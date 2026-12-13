package bencode

// Magnet links (BEP 9, BEP 53): magnet:?xt=urn:btih:<hash>&dn=..&tr=..
// Both 40-char hex and 32-char base32 v1 hashes parse. V2 hashes
// (xt=urn:btmh:1220<64 hex>, the SHA-256 multihash) also parse and are
// kept alongside v1; a link with only a v2 hash is accepted (the brief
// differs from the Rust reference here, which rejected v2-only links).
// When both are present, the v1 hash is primary (info_hash/has_v1).

import "core:mem"
import "core:strings"

MAX_MAGNET_URI :: 64 * 1024
MAX_MAGNET_LIST :: 200
MAX_SELECTED :: 100_000

// Magnet_Error is why a magnet link was rejected. None means success.
Magnet_Error :: enum {
	None,
	Not_Magnet,
	Missing_Hash,
	Bad_Hash,
	Too_Long,
	Out_Of_Memory,
}

// Magnet is a parsed magnet link. Strings and slices are owned with the
// allocator given to parse_magnet; free with magnet_destroy.
Magnet :: struct {
	info_hash:    [20]u8,
	has_v1:       bool,
	info_hash_v2: [32]u8,
	has_v2:       bool,
	display_name: Maybe(string),
	trackers:     []string,
	peers:        []string,
	web_seeds:    []string,
	exact_length: Maybe(u64),
	select_only:  []u32,
	has_select_only: bool,
}

// magnet_destroy frees everything parse_magnet allocated.
magnet_destroy :: proc(m: ^Magnet, allocator := context.allocator) {
	if m == nil {
		return
	}
	if s, ok := m.display_name.(string); ok && len(s) > 0 {
		delete(s, allocator)
	}
	destroy_string_slice(m.trackers, allocator)
	destroy_string_slice(m.peers, allocator)
	destroy_string_slice(m.web_seeds, allocator)
	if len(m.select_only) > 0 {
		delete(m.select_only, allocator)
	}
	m^ = Magnet{}
}

destroy_string_slice :: proc(items: []string, allocator: mem.Allocator) {
	for s in items {
		if len(s) > 0 {
			delete(s, allocator)
		}
	}
	if len(items) > 0 {
		delete(items, allocator)
	}
}

// info_hash_from_hex parses 40 hex digits (either case).
info_hash_from_hex :: proc(s: string) -> ([20]u8, bool) {
	out: [20]u8
	if decode_hex_exact(out[:], s) {
		return out, true
	}
	return out, false
}

// info_hash_from_base32 parses 32 RFC 4648 base32 chars (either case).
info_hash_from_base32 :: proc(s: string) -> ([20]u8, bool) {
	return decode_base32_20(s)
}

hash_v2_from_hex :: proc(s: string) -> ([32]u8, bool) {
	out: [32]u8
	if decode_hex_exact(out[:], s) {
		return out, true
	}
	return out, false
}

magnet_state :: struct {
	m:             Magnet,
	trackers:      [dynamic]string,
	peers:         [dynamic]string,
	web_seeds:     [dynamic]string,
	v1_seen:       bool,
	v2_valid:      bool,
	v2_bad:        bool,
	failed:        bool,
}

destroy_magnet_state :: proc(st: ^magnet_state, allocator: mem.Allocator) {
	if s, ok := st.m.display_name.(string); ok && len(s) > 0 {
		delete(s, allocator)
	}
	if len(st.m.select_only) > 0 {
		delete(st.m.select_only, allocator)
	}
	destroy_dyn_strings(st.trackers, allocator)
	destroy_dyn_strings(st.peers, allocator)
	destroy_dyn_strings(st.web_seeds, allocator)
}

// parse_magnet parses a magnet: URI.
parse_magnet :: proc(uri: string, allocator := context.allocator) -> (Magnet, Magnet_Error) {
	if len(uri) > MAX_MAGNET_URI {
		return Magnet{}, .Too_Long
	}
	u := trimmed(uri)
	if !has_prefix_ignore_case(u, "magnet:?") {
		return Magnet{}, .Not_Magnet
	}
	st: magnet_state
	st.trackers = make([dynamic]string, allocator)
	st.peers = make([dynamic]string, allocator)
	st.web_seeds = make([dynamic]string, allocator)
	query := u[8:]
	apply_query(&st, query, allocator)
	if st.failed {
		destroy_magnet_state(&st, allocator)
		return Magnet{}, .Out_Of_Memory
	}
	if !st.m.has_v1 {
		if st.v1_seen {
			destroy_magnet_state(&st, allocator)
			return Magnet{}, .Bad_Hash
		}
		if st.v2_bad && !st.v2_valid {
			destroy_magnet_state(&st, allocator)
			return Magnet{}, .Bad_Hash
		}
		if !st.v2_valid {
			destroy_magnet_state(&st, allocator)
			return Magnet{}, .Missing_Hash
		}
	}
	st.m.trackers = dyn_to_strings(st.trackers)
	st.m.peers = dyn_to_strings(st.peers)
	st.m.web_seeds = dyn_to_strings(st.web_seeds)
	return st.m, .None
}

dyn_to_strings :: proc(dyn: [dynamic]string) -> []string {
	if len(dyn) == 0 {
		delete(dyn)
		return nil
	}
	return dyn[:]
}

// apply_query walks the &-separated params (borrowed views, no copies
// beyond the decoded values apply_param owns).
apply_query :: proc(st: ^magnet_state, query: string, allocator: mem.Allocator) {
	start := 0
	for start <= len(query) {
		end := start
		for end < len(query) && query[end] != '&' {
			end += 1
		}
		param := query[start:end]
		eq := -1
		for i in 0 ..< len(param) {
			if param[i] == '=' {
				eq = i
				break
			}
		}
		if eq >= 0 {
			apply_param(st, param[:eq], param[eq + 1:], allocator)
			if st.failed {
				return
			}
		}
		if end >= len(query) {
			break
		}
		start = end + 1
	}
}

apply_param :: proc(st: ^magnet_state, key: string, value: string, allocator: mem.Allocator) {
	if eq_ignore_case(key, "xt") {
		apply_xt(st, value, allocator)
	} else if eq_ignore_case(key, "dn") {
		apply_dn(st, value, allocator)
	} else if eq_ignore_case(key, "xl") {
		apply_xl(st, value, allocator)
	} else if eq_ignore_case(key, "so") {
		apply_so(st, value, allocator)
	} else if eq_ignore_case(key, "x.pe") {
		apply_list_value(st, &st.peers, value, allocator)
	} else if eq_ignore_case(key, "ws") {
		apply_list_value(st, &st.web_seeds, value, allocator)
	} else if is_tracker_key(key) {
		apply_list_value(st, &st.trackers, value, allocator)
	}
}

is_tracker_key :: proc(key: string) -> bool {
	if eq_ignore_case(key, "tr") {
		return true
	}
	if len(key) > 3 && eq_ignore_case(key[:3], "tr.") {
		_, ok := parse_u32_decimal(key[3:])
		return ok
	}
	return false
}

apply_xt :: proc(st: ^magnet_state, value: string, allocator: mem.Allocator) {
	decoded, ok := percent_decode(value, false, allocator)
	if !ok {
		st.failed = true
		return
	}
	defer if len(decoded) > 0 {
		delete(decoded, allocator)
	}
	if has_prefix_ignore_case(decoded, "urn:btih:") {
		if st.v1_seen {
			return
		}
		st.v1_seen = true
		rest := trimmed(decoded[9:])
		if len(rest) == 40 {
			if h, hok := info_hash_from_hex(rest); hok {
				st.m.info_hash = h
				st.m.has_v1 = true
			}
		} else if len(rest) == 32 {
			if h, hok := info_hash_from_base32(rest); hok {
				st.m.info_hash = h
				st.m.has_v1 = true
			}
		}
		return
	}
	if has_prefix_ignore_case(decoded, "urn:btmh:") {
		apply_btmh(st, trimmed(decoded[9:]))
	}
}

// apply_btmh parses a v2 multihash hex string: "1220" + 64 hex digits,
// or a bare 64 hex digits.
apply_btmh :: proc(st: ^magnet_state, rest: string) {
	hex_part := rest
	if len(rest) == 68 && rest[:4] == "1220" {
		hex_part = rest[4:]
	}
	if len(hex_part) != 64 {
		st.v2_bad = true
		return
	}
	if h, ok := hash_v2_from_hex(hex_part); ok {
		st.m.info_hash_v2 = h
		st.m.has_v2 = true
		st.v2_valid = true
	} else {
		st.v2_bad = true
	}
}

apply_dn :: proc(st: ^magnet_state, value: string, allocator: mem.Allocator) {
	if _, has := st.m.display_name.(string); has {
		return
	}
	decoded, ok := percent_decode(value, true, allocator)
	if !ok {
		st.failed = true
		return
	}
	defer if len(decoded) > 0 {
		delete(decoded, allocator)
	}
	name := trimmed(decoded)
	if name == "" {
		return
	}
	cloned, cerr := strings.clone(name, allocator)
	if cerr != nil {
		st.failed = true
		return
	}
	st.m.display_name = cloned
}

apply_xl :: proc(st: ^magnet_state, value: string, allocator: mem.Allocator) {
	if _, has := st.m.exact_length.(u64); has {
		return
	}
	decoded, ok := percent_decode(value, false, allocator)
	if !ok {
		st.failed = true
		return
	}
	defer if len(decoded) > 0 {
		delete(decoded, allocator)
	}
	if n, nok := parse_u64_decimal(trimmed(decoded)); nok {
		st.m.exact_length = n
	}
}

apply_so :: proc(st: ^magnet_state, value: string, allocator: mem.Allocator) {
	if st.m.has_select_only {
		return
	}
	decoded, ok := percent_decode(value, false, allocator)
	if !ok {
		st.failed = true
		return
	}
	defer if len(decoded) > 0 {
		delete(decoded, allocator)
	}
	sel, status := parse_selection(decoded, allocator)
	switch status {
	case .Ok:
		st.m.select_only = sel
		st.m.has_select_only = true
	case .Invalid:
	case .Out_Of_Memory:
		st.failed = true
	}
}

apply_list_value :: proc(st: ^magnet_state, list: ^[dynamic]string, value: string, allocator: mem.Allocator) {
	decoded, ok := percent_decode(value, false, allocator)
	if !ok {
		st.failed = true
		return
	}
	defer if len(decoded) > 0 {
		delete(decoded, allocator)
	}
	if !push_unique(list, trimmed(decoded), allocator) {
		st.failed = true
	}
}

// push_unique appends a clone of url (already trimmed) unless empty,
// already present, or the list is at the cap. False means OOM only.
push_unique :: proc(list: ^[dynamic]string, url: string, allocator: mem.Allocator) -> bool {
	if url == "" || len(list^) >= MAX_MAGNET_LIST {
		return true
	}
	for prev in list^ {
		if prev == url {
			return true
		}
	}
	cloned, cerr := strings.clone(url, allocator)
	if cerr != nil {
		return false
	}
	_, aerr := append(list, cloned)
	if aerr != nil {
		if len(cloned) > 0 {
			delete(cloned, allocator)
		}
		return false
	}
	return true
}

Selection_Status :: enum {
	Ok,
	Invalid,
	Out_Of_Memory,
}

// parse_selection parses BEP 53 `so` values: "0,2,4-6" -> [0,2,4,5,6].
// Malformed or over-cap values are Invalid (the field stays unset).
parse_selection :: proc(value: string, allocator: mem.Allocator) -> ([]u32, Selection_Status) {
	if value == "" {
		return nil, .Invalid
	}
	dyn := make([dynamic]u32, allocator)
	start := 0
	for start <= len(value) {
		end := start
		for end < len(value) && value[end] != ',' {
			end += 1
		}
		part := value[start:end]
		first, last, ok := parse_selection_part(part)
		if !ok || first > last {
			delete(dyn)
			return nil, .Invalid
		}
		count := u64(last) - u64(first) + 1
		if u64(len(dyn)) + count > MAX_SELECTED {
			delete(dyn)
			return nil, .Invalid
		}
		for n: u64 = 0; n < count; n += 1 {
			_, aerr := append(&dyn, first + u32(n))
			if aerr != nil {
				delete(dyn)
				return nil, .Out_Of_Memory
			}
		}
		if end >= len(value) {
			break
		}
		start = end + 1
	}
	if len(dyn) == 0 {
		delete(dyn)
		return nil, .Invalid
	}
	return dyn[:], .Ok
}

parse_selection_part :: proc(part: string) -> (u32, u32, bool) {
	dash := -1
	for i in 0 ..< len(part) {
		if part[i] == '-' {
			dash = i
			break
		}
	}
	if dash < 0 {
		n, ok := parse_u32_decimal(part)
		return n, n, ok
	}
	first, ok1 := parse_u32_decimal(part[:dash])
	last, ok2 := parse_u32_decimal(part[dash + 1:])
	return first, last, ok1 && ok2
}

// ---- writing ----

// magnet_to_uri writes the canonical magnet:?xt=urn:btih:<hex>&dn=..
// form (v2-only magnets write the urn:btmh:1220 form).
magnet_to_uri :: proc(m: ^Magnet, allocator := context.allocator) -> (string, Magnet_Error) {
	if m == nil {
		return "", .Missing_Hash
	}
	buf := make([dynamic]u8, allocator)
	ok := dyn_push_string(&buf, "magnet:?xt=urn:")
	if m.has_v1 || !m.has_v2 {
		ok = ok && dyn_push_string(&buf, "btih:")
		ok = ok && hex_encode_into(&buf, m.info_hash[:])
		if m.has_v2 {
			ok = ok && dyn_push_string(&buf, "&xt=urn:btmh:1220")
			ok = ok && hex_encode_into(&buf, m.info_hash_v2[:])
		}
	} else {
		ok = ok && dyn_push_string(&buf, "btmh:1220")
		ok = ok && hex_encode_into(&buf, m.info_hash_v2[:])
	}
	if name, has := m.display_name.(string); has {
		ok = ok && push_uri_param(&buf, "dn", name)
	}
	if n, has := m.exact_length.(u64); has {
		digits: [20]u8
		ok = ok && push_uri_param(&buf, "xl", u64_to_string(n, &digits))
	}
	for tr in m.trackers {
		ok = ok && push_uri_param(&buf, "tr", tr)
	}
	for peer in m.peers {
		ok = ok && push_uri_param(&buf, "x.pe", peer)
	}
	for seed in m.web_seeds {
		ok = ok && push_uri_param(&buf, "ws", seed)
	}
	if m.has_select_only {
		ok = ok && dyn_push_string(&buf, "&so=")
		ok = ok && format_selection_into(&buf, m.select_only)
	}
	if !ok {
		delete(buf)
		return "", .Out_Of_Memory
	}
	res, cerr := strings.clone_from_bytes(buf[:], allocator)
	delete(buf)
	if cerr != nil {
		return "", .Out_Of_Memory
	}
	return res, .None
}

u64_to_string :: proc(n: u64, buf: ^[20]u8) -> string {
	digits: [20]u8
	at := len(digits)
	v := n
	for {
		at -= 1
		digits[at] = '0' + u8(v % 10)
		v /= 10
		if v == 0 {
			break
		}
	}
	copy(buf[:], digits[at:])
	return transmute(string)buf[:len(digits) - at]
}

hex_encode_into :: proc(buf: ^[dynamic]u8, data: []u8) -> bool {
	digits := "0123456789abcdef"
	for b in data {
		if !dyn_push_byte(buf, digits[b >> 4]) || !dyn_push_byte(buf, digits[b & 15]) {
			return false
		}
	}
	return true
}

push_uri_param :: proc(buf: ^[dynamic]u8, key: string, value: string) -> bool {
	if !dyn_push_byte(buf, '&') || !dyn_push_string(buf, key) || !dyn_push_byte(buf, '=') {
		return false
	}
	return percent_encode_into(buf, value)
}

percent_encode_into :: proc(buf: ^[dynamic]u8, value: string) -> bool {
	upper := "0123456789ABCDEF"
	for i in 0 ..< len(value) {
		b := value[i]
		if uri_needs_escape(b) {
			if !dyn_push_byte(buf, '%') || !dyn_push_byte(buf, upper[b >> 4]) || !dyn_push_byte(buf, upper[b & 15]) {
				return false
			}
		} else if !dyn_push_byte(buf, b) {
			return false
		}
	}
	return true
}

uri_needs_escape :: proc "contextless" (b: u8) -> bool {
	if b < 0x20 || b == 0x7f || b >= 0x80 {
		return true
	}
	switch b {
	case ' ', '"', '#', '%', '&', '+', '<', '=', '>', '?', '[', ']', '\\', '^', '`', '{', '|', '}':
		return true
	}
	return false
}

format_selection_into :: proc(buf: ^[dynamic]u8, indices: []u32) -> bool {
	i := 0
	first_out := true
	for i < len(indices) {
		start := indices[i]
		end := start
		i += 1
		for i < len(indices) && u64(end) + 1 == u64(indices[i]) {
			end = indices[i]
			i += 1
		}
		if !first_out {
			if !dyn_push_byte(buf, ',') {
				return false
			}
		}
		first_out = false
		digits: [20]u8
		if !dyn_push_string(buf, u32_to_string(start, &digits)) {
			return false
		}
		if end != start {
			if !dyn_push_byte(buf, '-') {
				return false
			}
			digits2: [20]u8
			if !dyn_push_string(buf, u32_to_string(end, &digits2)) {
				return false
			}
		}
	}
	return true
}

u32_to_string :: proc(n: u32, buf: ^[20]u8) -> string {
	return u64_to_string(u64(n), buf)
}

// magnet_name_or_hash is the display name, or the hex info hash (v1 when
// present, else v2) when there is none. Owned string.
magnet_name_or_hash :: proc(m: ^Magnet, allocator := context.allocator) -> (string, bool) {
	if m == nil {
		return "", false
	}
	if name, has := m.display_name.(string); has {
		cloned, cerr := strings.clone(name, allocator)
		if cerr != nil {
			return "", false
		}
		return cloned, true
	}
	if m.has_v1 || !m.has_v2 {
		return hex_encode(m.info_hash[:], allocator)
	}
	return hex_encode(m.info_hash_v2[:], allocator)
}