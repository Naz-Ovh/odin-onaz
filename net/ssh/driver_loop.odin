// Async SSH session driver over caller-owned onaz:net/loop.
package ssh

import "core:mem"
import "core:net"
import nloop "onaz:net/loop"

@(private)
ASYNC_DEFAULT_BACKPRESSURE :: 256 * 1024

// Async_Session_State tracks one async SSH connection lifecycle.
Async_Session_State :: enum u8 {
	Uninitialized,
	Connecting,
	Handshaking,
	Established,
	Authenticated,
	Closing,
	Closed,
	Failed,
}

// Async_Callbacks receives async session lifecycle and channel events.
Async_Callbacks :: struct {
	on_kex_complete:    proc(s: ^Async_Session, user_data: rawptr),
	on_authenticated:   proc(s: ^Async_Session, user: string, user_data: rawptr),
	on_channel_event:   proc(s: ^Async_Session, ev: Channel_Event, user_data: rawptr),
	on_disconnect:      proc(s: ^Async_Session, code: u32, user_data: rawptr),
	on_error:           proc(s: ^Async_Session, err: Error, user_data: rawptr),
	on_close:           proc(s: ^Async_Session, user_data: rawptr),
	user_data:          rawptr,
}

// Async_Session is one nonblocking SSH connection on a caller-owned loop.
Async_Session :: struct {
	loop:              ^nloop.Loop,
	socket:            nloop.Socket,
	ctx:               nloop.Context,
	t:                 Transport,
	channels:          Channel_Manager,
	server_auth:       Server_Auth,
	has_server_auth:   bool,
	cbs:               Async_Callbacks,
	recv_buf:          []u8,
	send_buf:          []u8,
	recv_len:          int,
	allocator:         mem.Allocator,
	state:             Async_Session_State,
	role:              Role,
	kex_done:          bool,
	authenticated:     bool,
	auth_service_sent: bool,
	auth_user:         [MAX_AUTH_USER]u8,
	auth_user_len:     int,
	disconnect_seen:   bool,
	active:            bool,
	pooled:            bool,
	in_pool:           bool,
	server:            ^Async_Server,
	destroying:        bool,
	error_notified:    bool,
	close_notified:    bool,
	dispatch_depth:    int,
}

@(private, require_results)
_async_map_loop_error :: proc(err: nloop.Error) -> Error {
	switch err {
	case .None:
		return .None
	case .Allocation, .Capacity:
		return .Out_Of_Memory
	case .Invalid, .Unsupported:
		return .Invalid_Argument
	case .Permission_Denied, .System, .Backpressure, .Closed:
		return .IO_Error
	}
	return .IO_Error
}

@(private, require_results)
_async_buffer_size :: proc(max_packet: int, chan_max: u32) -> int {
	mp := max_packet
	if mp <= 0 {
		mp = DEFAULT_MAX_PACKET_SIZE
	}
	cm := int(chan_max)
	if cm <= 0 {
		cm = int(DEFAULT_CHANNEL_MAX_PACKET)
	}
	base := max(mp, cm + 256, 8192)
	return base + 128
}

@(private)
_async_session_release_resources :: proc(s: ^Async_Session) {
	channel_manager_destroy(&s.channels)
	transport_reset(&s.t)
	if len(s.recv_buf) > 0 {
		delete(s.recv_buf, s.allocator)
	}
	if len(s.send_buf) > 0 {
		delete(s.send_buf, s.allocator)
	}
	s.recv_buf = nil
	s.send_buf = nil
}

@(private, require_results)
_async_session_prepare :: proc(
	s: ^Async_Session,
	l: ^nloop.Loop,
	cfg: Transport_Config,
	chan_cfg: Channel_Config,
	cbs: Async_Callbacks,
	allocator: mem.Allocator,
) -> Error {
	if s == nil || l == nil || s.loop != nil {
		return .Invalid_Argument
	}
	s^ = {}
	s.loop = l
	s.allocator = allocator
	s.cbs = cbs
	local_cfg := cfg
	local_cfg.role = .Client
	s.role = .Client
	if terr := transport_init(&s.t, local_cfg); terr != .None {
		s^ = {}
		return terr
	}
	if cerr := channel_manager_init(&s.channels, chan_cfg, allocator); cerr != .None {
		transport_reset(&s.t)
		s^ = {}
		return cerr
	}
	buf_size := _async_buffer_size(s.t.max_packet_size, s.channels.cfg.max_packet_size)
	recv := make([]u8, buf_size, allocator)
	if len(recv) != buf_size {
		if len(recv) > 0 {
			delete(recv, allocator)
		}
		_async_session_release_resources(s)
		s^ = {}
		return .Out_Of_Memory
	}
	send := make([]u8, buf_size, allocator)
	if len(send) != buf_size {
		if len(send) > 0 {
			delete(send, allocator)
		}
		delete(recv, allocator)
		_async_session_release_resources(s)
		s^ = {}
		return .Out_Of_Memory
	}
	s.recv_buf = recv
	s.send_buf = send
	s.ctx = nloop.Context{
		ext_size         = size_of(^Async_Session),
		max_backpressure = ASYNC_DEFAULT_BACKPRESSURE,
		on_open          = _async_session_on_open,
		on_data          = _async_session_on_data,
		on_end           = _async_session_on_end,
		on_close         = _async_session_on_close,
		on_connect_error = _async_session_on_connect_error,
	}
	return .None
}

@(private, require_results)
_async_session_attach :: proc(s: ^Async_Session, sock: nloop.Socket) -> Error {
	ext := nloop.socket_ext(s.loop, sock)
	if ext == nil {
		nloop.close(s.loop, sock)
		_async_session_release_resources(s)
		s^ = {}
		return .Invalid_Argument
	}
	ptr := cast(^^Async_Session)ext
	ptr^ = s
	s.socket = sock
	s.state = .Connecting
	s.active = true
	return .None
}

// async_connect_tcp starts a nonblocking client TCP connection to ep.
@(require_results)
async_connect_tcp :: proc(
	s: ^Async_Session,
	l: ^nloop.Loop,
	ep: net.Endpoint,
	transport_cfg: Transport_Config,
	chan_cfg: Channel_Config,
	cbs: Async_Callbacks,
	allocator := context.allocator,
) -> Error {
	if s == nil || l == nil || s.loop != nil {
		return .Invalid_Argument
	}
	if err := _async_session_prepare(s, l, transport_cfg, chan_cfg, cbs, allocator); err != .None {
		return err
	}
	sock, lerr := nloop.connect(l, &s.ctx, ep)
	if lerr != .None {
		_async_session_release_resources(s)
		s^ = {}
		return _async_map_loop_error(lerr)
	}
	return _async_session_attach(s, sock)
}

// async_connect_unix starts a nonblocking client AF_UNIX connection to path.
@(require_results)
async_connect_unix :: proc(
	s: ^Async_Session,
	l: ^nloop.Loop,
	path: string,
	transport_cfg: Transport_Config,
	chan_cfg: Channel_Config,
	cbs: Async_Callbacks,
	allocator := context.allocator,
) -> Error {
	if s == nil || l == nil || s.loop != nil {
		return .Invalid_Argument
	}
	if err := _async_session_prepare(s, l, transport_cfg, chan_cfg, cbs, allocator); err != .None {
		return err
	}
	sock, lerr := nloop.connect_unix(l, &s.ctx, path)
	if lerr != .None {
		_async_session_release_resources(s)
		s^ = {}
		return _async_map_loop_error(lerr)
	}
	return _async_session_attach(s, sock)
}

@(private, require_results)
_async_session_from_socket :: proc(l: ^nloop.Loop, sock: nloop.Socket) -> ^Async_Session {
	ext := nloop.socket_ext(l, sock)
	if ext == nil {
		return nil
	}
	return (cast(^^Async_Session)ext)^
}

@(private, require_results)
_async_session_active :: proc(s: ^Async_Session) -> bool {
	if s == nil || s.destroying || !s.active {
		return false
	}
	return s.state != .Closed && s.state != .Failed && s.state != .Uninitialized
}

@(private, require_results)
_async_session_can_send :: proc(s: ^Async_Session) -> bool {
	return _async_session_active(s) && s.loop != nil && s.socket != 0 && s.t.started
}

@(private, require_results)
_async_session_write :: proc(s: ^Async_Session, data: []u8) -> Error {
	if s.socket == 0 || s.loop == nil {
		return .Invalid_State
	}
	n, werr := nloop.write(s.loop, s.socket, data)
	if werr != .None {
		return _async_map_loop_error(werr)
	}
	if n != len(data) {
		return .IO_Error
	}
	return .None
}

@(private, require_results)
_async_session_flush_buffer :: proc(s: ^Async_Session, n: int) -> Error {
	if n <= 0 {
		return .None
	}
	return _async_session_write(s, s.send_buf[:n])
}

@(private, require_results)
_async_session_commit :: proc(s: ^Async_Session, n: int) -> Error {
	werr := _async_session_flush_buffer(s, n)
	if werr != .None && _async_session_active(s) {
		_async_session_fail(s, werr)
	}
	return werr
}

@(private)
_async_session_notify_close :: proc(s: ^Async_Session) {
	if s == nil || s.close_notified {
		return
	}
	s.state = .Closed
	s.active = false
	if s.pooled && s.server != nil {
		_async_server_release_session(s.server, s)
	}
	s.close_notified = true
	if s.cbs.on_close != nil && !s.destroying {
		s.cbs.on_close(s, s.cbs.user_data)
	}
}

@(private)
_async_session_close_socket :: proc(s: ^Async_Session) {
	if s == nil {
		return
	}
	sock := s.socket
	s.socket = 0
	if sock != 0 && s.loop != nil {
		nloop.close(s.loop, sock)
	} else {
		_async_session_notify_close(s)
	}
}

@(private)
_async_session_fail :: proc(s: ^Async_Session, err: Error) {
	if s == nil || s.destroying || s.state == .Closed || s.state == .Uninitialized {
		return
	}
	if !s.error_notified {
		s.error_notified = true
		if s.cbs.on_error != nil {
			s.cbs.on_error(s, err, s.cbs.user_data)
		}
	}
	if s.destroying || s.state == .Closed || s.state == .Failed {
		return
	}
	s.state = .Failed
	_async_session_close_socket(s)
}

@(private)
_async_session_on_open :: proc(l: ^nloop.Loop, sock: nloop.Socket) {
	s := _async_session_from_socket(l, sock)
	if s == nil || s.destroying || s.state != .Connecting || s.role != .Client {
		return
	}
	s.state = .Handshaking
	n, err := transport_start(&s.t, s.send_buf)
	if err != .None {
		_async_session_fail(s, err)
		return
	}
	if werr := _async_session_flush_buffer(s, n); werr != .None {
		_async_session_fail(s, werr)
	}
}

@(private)
_async_session_on_connect_error :: proc(l: ^nloop.Loop, sock: nloop.Socket) {
	s := _async_session_from_socket(l, sock)
	if s == nil || s.destroying {
		return
	}
	_async_session_fail(s, .IO_Error)
}

@(private)
_async_session_on_end :: proc(l: ^nloop.Loop, sock: nloop.Socket) {
	s := _async_session_from_socket(l, sock)
	if s == nil || s.destroying || s.state == .Closed {
		return
	}
	if s.disconnect_seen || s.state == .Closing {
		_async_session_close_socket(s)
		return
	}
	_async_session_fail(s, .IO_Error)
}

@(private)
_async_session_on_close :: proc(l: ^nloop.Loop, sock: nloop.Socket) {
	s := _async_session_from_socket(l, sock)
	if s == nil {
		return
	}
	if s.socket == sock {
		s.socket = 0
	}
	if s.destroying {
		s.state = .Closed
		s.active = false
		return
	}
	_async_session_notify_close(s)
}

@(private)
_async_session_on_data :: proc(l: ^nloop.Loop, sock: nloop.Socket, data: []u8) {
	s := _async_session_from_socket(l, sock)
	if s == nil || !_async_session_active(s) {
		return
	}
	s.dispatch_depth += 1
	defer if s.dispatch_depth > 0 {
		s.dispatch_depth -= 1
	}
	err: Error
	if s.recv_len > 0 {
		err = _async_session_append_and_process(s, data)
	} else {
		err = _async_session_ingest_borrowed(s, data)
	}
	if err != .None && _async_session_active(s) {
		_async_session_fail(s, err)
	}
}

@(private, require_results)
_async_session_ingest_borrowed :: proc(s: ^Async_Session, data: []u8) -> Error {
	off := 0
	for off < len(data) && _async_session_active(s) {
		consumed, stop, err := _async_session_feed_step(s, data[off:])
		if err != .None {
			return err
		}
		if consumed < 0 {
			return .Protocol_Error
		}
		off += consumed
		if stop || consumed == 0 {
			break
		}
	}
	if !_async_session_active(s) {
		return .None
	}
	if off < len(data) {
		rem := len(data) - off
		if rem > len(s.recv_buf) {
			return .Protocol_Error
		}
		copy(s.recv_buf[:rem], data[off:])
		s.recv_len = rem
	}
	return .None
}

@(private, require_results)
_async_session_process_recv :: proc(s: ^Async_Session) -> Error {
	for s.recv_len > 0 && _async_session_active(s) {
		consumed, stop, err := _async_session_feed_step(s, s.recv_buf[:s.recv_len])
		if err != .None {
			return err
		}
		if consumed > s.recv_len || consumed < 0 {
			return .Protocol_Error
		}
		if consumed > 0 {
			rem := s.recv_len - consumed
			if rem > 0 {
				copy(s.recv_buf[:rem], s.recv_buf[consumed:s.recv_len])
			}
			s.recv_len = rem
		}
		if stop || consumed == 0 {
			break
		}
	}
	return .None
}

@(private, require_results)
_async_session_append_and_process :: proc(s: ^Async_Session, data: []u8) -> Error {
	off := 0
	for off < len(data) && _async_session_active(s) {
		if s.recv_len == 0 {
			return _async_session_ingest_borrowed(s, data[off:])
		}
		if s.recv_len >= len(s.recv_buf) {
			if err := _async_session_process_recv(s); err != .None {
				return err
			}
			if !_async_session_active(s) {
				return .None
			}
			if s.recv_len >= len(s.recv_buf) {
				return .Protocol_Error
			}
		}
		take := min(len(s.recv_buf) - s.recv_len, len(data) - off)
		copy(s.recv_buf[s.recv_len:s.recv_len + take], data[off:off + take])
		s.recv_len += take
		off += take
		if err := _async_session_process_recv(s); err != .None {
			return err
		}
	}
	if !_async_session_active(s) || off >= len(data) {
		return .None
	}
	if s.recv_len == 0 {
		return _async_session_ingest_borrowed(s, data[off:])
	}
	rem := len(data) - off
	if rem > len(s.recv_buf) {
		return .Protocol_Error
	}
	copy(s.recv_buf[:rem], data[off:])
	s.recv_len = rem
	return .None
}

@(private, require_results)
_async_session_feed_step :: proc(s: ^Async_Session, data: []u8) -> (consumed: int, stop: bool, err: Error) {
	written: int
	ev: Event
	consumed, written, ev, err = transport_feed(&s.t, data, s.send_buf)
	if written > 0 {
		if werr := _async_session_flush_buffer(s, written); werr != .None {
			return consumed, true, werr
		}
		if !_async_session_active(s) {
			return consumed, true, .None
		}
	}
	if err == .Need_More_Data {
		return consumed, true, .None
	}
	if err != .None {
		return consumed, true, err
	}
	switch ev.kind {
	case .None, .Need_Flush:
		return consumed, false, .None
	case .KEX_Complete:
		if !s.kex_done {
			s.kex_done = true
			if s.state == .Handshaking {
				s.state = .Established
			}
			if s.cbs.on_kex_complete != nil {
				s.cbs.on_kex_complete(s, s.cbs.user_data)
			}
		}
		return consumed, !_async_session_active(s), .None
	case .Packet:
		perr := _async_session_handle_packet(s, ev.msg_type, ev.payload)
		return consumed, !_async_session_active(s), perr
	case .Disconnect:
		if s.cbs.on_disconnect != nil {
			s.cbs.on_disconnect(s, ev.disconnect_code, s.cbs.user_data)
		}
		if _async_session_active(s) {
			s.disconnect_seen = true
			s.state = .Closing
			_async_session_close_socket(s)
		}
		return consumed, true, .None
	}
	return consumed, false, .None
}

@(private, require_results)
_async_session_store_user :: proc(s: ^Async_Session, user: string) -> Error {
	if len(user) > len(s.auth_user) {
		return .Invalid_Argument
	}
	copy(s.auth_user[:len(user)], transmute([]u8)user)
	s.auth_user_len = len(user)
	return .None
}

@(private, require_results)
_async_session_ensure_service :: proc(s: ^Async_Session) -> Error {
	if s.auth_service_sent {
		return .None
	}
	n, err := auth_request_service(&s.t, s.send_buf)
	if err != .None {
		return err
	}
	if werr := _async_session_commit(s, n); werr != .None {
		return werr
	}
	s.auth_service_sent = true
	return .None
}

@(private, require_results)
_async_session_handle_channel :: proc(s: ^Async_Session, msg_type: u8, payload: []u8) -> Error {
	ev, err := channel_handle_packet(&s.channels, msg_type, payload)
	if err != .None {
		return err
	}
	if ev.kind == .None {
		return .None
	}
	if s.role == .Server {
		if aerr := _async_server_auto_channel(s, &ev); aerr != .None {
			return aerr
		}
	}
	if ev.kind == .Close {
		n, cerr := channel_send_close(&s.channels, &s.t, s.send_buf, ev.handle)
		if cerr == .None {
			if werr := _async_session_flush_buffer(s, n); werr != .None {
				return werr
			}
		} else if cerr != .Channel_Closed {
			return cerr
		}
	}
	if ev.kind == .Data || ev.kind == .Extended_Data {
		if len(ev.data) > 0 {
			n, werr := channel_send_window_adjust(&s.channels, &s.t, s.send_buf, ev.handle, u32(len(ev.data)))
			if werr == .None {
				if ferr := _async_session_flush_buffer(s, n); ferr != .None {
					return ferr
				}
			} else if werr != .Channel_Closed {
				return werr
			}
		}
	}
	if s.cbs.on_channel_event != nil && _async_session_active(s) {
		s.cbs.on_channel_event(s, ev, s.cbs.user_data)
	}
	return .None
}

@(private, require_results)
_async_session_handle_client_packet :: proc(s: ^Async_Session, msg_type: u8, payload: []u8) -> Error {
	switch msg_type {
	case SSH_MSG_SERVICE_ACCEPT, SSH_MSG_USERAUTH_BANNER, SSH_MSG_USERAUTH_PK_OK:
		return .None
	case SSH_MSG_USERAUTH_SUCCESS:
		reply: Auth_Reply
		rerr := auth_parse_reply(msg_type, payload, &reply)
		if rerr != .None {
			return rerr
		}
		if reply.kind != .Success {
			return .Protocol_Error
		}
		if !s.authenticated {
			s.authenticated = true
			s.state = .Authenticated
			if s.cbs.on_authenticated != nil {
				user := string(s.auth_user[:s.auth_user_len])
				s.cbs.on_authenticated(s, user, s.cbs.user_data)
			}
		}
		return .None
	case SSH_MSG_USERAUTH_FAILURE:
		reply: Auth_Reply
		rerr := auth_parse_reply(msg_type, payload, &reply)
		if rerr != .None {
			return rerr
		}
		if s.cbs.on_error != nil {
			ferr := Error.Auth_Partial if reply.partial else Error.Auth_Failed
			s.cbs.on_error(s, ferr, s.cbs.user_data)
		}
		return .None
	}
	if msg_type >= SSH_MSG_CHANNEL_OPEN && msg_type <= SSH_MSG_CHANNEL_FAILURE {
		return _async_session_handle_channel(s, msg_type, payload)
	}
	return .None
}

@(private, require_results)
_async_session_handle_server_packet :: proc(s: ^Async_Session, msg_type: u8, payload: []u8) -> Error {
	if s.has_server_auth && s.server_auth.state != .Authenticated {
		n, err := server_auth_handle_packet(&s.server_auth, &s.t, msg_type, payload, s.send_buf)
		if n > 0 {
			if werr := _async_session_flush_buffer(s, n); werr != .None {
				return werr
			}
		}
		if err != .None {
			return err
		}
		if s.server_auth.state == .Authenticated && !s.authenticated {
			s.authenticated = true
			s.state = .Authenticated
			if s.cbs.on_authenticated != nil {
				user := string(s.server_auth.user_buf[:s.server_auth.user_len])
				s.cbs.on_authenticated(s, user, s.cbs.user_data)
			}
		}
		return .None
	}
	if msg_type >= SSH_MSG_CHANNEL_OPEN && msg_type <= SSH_MSG_CHANNEL_FAILURE {
		return _async_session_handle_channel(s, msg_type, payload)
	}
	return .None
}

@(private, require_results)
_async_session_handle_packet :: proc(s: ^Async_Session, msg_type: u8, payload: []u8) -> Error {
	if !_async_session_active(s) {
		return .None
	}
	if msg_type == SSH_MSG_IGNORE || msg_type == SSH_MSG_DEBUG ||
	   msg_type == SSH_MSG_UNIMPLEMENTED || msg_type == SSH_MSG_EXT_INFO {
		return .None
	}
	if s.role == .Server {
		return _async_session_handle_server_packet(s, msg_type, payload)
	}
	return _async_session_handle_client_packet(s, msg_type, payload)
}

// async_session_close sends SSH_MSG_DISCONNECT best effort and closes the socket.
async_session_close :: proc(s: ^Async_Session) {
	if s == nil || s.loop == nil || s.state == .Closed || s.state == .Uninitialized {
		return
	}
	if s.socket != 0 && s.t.started && _async_session_active(s) {
		payload: [64]u8 = {}
		w: Wire_Writer
		writer_init(&w, payload[:])
		werr := writer_u8(&w, SSH_MSG_DISCONNECT)
		if werr == .None {
			werr = writer_u32(&w, SSH_DISCONNECT_BY_APPLICATION)
		}
		if werr == .None {
			werr = writer_string_str(&w, "bye")
		}
		if werr == .None {
			werr = writer_string_str(&w, "")
		}
		if werr == .None {
			n, perr := transport_write_packet(&s.t, s.send_buf, payload[:writer_len(&w)])
			if perr == .None {
				_ = _async_session_flush_buffer(s, n)
			}
		}
	}
	if s.state != .Closed {
		s.state = .Closing
	}
	_async_session_close_socket(s)
}

// async_session_destroy closes any live socket and releases all owned resources.
async_session_destroy :: proc(s: ^Async_Session) {
	if s == nil || (s.loop == nil && s.state == .Uninitialized) {
		return
	}
	if s.pooled {
		if s.socket != 0 && s.loop != nil {
			sock := s.socket
			s.socket = 0
			nloop.close(s.loop, sock)
		}
		return
	}
	s.destroying = true
	if s.socket != 0 && s.loop != nil {
		sock := s.socket
		s.socket = 0
		nloop.close(s.loop, sock)
	}
	_async_session_release_resources(s)
	s^ = {}
}
