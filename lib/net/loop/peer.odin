package loop

import "core:net"

// Peer_Family tells what kind of peer a socket has.
Peer_Family :: enum u8 {
	Other, // A family that has no address here.
	Ip4,
	Ip6,
	Unix, // A Unix socket peer: it has no IP address.
}

// peer_address reads the address of the remote end of a live socket. It asks the system when called,
// so a program that never calls it pays nothing. For a Unix socket peer, unix is true and addr is empty.
// An IPv4-mapped IPv6 address (::ffff:a.b.c.d) is returned as the IPv4 address.
@(require_results)
peer_address :: proc(l: ^Loop, s: Socket) -> (addr: net.Address, unix: bool, err: Error) {
	p := lookup(l, s)
	if p == nil {
		return nil, false, .Closed
	}
	raw: [16]u8
	family := backend_peer(p.fd, &raw) or_return
	switch family {
	case .Ip4:
		return net.IP4_Address{raw[0], raw[1], raw[2], raw[3]}, false, .None
	case .Ip6:
		return peer_ip6(raw), false, .None
	case .Unix:
		return nil, true, .None
	case .Other:
	}
	return nil, false, .Unsupported
}

// peer_ip6 builds an IPv6 address from 16 bytes in network order and folds a mapped IPv4 address.
@(private)
peer_ip6 :: proc(raw: [16]u8) -> net.Address {
	mapped := raw[10] == 0xff && raw[11] == 0xff
	for i in 0 ..< 10 {
		mapped = mapped && raw[i] == 0
	}
	if mapped {
		return net.IP4_Address{raw[12], raw[13], raw[14], raw[15]}
	}
	words: [8]u16be
	for i in 0 ..< 8 {
		words[i] = u16be(u16(raw[2 * i]) << 8 | u16(raw[2 * i + 1]))
	}
	return net.IP6_Address(words)
}
