// Async connection transport, buffers, pending writes and loop error mapping.
package mysql

import "core:mem"
import nloop "onaz:net/loop"
import tls "onaz:crypto/tls"

// --- buffers and allocation ---

@(private)
_async_conn_alloc :: proc(c: ^Async_Conn) -> mem.Allocator {
	if c.allocator.procedure != nil {
		return c.allocator
	}
	return context.allocator
}

@(private)
_async_conn_release_buffers :: proc(c: ^Async_Conn) {
	alloc := _async_conn_alloc(c)
	if raw_data(c.recv_buf) != nil {
		delete(c.recv_buf, alloc)
	}
	if raw_data(c.send_buf) != nil {
		delete(c.send_buf, alloc)
	}
	if raw_data(c.pending) != nil {
		delete(c.pending, alloc)
	}
	c.recv_buf = nil
	c.send_buf = nil
	c.pending = nil
	c.recv_len = 0
	c.pending_len = 0
}

@(private)
_async_resize_buf :: proc(old: []u8, used: int, new_len: int, alloc: mem.Allocator) -> ([]u8, Error) {
	if new_len < used {
		return nil, .Invalid_Argument
	}
	buf, aerr := make([]u8, new_len, alloc)
	if aerr != nil {
		return nil, .Out_Of_Memory
	}
	if used > 0 && old != nil {
		copy(buf[:used], old[:used])
	}
	if raw_data(old) != nil {
		delete(old, alloc)
	}
	return buf, .None
}

@(private)
_async_conn_ensure_recv :: proc(c: ^Async_Conn, need: int) -> Error {
	if len(c.recv_buf) >= need {
		return .None
	}
	new_len := max(len(c.recv_buf) * 2, need, ASYNC_RECV_BASE)
	buf, err := _async_resize_buf(c.recv_buf, c.recv_len, new_len, _async_conn_alloc(c))
	if err != .None {
		return err
	}
	c.recv_buf = buf
	return .None
}

@(private)
_async_conn_ensure_send :: proc(c: ^Async_Conn, need: int) -> Error {
	if len(c.send_buf) >= need {
		return .None
	}
	new_len := max(len(c.send_buf) * 2, need, ASYNC_SEND_BASE)
	buf, err := _async_resize_buf(c.send_buf, 0, new_len, _async_conn_alloc(c))
	if err != .None {
		return err
	}
	c.send_buf = buf
	return .None
}

@(private)
_async_conn_shrink_send :: proc(c: ^Async_Conn) {
	if len(c.send_buf) <= ASYNC_SEND_BASE {
		return
	}
	if buf, err := _async_resize_buf(c.send_buf, 0, ASYNC_SEND_BASE, _async_conn_alloc(c)); err == .None {
		c.send_buf = buf
	}
}

@(private)
_async_conn_maybe_shrink :: proc(c: ^Async_Conn) {
	if len(c.recv_buf) > ASYNC_RECV_BASE && c.recv_len <= ASYNC_RECV_BASE {
		if buf, err := _async_resize_buf(c.recv_buf, c.recv_len, ASYNC_RECV_BASE, _async_conn_alloc(c)); err == .None {
			c.recv_buf = buf
		}
	}
}

// --- pending writes ---

@(private)
_async_conn_pending_append :: proc(c: ^Async_Conn, data: []u8) -> Error {
	if len(data) == 0 {
		return .None
	}
	need := c.pending_len + len(data)
	if len(c.pending) < need {
		new_len := max(len(c.pending) * 2, need, 256)
		buf, err := _async_resize_buf(c.pending, c.pending_len, new_len, _async_conn_alloc(c))
		if err != .None {
			return err
		}
		c.pending = buf
	}
	copy(c.pending[c.pending_len:need], data)
	c.pending_len = need
	return .None
}

@(private)
_async_conn_flush_pending :: proc(c: ^Async_Conn) -> Error {
	if c.pending_len == 0 {
		return .None
	}
	if c.socket == 0 || c.loop == nil {
		return .IO_Error
	}
	for c.pending_len > 0 {
		n, lerr := nloop.write(c.loop, c.socket, c.pending[:c.pending_len])
		if n > 0 {
			rem := c.pending_len - n
			if rem > 0 {
				copy(c.pending[:rem], c.pending[n:c.pending_len])
			}
			c.pending_len = rem
		}
		if lerr == .Backpressure {
			return .None
		}
		if lerr != .None {
			return _async_loop_error(lerr)
		}
		if n <= 0 {
			return .None
		}
	}
	if raw_data(c.pending) != nil {
		delete(c.pending, _async_conn_alloc(c))
		c.pending = nil
	}
	return .None
}

@(private)
_async_conn_send_wire :: proc(c: ^Async_Conn, data: []u8) -> Error {
	if len(data) == 0 {
		return .None
	}
	if c.pending_len > 0 {
		if err := _async_conn_pending_append(c, data); err != .None {
			return err
		}
		return _async_conn_flush_pending(c)
	}
	if c.socket == 0 || c.loop == nil {
		return .IO_Error
	}
	n, lerr := nloop.write(c.loop, c.socket, data)
	if lerr == .Backpressure {
		if n < len(data) {
			if err := _async_conn_pending_append(c, data[n:]); err != .None {
				return err
			}
		}
		return .None
	}
	if lerr != .None {
		return _async_loop_error(lerr)
	}
	if n < len(data) {
		return _async_conn_pending_append(c, data[n:])
	}
	return .None
}

// _async_conn_send_plain encrypts plaintext frontend bytes when TLS is active.
@(private)
_async_conn_send_plain :: proc(c: ^Async_Conn, data: []u8) -> Error {
	if len(data) == 0 {
		return .None
	}
	if !c.core.tls_active {
		return _async_conn_send_wire(c, data)
	}
	sent := 0
	for sent < len(data) {
		end := min(sent + tls.MAX_PLAINTEXT_LEN, len(data))
		if err := _async_conn_ensure_send(c, tls.MAX_CIPHERTEXT_RECORD); err != .None {
			return err
		}
		n, terr := tls.client_encrypt(&c.core.tls_client, c.send_buf, data[sent:end])
		if terr != .None {
			return .IO_Error
		}
		if serr := _async_conn_send_wire(c, c.send_buf[:n]); serr != .None {
			return serr
		}
		sent = end
	}
	return .None
}

@(private)
_async_loop_error :: proc(err: nloop.Error) -> Error {
	switch err {
	case .None:
		return .None
	case .Invalid:
		return .Invalid_Argument
	case .Allocation:
		return .Out_Of_Memory
	case .Unsupported, .Permission_Denied, .System, .Capacity, .Backpressure, .Closed:
		return .IO_Error
	}
	return .IO_Error
}
