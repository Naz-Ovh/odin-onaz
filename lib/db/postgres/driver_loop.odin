// Async driver over Core on caller-owned onaz:net/loop with optional TLS 1.3.
package postgres

import "core:mem"
import "core:net"
import nloop "onaz:net/loop"
import tls "onaz:crypto/tls"

@(private)
ASYNC_RECV_BASE :: 8 * 1024
@(private)
ASYNC_SEND_BASE :: 2 * 1024
@(private)
ASYNC_TLS_RECV_BASE :: 4 * 1024

// Core_Config is the startup configuration consumed by Core.
Core_Config :: Startup_Config

// Async_Conn_Callbacks receives lifecycle notifications; ev borrows driver buffers.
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
	Wait_SSL_Response,
	TLS_Handshake,
	Startup,
	Ready,
	Closed,
	Failed,
}

// Async_Conn drives Core and optional tls.Client directly over one nloop.Socket.
Async_Conn :: struct {
	core:              Core,
	loop:              ^nloop.Loop,
	socket:            nloop.Socket,
	ctx:               nloop.Context,
	allocator:         mem.Allocator,
	cfg:               Core_Config,
	startup:           Core_Config,
	tls_cfg:           Maybe(tls.Client_Config),
	tls_client:        tls.Client,
	tls_hybrid:        ^tls.X25519MLKEM768_State,
	cbs:               Async_Conn_Callbacks,
	state:             Async_Conn_State,
	use_tls:           bool,
	recv_buf:          []u8,
	recv_len:          int,
	send_buf:          []u8,
	pending:           []u8,
	pending_len:       int,
	tls_recv:          []u8,
	tls_recv_len:      int,
	cb_data:           [32]u8,
	cb_len:            int,
	error_notified:    bool,
	closed_notified:   bool,
	ready_notified:    bool,
	destroying:        bool,
	tls_quantum:       bool,
}

// async_conn_init prepares a connection; the caller keeps c at a stable address.
@(require_results)
async_conn_init :: proc(
	c: ^Async_Conn,
	l: ^nloop.Loop,
	cfg: Core_Config,
	tls_cfg: Maybe(tls.Client_Config),
	cbs: Async_Conn_Callbacks,
	allocator := context.allocator,
	quantum_safe := false,
) -> Error {
	if c == nil || l == nil || c.state != .Uninitialized {
		return .Invalid_Argument
	}
	c^ = {}
	c.loop = l
	c.cfg = cfg
	c.startup = cfg
	c.tls_cfg = tls_cfg
	c.tls_quantum = quantum_safe
	c.cbs = cbs
	c.allocator = allocator
	if err := core_init(&c.core, allocator); err != .None {
		c^ = {}
		return err
	}
	if tcfg, ok := tls_cfg.?; ok {
		validate := tcfg
		validate.hybrid = nil
		if terr := tls.client_init(&c.tls_client, validate); terr != .None {
			_async_conn_release_buffers(c)
			core_reset(&c.core)
			c^ = {}
			return .Invalid_Argument
		}
	}
	recv, rerr := make([]u8, ASYNC_RECV_BASE, allocator)
	if rerr != nil {
		_async_conn_release_buffers(c)
		core_reset(&c.core)
		c^ = {}
		return .Out_Of_Memory
	}
	send, serr := make([]u8, ASYNC_SEND_BASE, allocator)
	if serr != nil {
		delete(recv, allocator)
		_async_conn_release_buffers(c)
		core_reset(&c.core)
		c^ = {}
		return .Out_Of_Memory
	}
	c.recv_buf = recv
	c.send_buf = send
	if _, ok := tls_cfg.?; ok {
		tr, terr := make([]u8, ASYNC_TLS_RECV_BASE, allocator)
		if terr != nil {
			_async_conn_release_buffers(c)
			core_reset(&c.core)
			c^ = {}
			return .Out_Of_Memory
		}
		c.tls_recv = tr
	}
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
	s, lerr := nloop.connect(c.loop, &c.ctx, ep)
	if lerr != .None {
		return _async_loop_error(lerr)
	}
	return _async_conn_socket_started(c, s)
}

// async_conn_connect_unix starts a nonblocking AF_UNIX connection to path.
@(require_results)
async_conn_connect_unix :: proc(c: ^Async_Conn, path: string) -> Error {
	if c == nil || c.loop == nil || c.state != .Inited {
		return .Invalid_State
	}
	s, lerr := nloop.connect_unix(c.loop, &c.ctx, path)
	if lerr != .None {
		return _async_loop_error(lerr)
	}
	return _async_conn_socket_started(c, s)
}

// async_conn_close sends Terminate and TLS close_notify best effort, then closes.
async_conn_close :: proc(c: ^Async_Conn) {
	if c == nil || c.destroying || c.state == .Uninitialized || c.state == .Closed {
		return
	}
	_async_conn_release_hybrid(c)
	if c.socket != 0 && c.state == .Ready && c.core.state == .Ready {
		tmp: [5]u8
		if n, werr := write_terminate(tmp[:]); werr == .None {
			_ = _async_conn_send_plain(c, tmp[:n])
		}
	}
	if c.socket != 0 && c.use_tls && tls.client_state(&c.tls_client) == .Connected {
		out: [tls.MAX_CIPHERTEXT_RECORD]u8
		if n, terr := tls.client_close_notify(&c.tls_client, out[:]); terr == .None && n > 0 {
			_ = _async_conn_send_wire(c, out[:n])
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
	tls.client_reset(&c.tls_client)
	core_reset(&c.core)
	c^ = {}
}

// async_conn_query sends one simple Query message without waiting for a reply.
@(require_results)
async_conn_query :: proc(c: ^Async_Conn, sql: string) -> Error {
	if c == nil || c.state != .Ready || c.core.state != .Ready {
		return .Invalid_State
	}
	needed := 5 + len(sql) + 1
	if err := _async_conn_ensure_send(c, needed); err != .None {
		return err
	}
	n, werr := write_simple_query(c.send_buf, sql)
	if werr != .None {
		return werr
	}
	err := _async_conn_send_plain(c, c.send_buf[:n])
	_async_conn_shrink_send(c)
	if err != .None {
		_async_conn_fail(c, err)
	}
	return err
}

// async_conn_send_raw writes arbitrary pipelined frontend message bytes.
@(require_results)
async_conn_send_raw :: proc(c: ^Async_Conn, wire_bytes: []u8) -> Error {
	if c == nil || c.state != .Ready || c.core.state != .Ready {
		return .Invalid_State
	}
	return _async_conn_send_plain(c, wire_bytes)
}

// --- socket callbacks ---

@(private)
_async_conn_on_open :: proc(l: ^nloop.Loop, s: nloop.Socket) {
	c := _async_conn_from_socket(l, s)
	if c == nil || c.destroying || c.state != .Connecting {
		return
	}
	if _, ok := c.tls_cfg.?; ok {
		c.state = .Wait_SSL_Response
		n, err := core_start_ssl_request(&c.core, c.send_buf)
		if err != .None {
			_async_conn_fail(c, err)
			return
		}
		if serr := _async_conn_send_wire(c, c.send_buf[:n]); serr != .None {
			_async_conn_fail(c, serr)
		}
		return
	}
	c.state = .Startup
	if err := _async_conn_begin_startup(c); err != .None {
		_async_conn_fail(c, err)
	}
}

@(private)
_async_conn_on_data :: proc(l: ^nloop.Loop, s: nloop.Socket, data: []u8) {
	c := _async_conn_from_socket(l, s)
	if c == nil || c.destroying || c.state == .Closed || c.state == .Failed {
		return
	}
	err: Error
	if c.use_tls {
		err = _async_conn_tls_input(c, data)
	} else {
		err = _async_conn_feed_borrowed(c, data)
	}
	if err != .None {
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
	if c == nil || c.destroying || c.state == .Closed {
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

// --- connection start and state transitions ---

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
_async_conn_begin_startup :: proc(c: ^Async_Conn) -> Error {
	for {
		n, werr := core_start_startup(&c.core, c.send_buf, c.startup)
		if werr == .Output_Too_Small {
			if gerr := _async_conn_ensure_send(c, len(c.send_buf) * 2); gerr != .None {
				return gerr
			}
			continue
		}
		if werr != .None {
			return werr
		}
		return _async_conn_send_plain(c, c.send_buf[:n])
	}
}

@(private)
_async_conn_release_hybrid :: proc(c: ^Async_Conn) {
	if c.tls_hybrid == nil {
		return
	}
	tls.client_hybrid_state_free(&c.tls_client, c.tls_hybrid, _async_conn_alloc(c))
	c.tls_hybrid = nil
}

@(private)
_async_conn_start_tls :: proc(c: ^Async_Conn) -> Error {
	c.state = .TLS_Handshake
	c.use_tls = true
	tcfg, tok := c.tls_cfg.?
	if !tok {
		return .Invalid_State
	}
	if c.tls_quantum && tcfg.hybrid == nil {
		state, aerr := tls.client_hybrid_state_alloc(_async_conn_alloc(c))
		if aerr != nil {
			return .Out_Of_Memory
		}
		c.tls_hybrid = state
		tcfg.hybrid = state
	}
	if terr := tls.client_init(&c.tls_client, tcfg); terr != .None {
		_async_conn_release_hybrid(c)
		return .IO_Error
	}
	for {
		n, terr := tls.client_start_handshake(&c.tls_client, c.send_buf)
		if terr == .Output_Too_Small {
			if gerr := _async_conn_ensure_send(c, len(c.send_buf) * 2); gerr != .None {
				_async_conn_release_hybrid(c)
				return gerr
			}
			continue
		}
		if terr != .None {
			_async_conn_release_hybrid(c)
			return .IO_Error
		}
		if serr := _async_conn_send_wire(c, c.send_buf[:n]); serr != .None {
			_async_conn_release_hybrid(c)
			return serr
		}
		return .None
	}
}

@(private)
_async_conn_finish_tls :: proc(c: ^Async_Conn) -> Error {
	_async_conn_release_hybrid(c)
	if terr := tls.client_channel_binding_exporter(&c.tls_client, c.cb_data[:]); terr == .None {
		c.cb_len = len(c.cb_data)
		if len(c.startup.channel_binding_type) == 0 {
			c.startup.channel_binding_type = "tls-exporter"
			c.startup.channel_binding_data = c.cb_data[:c.cb_len]
		} else if c.startup.channel_binding_type == "tls-exporter" &&
		          len(c.startup.channel_binding_data) == 0 {
			c.startup.channel_binding_data = c.cb_data[:c.cb_len]
		}
	}
	c.state = .Startup
	return _async_conn_begin_startup(c)
}

// --- core feeding ---

@(private)
_async_conn_feed_borrowed :: proc(c: ^Async_Conn, data: []u8) -> Error {
	offset := 0
	for offset < len(data) && _async_conn_active(c) {
		if c.recv_len > 0 {
			need := c.recv_len + len(data) - offset
			if err := _async_conn_ensure_recv(c, need); err != .None {
				return err
			}
			copy(c.recv_buf[c.recv_len:need], data[offset:])
			c.recv_len = need
			return _async_conn_process_recv(c)
		}
		consumed, more, err := _async_conn_step(c, data[offset:])
		if err == .Output_Too_Small {
			if gerr := _async_conn_ensure_send(c, max(len(c.send_buf) * 2, ASYNC_SEND_BASE)); gerr != .None {
				return gerr
			}
			continue
		}
		if err != .None {
			return err
		}
		if more {
			break
		}
		if consumed <= 0 {
			break
		}
		offset += consumed
	}
	if !_async_conn_active(c) {
		return .None
	}
	rem := len(data) - offset
	if rem > 0 {
		if err := _async_conn_ensure_recv(c, rem); err != .None {
			return err
		}
		copy(c.recv_buf[:rem], data[offset:])
		c.recv_len = rem
	}
	return .None
}

@(private)
_async_conn_process_recv :: proc(c: ^Async_Conn) -> Error {
	for c.recv_len > 0 && _async_conn_active(c) {
		consumed, more, err := _async_conn_step(c, c.recv_buf[:c.recv_len])
		if err == .Output_Too_Small {
			if gerr := _async_conn_ensure_send(c, max(len(c.send_buf) * 2, ASYNC_SEND_BASE)); gerr != .None {
				return gerr
			}
			continue
		}
		if err != .None {
			return err
		}
		if more || consumed <= 0 {
			break
		}
		rem := c.recv_len - consumed
		if rem > 0 {
			copy(c.recv_buf[:rem], c.recv_buf[consumed:c.recv_len])
		}
		c.recv_len = rem
	}
	return .None
}

@(private)
_async_conn_step :: proc(c: ^Async_Conn, data: []u8) -> (used: int, more: bool, err: Error) {
	written: int
	ev: Event
	ferr: Error
	used, written, ev, ferr = core_feed(&c.core, data, c.send_buf)
	if ferr == .Output_Too_Small {
		return 0, false, .Output_Too_Small
	}
	if written > 0 {
		if serr := _async_conn_send_plain(c, c.send_buf[:written]); serr != .None {
			_async_conn_fail(c, serr)
			return used, false, serr
		}
	}
	if ferr == .Server_Error {
		if ev.kind != .None {
			_async_conn_emit_event(c, ev)
		}
		if c.core.state == .Failed {
			_async_conn_fail(c, .Server_Error)
			return used, false, .Server_Error
		}
		return used, false, _async_conn_after_feed(c)
	}
	if ferr == .Need_More_Data {
		return 0, true, .None
	}
	if ferr != .None {
		_async_conn_fail(c, ferr)
		return used, false, ferr
	}
	became_ready := false
	if ev.kind == .Ready && c.core.state == .Ready && c.state == .Startup {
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
	if !_async_conn_active(c) {
		return used, false, .None
	}
	return used, false, _async_conn_after_feed(c)
}

@(private)
_async_conn_after_feed :: proc(c: ^Async_Conn) -> Error {
	if c.state == .Wait_SSL_Response && c.core.state == .SSL_Negotiated {
		if !c.core.ssl_accepted {
			_async_conn_fail(c, .Protocol_Error)
			return .Protocol_Error
		}
		if err := _async_conn_start_tls(c); err != .None {
			_async_conn_fail(c, err)
			return err
		}
		return .None
	}
	if c.state == .Startup && c.core.state == .Ready {
		c.state = .Ready
		if !c.ready_notified && c.cbs.on_ready != nil {
			c.ready_notified = true
			c.cbs.on_ready(c, c.cbs.user_data)
		}
		return .None
	}
	if c.core.state == .Failed {
		_async_conn_fail(c, .Protocol_Error)
		return .Protocol_Error
	}
	return .None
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
