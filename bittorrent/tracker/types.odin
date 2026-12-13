package tracker

// Shared types for the tracker package: one announce/scrape vocabulary for
// the HTTP tracker (BEP 3/BEP 23) and the UDP tracker (BEP 15). All slices
// and strings in Announce_Response are owned with the allocator given to
// the producing proc and freed with announce_response_destroy.

import "onaz:bittorrent/bencode"
import "onaz:net/http"
import "core:net"
import "core:unicode/utf8"

MAX_BODY :: 1_048_576
MAX_PEERS :: 2000
MAX_TEXT :: 4096
MAX_HOST_PEERS :: 32

// Peer_Addr is one tracker-supplied peer. The zero value (nil address,
// port 0) is invalid and is dropped by the parsers.
Peer_Addr :: struct {
	address: net.Address,
	port:    u16,
}

// Host_Peer is a dictionary-format peer named by a DNS host instead of an
// IP literal. The HTTP layer resolves these after parsing.
Host_Peer :: struct {
	host: string,
	port: u16,
}

// Announce_Event is the BEP 3 event parameter (UDP codes differ: none 0,
// completed 1, started 2, stopped 3; see udp_announce_request).
Announce_Event :: enum {
	None,
	Started,
	Stopped,
	Completed,
}

// Announce_Request carries one peer's counters into an announce.
Announce_Request :: struct {
	info_hash:  [20]u8,
	peer_id:    [20]u8,
	port:       u16,
	uploaded:   u64,
	downloaded: u64,
	left:       u64,
	event:      Announce_Event,
	num_want:   u32,
}

// Announce_Response is one successful announce. interval and min_interval
// are seconds. warning is nil when the tracker sent no message.
Announce_Response :: struct {
	interval:     u64,
	min_interval: Maybe(u64),
	complete:     Maybe(u32),
	incomplete:   Maybe(u32),
	peers:        []Peer_Addr,
	tracker_id:   []u8,
	warning:      Maybe(string),
	host_peers:   []Host_Peer,
}

// Scrape_Response is one scrape result: swarm counts for one info hash.
Scrape_Response :: struct {
	complete:   u32,
	incomplete: u32,
	downloaded: u32,
}

// Tracker_Error_Kind is what went wrong, at the level the caller acts on.
Tracker_Error_Kind :: enum {
	None,
	Invalid,
	Tracker,
	Http,
	Network,
	Timeout,
	Bencode,
	Out_Of_Memory,
}

// Tracker_Error carries a static message for Invalid, an owned message
// (freed with tracker_error_destroy) for Tracker failures, and the wrapped
// transport error for Http/Network/Bencode kinds.
Tracker_Error :: struct {
	kind:           Tracker_Error_Kind,
	message:        string,
	message_owned:  bool,
	http_error:     http.Error,
	net_error:      net.Network_Error,
	bencode_error:  bencode.Error,
}

invalid_error :: proc "contextless" (message: string) -> Tracker_Error {
	return Tracker_Error{kind = .Invalid, message = message}
}

timeout_error :: proc "contextless" (message: string) -> Tracker_Error {
	return Tracker_Error{kind = .Timeout, message = message}
}

out_of_memory_error :: proc "contextless" () -> Tracker_Error {
	return Tracker_Error{kind = .Out_Of_Memory, message = "out of memory"}
}

// tracker_error_destroy frees an owned tracker-failure message.
tracker_error_destroy :: proc(err: ^Tracker_Error, allocator := context.allocator) {
	if err == nil {
		return
	}
	if err.message_owned && len(err.message) > 0 {
		delete(err.message, allocator)
	}
	err^ = Tracker_Error{}
}

// announce_response_destroy frees everything a parse or live announce
// allocated and resets resp to the zero value.
announce_response_destroy :: proc(resp: ^Announce_Response, allocator := context.allocator) {
	if resp == nil {
		return
	}
	if len(resp.peers) > 0 {
		delete(resp.peers, allocator)
	}
	if len(resp.tracker_id) > 0 {
		delete(resp.tracker_id, allocator)
	}
	if warning, ok := resp.warning.(string); ok && len(warning) > 0 {
		delete(warning, allocator)
	}
	for host_peer in resp.host_peers {
		if len(host_peer.host) > 0 {
			delete(host_peer.host, allocator)
		}
	}
	if len(resp.host_peers) > 0 {
		delete(resp.host_peers, allocator)
	}
	resp^ = Announce_Response{}
}

// next_announce_secs is when to announce again: max(interval, min_interval).
next_announce_secs :: proc "contextless" (resp: Announce_Response) -> u64 {
	if min_interval, ok := resp.min_interval.(u64); ok && min_interval > resp.interval {
		return min_interval
	}
	return resp.interval
}

// peer_from_endpoint converts a resolved endpoint into a Peer_Addr.
peer_from_endpoint :: proc "contextless" (ep: net.Endpoint) -> Peer_Addr {
	return Peer_Addr{address = ep.address, port = u16(ep.port)}
}

// peer_to_endpoint is the inverse of peer_from_endpoint.
peer_to_endpoint :: proc "contextless" (peer: Peer_Addr) -> net.Endpoint {
	return net.Endpoint{address = peer.address, port = int(peer.port)}
}

peer_ipv4 :: proc "contextless" (octets: [4]u8, port: u16) -> Peer_Addr {
	return Peer_Addr{address = net.IP4_Address(octets), port = port}
}

peer_ipv6 :: proc "contextless" (bytes: [16]u8, port: u16) -> Peer_Addr {
	pieces: [8]u16be
	for i in 0 ..< 8 {
		pieces[i] = u16be((u16(bytes[i * 2]) << 8) | u16(bytes[i * 2 + 1]))
	}
	return Peer_Addr{address = net.IP6_Address(pieces), port = port}
}

peer_ipv6_bytes :: proc "contextless" (peer: Peer_Addr) -> [16]u8 {
	out: [16]u8
	addr6, ok := peer.address.(net.IP6_Address)
	if !ok {
		return out
	}
	for i in 0 ..< 8 {
		piece := u16(addr6[i])
		out[i * 2] = u8(piece >> 8)
		out[i * 2 + 1] = u8(piece)
	}
	return out
}

peer_is_ipv6 :: proc "contextless" (peer: Peer_Addr) -> bool {
	_, ok := peer.address.(net.IP6_Address)
	return ok
}

// peer_is_usable drops port-0, unspecified and multicast peers, matching
// the Rust push_peer filter.
peer_is_usable :: proc "contextless" (peer: Peer_Addr) -> bool {
	if peer.port == 0 || peer.address == nil {
		return false
	}
	switch addr in peer.address {
	case net.IP4_Address:
		if addr == net.IP4_Any {
			return false
		}
		return addr[0] < 224 || addr[0] > 239
	case net.IP6_Address:
		bytes := peer_ipv6_bytes(peer)
		unspecified := true
		for b in bytes {
			if b != 0 {
				unspecified = false
			}
		}
		if unspecified {
			return false
		}
		return bytes[0] != 0xff
	}
	return false
}

peer_less :: proc (a, b: Peer_Addr) -> bool {
	a6 := peer_is_ipv6(a)
	b6 := peer_is_ipv6(b)
	if a6 != b6 {
		return !a6
	}
	if !a6 {
		addr_a, _ := a.address.(net.IP4_Address)
		addr_b, _ := b.address.(net.IP4_Address)
		for i in 0 ..< 4 {
			if addr_a[i] != addr_b[i] {
				return addr_a[i] < addr_b[i]
			}
		}
	} else {
		bytes_a := peer_ipv6_bytes(a)
		bytes_b := peer_ipv6_bytes(b)
		for i in 0 ..< 16 {
			if bytes_a[i] != bytes_b[i] {
				return bytes_a[i] < bytes_b[i]
			}
		}
	}
	return a.port < b.port
}

// clone_lossy_text copies tracker message bytes as UTF-8, replacing each
// invalid byte with U+FFFD (the Rust from_utf8_lossy behavior).
clone_lossy_text :: proc(data: []u8, allocator := context.allocator) -> (string, bool) {
	if len(data) == 0 {
		return "", true
	}
	out := make([dynamic]u8, 0, len(data), allocator)
	rest := transmute(string)data
	ok := true
	for len(rest) > 0 {
		r, size := utf8.decode_rune_in_string(rest)
		if r == utf8.RUNE_ERROR && size <= 1 {
			repl := [3]u8{0xef, 0xbf, 0xbd}
			for b in repl {
				_, aerr := append(&out, b)
				if aerr != nil {
					ok = false
				}
			}
			rest = rest[1:]
		} else {
			for b in transmute([]u8)rest[:size] {
				_, aerr := append(&out, b)
				if aerr != nil {
					ok = false
				}
			}
			rest = rest[size:]
		}
		if !ok {
			break
		}
	}
	if !ok {
		delete(out)
		return "", false
	}
	return transmute(string)out[:], true
}
