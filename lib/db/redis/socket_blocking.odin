// Raw socket I/O of the blocking driver: the timeout_ms window and dead connections.
package redis

import "core:net"
import "core:time"

// _conn_arm_timeouts bounds every later read and write; 0 leaves the socket unbounded.
@(private, require_results)
_conn_arm_timeouts :: proc(c: ^Conn, timeout_ms: i64) -> Error {
	if timeout_ms == 0 { return .None }
	// Capped at max(i32) ms (24 days): Windows stores the window in 32 bits.
	window := time.Duration(min(timeout_ms, i64(max(i32)))) * time.Millisecond
	if net.set_option(c.socket, .Receive_Timeout, window) != nil { return .Io_Error }
	if net.set_option(c.socket, .Send_Timeout, window) != nil { return .Io_Error }
	return .None
}

// _conn_drop closes a timed-out socket, so a late answer can never be read.
@(private)
_conn_drop :: proc(c: ^Conn) {
	if !c.socket_open { return }
	net.close(c.socket)
	c.socket_open = false
}

// A signal ends a call that has a timeout instead of restarting it, so both procs retry.
@(private, require_results)
_conn_raw_send_all :: proc(c: ^Conn, data: []u8) -> Error {
	sent := 0
	for sent < len(data) {
		n, serr := net.send_tcp(c.socket, data[sent:])
		sent += n
		if serr == .Interrupted { continue }
		// The expired window is Would_Block or Timeout, depending on the OS.
		if serr == .Timeout || serr == .Would_Block {
			_conn_drop(c)
			return .Timeout
		}
		if serr != nil || n <= 0 { return .Io_Error }
	}
	return .None
}

@(private, require_results)
_conn_raw_recv_some :: proc(c: ^Conn, dst: []u8) -> (int, Error) {
	n, rerr := net.recv_tcp(c.socket, dst)
	for rerr == .Interrupted {
		n, rerr = net.recv_tcp(c.socket, dst)
	}
	if rerr == .Timeout || rerr == .Would_Block {
		_conn_drop(c)
		return 0, .Timeout
	}
	if rerr != nil || n < 0 { return 0, .Io_Error }
	if n == 0 { return 0, .Closed }
	return n, .None
}
