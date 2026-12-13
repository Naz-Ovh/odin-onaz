#+build !linux
#+build !windows
#+build !darwin
package dial

// Connect-primitive fallback for operating systems without a
// hand-written non-blocking connect: the blocking core:net dial,
// whose window is the kernel's connect timeout. Linux, Windows
// and macOS use their own files; adding one is a new file plus
// removing that OS from the tags above. Racing degrades to
// sequential attempts here (dial_begin never reports pending),
// which keeps every result correct, just unraced.

import "core:net"
import "core:time"

@(require_results)
dial_begin :: proc(endpoint: net.Endpoint) -> (socket: net.TCP_Socket, pending: bool, err: Dial_Error) {
	if !endpoint_valid(endpoint) {
		return {}, false, .Invalid
	}
	sock, derr := dial_blocking(endpoint)
	if derr != .None {
		return {}, false, derr
	}
	return sock, false, .None
}

@(require_results)
dial_wait_any :: proc(socks: []net.TCP_Socket, timeout: time.Duration) -> (index: int, ready: bool, err: Dial_Error) {
	_ = socks
	_ = timeout
	return -1, false, .None
}

@(require_results)
dial_finish :: proc(socket: net.TCP_Socket) -> Dial_Error {
	_ = socket
	return .None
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
