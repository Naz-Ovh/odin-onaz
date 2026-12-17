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

// fetch_tracker_body owns url_in and frees it on every path (the
// http_announce/http_scrape callers rely on that), following at
// most MAX_TRACKER_REDIRECTS redirects through http.request, with
// the 1 MiB reply cap enforced there. The returned body is owned
// with allocator.
fetch_tracker_body :: proc(url_in: string, allocator := context.allocator) -> ([]u8, Tracker_Error) {
	defer delete(url_in, allocator)
	res, ferr := http.request(
		.GET,
		url_in,
		nil,
		http.Options{
			max_redirects = MAX_TRACKER_REDIRECTS,
			max_body_bytes = MAX_BODY,
			timeout = TRACKER_FETCH_TIMEOUT,
		},
		allocator,
	)
	if ferr != nil {
		return nil, http_wrap(ferr)
	}
	if res.status < 200 || res.status >= 300 {
		message := status_message(res.status, allocator)
		http.result_destroy(&res)
		return nil, Tracker_Error{kind = .Tracker, message = message, message_owned = true}
	}
	body, berr := http.body_read_all(&res)
	http.result_destroy(&res)
	if berr != nil {
		return nil, http_wrap(berr)
	}
	return body, Tracker_Error{}
}

status_message :: proc(status: u16, allocator := context.allocator) -> string {
	b := strings.builder_make(allocator)
	strings.write_string(&b, "Tracker HTTP ")
	write_u64_decimal(&b, u64(status))
	return strings.to_string(b)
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
