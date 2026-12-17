// Thin blocking driver over core:net for onaz:net/ssh: low-tier Conn
// session stepping and high-tier run() convenience helper.
package ssh

import "core:mem"
import "core:net"

// Conn is one blocking SSH connection with fixed transport/channel buffers.
Conn :: struct {
	sock:               net.TCP_Socket,
	t:                  Transport,
	channels:           Channel_Manager,
	send_buf:           []u8,
	recv_buf:           []u8,
	recv_len:           int,
	recv_consumed:      int,
	pending:            []u8,
	pending_len:        int,
	pending_pos:        int,
	pending_stderr:     bool,
	auth_service_started: bool,
	allocator:          mem.Allocator,
	open:               bool,
}

// Channel_Read_Result reports one blocking channel read result.
Channel_Read_Result :: struct {
	len:            int,
	stderr:         bool,
	eof:            bool,
	closed:         bool,
	request_result: Channel_Event_Kind,
	exit_status:    u32,
	has_exit_status: bool,
}

// Run_Result holds the captured output and exit status of a remote command.
Run_Result :: struct {
	stdout:          []u8,
	stderr:          []u8,
	exit_status:     u32,
	has_exit_status: bool,
}

@(private, require_results)
conn_flush :: proc(c: ^Conn, data: []u8) -> Error {
	rem := data
	for len(rem) > 0 {
		n, serr := net.send_tcp(c.sock, rem)
		if serr != nil || n <= 0 {
			return .IO_Error
		}
		rem = rem[n:]
	}
	return .None
}

@(private)
conn_compact :: proc(c: ^Conn) {
	if c.recv_consumed <= 0 {
		return
	}
	if c.recv_consumed >= c.recv_len {
		c.recv_len = 0
		c.recv_consumed = 0
		return
	}
	rem := c.recv_len - c.recv_consumed
	for i in 0 ..< rem {
		c.recv_buf[i] = c.recv_buf[c.recv_consumed + i]
	}
	c.recv_len = rem
	c.recv_consumed = 0
}

@(private, require_results)
conn_read_more :: proc(c: ^Conn) -> Error {
	if c.recv_len >= len(c.recv_buf) {
		return .Protocol_Error
	}
	n, rerr := net.recv_tcp(c.sock, c.recv_buf[c.recv_len:])
	if rerr != nil {
		return .IO_Error
	}
	if n <= 0 {
		return .IO_Error
	}
	c.recv_len += n
	return .None
}

// conn_next_event advances the transport once, flushing any handshake
// output and returning the next event; Packet/Disconnect payloads stay
// valid until the next call.
@(private, require_results)
conn_next_event :: proc(c: ^Conn) -> (ev: Event, err: Error) {
	if c == nil || !c.open {
		return ev, .Invalid_State
	}
	for {
		if c.recv_consumed > 0 {
			conn_compact(c)
		}
		consumed, written, tev, ferr := transport_feed(&c.t, c.recv_buf[:c.recv_len], c.send_buf)
		if written > 0 {
			if flerr := conn_flush(c, c.send_buf[:written]); flerr != .None {
				return {}, flerr
			}
		}
		if ferr == .Need_More_Data {
			c.recv_consumed = consumed
			conn_compact(c)
			if rerr := conn_read_more(c); rerr != .None {
				return {}, rerr
			}
			continue
		}
		if ferr != .None {
			c.recv_consumed = consumed
			return {}, ferr
		}
		if tev.kind == .Need_Flush {
			c.recv_consumed = consumed
			continue
		}
		if tev.kind == .KEX_Complete {
			c.recv_consumed = consumed
			conn_compact(c)
			return tev, .None
		}
		c.recv_consumed = consumed
		return tev, .None
	}
}

@(private, require_results)
conn_do_handshake :: proc(c: ^Conn) -> Error {
	n, serr := transport_start(&c.t, c.send_buf)
	if serr != .None {
		return serr
	}
	if ferr := conn_flush(c, c.send_buf[:n]); ferr != .None {
		return ferr
	}
	for {
		ev, eerr := conn_next_event(c)
		if eerr != .None {
			return eerr
		}
		switch ev.kind {
		case .KEX_Complete:
			return .None
		case .Disconnect:
			return .Protocol_Error
		case .None, .Need_Flush, .Packet:
			continue
		}
	}
}

@(private, require_results)
conn_buffer_size :: proc(c: ^Conn) -> int {
	mp := c.t.max_packet_size
	cm := int(c.channels.cfg.max_packet_size) + 256
	size := max(mp, cm, 8192) + 128
	return size
}

@(private, require_results)
conn_setup :: proc(
	sock: net.TCP_Socket,
	cfg: Transport_Config,
	is_client: bool,
	allocator: mem.Allocator,
) -> (conn: ^Conn, err: Error) {
	c := new(Conn, allocator)
	if c == nil {
		net.close(sock)
		return nil, .Out_Of_Memory
	}
	c^ = {}
	c.sock = sock
	c.allocator = allocator
	c.open = true
	local_cfg := cfg
	local_cfg.role = .Client if is_client else .Server
	if terr := transport_init(&c.t, local_cfg); terr != .None {
		conn_close(c)
		return nil, terr
	}
	if cerr := channel_manager_init(&c.channels, channel_default_config(), allocator); cerr != .None {
		conn_close(c)
		return nil, cerr
	}
	buf_size := conn_buffer_size(c)
	c.send_buf = make([]u8, buf_size, allocator)
	c.recv_buf = make([]u8, buf_size, allocator)
	if len(c.send_buf) != buf_size || len(c.recv_buf) != buf_size {
		conn_close(c)
		return nil, .Out_Of_Memory
	}
	if herr := conn_do_handshake(c); herr != .None {
		conn_close(c)
		return nil, herr
	}
	return c, .None
}

// dial_tcp connects to ep, completes transport key exchange and returns a
// ready Conn. Release it with conn_close.
@(require_results)
dial_tcp :: proc(
	ep: net.Endpoint,
	cfg: Transport_Config,
	allocator := context.allocator,
) -> (conn: ^Conn, err: Error) {
	sock, derr := net.dial_tcp(ep)
	if derr != nil {
		return nil, .IO_Error
	}
	return conn_setup(sock, cfg, true, allocator)
}

// accept_tcp accepts one TCP connection from a listening socket, completes
// server transport key exchange and returns a ready Conn.
@(require_results)
accept_tcp :: proc(
	listen_sock: net.TCP_Socket,
	cfg: Transport_Config,
	allocator := context.allocator,
) -> (conn: ^Conn, err: Error) {
	sock, _, aerr := net.accept_tcp(listen_sock)
	if aerr != nil {
		return nil, .IO_Error
	}
	return conn_setup(sock, cfg, false, allocator)
}

// conn_close closes the socket, frees every buffer/table and frees conn.
conn_close :: proc(c: ^Conn) {
	if c == nil {
		return
	}
	alloc := c.allocator
	if c.open {
		net.close(c.sock)
		c.open = false
	}
	channel_manager_destroy(&c.channels)
	transport_reset(&c.t)
	if len(c.send_buf) > 0 {
		delete(c.send_buf, alloc)
	}
	if len(c.recv_buf) > 0 {
		delete(c.recv_buf, alloc)
	}
	if len(c.pending) > 0 {
		delete(c.pending, alloc)
	}
	free(c, alloc)
}

@(private, require_results)
conn_wait_auth_packet :: proc(c: ^Conn) -> (msg_type: u8, payload: []u8, err: Error) {
	for {
		ev, eerr := conn_next_event(c)
		if eerr != .None {
			return 0, nil, eerr
		}
		switch ev.kind {
		case .Packet:
			if ev.msg_type == SSH_MSG_SERVICE_ACCEPT ||
				(ev.msg_type >= SSH_MSG_USERAUTH_REQUEST && ev.msg_type <= SSH_MSG_USERAUTH_INFO_RESPONSE) {
				return ev.msg_type, ev.payload, .None
			}
			continue
		case .Disconnect:
			return 0, nil, .Protocol_Error
		case .None, .Need_Flush, .KEX_Complete:
			continue
		}
	}
}

@(private, require_results)
conn_ensure_auth_service :: proc(c: ^Conn) -> Error {
	if c.auth_service_started {
		return .None
	}
	n, werr := auth_request_service(&c.t, c.send_buf)
	if werr != .None {
		return werr
	}
	if ferr := conn_flush(c, c.send_buf[:n]); ferr != .None {
		return ferr
	}
	mt, payload, perr := conn_wait_auth_packet(c)
	if perr != .None {
		return perr
	}
	if mt != SSH_MSG_SERVICE_ACCEPT {
		return .Protocol_Error
	}
	r: Wire_Reader
	reader_init(&r, payload)
	svc, serr := read_string_strict(&r)
	if serr != .None || string(svc) != AUTH_SERVICE_USERAUTH || read_end_strict(&r) != .None {
		return .Protocol_Error
	}
	c.auth_service_started = true
	return .None
}

@(private, require_results)
conn_wait_auth_result :: proc(c: ^Conn) -> Error {
	for {
		mt, payload, perr := conn_wait_auth_packet(c)
		if perr != .None {
			return perr
		}
		reply: Auth_Reply
		rerr := auth_parse_reply(mt, payload, &reply)
		if rerr != .None {
			return rerr
		}
		switch reply.kind {
		case .Success:
			return .None
		case .Failure:
			if reply.partial {
				return .Auth_Partial
			}
			return .Auth_Failed
		case .Banner:
			continue
		case .Public_Key_OK, .Info_Request, .None:
			return .Protocol_Error
		}
	}
}

// conn_authenticate_none performs ssh-userauth with the "none" method.
@(require_results)
conn_authenticate_none :: proc(c: ^Conn, user: string) -> Error {
	if c == nil || !c.open {
		return .Invalid_State
	}
	if aerr := conn_ensure_auth_service(c); aerr != .None {
		return aerr
	}
	n, werr := auth_try_none(&c.t, c.send_buf, user)
	if werr != .None {
		return werr
	}
	if ferr := conn_flush(c, c.send_buf[:n]); ferr != .None {
		return ferr
	}
	return conn_wait_auth_result(c)
}

// conn_authenticate_password performs ssh-userauth with the password method.
@(require_results)
conn_authenticate_password :: proc(c: ^Conn, user, password: string) -> Error {
	if c == nil || !c.open {
		return .Invalid_State
	}
	if aerr := conn_ensure_auth_service(c); aerr != .None {
		return aerr
	}
	n, werr := auth_try_password(&c.t, c.send_buf, user, password)
	if werr != .None {
		return werr
	}
	if ferr := conn_flush(c, c.send_buf[:n]); ferr != .None {
		return ferr
	}
	return conn_wait_auth_result(c)
}

// conn_authenticate_pubkey performs ssh-userauth with a signed publickey
// request using key and optional algorithm override.
@(require_results)
conn_authenticate_pubkey :: proc(
	c: ^Conn,
	user: string,
	key: ^Private_Key,
	algorithm: string = "",
) -> Error {
	if c == nil || !c.open {
		return .Invalid_State
	}
	if aerr := conn_ensure_auth_service(c); aerr != .None {
		return aerr
	}
	n, werr := auth_try_pubkey_sign(&c.t, c.send_buf, user, key, algorithm)
	if werr != .None {
		return werr
	}
	if ferr := conn_flush(c, c.send_buf[:n]); ferr != .None {
		return ferr
	}
	return conn_wait_auth_result(c)
}

@(private, require_results)
conn_wait_channel_event :: proc(c: ^Conn) -> (ev: Channel_Event, err: Error) {
	for {
		tev, terr := conn_next_event(c)
		if terr != .None {
			return {}, terr
		}
		switch tev.kind {
		case .Packet:
			if tev.msg_type >= SSH_MSG_CHANNEL_OPEN && tev.msg_type <= SSH_MSG_CHANNEL_FAILURE {
				cev, cerr := channel_handle_packet(&c.channels, tev.msg_type, tev.payload)
				if cerr != .None {
					return {}, cerr
				}
				return cev, .None
			}
			if tev.msg_type >= SSH_MSG_GLOBAL_REQUEST && tev.msg_type <= SSH_MSG_REQUEST_FAILURE {
				continue
			}
			continue
		case .Disconnect:
			return {}, .Protocol_Error
		case .None, .Need_Flush, .KEX_Complete:
			continue
		}
	}
}

// conn_open_session opens one "session" channel and waits for confirmation.
@(require_results)
conn_open_session :: proc(c: ^Conn) -> (handle: Channel_Handle, err: Error) {
	if c == nil || !c.open {
		return 0, .Invalid_State
	}
	h, n, werr := channel_open_session(&c.channels, &c.t, c.send_buf)
	if werr != .None {
		return 0, werr
	}
	if ferr := conn_flush(c, c.send_buf[:n]); ferr != .None {
		return 0, ferr
	}
	for {
		ev, eerr := conn_wait_channel_event(c)
		if eerr != .None {
			return 0, eerr
		}
		#partial switch ev.kind {
		case .Open_Confirm:
			if ev.handle == h {
				return h, .None
			}
		case .Open_Failure:
			if ev.handle == h {
				return 0, .Channel_Open_Failed
			}
		}
	}
}

// conn_exec sends an "exec" request and waits for its reply.
@(require_results)
conn_exec :: proc(c: ^Conn, handle: Channel_Handle, cmd: string) -> Error {
	if c == nil || !c.open {
		return .Invalid_State
	}
	n, werr := channel_send_exec(&c.channels, &c.t, c.send_buf, handle, cmd, true)
	if werr != .None {
		return werr
	}
	if ferr := conn_flush(c, c.send_buf[:n]); ferr != .None {
		return ferr
	}
	for {
		ev, eerr := conn_wait_channel_event(c)
		if eerr != .None {
			return eerr
		}
		if ev.handle != handle {
			continue
		}
		#partial switch ev.kind {
		case .Request_Success:
			return .None
		case .Request_Failure:
			return .Channel_Request_Failed
		}
	}
}

@(private, require_results)
conn_store_pending :: proc(c: ^Conn, data: []u8, stderr: bool) -> Error {
	if len(data) == 0 {
		return .None
	}
	if len(c.pending) < len(data) {
		if len(c.pending) > 0 {
			delete(c.pending, c.allocator)
		}
		c.pending = make([]u8, len(data), c.allocator)
		if len(c.pending) != len(data) {
			c.pending = nil
			return .Out_Of_Memory
		}
	}
	copy(c.pending[:len(data)], data)
	c.pending_len = len(data)
	c.pending_pos = 0
	c.pending_stderr = stderr
	return .None
}

// conn_read_channel advances the connection until one channel data,
// stderr, exit-status, EOF, close or request-reply result is available.
@(require_results)
conn_read_channel :: proc(
	c: ^Conn,
	handle: Channel_Handle,
	out: []u8,
) -> (res: Channel_Read_Result, err: Error) {
	if c == nil || !c.open {
		return res, .Invalid_State
	}
	if len(out) == 0 {
		return res, .Invalid_Argument
	}
	if c.pending_pos < c.pending_len {
		avail := c.pending_len - c.pending_pos
		take := min(len(out), avail)
		copy(out[:take], c.pending[c.pending_pos:c.pending_pos + take])
		c.pending_pos += take
		res.len = take
		res.stderr = c.pending_stderr
		if c.pending_pos >= c.pending_len {
			c.pending_len = 0
			c.pending_pos = 0
		}
		return res, .None
	}
	for {
		ev, eerr := conn_wait_channel_event(c)
		if eerr != .None {
			return res, eerr
		}
		if ev.handle != handle {
			continue
		}
		#partial switch ev.kind {
		case .Data, .Extended_Data:
			is_err := ev.kind == .Extended_Data && ev.ext_type == SSH_EXTENDED_DATA_STDERR
			take := min(len(ev.data), len(out))
			if take > 0 {
				copy(out[:take], ev.data[:take])
			}
			if take < len(ev.data) {
				if serr := conn_store_pending(c, ev.data[take:], is_err); serr != .None {
					return res, serr
				}
			}
			res.len = take
			res.stderr = is_err
			return res, .None
		case .EOF:
			res.eof = true
			return res, .None
		case .Close:
			res.closed = true
			return res, .None
		case .Request:
			if ev.has_exit_status {
				res.exit_status = ev.exit_status
				res.has_exit_status = true
				return res, .None
			}
			continue
		case .Request_Success, .Request_Failure:
			res.request_result = ev.kind
			return res, .None
		case .Window_Adjust:
			continue
		}
	}
}

// conn_write_channel writes all of data in chunks bounded by the remote
// window and maximum packet size.
@(require_results)
conn_write_channel :: proc(
	c: ^Conn,
	handle: Channel_Handle,
	data: []u8,
) -> (written: int, err: Error) {
	if c == nil || !c.open {
		return 0, .Invalid_State
	}
	total := 0
	max_data := len(c.channels.scratch) - 9
	for total < len(data) {
		info, ierr := channel_get_info(&c.channels, handle)
		if ierr != .None {
			return total, ierr
		}
		if info.state != .Open {
			return total, .Channel_Closed
		}
		avail := int(info.remote_window)
		if avail <= 0 {
			return total, .Window_Exceeded
		}
		chunk := min(len(data) - total, avail, int(info.remote_max_packet), max_data)
		if chunk <= 0 {
			return total, .Invalid_Argument
		}
		n, werr := channel_send_data(&c.channels, &c.t, c.send_buf, handle, data[total:total + chunk])
		if werr != .None {
			return total, werr
		}
		if ferr := conn_flush(c, c.send_buf[:n]); ferr != .None {
			return total, ferr
		}
		total += chunk
	}
	return total, .None
}

@(private, require_results)
conn_capture_run :: proc(
	conn: ^Conn,
	handle: Channel_Handle,
	allocator: mem.Allocator,
) -> (res: Run_Result, err: Error) {
	stdout := make([dynamic]u8, 0, 4096, allocator)
	stderr := make([dynamic]u8, 0, 1024, allocator)
	buf: [4096]u8 = {}
	eof := false
	for {
		rr, rerr := conn_read_channel(conn, handle, buf[:])
		if rerr != .None {
			delete(stdout)
			delete(stderr)
			return Run_Result{}, rerr
		}
		if rr.len > 0 {
			if rr.stderr {
				append(&stderr, ..buf[:rr.len])
			} else {
				append(&stdout, ..buf[:rr.len])
			}
		}
		if rr.has_exit_status {
			res.exit_status = rr.exit_status
			res.has_exit_status = true
		}
		if rr.eof {
			eof = true
		}
		if rr.closed {
			break
		}
		if eof && res.has_exit_status {
			break
		}
	}
	out_stdout := make([]u8, len(stdout), allocator)
	out_stderr := make([]u8, len(stderr), allocator)
	if len(out_stdout) != len(stdout) || len(out_stderr) != len(stderr) {
		if len(out_stdout) > 0 {
			delete(out_stdout, allocator)
		}
		if len(out_stderr) > 0 {
			delete(out_stderr, allocator)
		}
		delete(stdout)
		delete(stderr)
		return Run_Result{}, .Out_Of_Memory
	}
	if len(stdout) > 0 {
		copy(out_stdout, stdout[:])
	}
	if len(stderr) > 0 {
		copy(out_stderr, stderr[:])
	}
	delete(stdout)
	delete(stderr)
	res.stdout = out_stdout
	res.stderr = out_stderr
	return res, .None
}

// run connects to ep, authenticates with auth, runs cmd on one session
// channel and captures stdout, stderr and exit status into allocator.
// A nil verify_host_key is rejected unless insecure_skip_host_key_check is
// explicitly true.
@(require_results)
run :: proc(
	ep: net.Endpoint,
	user: string,
	auth: Client_Auth,
	verify_host_key: proc(key_blob: []u8, user_data: rawptr) -> bool,
	cmd: string,
	allocator := context.allocator,
	insecure_skip_host_key_check := false,
	verify_user_data: rawptr = nil,
) -> (res: Run_Result, err: Error) {
	if verify_host_key == nil && !insecure_skip_host_key_check {
		return res, .Host_Key_Rejected
	}
	if auth.kind == .Public_Key && (auth.private_key == nil || !auth.private_key.valid) {
		return res, .Invalid_Key
	}
	cfg := Transport_Config{
		role            = .Client,
		verify_host_key = nil if insecure_skip_host_key_check else verify_host_key,
		user_data       = verify_user_data,
	}
	conn, derr := dial_tcp(ep, cfg, allocator)
	if derr != .None {
		return res, derr
	}
	defer conn_close(conn)
	switch auth.kind {
	case .None:
		if aerr := conn_authenticate_none(conn, user); aerr != .None {
			return res, aerr
		}
	case .Password:
		if aerr := conn_authenticate_password(conn, user, auth.password); aerr != .None {
			return res, aerr
		}
	case .Public_Key:
		if aerr := conn_authenticate_pubkey(conn, user, auth.private_key, auth.algorithm); aerr != .None {
			return res, aerr
		}
	}
	handle, oerr := conn_open_session(conn)
	if oerr != .None {
		return res, oerr
	}
	if xerr := conn_exec(conn, handle, cmd); xerr != .None {
		return res, xerr
	}
	return conn_capture_run(conn, handle, allocator)
}
