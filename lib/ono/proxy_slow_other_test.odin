#+build !linux
package ono

import "core:net"

// proxy_slow_dial connects to loopback with a small receive buffer.
@(private)
proxy_slow_dial :: proc(port: int) -> (sock: net.TCP_Socket, ok: bool) {
	s, err := net.dial_tcp(net.Endpoint{address = net.IP4_Loopback, port = port})
	if err != nil {
		return {}, false
	}
	_ = net.set_option(s, .Receive_Buffer_Size, 4096)
	return s, true
}
