package server

import "core:net"
import "onaz:net/loop"

@(private)
Peer_Cache_Kind :: enum u8 {
	Unknown,
	Ip4,
	Ip6,
	Unix,
}

// response_peer_address returns the remote address of h's connection. The first question asks the
// socket and stores the answer in Conn_State; later questions use it. A request that never asks
// pays nothing.
@(require_results)
response_peer_address :: proc(h: Response_Handle) -> (addr: net.Address, unix: bool, err: loop.Error) {
	if h.server == nil || !h.server.initialized {
		return nil, false, .Closed
	}
	ext := loop.socket_ext(&h.server.lp, h.sock)
	if ext == nil {
		return nil, false, .Closed
	}
	c := cast(^Conn_State)ext
	if c.server != h.server || c.sock != h.sock {
		return nil, false, .Closed
	}
	switch c.peer_kind {
	case .Ip4:
		a4: net.IP4_Address
		copy(a4[:], c.peer_addr[:4])
		return a4, false, .None
	case .Ip6:
		words: [8]u16be
		for i in 0 ..< 8 {
			words[i] = u16be(u16(c.peer_addr[2 * i]) << 8 | u16(c.peer_addr[2 * i + 1]))
		}
		return net.IP6_Address(words), false, .None
	case .Unix:
		return nil, true, .None
	case .Unknown:
	}
	addr, unix, err = loop.peer_address(&h.server.lp, h.sock)
	if err != .None {
		return nil, false, err
	}
	if unix {
		c.peer_kind = .Unix
		return nil, true, .None
	}
	switch a in addr {
	case net.IP4_Address:
		for i in 0 ..< 4 {
			c.peer_addr[i] = a[i]
		}
		c.peer_kind = .Ip4
	case net.IP6_Address:
		for word, i in a {
			c.peer_addr[2 * i] = u8(u16(word) >> 8)
			c.peer_addr[2 * i + 1] = u8(u16(word))
		}
		c.peer_kind = .Ip6
	}
	return addr, false, .None
}
