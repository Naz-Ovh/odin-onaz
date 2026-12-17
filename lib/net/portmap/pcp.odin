package portmap

// PCP MAP binary codecs (RFC 6887), ported from crates/fdm-portmap/src/wire.rs.
// All integers are network order; parsing is bounds-checked field by field.

import "core:net"

PCP_REQUEST_VERSION :: 2
PCP_REPLY_OPCODE :: 0x81
PCP_MAP_REQUEST_BYTES :: 60
PCP_MAX_REPLY_BYTES :: 1100

// ipv4_mapped_bytes renders an IPv4 address as its IPv6-mapped form.
ipv4_mapped_bytes :: proc "contextless" (ip: net.IP4_Address) -> [16]u8 {
	out: [16]u8
	out[10] = 0xff
	out[11] = 0xff
	out[12] = ip[0]
	out[13] = ip[1]
	out[14] = ip[2]
	out[15] = ip[3]
	return out
}

// endpoint_ip_bytes renders a suggested external endpoint for the PCP wire:
// IPv4 endpoints are IPv6-mapped, IPv6 endpoints go out verbatim, and a nil
// address goes out as zeros (the unspecified address).
endpoint_ip_bytes :: proc "contextless" (endpoint: net.Endpoint) -> [16]u8 {
	out: [16]u8
	switch addr in endpoint.address {
	case net.IP4_Address:
		return ipv4_mapped_bytes(addr)
	case net.IP6_Address:
		return ip6_to_bytes(addr)
	case:
		return out
	}
}

// pcp_request builds the 60-byte MAP request for an IPv4 client: its
// address goes on the wire in IPv6-mapped form (RFC 6887 section 5.1).
// Reserved bytes stay zero; a lifetime of zero deletes the mapping.
pcp_request :: proc "contextless" (client_ip: net.IP4_Address, nonce: [12]u8, transport: Transport, internal_port: u16, external: net.Endpoint, lifetime: u32) -> [60]u8 {
	return pcp_request_bytes(ipv4_mapped_bytes(client_ip), nonce, transport, internal_port, external, lifetime)
}

// pcp_request_ipv6 builds the 60-byte MAP request for an IPv6 client
// talking to an IPv6 PCP server: the client address goes out verbatim
// (no IPv6 mapping), and the suggested external endpoint may itself be
// IPv6 (see endpoint_ip_bytes).
pcp_request_ipv6 :: proc "contextless" (client_ip: net.IP6_Address, nonce: [12]u8, transport: Transport, internal_port: u16, external: net.Endpoint, lifetime: u32) -> [60]u8 {
	return pcp_request_bytes(ip6_to_bytes(client_ip), nonce, transport, internal_port, external, lifetime)
}

pcp_request_bytes :: proc "contextless" (client_bytes: [16]u8, nonce: [12]u8, transport: Transport, internal_port: u16, external: net.Endpoint, lifetime: u32) -> [60]u8 {
	packet: [60]u8
	packet[0] = PCP_REQUEST_VERSION
	packet[1] = 1
	put_u32_be(packet[:], 4, lifetime)
	client_copy := client_bytes
	copy(packet[8:24], client_copy[:])
	nonce_copy := nonce
	copy(packet[24:36], nonce_copy[:])
	packet[36] = transport_number(transport)
	put_u16_be(packet[:], 40, internal_port)
	put_u16_be(packet[:], 42, endpoint_port_u16(external))
	external_bytes := endpoint_ip_bytes(external)
	copy(packet[44:60], external_bytes[:])
	return packet
}

// pcp_result_message maps a reply result code to the Rust crate's text.
pcp_result_message :: proc "contextless" (code: u8) -> string {
	switch code {
	case 1:
		return "Unsupported version"
	case 2:
		return "Not authorized"
	case 3:
		return "Malformed request"
	case 4:
		return "Unsupported opcode"
	case 5:
		return "Unsupported option"
	case 6:
		return "Malformed option"
	case 7:
		return "Network failure"
	case 8:
		return "No resources"
	case 9:
		return "Unsupported protocol"
	case 10:
		return "User quota exceeded"
	case 11:
		return "Cannot provide requested external address"
	case 12:
		return "Address mismatch"
	case 13:
		return "Excessive remote peers"
	case:
		return "Router rejected request"
	}
}

// pcp_reply_decode parses a MAP reply, mirroring the Rust decoder order:
// packets that are too short, the wrong version/opcode, or (when at least
// 60 bytes arrived) naming another nonce, protocol or internal port are
// unmatched and ignored. A nonzero result code is reported before the
// length checks, so a short error reply still surfaces its code.
pcp_reply_decode :: proc "contextless" (data: []u8, nonce: [12]u8, transport: Transport, internal_port: u16) -> Decode_Result {
	if len(data) < 24 || data[0] != PCP_REQUEST_VERSION || data[1] != PCP_REPLY_OPCODE {
		return {}
	}
	if len(data) >= PCP_MAP_REQUEST_BYTES {
		nonce_copy := nonce
		if !equal_bytes(data[24:36], nonce_copy[:]) {
			return {}
		}
		if data[36] != transport_number(transport) {
			return {}
		}
		reply_port, ok := get_u16_be(data, 40)
		if !ok || reply_port != internal_port {
			return {}
		}
	}
	result := Decode_Result{matched = true}
	code := data[3]
	result.result_code = u32(code)
	if code != 0 {
		result.err = router_error(u32(code), pcp_result_message(code))
		return result
	}
	if len(data) < PCP_MAP_REQUEST_BYTES || len(data) > PCP_MAX_REPLY_BYTES || len(data) % 4 != 0 {
		result.err = malformed_error("malformed PCP MAP reply")
		return result
	}
	ip_bytes: [16]u8
	copy(ip_bytes[:], data[44:60])
	addr6 := ip6_from_bytes(ip_bytes)
	address: net.Address = addr6
	mapped := true
	for i in 0 ..< 10 {
		if ip_bytes[i] != 0 {
			mapped = false
		}
	}
	if mapped && ip_bytes[10] == 0xff && ip_bytes[11] == 0xff {
		address = net.IP4_Address{ip_bytes[12], ip_bytes[13], ip_bytes[14], ip_bytes[15]}
	}
	external_port, pok := get_u16_be(data, 42)
	lifetime, lok := get_u32_be(data, 4)
	if !pok || !lok {
		result.err = malformed_error("malformed PCP MAP reply")
		return result
	}
	result.lease = Lease{
		external = net.Endpoint{address = address, port = int(external_port)},
		lifetime = lifetime,
	}
	return result
}