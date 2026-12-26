// Raw socket I/O of the blocking driver: the timeout_ms window and dead connections.
package mysql

import "core:net"
import "core:time"

// conn_arm_timeouts bounds every later read and write; 0 leaves the socket unbounded.
@(private, require_results)
conn_arm_timeouts :: proc(c: ^Conn, timeout_ms: i64) -> Error {
	if timeout_ms == 0 {
		return .None
	}
	// Capped at max(i32) ms (24 days): Windows stores the window in 32 bits.
	window := time.Duration(min(timeout_ms, i64(max(i32)))) * time.Millisecond
	if net.set_option(c.sock, .Receive_Timeout, window) != nil {
		return .IO_Error
	}
	if net.set_option(c.sock, .Send_Timeout, window) != nil {
		return .IO_Error
	}
	return .None
}

// conn_drop closes the socket and marks the connection dead, so a late answer is never read.
@(private)
conn_drop :: proc(c: ^Conn) {
	if !c.has_sock {
		return
	}
	net.close(c.sock)
	c.has_sock = false
	c.connected = false
	c.core.state = .Failed
	c.tx_len = 0
	c.rx_len = 0
}

// A signal ends a call that has a timeout instead of restarting it, so both procs retry.
// has_sock is checked because conn_pump is public and a dropped descriptor may be reused.
@(private)
conn_flush_tx :: proc(c: ^Conn) -> Error {
	if !c.has_sock {
		return .IO_Error
	}
	sent := 0
	for sent < c.tx_len {
		n, serr := net.send_tcp(c.sock, c.tx[sent:c.tx_len])
		sent += n
		if serr == .Interrupted {
			continue
		}
		// The expired window is Would_Block or Timeout, depending on the OS.
		if serr == .Timeout || serr == .Would_Block {
			conn_drop(c)
			return .Timeout
		}
		if serr != .None || n <= 0 {
			return .IO_Error
		}
	}
	c.tx_len = 0
	return .None
}

@(private)
conn_read_some :: proc(c: ^Conn) -> Error {
	if !c.has_sock {
		return .IO_Error
	}
	constant :: 16384
	need := c.rx_len + constant
	if len(c.rx) < need {
		resize(&c.rx, need)
	}
	n, rerr := net.recv_tcp(c.sock, c.rx[c.rx_len:need])
	for rerr == .Interrupted {
		n, rerr = net.recv_tcp(c.sock, c.rx[c.rx_len:need])
	}
	if rerr == .Timeout || rerr == .Would_Block {
		conn_drop(c)
		return .Timeout
	}
	if rerr != .None || n <= 0 {
		return .IO_Error
	}
	c.rx_len += n
	return .None
}
