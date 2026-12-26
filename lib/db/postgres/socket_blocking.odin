// Raw socket I/O of the blocking driver: the timeout_ms window and dead connections.
package postgres

import "core:net"
import "core:time"

// _conn_arm_timeouts bounds every later read and write; 0 leaves the socket unbounded.
@(private, require_results)
_conn_arm_timeouts :: proc(c: ^Conn, timeout_ms: i64) -> Error {
	if timeout_ms == 0 {
		return .None
	}
	// Capped at max(i32) ms (24 days): Windows stores the window in 32 bits.
	window := time.Duration(min(timeout_ms, i64(max(i32)))) * time.Millisecond
	if net.set_option(c.socket, .Receive_Timeout, window) != nil {
		return .IO_Error
	}
	if net.set_option(c.socket, .Send_Timeout, window) != nil {
		return .IO_Error
	}
	return .None
}

// _conn_drop closes a timed-out socket, so a late answer can never be read.
@(private)
_conn_drop :: proc(c: ^Conn) {
	if !c.socket_open {
		return
	}
	net.close(c.socket)
	c.socket_open = false
	c.core.state = .Failed
}

// A signal ends a call that has a timeout instead of restarting it, so both procs retry.
@(private)
_conn_raw_send_all :: proc(c: ^Conn, data: []byte) -> Error {
	sent := 0
	for sent < len(data) {
		n, err := net.send_tcp(c.socket, data[sent:])
		sent += n
		if err == .Interrupted {
			continue
		}
		// The expired window is Would_Block or Timeout, depending on the OS.
		if err == .Timeout || err == .Would_Block {
			_conn_drop(c)
			return .Timeout
		}
		if err != nil || n <= 0 {
			return .IO_Error
		}
	}
	return .None
}

@(private)
_conn_raw_recv :: proc(c: ^Conn, dst: []byte) -> (int, Error) {
	n, err := net.recv_tcp(c.socket, dst)
	for err == .Interrupted {
		n, err = net.recv_tcp(c.socket, dst)
	}
	if err == .Timeout || err == .Would_Block {
		_conn_drop(c)
		return 0, .Timeout
	}
	if err != nil || n <= 0 {
		return 0, .IO_Error
	}
	return n, .None
}
