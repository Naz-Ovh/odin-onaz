#+build !linux
#+build !windows
#+build !darwin
package netdial

// Timed-dial fallback for operating systems without a hand-written
// non-blocking connect: core:net's blocking dial, whose window is
// the kernel's connect timeout. Linux, Windows and macOS use their
// own files; adding one is a new file plus removing that OS from
// the tags above.

import "core:net"
import "core:time"

dial_tcp_timed :: proc(endpoint: net.Endpoint, timeout: time.Duration) -> (socket: net.TCP_Socket, err: Dial_Error) {
	_ = timeout
	if !endpoint_valid(endpoint) {
		return {}, .Invalid
	}
	return dial_blocking(endpoint)
}

dial_blocking :: proc(endpoint: net.Endpoint) -> (socket: net.TCP_Socket, err: Dial_Error) {
	tcp, derr := net.dial_tcp_from_endpoint(endpoint)
	if derr != nil {
		#partial switch e in derr {
		case net.Dial_Error:
			#partial switch e {
			case .Timeout, .Would_Block:
				return {}, .Timed_Out
			case .Refused:
				return {}, .Refused
			case .Host_Unreachable, .Network_Unreachable:
				return {}, .Unreachable
			case:
				return {}, .Io
			}
		case:
			return {}, .Io
		}
	}
	return tcp, .None
}
