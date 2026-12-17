package dht

// BEP-5 BitTorrent Kademlia DHT (KRPC over UDP): wire codec, routing
// table, token manager, peer store and a synchronous iterative lookup
// driver. Pure Odin over core:net / core:crypto; no foreign code and no
// OS-specific code. This is a port of the Rust crates/fdm-dht crate,
// minus its async task, persistence file, rate limiter and public
// bootstrap DNS (callers supply seeds and drive the node).

import "core:net"

MAX_PACKET :: 2048
NODE_ID_SIZE :: 20
TOKEN_MAX_SIZE :: 64
TX_MAX_SIZE :: 16

// Error is the package result kind. None means success. Network wraps a
// core:net failure the caller can inspect through the socket it owns.
Error :: enum {
	None,
	Invalid,
	Closed,
	Busy,
	Network,
	Random,
}

// Node_Id is a 20-byte Kademlia identifier, compared and XORed as bytes.
Node_Id :: [NODE_ID_SIZE]u8

// Address is an IPv4 socket address (the Rust SocketAddrV4).
Address :: struct {
	ip:   net.IP4_Address,
	port: u16,
}

// Contact pairs a node id with the address it was verified at.
Contact :: struct {
	id:   Node_Id,
	addr: Address,
}

// valid_address reports whether addr can appear in compact form and be
// dialed: a nonzero port, not unspecified, multicast or broadcast.
valid_address :: proc(addr: Address) -> bool {
	if addr.port == 0 {
		return false
	}
	if addr.ip[0] == 0 && addr.ip[1] == 0 && addr.ip[2] == 0 && addr.ip[3] == 0 {
		return false
	}
	if addr.ip[0] == 255 && addr.ip[1] == 255 && addr.ip[2] == 255 && addr.ip[3] == 255 {
		return false
	}
	if addr.ip[0] >= 224 && addr.ip[0] <= 239 {
		return false
	}
	return true
}

// endpoint_of converts to a core:net endpoint for UDP send/recv.
endpoint_of :: proc(addr: Address) -> net.Endpoint {
	return net.Endpoint{address = addr.ip, port = int(addr.port)}
}

// address_of_endpoint converts a core:net endpoint back; IPv6 endpoints
// and invalid IPv4 addresses report ok=false.
address_of_endpoint :: proc(ep: net.Endpoint) -> (addr: Address, ok: bool) {
	ip4, is4 := ep.address.(net.IP4_Address)
	if !is4 || ep.port < 0 || ep.port > int(max(u16)) {
		return Address{}, false
	}
	addr = Address{ip = ip4, port = u16(ep.port)}
	return addr, valid_address(addr)
}

// make_address builds an IPv4 address from four octets and a port.
make_address :: proc "contextless" (a, b, c, d: u8, port: u16) -> Address {
	return Address{ip = net.IP4_Address{a, b, c, d}, port = port}
}

// loopback_address builds a 127.0.0.1 address.
loopback_address :: proc "contextless" (port: u16) -> Address {
	return Address{ip = net.IP4_Address{127, 0, 0, 1}, port = port}
}

// Address6 is an IPv6 socket address (BEP 32 compact form is 18 bytes:
// 16-byte IPv6 address + 2-byte BE port).
Address6 :: struct {
	ip:   net.IP6_Address,
	port: u16,
}

// Contact6 pairs a node id with the IPv6 address it was verified at.
Contact6 :: struct {
	id:   Node_Id,
	addr: Address6,
}

// Node_Address is either address family. Bootstrap resolvers return
// these so one seed list can carry both families.
Node_Address :: union {
	Address,
	Address6,
}

// valid_address6 mirrors valid_address for IPv6: a nonzero port, not
// unspecified and not multicast. Loopback and link-local addresses are
// accepted (tests and private DHTs use them).
valid_address6 :: proc(addr: Address6) -> bool {
	if addr.port == 0 {
		return false
	}
	raw := transmute([16]u8)addr.ip
	all_zero := true
	for b in raw {
		if b != 0 {
			all_zero = false
			break
		}
	}
	if all_zero {
		return false
	}
	if raw[0] == 0xff {
		return false
	}
	return true
}

// endpoint_of6 converts to a core:net endpoint for UDP send/recv.
endpoint_of6 :: proc(addr: Address6) -> net.Endpoint {
	return net.Endpoint{address = addr.ip, port = int(addr.port)}
}

// address_of_endpoint6 converts a core:net endpoint back; IPv4
// endpoints and invalid IPv6 addresses report ok=false.
address_of_endpoint6 :: proc(ep: net.Endpoint) -> (addr: Address6, ok: bool) {
	ip6, is6 := ep.address.(net.IP6_Address)
	if !is6 || ep.port < 0 || ep.port > int(max(u16)) {
		return Address6{}, false
	}
	addr = Address6{ip = ip6, port = u16(ep.port)}
	return addr, valid_address6(addr)
}

// make_address6 builds an IPv6 address from 16 wire-order bytes.
make_address6 :: proc(bytes: [16]u8, port: u16) -> Address6 {
	return Address6{ip = transmute(net.IP6_Address)bytes, port = port}
}

// loopback_address6 builds a ::1 address.
loopback_address6 :: proc "contextless" (port: u16) -> Address6 {
	return Address6{ip = net.IP6_Loopback, port = port}
}

// node_address_of returns the union form of either address type.
node_address_of4 :: proc "contextless" (addr: Address) -> Node_Address {
	return addr
}

node_address_of6 :: proc "contextless" (addr: Address6) -> Node_Address {
	return addr
}