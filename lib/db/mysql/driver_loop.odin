// Async driver over Core on caller-owned onaz:net/loop with optional TLS.
package mysql

import "core:mem"
import "core:net"
import nloop "onaz:net/loop"
import tls "onaz:crypto/tls"

@(private)
ASYNC_RECV_BASE :: 8 * 1024
@(private)
ASYNC_SEND_BASE :: 2 * 1024

// Async_Conn_Callbacks receives lifecycle notifications; event slices borrow driver buffers.
Async_Conn_Callbacks :: struct {
	on_ready: proc(c: ^Async_Conn, user_data: rawptr),
	on_event: proc(c: ^Async_Conn, ev: Event, user_data: rawptr),
	on_error: proc(c: ^Async_Conn, err: Error, user_data: rawptr),
	on_close: proc(c: ^Async_Conn, user_data: rawptr),
	user_data: rawptr,
}

@(private)
Async_Conn_State :: enum u8 {
	Uninitialized,
	Inited,
	Connecting,
	Startup,
	Ready,
	Closed,
	Failed,
}

// Async_Conn drives Core directly over one nloop.Socket without locks or threads.
Async_Conn :: struct {
	core:            Core,
	tls_hybrid:      ^tls.X25519MLKEM768_State,
	loop:            ^nloop.Loop,
	socket:          nloop.Socket,
	ctx:             nloop.Context,
	allocator:       mem.Allocator,
	cfg:             Client_Config,
	cbs:             Async_Conn_Callbacks,
	state:           Async_Conn_State,
	recv_buf:        []u8,
	recv_len:        int,
	send_buf:        []u8,
	pending:         []u8,
	pending_len:     int,
	error_notified:  bool,
	closed_notified: bool,
	ready_notified:  bool,
	destroying:      bool,
}

@(private)
_async_conn_release_hybrid :: proc(c: ^Async_Conn) {
	if c == nil || c.tls_hybrid == nil {
		return
	}
	tls.client_hybrid_state_free(&c.core.tls_client, c.tls_hybrid, _async_conn_alloc(c))
	c.core.cfg.tls_config.hybrid = nil
	c.cfg.tls_config.hybrid = nil
	c.tls_hybrid = nil
}

@(private, require_results)
_async_conn_prepare_hybrid :: proc(c: ^Async_Conn) -> Error {
	if c == nil || !c.cfg.use_tls || !c.cfg.quantum_safe || c.cfg.tls_config.hybrid != nil {
		return .None
	}
	state, aerr := tls.client_hybrid_state_alloc(_async_conn_alloc(c))
	if aerr != nil {
		return .Out_Of_Memory
	}
	c.tls_hybrid = state
	c.cfg.tls_config.hybrid = state
	c.core.cfg.tls_config.hybrid = state
	return .None
}

// async_conn_init prepares a connection; the caller keeps c at a stable address.
@(require_results)
async_conn_init :: proc(
	c: ^Async_Conn,
	l: ^nloop.Loop,
	cfg: Client_Config,
	cbs: Async_Conn_Callbacks,
	allocator := context.allocator,
) -> Error {
	if c == nil || l == nil || c.state != .Uninitialized {
		return .Invalid_Argument
	}
	a := allocator
	if a.procedure == nil {
		a = context.allocator
	}
	c^ = {}
	c.loop = l
	c.cfg = cfg
	c.cbs = cbs
	c.allocator = a
	if err := core_init(&c.core, cfg); err != .None {
		c^ = {}
		return err
	}
	recv, rerr := make([]u8, ASYNC_RECV_BASE, a)
	if rerr != nil {
		core_destroy(&c.core)
		c^ = {}
		return .Out_Of_Memory
	}
	send, serr := make([]u8, ASYNC_SEND_BASE, a)
	if serr != nil {
		delete(recv, a)
		core_destroy(&c.core)
		c^ = {}
		return .Out_Of_Memory
	}
	c.recv_buf = recv
	c.send_buf = send
	c.ctx = nloop.Context{
		ext_size         = size_of(^Async_Conn),
		max_backpressure = 0,
		on_open          = _async_conn_on_open,
		on_writable      = _async_conn_on_writable,
		on_connect_error = _async_conn_on_connect_error,
		on_end           = _async_conn_on_end,
		on_close         = _async_conn_on_close,
		on_data          = _async_conn_on_data,
	}
	c.state = .Inited
	return .None
}

// async_conn_connect_tcp starts a nonblocking TCP connection to ep.
@(require_results)
async_conn_connect_tcp :: proc(c: ^Async_Conn, ep: net.Endpoint) -> Error {
	if c == nil || c.loop == nil || c.state != .Inited {
		return .Invalid_State
	}
	if herr := _async_conn_prepare_hybrid(c); herr != .None {
		return herr
	}
	s, lerr := nloop.connect(c.loop, &c.ctx, ep)
	if lerr != .None {
		_async_conn_release_hybrid(c)
		return _async_loop_error(lerr)
	}
	if serr := _async_conn_socket_started(c, s); serr != .None {
		_async_conn_release_hybrid(c)
		return serr
	}
	return .None
}

// async_conn_connect_unix starts a nonblocking AF_UNIX connection to path.
@(require_results)
async_conn_connect_unix :: proc(c: ^Async_Conn, path: string) -> Error {
	if c == nil || c.loop == nil || c.state != .Inited {
		return .Invalid_State
	}
	if herr := _async_conn_prepare_hybrid(c); herr != .None {
		return herr
	}
	s, lerr := nloop.connect_unix(c.loop, &c.ctx, path)
	if lerr != .None {
		_async_conn_release_hybrid(c)
		return _async_loop_error(lerr)
	}
	if serr := _async_conn_socket_started(c, s); serr != .None {
		_async_conn_release_hybrid(c)
		return serr
	}
	return .None
}

// async_conn_close sends COM_QUIT best effort, then closes the socket.
async_conn_close :: proc(c: ^Async_Conn) {
	if c == nil || c.destroying || c.state == .Uninitialized || c.state == .Closed {
		return
	}
	_async_conn_release_hybrid(c)
	if c.socket != 0 && c.state == .Ready && c.core.state == .Ready {
		for {
			if err := _async_conn_ensure_send(c, 64); err != .None {
				break
			}
			n, werr := write_quit(&c.core, c.send_buf)
			if werr == .Output_Too_Small {
				if gerr := _async_conn_ensure_send(c, max(len(c.send_buf) * 2, 64)); gerr != .None {
					break
				}
				continue
			}
			if werr == .None {
				_ = _async_conn_send_wire(c, c.send_buf[:n])
			}
			break
		}
	}
	c.state = .Closed
	sock := c.socket
	c.socket = 0
	if sock != 0 && c.loop != nil {
		nloop.close(c.loop, sock)
	} else {
		_async_conn_notify_close(c)
	}
}

// async_conn_destroy closes any live socket and releases all owned resources.
async_conn_destroy :: proc(c: ^Async_Conn) {
	if c == nil || c.state == .Uninitialized {
		return
	}
	c.destroying = true
	if c.socket != 0 && c.loop != nil {
		sock := c.socket
		c.socket = 0
		nloop.close(c.loop, sock)
	}
	_async_conn_release_hybrid(c)
	_async_conn_release_buffers(c)
	core_destroy(&c.core)
	c^ = {}
}

// async_conn_query sends COM_QUERY without waiting for its result events.
@(require_results)
async_conn_query :: proc(c: ^Async_Conn, sql: string) -> Error {
	if c == nil || c.state != .Ready || c.core.state != .Ready {
		return .Invalid_State
	}
	needed := max(5 + len(sql) + 1, ASYNC_SEND_BASE)
	for {
		if err := _async_conn_ensure_send(c, needed); err != .None {
			return err
		}
		n, werr := write_query(&c.core, c.send_buf, sql)
		if werr == .Output_Too_Small {
			needed = max(len(c.send_buf) * 2, needed * 2)
			continue
		}
		if werr != .None {
			return werr
		}
		err := _async_conn_send_wire(c, c.send_buf[:n])
		_async_conn_shrink_send(c)
		if err != .None {
			_async_conn_fail(c, err)
		}
		return err
	}
}

// async_conn_ping sends COM_PING without waiting for its OK event.
@(require_results)
async_conn_ping :: proc(c: ^Async_Conn) -> Error {
	if c == nil || c.state != .Ready || c.core.state != .Ready {
		return .Invalid_State
	}
	needed := ASYNC_SEND_BASE
	for {
		if err := _async_conn_ensure_send(c, needed); err != .None {
			return err
		}
		n, werr := write_ping(&c.core, c.send_buf)
		if werr == .Output_Too_Small {
			needed = max(len(c.send_buf) * 2, needed * 2)
			continue
		}
		if werr != .None {
			return werr
		}
		err := _async_conn_send_wire(c, c.send_buf[:n])
		_async_conn_shrink_send(c)
		if err != .None {
			_async_conn_fail(c, err)
		}
		return err
	}
}

// async_conn_reset_connection sends COM_RESET_CONNECTION without waiting for its OK event.
@(require_results)
async_conn_reset_connection :: proc(c: ^Async_Conn) -> Error {
	if c == nil || c.state != .Ready || c.core.state != .Ready {
		return .Invalid_State
	}
	needed := ASYNC_SEND_BASE
	for {
		if err := _async_conn_ensure_send(c, needed); err != .None {
			return err
		}
		n, werr := write_reset_connection(&c.core, c.send_buf)
		if werr == .Output_Too_Small {
			needed = max(len(c.send_buf) * 2, needed * 2)
			continue
		}
		if werr != .None {
			return werr
		}
		err := _async_conn_send_wire(c, c.send_buf[:n])
		_async_conn_shrink_send(c)
		if err != .None {
			_async_conn_fail(c, err)
		}
		return err
	}
}

// async_conn_stmt_prepare sends COM_STMT_PREPARE without waiting for its metadata events.
@(require_results)
async_conn_stmt_prepare :: proc(c: ^Async_Conn, sql: string) -> Error {
	if c == nil || c.state != .Ready || c.core.state != .Ready {
		return .Invalid_State
	}
	needed := max(6 + len(sql) + 1, ASYNC_SEND_BASE)
	for {
		if err := _async_conn_ensure_send(c, needed); err != .None {
			return err
		}
		n, werr := write_stmt_prepare(&c.core, c.send_buf, sql)
		if werr == .Output_Too_Small {
			needed = max(len(c.send_buf) * 2, needed * 2)
			continue
		}
		if werr != .None {
			return werr
		}
		err := _async_conn_send_wire(c, c.send_buf[:n])
		_async_conn_shrink_send(c)
		if err != .None {
			_async_conn_fail(c, err)
		}
		return err
	}
}

// async_conn_stmt_execute sends COM_STMT_EXECUTE without waiting for its result events.
@(require_results)
async_conn_stmt_execute :: proc(
	c: ^Async_Conn,
	stmt_id: u32,
	params: []Param,
	new_params_bound := true,
) -> Error {
	if c == nil || c.state != .Ready || c.core.state != .Ready {
		return .Invalid_State
	}
	needed := ASYNC_SEND_BASE
	for {
		if err := _async_conn_ensure_send(c, needed); err != .None {
			return err
		}
		n, werr := write_stmt_execute(&c.core, c.send_buf, stmt_id, params, new_params_bound)
		if werr == .Output_Too_Small {
			needed = max(len(c.send_buf) * 2, needed * 2)
			continue
		}
		if werr != .None {
			return werr
		}
		err := _async_conn_send_wire(c, c.send_buf[:n])
		_async_conn_shrink_send(c)
		if err != .None {
			_async_conn_fail(c, err)
		}
		return err
	}
}

// async_conn_send_raw writes plaintext frontend wire bytes, encrypting them when TLS is active.
@(require_results)
async_conn_send_raw :: proc(c: ^Async_Conn, wire_bytes: []u8) -> Error {
	if c == nil || c.state != .Ready || c.core.state != .Ready {
		return .Invalid_State
	}
	err := _async_conn_send_plain(c, wire_bytes)
	_async_conn_shrink_send(c)
	if err != .None {
		_async_conn_fail(c, err)
	}
	return err
}

// --- socket callbacks ---

@(private)
_async_conn_on_open :: proc(l: ^nloop.Loop, s: nloop.Socket) {
	c := _async_conn_from_socket(l, s)
	if c == nil || c.destroying || c.state != .Connecting {
		return
	}
	c.state = .Startup
}

@(private)
_async_conn_on_data :: proc(l: ^nloop.Loop, s: nloop.Socket, data: []u8) {
	c := _async_conn_from_socket(l, s)
	if c == nil || c.destroying || c.state == .Closed || c.state == .Failed {
		return
	}
	if err := _async_conn_feed_borrowed(c, data); err != .None {
		_async_conn_fail(c, err)
		return
	}
	if !c.destroying && c.state != .Closed && c.state != .Failed {
		_async_conn_maybe_shrink(c)
	}
}

@(private)
_async_conn_on_writable :: proc(l: ^nloop.Loop, s: nloop.Socket) {
	c := _async_conn_from_socket(l, s)
	if c == nil || c.destroying || c.state == .Closed || c.state == .Failed {
		return
	}
	if err := _async_conn_flush_pending(c); err != .None {
		_async_conn_fail(c, err)
	}
}

@(private)
_async_conn_on_connect_error :: proc(l: ^nloop.Loop, s: nloop.Socket) {
	c := _async_conn_from_socket(l, s)
	if c == nil || c.destroying {
		return
	}
	_async_conn_fail(c, .IO_Error)
}

@(private)
_async_conn_on_end :: proc(l: ^nloop.Loop, s: nloop.Socket) {
	c := _async_conn_from_socket(l, s)
	if c == nil || c.destroying || c.state == .Closed || c.state == .Failed {
		return
	}
	_async_conn_fail(c, .IO_Error)
}

@(private)
_async_conn_on_close :: proc(l: ^nloop.Loop, s: nloop.Socket) {
	c := _async_conn_from_socket(l, s)
	if c == nil {
		return
	}
	if c.socket == s {
		c.socket = 0
	}
	if c.destroying {
		return
	}
	was_active := c.state != .Closed && c.state != .Failed
	if was_active {
		c.state = .Failed
		if !c.error_notified {
			c.error_notified = true
			if c.cbs.on_error != nil {
				c.cbs.on_error(c, .IO_Error, c.cbs.user_data)
			}
		}
	}
	c.state = .Closed
	if !c.closed_notified {
		c.closed_notified = true
		if c.cbs.on_close != nil {
			c.cbs.on_close(c, c.cbs.user_data)
		}
	}
}

// --- lifecycle, feeding and failure ---

@(private)
_async_conn_socket_started :: proc(c: ^Async_Conn, s: nloop.Socket) -> Error {
	ext := nloop.socket_ext(c.loop, s)
	if ext == nil {
		nloop.close(c.loop, s)
		return .Invalid_Argument
	}
	ptr := cast(^^Async_Conn)ext
	ptr^ = c
	c.socket = s
	c.state = .Connecting
	return .None
}

@(private)
_async_conn_from_socket :: proc(l: ^nloop.Loop, s: nloop.Socket) -> ^Async_Conn {
	ext := nloop.socket_ext(l, s)
	if ext == nil {
		return nil
	}
	return (cast(^^Async_Conn)ext)^
}

@(private)
_async_conn_feed_borrowed :: proc(c: ^Async_Conn, data: []u8) -> Error {
	if c.recv_len > 0 {
		need := c.recv_len + len(data)
		if err := _async_conn_ensure_recv(c, need); err != .None {
			return err
		}
		copy(c.recv_buf[c.recv_len:need], data)
		c.recv_len = need
		return _async_conn_process_recv(c)
	}
	used, more, err := _async_conn_consume(c, data)
	if err != .None {
		return err
	}
	if more && _async_conn_active(c) {
		rem := len(data) - used
		if rem > 0 {
			if gerr := _async_conn_ensure_recv(c, rem); gerr != .None {
				return gerr
			}
			copy(c.recv_buf[:rem], data[used:])
			c.recv_len = rem
		}
	}
	return .None
}

@(private)
_async_conn_process_recv :: proc(c: ^Async_Conn) -> Error {
	for c.recv_len > 0 && _async_conn_active(c) {
		used, more, err := _async_conn_consume(c, c.recv_buf[:c.recv_len])
		if err != .None {
			return err
		}
		if used > c.recv_len {
			used = c.recv_len
		}
		if used > 0 {
			rem := c.recv_len - used
			if rem > 0 {
				copy(c.recv_buf[:rem], c.recv_buf[used:c.recv_len])
			}
			c.recv_len = rem
		}
		if more || used <= 0 {
			break
		}
	}
	return .None
}

@(private)
_async_conn_consume :: proc(c: ^Async_Conn, data: []u8) -> (used: int, more: bool, err: Error) {
	offset := 0
	for offset < len(data) && _async_conn_active(c) {
		u, m, e := _async_conn_step(c, data[offset:])
		if e == .Output_Too_Small {
			if gerr := _async_conn_ensure_send(c, max(len(c.send_buf) * 2, ASYNC_SEND_BASE)); gerr != .None {
				return offset, false, gerr
			}
			continue
		}
		if e != .None {
			return offset + u, false, e
		}
		offset += u
		if m {
			return offset, true, .None
		}
		if u <= 0 && core_pending_bytes(&c.core) <= 0 {
			break
		}
	}
	if offset < len(data) {
		return offset, true, .None
	}
	for _async_conn_active(c) && core_pending_bytes(&c.core) > 0 {
		u, m, e := _async_conn_step(c, nil)
		if e == .Output_Too_Small {
			if gerr := _async_conn_ensure_send(c, max(len(c.send_buf) * 2, ASYNC_SEND_BASE)); gerr != .None {
				return offset, false, gerr
			}
			continue
		}
		if e != .None {
			return offset, false, e
		}
		_ = u
		if m {
			break
		}
	}
	return offset, false, .None
}

@(private)
_async_conn_step :: proc(c: ^Async_Conn, data: []u8) -> (used: int, more: bool, err: Error) {
	written: int
	ev: Event
	ferr: Error
	used, written, ev, ferr = core_feed(&c.core, data, c.send_buf)
	if ferr == .Output_Too_Small {
		return used, false, .Output_Too_Small
	}
	if written > 0 {
		if serr := _async_conn_send_wire(c, c.send_buf[:written]); serr != .None {
			_async_conn_fail(c, serr)
			return used, false, serr
		}
	}
	if ferr == .Server_Error {
		if ev.kind != .None {
			_async_conn_emit_event(c, ev)
		}
		if c.core.state == .Failed || c.core.state == .Closed {
			_async_conn_fail(c, .Server_Error)
			return used, false, .Server_Error
		}
		return used, false, .None
	}
	if ferr == .Need_More_Data {
		return used, true, .None
	}
	if ferr != .None {
		if ev.kind != .None {
			_async_conn_emit_event(c, ev)
		}
		_async_conn_fail(c, ferr)
		return used, false, ferr
	}
	became_ready := false
	if ev.kind == .Ready && c.core.state == .Ready && c.state != .Ready {
		_async_conn_release_hybrid(c)
		c.state = .Ready
		became_ready = true
	}
	if ev.kind != .None {
		_async_conn_emit_event(c, ev)
	}
	if became_ready && c.state == .Ready && _async_conn_active(c) {
		if !c.ready_notified && c.cbs.on_ready != nil {
			c.ready_notified = true
			c.cbs.on_ready(c, c.cbs.user_data)
		}
	}
	if c.core.state == .Failed && _async_conn_active(c) {
		_async_conn_fail(c, .Protocol_Error)
		return used, false, .Protocol_Error
	}
	return used, false, .None
}

@(private)
_async_conn_emit_event :: proc(c: ^Async_Conn, ev: Event) {
	if c.cbs.on_event != nil {
		c.cbs.on_event(c, ev, c.cbs.user_data)
	}
}

@(private)
_async_conn_active :: proc(c: ^Async_Conn) -> bool {
	return !c.destroying && c.state != .Closed && c.state != .Failed
}

@(private)
_async_conn_fail :: proc(c: ^Async_Conn, err: Error) {
	if c == nil || c.destroying || c.state == .Closed {
		return
	}
	_async_conn_release_hybrid(c)
	c.state = .Failed
	if !c.error_notified {
		c.error_notified = true
		if c.cbs.on_error != nil {
			c.cbs.on_error(c, err, c.cbs.user_data)
		}
	}
	if c.destroying {
		return
	}
	sock := c.socket
	c.socket = 0
	if sock != 0 && c.loop != nil {
		nloop.close(c.loop, sock)
	} else {
		_async_conn_notify_close(c)
	}
}

@(private)
_async_conn_notify_close :: proc(c: ^Async_Conn) {
	c.state = .Closed
	if !c.closed_notified {
		c.closed_notified = true
		if c.cbs.on_close != nil {
			c.cbs.on_close(c, c.cbs.user_data)
		}
	}
}
