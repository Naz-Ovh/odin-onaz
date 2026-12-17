package dht

// BEP 32 compact IPv6 codecs: 18-byte peers and 38-byte nodes.
// The IPv4 forms live in krpc.odin; both share the strict bounds.

import "core:net"

// compact_address6 encodes addr as 18 bytes: 16-byte IPv6 + BE port.
compact_address6 :: proc(addr: Address6) -> [COMPACT6_PEER_SIZE]u8 {
	out: [COMPACT6_PEER_SIZE]u8
	raw := transmute([16]u8)addr.ip
	copy(out[0:16], raw[:])
	out[16] = u8(addr.port >> 8)
	out[17] = u8(addr.port)
	return out
}

// parse_compact_address6 decodes 18 compact bytes; invalid fail.
parse_compact_address6 :: proc(bytes: []u8) -> (addr: Address6, ok: bool) {
	if len(bytes) != COMPACT6_PEER_SIZE {
		return Address6{}, false
	}
	raw: [16]u8
	copy(raw[:], bytes[0:16])
	port := (u16(bytes[16]) << 8) | u16(bytes[17])
	addr = Address6{ip = transmute(net.IP6_Address)raw, port = port}
	return addr, valid_address6(addr)
}

// compact_node6 encodes a contact as 38 bytes: id + compact6 addr.
compact_node6 :: proc(contact: Contact6) -> [COMPACT6_NODE_SIZE]u8 {
	out: [COMPACT6_NODE_SIZE]u8
	for i in 0 ..< 20 {
		out[i] = contact.id[i]
	}
	compact := compact_address6(contact.addr)
	copy(out[20:38], compact[:])
	return out
}

// parse_compact_node6 decodes 38 compact bytes; unusable addr fails.
parse_compact_node6 :: proc(bytes: []u8) -> (contact: Contact6, ok: bool) {
	if len(bytes) != COMPACT6_NODE_SIZE {
		return Contact6{}, false
	}
	id, id_ok := id_from_bytes(bytes[0:20])
	if !id_ok {
		return Contact6{}, false
	}
	addr, addr_ok := parse_compact_address6(bytes[20:38])
	if !addr_ok {
		return Contact6{}, false
	}
	return Contact6{id = id, addr = addr}, true
}

