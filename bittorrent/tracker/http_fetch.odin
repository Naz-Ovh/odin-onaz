package tracker

// Live HTTP fetch for the tracker package: dials through onaz:net/http, follows
// at most five redirects, caps replies at 1 MiB, and resolves DNS-named
// dictionary peers. Parsing and URL building live in http_tracker.odin.

import "onaz:net/http"
import "core:mem"
import "core:net"
import "core:strings"
import "core:time"

MAX_TRACKER_REDIRECTS :: 5
TRACKER_FETCH_TIMEOUT :: 15 * time.Second

// ---- live HTTP fetch ----

close_and_free_conn :: proc(conn: ^http.Conn, allocator: mem.Allocator) {
	http.close(conn)
	free(conn, allocator)
}

// fetch_tracker_body owns url and frees it on every path.
fetch_tracker_body :: proc(url_in: string, allocator := context.allocator) -> ([]u8, Tracker_Error) {
	current_url := url_in
	for redirect in 0 ..= MAX_TRACKER_REDIRECTS {
		conn, merr := new(http.Conn, allocator)
		if merr != nil {
			delete(current_url, allocator)
			return nil, out_of_memory_error()
		}
		if derr := http.dial(conn, current_url, allocator); derr != nil {
			close_and_free_conn(conn, allocator)
			delete(current_url, allocator)
			return nil, http_wrap(derr)
		}
		if serr := net.set_option(conn.tcp, net.Socket_Option.Receive_Timeout, TRACKER_FETCH_TIMEOUT); serr != nil {
			close_and_free_conn(conn, allocator)
			delete(current_url, allocator)
			return nil, net_wrap(net.Network_Error(serr))
		}
		if serr := http.send(conn, http.Request{method = .GET, url = current_url}); serr != nil {
			close_and_free_conn(conn, allocator)
			delete(current_url, allocator)
			return nil, http_wrap(serr)
		}
		resp, rerr := http.read_head(conn, allocator)
		if rerr != nil {
			close_and_free_conn(conn, allocator)
			delete(current_url, allocator)
			return nil, http_wrap(rerr)
		}
		if resp.status >= 300 && resp.status < 400 {
			if redirect == MAX_TRACKER_REDIRECTS {
				http.free_response(resp, allocator)
				close_and_free_conn(conn, allocator)
				delete(current_url, allocator)
				return nil, invalid_error("too many tracker redirects")
			}
			next_owned, redir_err := tracker_redirect(resp, current_url, allocator)
			http.free_response(resp, allocator)
			close_and_free_conn(conn, allocator)
			if redir_err.kind != .None {
				delete(current_url, allocator)
				return nil, redir_err
			}
			delete(current_url, allocator)
			current_url = next_owned
			continue
		}
		if resp.status < 200 || resp.status >= 300 {
			message := status_message(resp.status, allocator)
			http.free_response(resp, allocator)
			close_and_free_conn(conn, allocator)
			delete(current_url, allocator)
			if message == "" {
				return nil, invalid_error("tracker http error")
			}
			return nil, Tracker_Error{kind = .Tracker, message = message, message_owned = true}
		}
		if content_length, has_length := resp.content_length.(u64); has_length && content_length > u64(MAX_BODY) {
			http.free_response(resp, allocator)
			close_and_free_conn(conn, allocator)
			delete(current_url, allocator)
			return nil, invalid_error("tracker reply exceeds 1 MiB")
		}
		body, berr := read_tracker_body(conn, allocator)
		http.free_response(resp, allocator)
		close_and_free_conn(conn, allocator)
		delete(current_url, allocator)
		if berr.kind != .None {
			if body != nil {
				delete(body, allocator)
			}
			return nil, berr
		}
		return body, Tracker_Error{}
	}
	delete(current_url, allocator)
	return nil, invalid_error("too many tracker redirects")
}

// tracker_redirect resolves and validates one redirect target, returning
// it owned with allocator. The caller still owns resp and current_url.
tracker_redirect :: proc(resp: http.Response, current_url: string, allocator: mem.Allocator) -> (string, Tracker_Error) {
	location := http.header(resp, "Location")
	if len(location) == 0 {
		return "", invalid_error("tracker redirect has no location")
	}
	next_url, nerr := http.resolve_location(current_url, location, context.temp_allocator)
	if nerr != nil {
		return "", http_wrap(nerr)
	}
	parsed_next, perr := http.parse_url(next_url)
	is_https := parsed_next.scheme == "https" || parsed_next.scheme == "HTTPS"
	was_https := strings.has_prefix(current_url, "https://") || strings.has_prefix(current_url, "HTTPS://")
	if perr != nil || len(parsed_next.userinfo) > 0 || parsed_next.has_password || (was_https && !is_https) {
		return "", invalid_error("invalid tracker redirect")
	}
	owned_next, oerr := strings.clone(next_url, allocator)
	if oerr != nil {
		return "", out_of_memory_error()
	}
	return owned_next, Tracker_Error{}
}

status_message :: proc(status: u16, allocator := context.allocator) -> string {
	b := strings.builder_make(allocator)
	strings.write_string(&b, "Tracker HTTP ")
	write_u64_decimal(&b, u64(status))
	return strings.to_string(b)
}

read_tracker_body :: proc(conn: ^http.Conn, allocator: mem.Allocator) -> ([]u8, Tracker_Error) {
	body := make([dynamic]u8, 0, 8192, allocator)
	buf := make([]u8, 8192, allocator)
	defer delete(buf, allocator)
	for {
		count, done, berr := http.read_body(conn, buf)
		if berr != nil {
			delete(body)
			return nil, http_wrap(berr)
		}
		if count > 0 {
			if len(body) + count > MAX_BODY {
				delete(body)
				return nil, invalid_error("tracker reply exceeds 1 MiB")
			}
			for i in 0 ..< count {
				_, aerr := append(&body, buf[i])
				if aerr != nil {
					delete(body)
					return nil, out_of_memory_error()
				}
			}
		}
		if done {
			break
		}
		if count == 0 {
			break
		}
	}
	exact := make([]u8, len(body), allocator)
	copy(exact, body[:])
	delete(body)
	return exact, Tracker_Error{}
}

resolve_host_peers :: proc(resp: ^Announce_Response, allocator: mem.Allocator) -> Tracker_Error {
	if len(resp.host_peers) == 0 {
		return Tracker_Error{}
	}
	peers := make([dynamic]Peer_Addr, 0, len(resp.peers) + 8, allocator)
	for peer in resp.peers {
		_, aerr := append(&peers, peer)
		if aerr != nil {
			delete(peers)
			return out_of_memory_error()
		}
	}
	for host_peer in resp.host_peers {
		added := 0
		hostport, cerr := strings.concatenate([]string{host_peer.host, ":", port_text(host_peer.port)}, context.temp_allocator)
		if cerr == nil {
			ep4, err4 := net.resolve_ip4(hostport)
			if err4 == nil && added < 8 && len(peers) < MAX_PEERS {
				if push_peer_dyn(&peers, peer_from_endpoint(net.Endpoint{address = ep4.address, port = int(host_peer.port)})) {
					added += 1
				}
			}
			ep6, err6 := net.resolve_ip6(hostport)
			if err6 == nil && added < 8 && len(peers) < MAX_PEERS {
				if push_peer_dyn(&peers, peer_from_endpoint(net.Endpoint{address = ep6.address, port = int(host_peer.port)})) {
					added += 1
				}
			}
		}
	}
	sorted := sort_dedup_peers_slice(peers[:])
	exact := make([]Peer_Addr, len(sorted), allocator)
	copy(exact, sorted)
	delete(peers)
	for host_peer in resp.host_peers {
		if len(host_peer.host) > 0 {
			delete(host_peer.host, allocator)
		}
	}
	delete(resp.host_peers, allocator)
	resp.host_peers = nil
	if len(resp.peers) > 0 {
		delete(resp.peers, allocator)
	}
	resp.peers = exact
	return Tracker_Error{}
}

port_text :: proc(port: u16) -> string {
	// Only used inside a temp-allocator concatenation; the digits and the
	// string both live in temp memory for the resolve call.
	scratch := make([]u8, 5, context.temp_allocator)
	digits: [5]u8
	at := 5
	value := int(port)
	for {
		at -= 1
		digits[at] = '0' + u8(value % 10)
		value /= 10
		if value == 0 {
			break
		}
	}
	copy(scratch, digits[at:])
	return transmute(string)scratch[:5 - at]
}
