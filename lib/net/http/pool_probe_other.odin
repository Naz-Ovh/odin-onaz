#+build !linux
#+build !darwin
#+build !windows
package http

// Fallback probe for operating systems without a non-blocking peek:
// conservatively report every idle connection closed so checkout
// always dials fresh rather than blocking or reusing a dead socket.

import "core:net"

@(private)
pool_probe_tcp :: proc(tcp: net.TCP_Socket) -> pool_probe_result {
	_ = tcp
	return .Closed
}
