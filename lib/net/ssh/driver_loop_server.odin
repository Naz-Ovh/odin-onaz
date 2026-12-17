// Async SSH server driver over caller-owned onaz:net/loop with a fixed
// preallocated session pool, TCP SO_REUSEPORT listening and Unix sockets.
package ssh

import "core:mem"
import "core:net"
import nloop "onaz:net/loop"

@(private)
DEFAULT_MAX_SESSIONS :: 64

@(thread_local, private)
async_server_list_head: ^Async_Server

// Async_Server accepts SSH sessions on one loop into a fixed session pool.
Async_Server :: struct {
	loop:         ^nloop.Loop,
	listener:     nloop.Socket,
	listening:    bool,
	conn_ctx:     nloop.Context,
	host_key:     ^Private_Key,
	auth_cbs:     Server_Auth_Callbacks,
	chan_cfg:     Channel_Config,
	session_cbs:  Async_Callbacks,
	sessions:     []Async_Session,
	free_stack:   []^Async_Session,
	free_count:   int,
	allocator:    mem.Allocator,
	initialized:  bool,
	destroying:   bool,
	thread_next:  ^Async_Server,
}

@(private)
_async_server_registry_add :: proc(srv: ^Async_Server) {
	srv.thread_next = async_server_list_head
	async_server_list_head = srv
}

@(private)
_async_server_registry_remove :: proc(srv: ^Async_Server) {
	prev: ^Async_Server
	cur := async_server_list_head
	for cur != nil {
		if cur == srv {
			if prev == nil {
				async_server_list_head = cur.thread_next
			} else {
				prev.thread_next = cur.thread_next
			}
			srv.thread_next = nil
			return
		}
		prev = cur
		cur = cur.thread_next
	}
}

@(private, require_results)
_async_server_find :: proc(l: ^nloop.Loop) -> ^Async_Server {
	cur := async_server_list_head
	for cur != nil {
		if cur.loop == l && cur.initialized && !cur.destroying && cur.listening {
			return cur
		}
		cur = cur.thread_next
	}
	return nil
}

@(private)
_async_server_release_session :: proc(srv: ^Async_Server, s: ^Async_Session) {
	if srv == nil || s == nil || s.in_pool {
		return
	}
	s.in_pool = true
	s.active = false
	if srv.free_count < len(srv.free_stack) {
		srv.free_stack[srv.free_count] = s
		srv.free_count += 1
	}
}

@(private)
_async_server_push_session :: proc(srv: ^Async_Server, s: ^Async_Session) {
	_async_server_release_session(srv, s)
}

@(private, require_results)
_async_server_reset_session :: proc(
	srv: ^Async_Server,
	s: ^Async_Session,
	l: ^nloop.Loop,
	sock: nloop.Socket,
) -> Error {
	recv := s.recv_buf
	send := s.send_buf
	alloc := s.allocator
	chans := s.channels
	s^ = {}
	s.recv_buf = recv
	s.send_buf = send
	s.allocator = alloc
	s.channels = chans
	for i in 0 ..< len(s.channels.channels) {
		gen := s.channels.channels[i].gen
		s.channels.channels[i] = {}
		s.channels.channels[i].gen = gen
	}
	s.channels.next_local_id = 0
	s.loop = l
	s.socket = sock
	s.pooled = true
	s.server = srv
	s.active = true
	s.in_pool = false
	s.cbs = srv.session_cbs
	s.role = .Server
	s.has_server_auth = true
	s.state = .Handshaking
	if terr := transport_init(&s.t, Transport_Config{role = .Server, host_key = srv.host_key}); terr != .None {
		s.active = false
		return terr
	}
	if aerr := server_auth_init(&s.server_auth, srv.auth_cbs); aerr != .None {
		s.active = false
		return aerr
	}
	n, serr := transport_start(&s.t, s.send_buf)
	if serr != .None {
		s.active = false
		return serr
	}
	if werr := _async_session_flush_buffer(s, n); werr != .None {
		s.active = false
		return werr
	}
	return .None
}

@(private)
_async_server_on_open :: proc(l: ^nloop.Loop, sock: nloop.Socket) {
	srv := _async_server_find(l)
	if srv == nil || srv.destroying || srv.free_count <= 0 {
		nloop.close(l, sock)
		return
	}
	srv.free_count -= 1
	s := srv.free_stack[srv.free_count]
	srv.free_stack[srv.free_count] = nil
	ext := nloop.socket_ext(l, sock)
	if ext == nil {
		_async_server_push_session(srv, s)
		nloop.close(l, sock)
		return
	}
	(cast(^^Async_Session)ext)^ = s
	if err := _async_server_reset_session(srv, s, l, sock); err != .None {
		(cast(^^Async_Session)ext)^ = nil
		nloop.close(l, sock)
		s.socket = 0
		s.loop = nil
		_async_server_push_session(srv, s)
	}
}

@(private, require_results)
_async_server_auto_channel :: proc(s: ^Async_Session, ev: ^Channel_Event) -> Error {
	switch ev.kind {
	case .Open_Request:
		n, err := channel_accept_open(&s.channels, &s.t, s.send_buf, ev.handle)
		if err != .None {
			return err
		}
		return _async_session_flush_buffer(s, n)
	case .Request:
		if !ev.want_reply {
			return .None
		}
		n, err := channel_reply_request(&s.channels, &s.t, s.send_buf, ev.handle, true)
		if err != .None {
			return err
		}
		return _async_session_flush_buffer(s, n)
	case .None, .Open_Confirm, .Open_Failure, .Data, .Extended_Data,
	     .Window_Adjust, .EOF, .Close, .Request_Success, .Request_Failure:
		return .None
	}
	return .None
}

// async_server_init_pool allocates one preinitialized pooled session.
@(private, require_results)
_async_server_init_session :: proc(s: ^Async_Session, chan_cfg: Channel_Config, allocator: mem.Allocator) -> Error {
	s.allocator = allocator
	s.pooled = true
	s.in_pool = true
	if cerr := channel_manager_init(&s.channels, chan_cfg, allocator); cerr != .None {
		return cerr
	}
	buf_size := _async_buffer_size(DEFAULT_MAX_PACKET_SIZE, s.channels.cfg.max_packet_size)
	recv := make([]u8, buf_size, allocator)
	if len(recv) != buf_size {
		if len(recv) > 0 {
			delete(recv, allocator)
		}
		channel_manager_destroy(&s.channels)
		return .Out_Of_Memory
	}
	send := make([]u8, buf_size, allocator)
	if len(send) != buf_size {
		if len(send) > 0 {
			delete(send, allocator)
		}
		delete(recv, allocator)
		channel_manager_destroy(&s.channels)
		return .Out_Of_Memory
	}
	s.recv_buf = recv
	s.send_buf = send
	return .None
}

@(private)
_async_server_clear_pool :: proc(srv: ^Async_Server) {
	for i in 0 ..< len(srv.sessions) {
		_async_session_release_resources(&srv.sessions[i])
	}
	if len(srv.free_stack) > 0 {
		delete(srv.free_stack, srv.allocator)
	}
	if len(srv.sessions) > 0 {
		delete(srv.sessions, srv.allocator)
	}
	srv^ = {}
}

// async_server_init allocates a fixed session pool and binds callbacks to l.
@(require_results)
async_server_init :: proc(
	srv: ^Async_Server,
	l: ^nloop.Loop,
	host_key: ^Private_Key,
	auth_cbs: Server_Auth_Callbacks,
	chan_cfg: Channel_Config,
	session_cbs: Async_Callbacks,
	max_sessions: int,
	allocator := context.allocator,
) -> Error {
	if srv == nil || l == nil || host_key == nil || !host_key.valid || max_sessions < 0 {
		return .Invalid_Argument
	}
	if srv.loop != nil || srv.initialized {
		return .Invalid_State
	}
	count := max_sessions
	if count == 0 {
		count = DEFAULT_MAX_SESSIONS
	}
	srv^ = {}
	sessions := make([]Async_Session, count, allocator)
	if len(sessions) != count {
		if len(sessions) > 0 {
			delete(sessions, allocator)
		}
		return .Out_Of_Memory
	}
	free_stack := make([]^Async_Session, count, allocator)
	if len(free_stack) != count {
		if len(free_stack) > 0 {
			delete(free_stack, allocator)
		}
		delete(sessions, allocator)
		return .Out_Of_Memory
	}
	srv.sessions = sessions
	srv.free_stack = free_stack
	srv.allocator = allocator
	srv.loop = l
	srv.host_key = host_key
	srv.auth_cbs = auth_cbs
	srv.chan_cfg = chan_cfg
	srv.session_cbs = session_cbs
	for i in 0 ..< count {
		s := &srv.sessions[i]
		if err := _async_server_init_session(s, chan_cfg, allocator); err != .None {
			_async_server_clear_pool(srv)
			return err
		}
		free_stack[i] = s
	}
	srv.free_count = count
	srv.conn_ctx = nloop.Context{
		ext_size         = size_of(^Async_Session),
		max_backpressure = ASYNC_DEFAULT_BACKPRESSURE,
		on_open          = _async_server_on_open,
		on_data          = _async_session_on_data,
		on_end           = _async_session_on_end,
		on_close         = _async_session_on_close,
		on_connect_error = _async_session_on_connect_error,
	}
	_async_server_registry_add(srv)
	srv.initialized = true
	return .None
}

// async_server_listen_tcp binds the server listener; reuse_port shares the port.
@(require_results)
async_server_listen_tcp :: proc(
	srv: ^Async_Server,
	ep: net.Endpoint,
	reuse_port := false,
) -> Error {
	if srv == nil || !srv.initialized || srv.listening || srv.destroying {
		return .Invalid_State
	}
	sock, lerr := nloop.listen(srv.loop, &srv.conn_ctx, ep, reuse_port)
	if lerr != .None {
		return _async_map_loop_error(lerr)
	}
	srv.listener = sock
	srv.listening = true
	return .None
}

// async_server_listen_unix binds the server listener to an AF_UNIX path.
@(require_results)
async_server_listen_unix :: proc(srv: ^Async_Server, path: string) -> Error {
	if srv == nil || !srv.initialized || srv.listening || srv.destroying {
		return .Invalid_State
	}
	sock, lerr := nloop.listen_unix(srv.loop, &srv.conn_ctx, path)
	if lerr != .None {
		return _async_map_loop_error(lerr)
	}
	srv.listener = sock
	srv.listening = true
	return .None
}

// async_server_local_port reports the bound listening TCP port.
@(require_results)
async_server_local_port :: proc(srv: ^Async_Server) -> (int, Error) {
	if srv == nil || !srv.initialized || !srv.listening {
		return 0, .Invalid_State
	}
	port, lerr := nloop.local_port(srv.loop, srv.listener)
	if lerr != .None {
		return 0, _async_map_loop_error(lerr)
	}
	return port, .None
}

// async_server_close closes the listener and any active pooled sessions.
async_server_close :: proc(srv: ^Async_Server) {
	if srv == nil || !srv.initialized {
		return
	}
	if srv.listening && srv.listener != 0 {
		sock := srv.listener
		srv.listener = 0
		srv.listening = false
		nloop.close(srv.loop, sock)
	}
	for i in 0 ..< len(srv.sessions) {
		s := &srv.sessions[i]
		if s.in_pool || s.socket == 0 {
			continue
		}
		async_session_close(s)
	}
}

// async_server_destroy closes all sockets and releases the whole session pool.
async_server_destroy :: proc(srv: ^Async_Server) {
	if srv == nil || !srv.initialized {
		return
	}
	srv.destroying = true
	_async_server_registry_remove(srv)
	if srv.listening && srv.listener != 0 {
		sock := srv.listener
		srv.listener = 0
		srv.listening = false
		nloop.close(srv.loop, sock)
	}
	for i in 0 ..< len(srv.sessions) {
		s := &srv.sessions[i]
		s.destroying = true
		if s.socket != 0 && s.loop != nil {
			sock := s.socket
			s.socket = 0
			nloop.close(s.loop, sock)
		}
		_async_session_release_resources(s)
	}
	alloc := srv.allocator
	if len(srv.free_stack) > 0 {
		delete(srv.free_stack, alloc)
	}
	if len(srv.sessions) > 0 {
		delete(srv.sessions, alloc)
	}
	srv^ = {}
}
