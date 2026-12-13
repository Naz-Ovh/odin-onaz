package portmap

// NAT-PMP binary codecs (RFC 6886), ported from crates/fdm-portmap/src/wire.rs.
// All integers are network order; parsing is bounds-checked field by field.

import "core:net"

// natpmp_opcode is the request opcode: 2 for TCP, 1 for UDP.
natpmp_opcode :: proc "contextless" (transport: Transport) -> u8 {
	switch transport {
	case .Tcp:
		return 2
	case .Udp:
		return 1
	}
	return 2
}

// natpmp_request builds the 12-byte mapping request. Version and reserved
// bytes stay zero; a lifetime of zero deletes the mapping.
natpmp_request :: proc "contextless" (transport: Transport, internal_port, external_port: u16, lifetime: u32) -> [12]u8 {
	packet: [12]u8
	packet[1] = natpmp_opcode(transport)
	put_u16_be(packet[:], 4, internal_port)
	put_u16_be(packet[:], 6, external_port)
	put_u32_be(packet[:], 8, lifetime)
	return packet
}

// natpmp_result_message maps a reply result code to the Rust crate's text.
natpmp_result_message :: proc "contextless" (code: u16) -> string {
	switch code {
	case 1:
		return "Unsupported version"
	case 2:
		return "Not authorized"
	case 3:
		return "Network failure"
	case 4:
		return "Out of resources"
	case 5:
		return "Unsupported opcode"
	case:
		return "Router rejected request"
	}
}

natpmp_result_error :: proc "contextless" (code: u16) -> Portmap_Error {
	if code == 0 {
		return {}
	}
	return router_error(u32(code), natpmp_result_message(code))
}

// natpmp_address_request is the 2-byte external-address request.
natpmp_address_request :: proc "contextless" () -> [2]u8 {
	return [2]u8{0, 0}
}

// natpmp_address_decode parses a 12-byte external-address reply. Short,
// wrong-version or wrong-opcode packets are unmatched (ignored).
natpmp_address_decode :: proc "contextless" (data: []u8) -> Decode_Result {
	if len(data) < 8 || data[0] != 0 || data[1] != 128 {
		return {}
	}
	result := Decode_Result{matched = true}
	code, ok := get_u16_be(data, 2)
	if !ok {
		result.err = malformed_error("truncated NAT-PMP address reply")
		return result
	}
	result.result_code = u32(code)
	if rerr := natpmp_result_error(code); rerr.kind != .None {
		result.err = rerr
		return result
	}
	if len(data) != 12 {
		result.err = malformed_error("malformed NAT-PMP address reply")
		return result
	}
	result.address = net.IP4_Address{data[8], data[9], data[10], data[11]}
	return result
}

// natpmp_reply_decode parses a 16-byte mapping reply for transport and the
// internal port we asked for. A reply naming another internal port is
// unmatched (ignored), matching the Rust decoder order.
natpmp_reply_decode :: proc "contextless" (data: []u8, transport: Transport, internal_port: u16, public_ip: net.IP4_Address) -> Decode_Result {
	if len(data) < 8 || data[0] != 0 || data[1] != natpmp_opcode(transport) + 128 {
		return {}
	}
	if len(data) >= 16 {
		reply_port, ok := get_u16_be(data, 8)
		if !ok || reply_port != internal_port {
			return {}
		}
	}
	result := Decode_Result{matched = true}
	code, ok := get_u16_be(data, 2)
	if !ok {
		result.err = malformed_error("truncated NAT-PMP mapping reply")
		return result
	}
	result.result_code = u32(code)
	if rerr := natpmp_result_error(code); rerr.kind != .None {
		result.err = rerr
		return result
	}
	if len(data) != 16 {
		result.err = malformed_error("malformed NAT-PMP mapping reply")
		return result
	}
	external_port, pok := get_u16_be(data, 10)
	lifetime, lok := get_u32_be(data, 12)
	if !pok || !lok {
		result.err = malformed_error("truncated NAT-PMP mapping reply")
		return result
	}
	result.lease = Lease{
		external = net.Endpoint{address = public_ip, port = int(external_port)},
		lifetime = lifetime,
	}
	return result
}