#+build linux
package ono

import "core:net"
import "core:sys/posix"

// proxy_slow_dial connects to 127.0.0.1 with a tiny receive buffer set before the handshake.
@(private)
proxy_slow_dial :: proc(port: int) -> (sock: net.TCP_Socket, ok: bool) {
	any, cerr := net.create_socket(.IP4, .TCP)
	if cerr != nil {
		return {}, false
	}
	tcp := any.(net.TCP_Socket)
	if net.set_option(tcp, .Receive_Buffer_Size, 4096) != nil {
		net.close(tcp)
		return {}, false
	}
	addr: posix.sockaddr_in
	addr.sin_family = posix.sa_family_t(posix.AF_INET)
	addr.sin_port = u16be(u16(port))
	addr.sin_addr = {s_addr = transmute(posix.in_addr_t)([4]u8{127, 0, 0, 1})}
	if posix.connect(posix.FD(tcp), cast(^posix.sockaddr)&addr, size_of(addr)) != .OK {
		net.close(tcp)
		return {}, false
	}
	return tcp, true
}
