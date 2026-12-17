package tracker

// HTTP/HTTPS tracker announce and scrape (BEP 3 announce, BEP 23 compact
// peers). Parsing is a port of the Rust fdm-tracker parse.rs/limits.rs/
// http.rs behavior; live fetches go through onaz:net/http with at most five
// redirects and a 1 MiB reply cap.

import "onaz:bittorrent/bencode"
import "onaz:net/http"
import "core:mem"
import "core:net"
import "core:slice"
import "core:strings"

http_wrap :: proc "contextless" (err: http.Error) -> Tracker_Error {
	return Tracker_Error{kind = .Http, message = "http error", http_error = err}
}

net_wrap :: proc "contextless" (err: net.Network_Error) -> Tracker_Error {
	return Tracker_Error{kind = .Network, message = "network error", net_error = err}
}

// ---- bencode limits (Rust limits.rs preflight) ----

bencode_preflight :: proc(data: []u8) -> Tracker_Error {
	at := 0
	nodes := 0
	depth := 0
	for at < len(data) {
		byte_now := data[at]
		switch {
		case byte_now == 'e':
			if depth == 0 {
				return invalid_error("unexpected bencode end")
			}
			depth -= 1
			at += 1
			continue
		case byte_now == 'l' || byte_now == 'd':
			if depth == 64 {
				return invalid_error("tracker bencode nesting exceeds 64")
			}
			depth += 1
			at += 1
		case byte_now == 'i':
			end := -1
			for i in at + 1 ..< len(data) {
				if data[i] == 'e' {
					end = i - (at + 1)
					break
				}
			}
			if end < 0 {
				return invalid_error("truncated bencode integer")
			}
			next := at + end
			if next < at || next + 2 < next || next + 2 > len(data) + 1 {
				return invalid_error("bencode offset overflow")
			}
			at = next + 2
		case byte_now >= '0' && byte_now <= '9':
			length := 0
			for at < len(data) && data[at] >= '0' && data[at] <= '9' {
				digit := int(data[at] - '0')
				if length > (max(int) - digit) / 10 {
					return invalid_error("bencode string length overflow")
				}
				length = length * 10 + digit
				at += 1
			}
			if at >= len(data) || data[at] != ':' {
				return invalid_error("invalid bencode string length")
			}
			at += 1
			if length > len(data) - at {
				return invalid_error("truncated bencode string")
			}
			at += length
		case:
			return invalid_error("invalid bencode token")
		}
		nodes += 1
		if nodes > 16384 {
			return invalid_error("tracker reply exceeds 16384 bencode nodes")
		}
	}
	return Tracker_Error{}
}

decode_tracker_root :: proc(data: []u8, allocator := context.allocator) -> (bencode.Value, Tracker_Error) {
	if len(data) > MAX_BODY {
		return nil, invalid_error("tracker reply exceeds 1 MiB")
	}
	if err := bencode_preflight(data); err.kind != .None {
		return nil, err
	}
	value, berr := bencode.decode(data, allocator)
	if berr.kind != .None {
		return nil, Tracker_Error{kind = .Bencode, message = "bencode error", bencode_error = berr}
	}
	return value, Tracker_Error{}
}

// ---- dictionary helpers ----

dict_count :: proc(d: ^bencode.Dict, key: string) -> (Maybe(u32), Tracker_Error) {
	value := bencode.dict_get(d, key)
	if value == nil {
		return nil, Tracker_Error{}
	}
	number, ok := bencode.value_as_int(value^)
	if !ok || number < 0 || u64(number) > u64(max(u32)) {
		return nil, invalid_error("invalid tracker integer")
	}
	return u32(number), Tracker_Error{}
}

dict_text :: proc(d: ^bencode.Dict, key: string, allocator := context.allocator) -> (Maybe(string), Tracker_Error) {
	value := bencode.dict_get(d, key)
	if value == nil {
		return nil, Tracker_Error{}
	}
	bytes, ok := bencode.value_as_bytes(value^)
	if !ok {
		return nil, invalid_error("invalid tracker message")
	}
	if len(bytes) > MAX_TEXT {
		return nil, invalid_error("tracker message is too long")
	}
	text, cloned := clone_lossy_text(bytes, allocator)
	if !cloned {
		return nil, out_of_memory_error()
	}
	return text, Tracker_Error{}
}

// tracker_failure returns a Tracker error when the dict carries a failure
// reason; the error message is owned with allocator.
tracker_failure :: proc(d: ^bencode.Dict, allocator := context.allocator) -> Tracker_Error {
	for ki in 0 ..< 2 {
		key := ki == 0 ? "failure reason" : "failure_reason"
		value := bencode.dict_get(d, key)
		if value == nil {
			continue
		}
		bytes, ok := bencode.value_as_bytes(value^)
		if !ok {
			return invalid_error("invalid tracker message")
		}
		if len(bytes) > MAX_TEXT {
			return invalid_error("tracker message is too long")
		}
		text, cloned := clone_lossy_text(bytes, allocator)
		if !cloned {
			return out_of_memory_error()
		}
		return Tracker_Error{kind = .Tracker, message = text, message_owned = true}
	}
	return Tracker_Error{}
}

// ---- compact peer lists ----

push_peer_dyn :: proc(peers: ^[dynamic]Peer_Addr, peer: Peer_Addr) -> bool {
	if !peer_is_usable(peer) {
		return true
	}
	_, err := append(peers, peer)
	return err == nil
}

parse_compact_peers :: proc(data: []u8, ipv6: bool, peers: ^[dynamic]Peer_Addr) -> Tracker_Error {
	stride := ipv6 ? 18 : 6
	if len(data) % stride != 0 {
		return invalid_error("truncated compact peer list")
	}
	if len(peers^) > MAX_PEERS || len(data) / stride > MAX_PEERS - len(peers^) {
		return invalid_error("too many tracker peers")
	}
	for offset := 0; offset < len(data); offset += stride {
		peer: Peer_Addr
		if ipv6 {
			bytes: [16]u8
			copy(bytes[:], data[offset:offset + 16])
			port := (u16(data[offset + 16]) << 8) | u16(data[offset + 17])
			peer = peer_ipv6(bytes, port)
		} else {
			octets: [4]u8
			copy(octets[:], data[offset:offset + 4])
			port := (u16(data[offset + 4]) << 8) | u16(data[offset + 5])
			peer = peer_ipv4(octets, port)
		}
		if !push_peer_dyn(peers, peer) {
			return out_of_memory_error()
		}
	}
	return Tracker_Error{}
}

sort_dedup_peers_slice :: proc(peers: []Peer_Addr) -> []Peer_Addr {
	if len(peers) < 2 {
		return peers
	}
	slice.sort_by(peers, peer_less)
	kept := 1
	for i in 1 ..< len(peers) {
		if peers[i].address != peers[kept - 1].address || peers[i].port != peers[kept - 1].port {
			peers[kept] = peers[i]
			kept += 1
		}
	}
	return peers[:kept]
}

// ---- announce response parsing ----

announce_parse_cleanup :: proc(value: bencode.Value, peers: ^[dynamic]Peer_Addr, hosts: ^[dynamic]Host_Peer, allocator: mem.Allocator) {
	for host_peer in hosts^ {
		if len(host_peer.host) > 0 {
			delete(host_peer.host, allocator)
		}
	}
	delete(hosts^)
	delete(peers^)
	bencode.value_destroy(value, allocator)
}

parse_announce_response :: proc(data: []u8, allocator := context.allocator) -> (Announce_Response, Tracker_Error) {
	value, derr := decode_tracker_root(data, allocator)
	if derr.kind != .None {
		return {}, derr
	}
	dict, is_dict := bencode.value_as_dict(value)
	if !is_dict {
		bencode.value_destroy(value, allocator)
		return {}, invalid_error("tracker reply is not a dictionary")
	}
	if ferr := tracker_failure(&dict, allocator); ferr.kind != .None {
		bencode.value_destroy(value, allocator)
		return {}, ferr
	}
	interval_maybe, ierr := dict_count(&dict, "interval")
	if ierr.kind != .None {
		bencode.value_destroy(value, allocator)
		return {}, ierr
	}
	interval, has_interval := interval_maybe.(u32)
	if !has_interval {
		bencode.value_destroy(value, allocator)
		return {}, invalid_error("missing tracker interval")
	}
	if interval == 0 {
		bencode.value_destroy(value, allocator)
		return {}, invalid_error("tracker interval must be positive")
	}
	peers := make([dynamic]Peer_Addr, 0, 16, allocator)
	hosts := make([dynamic]Host_Peer, 0, allocator)
	peers_value := bencode.dict_get(&dict, "peers")
	if peers_value != nil {
		switch peers_variant in peers_value^ {
		case []u8:
			if perr := parse_compact_peers(peers_variant, false, &peers); perr.kind != .None {
				announce_parse_cleanup(value, &peers, &hosts, allocator)
				return {}, perr
			}
		case bencode.List:
			if len(peers_variant.items) > MAX_PEERS {
				announce_parse_cleanup(value, &peers, &hosts, allocator)
				return {}, invalid_error("too many tracker peers")
			}
			for item in peers_variant.items {
				peer_dict, item_is_dict := bencode.value_as_dict(item)
				if !item_is_dict {
					announce_parse_cleanup(value, &peers, &hosts, allocator)
					return {}, invalid_error("invalid peer dictionary")
				}
				if perr := parse_dict_peer(&peer_dict, &peers, &hosts, allocator); perr.kind != .None {
					announce_parse_cleanup(value, &peers, &hosts, allocator)
					return {}, perr
				}
			}
		case i64, bencode.Dict:
			announce_parse_cleanup(value, &peers, &hosts, allocator)
			return {}, invalid_error("invalid peers field")
		}
	} else if bencode.dict_get(&dict, "peers6") == nil {
		announce_parse_cleanup(value, &peers, &hosts, allocator)
		return {}, invalid_error("missing tracker peers")
	}
	if peers6_value := bencode.dict_get(&dict, "peers6"); peers6_value != nil {
		peers6_bytes, is_bytes := bencode.value_as_bytes(peers6_value^)
		if !is_bytes {
			announce_parse_cleanup(value, &peers, &hosts, allocator)
			return {}, invalid_error("invalid peers6 field")
		}
		if perr := parse_compact_peers(peers6_bytes, true, &peers); perr.kind != .None {
			announce_parse_cleanup(value, &peers, &hosts, allocator)
			return {}, perr
		}
	}
	return finish_announce_response(value, &dict, u64(interval), peers, hosts, allocator)
}

parse_dict_peer :: proc(peer_dict: ^bencode.Dict, peers: ^[dynamic]Peer_Addr, hosts: ^[dynamic]Host_Peer, allocator: mem.Allocator) -> Tracker_Error {
	ip_bytes, ip_ok := bencode.dict_get_bytes(peer_dict, "ip")
	if !ip_ok {
		return invalid_error("invalid peer ip")
	}
	if len(ip_bytes) > 255 {
		return invalid_error("peer hostname is too long")
	}
	port_number, port_ok := bencode.dict_get_int(peer_dict, "port")
	if !port_ok || port_number < 0 || port_number > i64(max(u16)) {
		return invalid_error("invalid peer port")
	}
	port := u16(port_number)
	ip_text := transmute(string)ip_bytes
	if addr4, parsed4 := net.parse_ip4_address(ip_text); parsed4 {
		if !push_peer_dyn(peers, Peer_Addr{address = addr4, port = port}) {
			return out_of_memory_error()
		}
		return Tracker_Error{}
	}
	if addr6, parsed6 := net.parse_ip6_address(ip_text); parsed6 {
		if !push_peer_dyn(peers, Peer_Addr{address = addr6, port = port}) {
			return out_of_memory_error()
		}
		return Tracker_Error{}
	}
	valid_host := port != 0 && len(ip_bytes) > 0 && len(hosts^) < MAX_HOST_PEERS
	if valid_host {
		for b in ip_bytes {
			is_alnum := (b >= '0' && b <= '9') || (b >= 'A' && b <= 'Z') || (b >= 'a' && b <= 'z')
			if !is_alnum && b != '.' && b != '-' {
				valid_host = false
			}
		}
	}
	if !valid_host {
		return invalid_error("invalid peer hostname or too many dns peers")
	}
	host, cloned := strings.clone(ip_text, allocator)
	if cloned != nil {
		return out_of_memory_error()
	}
	_, aerr := append(hosts, Host_Peer{host = host, port = port})
	if aerr != nil {
		delete(host, allocator)
		return out_of_memory_error()
	}
	return Tracker_Error{}
}

finish_announce_response :: proc(value: bencode.Value, dict: ^bencode.Dict, interval: u64, peers: [dynamic]Peer_Addr, hosts: [dynamic]Host_Peer, allocator: mem.Allocator) -> (Announce_Response, Tracker_Error) {
	resp: Announce_Response
	resp.interval = interval
	if min_interval, ierr := dict_count(dict, "min interval"); ierr.kind != .None {
		cleanup_partial_announce(&resp, peers, hosts, allocator)
		bencode.value_destroy(value, allocator)
		return {}, ierr
	} else if seconds, ok := min_interval.(u32); ok {
		resp.min_interval = u64(seconds)
	}
	if complete, cerr := dict_count(dict, "complete"); cerr.kind != .None {
		cleanup_partial_announce(&resp, peers, hosts, allocator)
		bencode.value_destroy(value, allocator)
		return {}, cerr
	} else if count, ok := complete.(u32); ok {
		resp.complete = count
	}
	if incomplete, ierr2 := dict_count(dict, "incomplete"); ierr2.kind != .None {
		cleanup_partial_announce(&resp, peers, hosts, allocator)
		bencode.value_destroy(value, allocator)
		return {}, ierr2
	} else if count, ok := incomplete.(u32); ok {
		resp.incomplete = count
	}
	if warning, werr := dict_text(dict, "warning message", allocator); werr.kind != .None {
		cleanup_partial_announce(&resp, peers, hosts, allocator)
		bencode.value_destroy(value, allocator)
		return {}, werr
	} else {
		resp.warning = warning
	}
	if tracker_id_value := bencode.dict_get(dict, "tracker id"); tracker_id_value != nil {
		tracker_bytes, is_bytes := bencode.value_as_bytes(tracker_id_value^)
		if !is_bytes {
			cleanup_partial_announce(&resp, peers, hosts, allocator)
			bencode.value_destroy(value, allocator)
			return {}, invalid_error("invalid tracker id")
		}
		if len(tracker_bytes) > MAX_TEXT {
			cleanup_partial_announce(&resp, peers, hosts, allocator)
			bencode.value_destroy(value, allocator)
			return {}, invalid_error("tracker id is too long")
		}
		copied := make([]u8, len(tracker_bytes), allocator)
		copy(copied, tracker_bytes)
		resp.tracker_id = copied
	}
	bencode.value_destroy(value, allocator)
	sorted := sort_dedup_peers_slice(peers[:])
	resp.peers = make([]Peer_Addr, len(sorted), allocator)
	copy(resp.peers, sorted)
	delete(peers)
	resp.host_peers = make([]Host_Peer, len(hosts), allocator)
	copy(resp.host_peers, hosts[:])
	delete(hosts)
	return resp, Tracker_Error{}
}

cleanup_partial_announce :: proc(resp: ^Announce_Response, peers: [dynamic]Peer_Addr, hosts: [dynamic]Host_Peer, allocator: mem.Allocator) {
	announce_response_destroy(resp, allocator)
	for host_peer in hosts {
		if len(host_peer.host) > 0 {
			delete(host_peer.host, allocator)
		}
	}
	delete(hosts)
	delete(peers)
}

// ---- scrape response parsing ----

parse_scrape_response :: proc(data: []u8, info_hash: [20]u8, allocator := context.allocator) -> (Scrape_Response, Tracker_Error) {
	value, derr := decode_tracker_root(data, allocator)
	if derr.kind != .None {
		return {}, derr
	}
	defer bencode.value_destroy(value, allocator)
	dict, is_dict := bencode.value_as_dict(value)
	if !is_dict {
		return {}, invalid_error("invalid scrape dictionary")
	}
	if ferr := tracker_failure(&dict, allocator); ferr.kind != .None {
		return {}, ferr
	}
	files, has_files := bencode.dict_get_dict(&dict, "files")
	if !has_files {
		return {}, invalid_error("scrape reply has no requested info hash")
	}
	hash_copy := info_hash
	hash_key := transmute(string)hash_copy[:]
	stats, has_stats := bencode.dict_get_dict(&files, hash_key)
	if !has_stats {
		return {}, invalid_error("scrape reply has no requested info hash")
	}
	return scrape_counts(&stats)
}

scrape_counts :: proc(stats: ^bencode.Dict) -> (Scrape_Response, Tracker_Error) {
	complete, cerr := required_count(stats, "complete")
	if cerr.kind != .None {
		return {}, cerr
	}
	incomplete, ierr := required_count(stats, "incomplete")
	if ierr.kind != .None {
		return {}, ierr
	}
	downloaded, derr := required_count(stats, "downloaded")
	if derr.kind != .None {
		return {}, derr
	}
	return Scrape_Response{complete = complete, incomplete = incomplete, downloaded = downloaded}, Tracker_Error{}
}

required_count :: proc(d: ^bencode.Dict, key: string) -> (u32, Tracker_Error) {
	count, err := dict_count(d, key)
	if err.kind != .None {
		return 0, err
	}
	value, ok := count.(u32)
	if !ok {
		return 0, invalid_error("missing scrape count")
	}
	return value, Tracker_Error{}
}

// ---- URL building ----

write_u64_decimal :: proc(b: ^strings.Builder, value: u64) {
	digits: [20]u8
	at := len(digits)
	remaining := value
	for {
		at -= 1
		digits[at] = '0' + u8(remaining % 10)
		remaining /= 10
		if remaining == 0 {
			break
		}
	}
	for i in at ..< len(digits) {
		strings.write_byte(b, digits[i])
	}
}

write_u32_hex8 :: proc(b: ^strings.Builder, value: u32) {
	hex_digits := "0123456789ABCDEF"
	for shift := 28; shift >= 0; shift -= 4 {
		strings.write_byte(b, hex_digits[(value >> uint(shift)) & 0xf])
	}
}

append_binary_param :: proc(b: ^strings.Builder, name: string, bytes: []u8, has_param: ^bool) {
	if has_param^ {
		strings.write_byte(b, '&')
	}
	strings.write_string(b, name)
	strings.write_byte(b, '=')
	hex_digits := "0123456789ABCDEF"
	for byte_now in bytes {
		strings.write_byte(b, '%')
		strings.write_byte(b, hex_digits[byte_now >> 4])
		strings.write_byte(b, hex_digits[byte_now & 15])
	}
	has_param^ = true
}

append_plain_param :: proc(b: ^strings.Builder, name: string, value: u64) {
	strings.write_byte(b, '&')
	strings.write_string(b, name)
	strings.write_byte(b, '=')
	write_u64_decimal(b, value)
}

strip_fragment :: proc "contextless" (url: string) -> string {
	if frag := strings.index_byte(url, '#'); frag >= 0 {
		return url[:frag]
	}
	return url
}

build_announce_url :: proc(base: string, req: Announce_Request, key: u32, tracker_id: []u8, allocator := context.allocator) -> (string, Tracker_Error) {
	if len(base) == 0 || len(base) > MAX_TEXT {
		return "", invalid_error("invalid tracker url")
	}
	if _, perr := http.parse_url(base); perr != nil {
		return "", http_wrap(perr)
	}
	clean := strip_fragment(base)
	query_at := strings.index_byte(clean, '?')
	has_query := query_at >= 0
	path_part := has_query ? clean[:query_at] : clean
	existing_query := has_query ? clean[query_at + 1:] : ""
	b := strings.builder_make(allocator)
	strings.write_string(&b, path_part)
	has_param := len(existing_query) > 0
	if has_param {
		strings.write_byte(&b, '?')
		strings.write_string(&b, existing_query)
	}
	if !has_param {
		strings.write_byte(&b, '?')
	}
	info_hash := req.info_hash
	append_binary_param(&b, "info_hash", info_hash[:], &has_param)
	peer_id := req.peer_id
	append_binary_param(&b, "peer_id", peer_id[:], &has_param)
	if tracker_id != nil {
		append_binary_param(&b, "trackerid", tracker_id, &has_param)
	}
	append_plain_param(&b, "port", u64(req.port))
	append_plain_param(&b, "uploaded", req.uploaded)
	append_plain_param(&b, "downloaded", req.downloaded)
	append_plain_param(&b, "left", req.left)
	strings.write_string(&b, "&compact=1")
	num_want := min(req.num_want, u32(2000))
	append_plain_param(&b, "numwant", u64(num_want))
	strings.write_string(&b, "&key=")
	write_u32_hex8(&b, key)
	switch req.event {
	case .None:
	case .Started:
		strings.write_string(&b, "&event=started")
	case .Stopped:
		strings.write_string(&b, "&event=stopped")
	case .Completed:
		strings.write_string(&b, "&event=completed")
	}
	return strings.to_string(b), Tracker_Error{}
}

build_scrape_url :: proc(base: string, info_hash: [20]u8, allocator := context.allocator) -> (string, Tracker_Error) {
	if len(base) == 0 || len(base) > MAX_TEXT {
		return "", invalid_error("invalid tracker url")
	}
	if _, perr := http.parse_url(base); perr != nil {
		return "", http_wrap(perr)
	}
	scheme_at := strings.index(base, "://")
	if scheme_at < 0 {
		return "", invalid_error("invalid tracker url")
	}
	path_start := strings.index_byte(base[scheme_at + 3:], '/')
	if path_start < 0 {
		return "", invalid_error("tracker url has no scrape endpoint")
	}
	path_start += scheme_at + 3
	path_end := len(base)
	for i in path_start ..< len(base) {
		if base[i] == '?' || base[i] == '#' {
			path_end = i
			break
		}
	}
	path := base[path_start:path_end]
	announce_at := strings.last_index(path, "announce")
	if announce_at < 0 {
		return "", invalid_error("tracker url has no scrape endpoint")
	}
	b := strings.builder_make(allocator)
	strings.write_string(&b, base[:path_start])
	strings.write_string(&b, path[:announce_at])
	strings.write_string(&b, "scrape")
	strings.write_string(&b, path[announce_at + 8:])
	has_param := false
	quest := strings.index_byte(base[path_end:], '?')
	if quest >= 0 {
		query_start := path_end + quest + 1
		query_end := len(base)
		if frag := strings.index_byte(base[query_start:], '#'); frag >= 0 {
			query_end = query_start + frag
		}
		existing_query := base[query_start:query_end]
		if len(existing_query) > 0 {
			strings.write_byte(&b, '?')
			strings.write_string(&b, existing_query)
			has_param = true
		}
	}
	if !has_param {
		strings.write_byte(&b, '?')
	}
	hash_copy := info_hash
	append_binary_param(&b, "info_hash", hash_copy[:], &has_param)
	return strings.to_string(b), Tracker_Error{}
}

// http_announce performs one live HTTP(S) announce. tracker_id is the
// previous tracker id (nil on the first announce); any new id arrives in
// the response.
http_announce :: proc(base_url: string, req: Announce_Request, key: u32, tracker_id: []u8, allocator := context.allocator) -> (Announce_Response, Tracker_Error) {
	if req.port == 0 {
		return {}, invalid_error("announce listen port must be nonzero")
	}
	url, uerr := build_announce_url(base_url, req, key, tracker_id, allocator)
	if uerr.kind != .None {
		return {}, uerr
	}
	body, ferr := fetch_tracker_body(url, allocator)
	if ferr.kind != .None {
		return {}, ferr
	}
	resp, perr := parse_announce_response(body, allocator)
	delete(body, allocator)
	if perr.kind != .None {
		return {}, perr
	}
	if rerr := resolve_host_peers(&resp, allocator); rerr.kind != .None {
		announce_response_destroy(&resp, allocator)
		return {}, rerr
	}
	return resp, Tracker_Error{}
}

// http_scrape performs one live HTTP(S) scrape.
http_scrape :: proc(base_url: string, info_hash: [20]u8, allocator := context.allocator) -> (Scrape_Response, Tracker_Error) {
	url, uerr := build_scrape_url(base_url, info_hash, allocator)
	if uerr.kind != .None {
		return {}, uerr
	}
	body, ferr := fetch_tracker_body(url, allocator)
	if ferr.kind != .None {
		return {}, ferr
	}
	resp, perr := parse_scrape_response(body, info_hash, allocator)
	delete(body, allocator)
	return resp, perr
}
