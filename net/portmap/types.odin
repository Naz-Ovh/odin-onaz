package portmap

// Shared vocabulary for the portmap package: UPnP IGD (SSDP/SOAP), NAT-PMP
// (RFC 6886) and PCP (RFC 6887) router port mapping over core:net and
// onaz:net/http. Pure Odin, OS-agnostic, no foreign code. Wire codecs live in
// natpmp.odin, pcp.odin and upnp.odin; the blocking clients live in
// client.odin. Error strings from the Rust crate are kept byte-compatible
// where a router or caller can observe them.

import "onaz:net/http"
import "core:net"

// Method is a router mapping protocol, in the Rust crate's preference order.
Method :: enum {
	Pcp,
	Nat_Pmp,
	Upnp,
}

// Transport is the protocol being mapped; its number is the IANA protocol
// number used on the PCP wire and in UPnP NewProtocol values.
Transport :: enum {
	Tcp,
	Udp,
}

transport_number :: proc "contextless" (transport: Transport) -> u8 {
	switch transport {
	case .Tcp:
		return 6
	case .Udp:
		return 17
	}
	return 6
}

transport_name :: proc "contextless" (transport: Transport) -> string {
	switch transport {
	case .Tcp:
		return "TCP"
	case .Udp:
		return "UDP"
	}
	return "TCP"
}

// Requested lease bounds, in seconds (Rust Config::validate). A lifetime of
// zero in a map request is a deletion, never a creation.
MIN_REQUEST_LEASE :: 60
MAX_REQUEST_LEASE :: 86_400
DEFAULT_REQUEST_LEASE :: 3600

// Lease bounds a router may grant back, in seconds (Rust udp.rs map check).
MIN_ROUTER_LEASE :: 2
MAX_ROUTER_LEASE :: 604_800

ROUTER_UDP_PORT :: 5351
SSDP_MULTICAST_PORT :: 1900
MAX_BODY_BYTES :: 1_048_576

// Config is a requested listening port and finite lease, in seconds.
Config :: struct {
	port:     u16,
	lifetime: u32,
}

config_new :: proc "contextless" (port: u16) -> Config {
	return Config{port = port, lifetime = DEFAULT_REQUEST_LEASE}
}

// validate_config mirrors Rust Config::validate: a creation lease must be
// present. Map requests themselves accept zero (delete) separately.
validate_config :: proc "contextless" (config: Config) -> Portmap_Error {
	if config.port == 0 {
		return invalid_error("listen port must be between 1 and 65535")
	}
	if config.lifetime < MIN_REQUEST_LEASE || config.lifetime > MAX_REQUEST_LEASE {
		return invalid_error("lease must be 60-86400 seconds")
	}
	return {}
}

// clamp_request_lifetime clamps a creation lifetime into the requested
// range, leaving zero (delete) untouched. The clients reject out-of-range
// lifetimes exactly like the Rust crate instead of clamping silently; this
// helper is for callers that prefer to clamp when building a Config.
clamp_request_lifetime :: proc "contextless" (lifetime: u32) -> u32 {
	if lifetime == 0 {
		return 0
	}
	if lifetime < MIN_REQUEST_LEASE {
		return MIN_REQUEST_LEASE
	}
	if lifetime > MAX_REQUEST_LEASE {
		return MAX_REQUEST_LEASE
	}
	return lifetime
}

// request_lifetime_valid reports whether a map request may carry lifetime:
// zero for a deletion, or a creation lease inside the requested range.
request_lifetime_valid :: proc "contextless" (lifetime: u32) -> bool {
	return lifetime == 0 ||
		(lifetime >= MIN_REQUEST_LEASE && lifetime <= MAX_REQUEST_LEASE)
}

// Lease is one granted mapping: the external endpoint and its duration.
Lease :: struct {
	external: net.Endpoint,
	lifetime: u32,
}

// Mapping is the pair of leases one session owns (Rust types::Mapping).
Mapping :: struct {
	method:       Method,
	tcp:          net.Endpoint,
	udp:          net.Endpoint,
	tcp_lifetime: u32,
	udp_lifetime: u32,
}

// Decode_Result is the outcome of decoding one router reply packet.
// matched=false means the packet is unrelated (wrong nonce, port or
// protocol) and the caller keeps waiting; matched=true with err.kind==None
// means lease (or address, for a NAT-PMP external-address reply) is valid.
Decode_Result :: struct {
	matched:     bool,
	lease:       Lease,
	address:     net.IP4_Address,
	result_code: u32,
	err:         Portmap_Error,
}

// Error_Kind is what went wrong, at the level the caller acts on.
Error_Kind :: enum {
	None,
	Invalid,
	Malformed,
	Timeout,
	Router,
	Http,
	Network,
	Out_Of_Memory,
}

// Portmap_Error carries a static message for Invalid/Malformed/Timeout, an
// owned message (freed with portmap_error_destroy) for Router failures that
// quote router text and for formatted HTTP failures, plus result codes.
Portmap_Error :: struct {
	kind:          Error_Kind,
	message:       string,
	message_owned: bool,
	code:          u32,
	has_code:      bool,
	http_error:    http.Error,
	net_error:     net.Network_Error,
}

invalid_error :: proc "contextless" (message: string) -> Portmap_Error {
	return Portmap_Error{kind = .Invalid, message = message}
}

malformed_error :: proc "contextless" (message: string) -> Portmap_Error {
	return Portmap_Error{kind = .Malformed, message = message}
}

timeout_error :: proc "contextless" () -> Portmap_Error {
	return Portmap_Error{kind = .Timeout, message = "timed out contacting router"}
}

router_error :: proc "contextless" (code: u32, message: string) -> Portmap_Error {
	return Portmap_Error{kind = .Router, message = message, code = code, has_code = true}
}

owned_router_error :: proc "contextless" (code: u32, has_code: bool, message: string) -> Portmap_Error {
	return Portmap_Error{kind = .Router, message = message, message_owned = true, code = code, has_code = has_code}
}

http_error_wrap :: proc "contextless" (err: http.Error) -> Portmap_Error {
	return Portmap_Error{kind = .Http, message = "http error", http_error = err}
}

net_error_wrap :: proc "contextless" (err: net.Network_Error) -> Portmap_Error {
	return Portmap_Error{kind = .Network, message = "network error", net_error = err}
}

out_of_memory_error :: proc "contextless" () -> Portmap_Error {
	return Portmap_Error{kind = .Out_Of_Memory, message = "out of memory"}
}

// portmap_error_destroy frees an owned error message and resets err.
portmap_error_destroy :: proc(err: ^Portmap_Error, allocator := context.allocator) {
	if err == nil {
		return
	}
	if err.message_owned && len(err.message) > 0 {
		delete(err.message, allocator)
	}
	err^ = Portmap_Error{}
}

eq_ignore_case :: proc "contextless" (a, b: string) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		ca := a[i]
		cb := b[i]
		if ca >= 'A' && ca <= 'Z' {
			ca += 'a' - 'A'
		}
		if cb >= 'A' && cb <= 'Z' {
			cb += 'a' - 'A'
		}
		if ca != cb {
			return false
		}
	}
	return true
}

ipv4_is_unspecified :: proc "contextless" (ip: net.IP4_Address) -> bool {
	return ip == net.IP4_Any
}

ipv4_is_multicast :: proc "contextless" (ip: net.IP4_Address) -> bool {
	return ip[0] >= 224 && ip[0] <= 239
}

ipv4_is_usable :: proc "contextless" (ip: net.IP4_Address) -> bool {
	return !ipv4_is_unspecified(ip) && !ipv4_is_multicast(ip)
}

ipv6_is_usable :: proc "contextless" (ip: net.IP6_Address) -> bool {
	bytes := ip6_to_bytes(ip)
	unspecified := true
	for b in bytes {
		if b != 0 {
			unspecified = false
		}
	}
	return !unspecified && bytes[0] != 0xff
}

ip6_to_bytes :: proc "contextless" (addr: net.IP6_Address) -> [16]u8 {
	out: [16]u8
	for i in 0 ..< 8 {
		piece := u16(addr[i])
		out[i * 2] = u8(piece >> 8)
		out[i * 2 + 1] = u8(piece)
	}
	return out
}

ip6_from_bytes :: proc "contextless" (bytes: [16]u8) -> net.IP6_Address {
	pieces: [8]u16be
	for i in 0 ..< 8 {
		pieces[i] = u16be((u16(bytes[i * 2]) << 8) | u16(bytes[i * 2 + 1]))
	}
	return net.IP6_Address(pieces)
}

// endpoint_is_usable mirrors the Rust lease validation: a nonzero port and
// an address that is neither unspecified nor multicast.
endpoint_is_usable :: proc "contextless" (endpoint: net.Endpoint) -> bool {
	if endpoint.port <= 0 || endpoint.port > int(max(u16)) || endpoint.address == nil {
		return false
	}
	switch addr in endpoint.address {
	case net.IP4_Address:
		return ipv4_is_usable(addr)
	case net.IP6_Address:
		bytes := ip6_to_bytes(addr)
		unspecified := true
		for b in bytes {
			if b != 0 {
				unspecified = false
			}
		}
		return !unspecified && bytes[0] != 0xff
	}
	return false
}

endpoint_port_u16 :: proc "contextless" (endpoint: net.Endpoint) -> u16 {
	if endpoint.port < 0 || endpoint.port > int(max(u16)) {
		return 0
	}
	return u16(endpoint.port)
}

// validate_router_lease mirrors the Rust udp.rs checks after a mapping
// exchange: creations grant a plausible lease and a usable external
// endpoint; deletions must confirm a zero lifetime.
validate_router_lease :: proc "contextless" (lease: Lease, deleting: bool) -> Portmap_Error {
	if deleting {
		if lease.lifetime != 0 {
			return invalid_error("router did not confirm lease deletion")
		}
		return {}
	}
	if lease.lifetime < MIN_ROUTER_LEASE || lease.lifetime > MAX_ROUTER_LEASE {
		return invalid_error("router returned invalid lease duration")
	}
	if !endpoint_is_usable(lease.external) {
		return invalid_error("router returned invalid external address")
	}
	return {}
}

// ---- big-endian wire helpers (bounds-checked by construction) ----

put_u16_be :: proc "contextless" (packet: []u8, offset: int, value: u16) {
	packet[offset] = u8(value >> 8)
	packet[offset + 1] = u8(value)
}

put_u32_be :: proc "contextless" (packet: []u8, offset: int, value: u32) {
	packet[offset] = u8(value >> 24)
	packet[offset + 1] = u8(value >> 16)
	packet[offset + 2] = u8(value >> 8)
	packet[offset + 3] = u8(value)
}

get_u16_be :: proc "contextless" (data: []u8, offset: int) -> (u16, bool) {
	if offset < 0 || offset + 2 > len(data) {
		return 0, false
	}
	return (u16(data[offset]) << 8) | u16(data[offset + 1]), true
}

get_u32_be :: proc "contextless" (data: []u8, offset: int) -> (u32, bool) {
	if offset < 0 || offset + 4 > len(data) {
		return 0, false
	}
	return (u32(data[offset]) << 24) | (u32(data[offset + 1]) << 16) | (u32(data[offset + 2]) << 8) | u32(data[offset + 3]), true
}

equal_bytes :: proc "contextless" (a, b: []u8) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

// parse_u32_decimal is a strict unsigned decimal: digits only, no sign, no
// spaces, with overflow rejected.
parse_u32_decimal :: proc "contextless" (s: string) -> (u32, bool) {
	if len(s) == 0 {
		return 0, false
	}
	value: u32
	for i in 0 ..< len(s) {
		c := s[i]
		if c < '0' || c > '9' {
			return 0, false
		}
		digit := u32(c - '0')
		if value > (max(u32) - digit) / 10 {
			return 0, false
		}
		value = value * 10 + digit
	}
	return value, true
}

