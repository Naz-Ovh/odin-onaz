// Blocking SFTP over an onaz:net/ssh subsystem channel: low-tier client
// session driver and fs_server loop helper.
package sftp

import "base:runtime"
import "core:net"
import "onaz:net/ssh"

// SSH_Session wraps one SSH session channel running the "sftp" subsystem.
SSH_Session :: struct {
	conn:          ^ssh.Conn,
	ch:            ssh.Channel_Handle,
	client:        Client,
	recv_buf:      []byte,
	send_buf:      []byte,
	limits:        Limits,
	recv_len:      int,
	recv_consumed: int,
	eof:           bool,
	closed:        bool,
	eof_sent:      bool,
	close_sent:    bool,
	allocator:     runtime.Allocator,
}

@(private)
ssh_map_err :: proc(e: ssh.Error) -> Error {
	switch e {
	case .None:              return .None
	case .Need_More_Data:    return .Need_More_Data
	case .Output_Too_Small:  return .Output_Too_Small
	case .Invalid_State:     return .Invalid_State
	case .Protocol_Error:    return .Protocol_Error
	case .Invalid_Argument:  return .Invalid_Argument
	case .Out_Of_Memory:     return .Out_Of_Memory
	case .Channel_Closed:    return .IO_Error
	case .Window_Exceeded:   return .Protocol_Error
	case .Channel_Open_Failed: return .Protocol_Error
	case .Channel_Request_Failed: return .Protocol_Error
	case .Channel_Full:      return .Out_Of_Memory
	case .IO_Error:          return .IO_Error
	case .Strict_KEX_Violation, .KEX_Failed, .Unsupported_Algorithm, .Bad_Packet_Length,
		.Bad_MAC, .Bad_Signature, .Invalid_Key, .Wrong_Passphrase, .Auth_Failed,
		.Auth_Partial, .Agent_Error, .Host_Key_Rejected:
		return .IO_Error
	}
	return .IO_Error
}

@(private, require_results)
ssh_conn_flush :: proc(conn: ^ssh.Conn, data: []byte) -> Error {
	rem := data
	for len(rem) > 0 {
		n, serr := net.send_tcp(conn.sock, rem)
		if serr != nil || n <= 0 {
			return .IO_Error
		}
		rem = rem[n:]
	}
	return .None
}

@(private)
ssh_conn_compact :: proc(c: ^ssh.Conn) {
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

// ssh_next_packet advances the blocking transport until one packet arrives.
// The payload borrows conn.recv_buf until the next call.
@(private, require_results)
ssh_next_packet :: proc(conn: ^ssh.Conn) -> (msg_type: u8, payload: []byte, err: Error) {
	if conn == nil {
		return 0, nil, .Invalid_Argument
	}
	for {
		ssh_conn_compact(conn)
		consumed, written, tev, ferr := ssh.transport_feed(
			&conn.t,
			conn.recv_buf[:conn.recv_len],
			conn.send_buf,
		)
		if written > 0 {
			if flerr := ssh_conn_flush(conn, conn.send_buf[:written]); flerr != .None {
				return 0, nil, flerr
			}
		}
		if ferr == .Need_More_Data {
			conn.recv_consumed = consumed
			ssh_conn_compact(conn)
			if conn.recv_len >= len(conn.recv_buf) {
				return 0, nil, .Protocol_Error
			}
			n, rerr := net.recv_tcp(conn.sock, conn.recv_buf[conn.recv_len:])
			if rerr != nil || n <= 0 {
				return 0, nil, .IO_Error
			}
			conn.recv_len += n
			continue
		}
		if ferr != .None {
			conn.recv_consumed = consumed
			return 0, nil, ssh_map_err(ferr)
		}
		if tev.kind == .Need_Flush {
			conn.recv_consumed = consumed
			continue
		}
		if tev.kind == .KEX_Complete {
			conn.recv_consumed = consumed
			continue
		}
		if tev.kind == .Disconnect {
			conn.recv_consumed = consumed
			return 0, nil, .IO_Error
		}
		conn.recv_consumed = consumed
		return tev.msg_type, tev.payload, .None
	}
}

@(private, require_results)
ssh_drive_event :: proc(conn: ^ssh.Conn) -> (ev: ssh.Channel_Event, err: Error) {
	for {
		mt, payload, perr := ssh_next_packet(conn)
		if perr != .None {
			return ev, perr
		}
		if mt >= ssh.SSH_MSG_CHANNEL_OPEN && mt <= ssh.SSH_MSG_CHANNEL_FAILURE {
			cev, cerr := ssh.channel_handle_packet(&conn.channels, mt, payload)
			if cerr != .None {
				return ev, ssh_map_err(cerr)
			}
			return cev, .None
		}
	}
}

@(private)
session_compact :: proc(s: ^SSH_Session) {
	if s.recv_consumed <= 0 {
		return
	}
	if s.recv_consumed >= s.recv_len {
		s.recv_len = 0
		s.recv_consumed = 0
		return
	}
	rem := s.recv_len - s.recv_consumed
	for i in 0 ..< rem {
		s.recv_buf[i] = s.recv_buf[s.recv_consumed + i]
	}
	s.recv_len = rem
	s.recv_consumed = 0
}

@(private)
session_send_close :: proc(s: ^SSH_Session) {
	if s == nil || s.conn == nil || s.ch == 0 {
		return
	}
	if !s.eof_sent {
		n, eerr := ssh.channel_send_eof(&s.conn.channels, &s.conn.t, s.conn.send_buf, s.ch)
		if eerr == .None {
			_ = ssh_conn_flush(s.conn, s.conn.send_buf[:n])
			s.eof_sent = true
		}
	}
	if !s.close_sent {
		n, cerr := ssh.channel_send_close(&s.conn.channels, &s.conn.t, s.conn.send_buf, s.ch)
		if cerr == .None {
			_ = ssh_conn_flush(s.conn, s.conn.send_buf[:n])
			s.close_sent = true
		}
	}
}

@(private, require_results)
session_channel_read :: proc(s: ^SSH_Session) -> Error {
	for {
		ev, eerr := ssh_drive_event(s.conn)
		if eerr != .None {
			return eerr
		}
		if ev.handle != s.ch {
			continue
		}
		switch ev.kind {
		case .Data, .Extended_Data:
			n := len(ev.data)
			if n == 0 {
				return .None
			}
			if s.recv_len + n > len(s.recv_buf) {
				session_compact(s)
				if s.recv_len + n > len(s.recv_buf) {
					return .Output_Too_Small
				}
			}
			if ev.kind == .Data {
				copy(s.recv_buf[s.recv_len:s.recv_len + n], ev.data[:n])
				s.recv_len += n
			}
			written, werr := ssh.channel_send_window_adjust(
				&s.conn.channels,
				&s.conn.t,
				s.conn.send_buf,
				s.ch,
				u32(n),
			)
			if werr != .None {
				return ssh_map_err(werr)
			}
			if flerr := ssh_conn_flush(s.conn, s.conn.send_buf[:written]); flerr != .None {
				return flerr
			}
			return .None
		case .EOF:
			s.eof = true
			return .None
		case .Close:
			s.closed = true
			session_send_close(s)
			return .None
		case .Window_Adjust, .Request_Success, .Request_Failure, .Request, .Open_Request,
			.Open_Confirm, .Open_Failure, .None:
			return .None
		}
	}
}

// session_send_bytes writes a raw SFTP byte stream over the SSH channel,
// chunked by the remote window and maximum packet size.
@(require_results)
session_send_bytes :: proc(s: ^SSH_Session, data: []byte) -> Error {
	if s == nil || s.conn == nil {
		return .Invalid_Argument
	}
	rem := data
	for len(rem) > 0 {
		info, ierr := ssh.channel_get_info(&s.conn.channels, s.ch)
		if ierr != .None {
			return ssh_map_err(ierr)
		}
		if info.state != .Open {
			return .IO_Error
		}
		avail := int(info.remote_window)
		if avail <= 0 {
			if s.eof || s.closed {
				return .IO_Error
			}
			if rerr := session_channel_read(s); rerr != .None {
				return rerr
			}
			continue
		}
		chunk := min(len(rem), avail, int(info.remote_max_packet))
		if chunk <= 0 {
			return .Protocol_Error
		}
		written, werr := ssh.channel_send_data(
			&s.conn.channels,
			&s.conn.t,
			s.conn.send_buf,
			s.ch,
			rem[:chunk],
		)
		if werr != .None {
			return ssh_map_err(werr)
		}
		if flerr := ssh_conn_flush(s.conn, s.conn.send_buf[:written]); flerr != .None {
			return flerr
		}
		rem = rem[chunk:]
	}
	return .None
}

// session_flush_send sends the first written bytes of s.send_buf.
@(require_results)
session_flush_send :: proc(s: ^SSH_Session, written: int) -> Error {
	if s == nil || written < 0 || written > len(s.send_buf) {
		return .Invalid_Argument
	}
	return session_send_bytes(s, s.send_buf[:written])
}

// session_pump_once waits for one complete SFTP reply packet and returns it.
// Every slice in the event borrows s.recv_buf until the next session call.
@(require_results)
session_pump_once :: proc(s: ^SSH_Session) -> (ev: Reply_Event, err: Error) {
	if s == nil || s.conn == nil || s.client.state == .Uninitialized {
		return ev, .Invalid_State
	}
	session_compact(s)
	for {
		consumed, rev, ferr := client_feed(&s.client, s.recv_buf[:s.recv_len])
		if ferr == .None {
			s.recv_consumed = consumed
			return rev, .None
		}
		if ferr != .Need_More_Data {
			s.recv_consumed = consumed
			return rev, ferr
		}
		if s.eof || s.closed {
			return rev, .IO_Error
		}
		before := s.recv_len
		if rerr := session_channel_read(s); rerr != .None {
			return rev, rerr
		}
		if s.recv_len == before && (s.eof || s.closed) {
			return rev, .IO_Error
		}
	}
}

@(private, require_results)
session_request_probe :: proc(
	s: ^SSH_Session,
	written: int,
	request_id: u32,
	werr: Error,
) -> (ev: Reply_Event, err: Error) {
	if werr != .None {
		return ev, werr
	}
	if serr := session_flush_send(s, written); serr != .None {
		return ev, serr
	}
	rev, perr := session_pump_once(s)
	if perr != .None {
		return rev, perr
	}
	if rev.request_id != request_id {
		return rev, .Protocol_Error
	}
	return rev, .None
}

@(private, require_results)
session_wait_status :: proc(
	s: ^SSH_Session,
	written: int,
	request_id: u32,
	werr: Error,
) -> (status: Status_Code, err: Error) {
	ev, perr := session_request_probe(s, written, request_id, werr)
	if perr != .None {
		return .Failure, perr
	}
	if ev.kind != .Status {
		return .Failure, .Protocol_Error
	}
	return ev.status, .None
}

@(private, require_results)
session_wait_attrs :: proc(
	s: ^SSH_Session,
	written: int,
	request_id: u32,
	werr: Error,
) -> (attrs: Attrs, status: Status_Code, err: Error) {
	ev, perr := session_request_probe(s, written, request_id, werr)
	if perr != .None {
		return attrs, .Failure, perr
	}
	#partial switch ev.kind {
	case .Attrs:
		return ev.attrs, .OK, .None
	case .Status:
		return attrs, ev.status, .None
	}
	return attrs, .Failure, .Protocol_Error
}

@(private, require_results)
session_default_limits :: proc(cfg: Client_Config) -> Limits {
	return Limits{
		max_packet_len   = u64(cfg.max_packet_size),
		max_read_len     = u64(cfg.block_size),
		max_write_len    = u64(cfg.block_size),
		max_open_handles = 64,
	}
}

@(private, require_results)
session_request_subsystem :: proc(s: ^SSH_Session) -> Error {
	written, werr := ssh.channel_send_subsystem(
		&s.conn.channels,
		&s.conn.t,
		s.conn.send_buf,
		s.ch,
		"sftp",
		true,
	)
	if werr != .None {
		return ssh_map_err(werr)
	}
	if flerr := ssh_conn_flush(s.conn, s.conn.send_buf[:written]); flerr != .None {
		return flerr
	}
	for {
		ev, eerr := ssh_drive_event(s.conn)
		if eerr != .None {
			return eerr
		}
		if ev.handle != s.ch {
			continue
		}
		#partial switch ev.kind {
		case .Request_Success:
			return .None
		case .Request_Failure, .Close, .EOF:
			return .Protocol_Error
		}
	}
}

@(private, require_results)
session_negotiate_limits :: proc(s: ^SSH_Session) -> Error {
	if .Limits in s.client.extensions {
		written, request_id, werr := write_limits(&s.client, s.send_buf)
		ev, perr := session_request_probe(s, written, request_id, werr)
		if perr != .None {
			return perr
		}
		if ev.kind == .Extended_Reply {
			s.limits = ev.limits
		} else if ev.kind != .Status {
			return .Protocol_Error
		}
	}
	if s.limits.max_packet_len == 0 {
		s.limits = session_default_limits(s.client.config)
	}
	if s.limits.max_packet_len >= 32 && s.limits.max_packet_len < u64(s.client.config.max_packet_size) {
		s.client.config.max_packet_size = int(s.limits.max_packet_len)
	}
	return .None
}

// ssh_session_open opens a session channel, requests subsystem "sftp", and
// performs SFTP INIT/VERSION plus optional limits@openssh.com discovery.
@(require_results)
ssh_session_open :: proc(
	s: ^SSH_Session,
	conn: ^ssh.Conn,
	cfg := Client_Config{},
	allocator := context.allocator,
) -> Error {
	if s == nil || conn == nil {
		return .Invalid_Argument
	}
	s^ = {}
	s.conn = conn
	s.allocator = allocator
	handle, oerr := ssh.conn_open_session(conn)
	if oerr != .None {
		s^ = {}
		return ssh_map_err(oerr)
	}
	s.ch = handle
	if subsys_err := session_request_subsystem(s); subsys_err != .None {
		ssh_session_close(s)
		return subsys_err
	}
	if cerr := client_init(&s.client, cfg, allocator); cerr != .None {
		ssh_session_close(s)
		return cerr
	}
	chan_max := int(conn.channels.cfg.max_packet_size)
	recv_size := s.client.config.max_packet_size + 4 + chan_max + 64
	send_size := s.client.config.max_packet_size + 16
	s.recv_buf = make([]byte, recv_size, allocator)
	s.send_buf = make([]byte, send_size, allocator)
	if s.recv_buf == nil || s.send_buf == nil {
		ssh_session_close(s)
		return .Out_Of_Memory
	}
	written, ierr := client_write_init(&s.client, s.send_buf)
	if ierr != .None {
		ssh_session_close(s)
		return ierr
	}
	if serr := session_send_bytes(s, s.send_buf[:written]); serr != .None {
		ssh_session_close(s)
		return serr
	}
	ev, perr := session_pump_once(s)
	if perr != .None {
		ssh_session_close(s)
		return perr
	}
	if ev.kind != .Version {
		ssh_session_close(s)
		return .Protocol_Error
	}
	if lerr := session_negotiate_limits(s); lerr != .None {
		ssh_session_close(s)
		return lerr
	}
	return .None
}

// ssh_session_close closes the SSH channel and releases all session memory.
ssh_session_close :: proc(s: ^SSH_Session) {
	if s == nil {
		return
	}
	session_send_close(s)
	allocator := s.allocator
	if len(s.client.slots) > 0 {
		client_destroy(&s.client)
	}
	if len(s.recv_buf) > 0 {
		delete(s.recv_buf, allocator)
	}
	if len(s.send_buf) > 0 {
		delete(s.send_buf, allocator)
	}
	s^ = {}
}

@(private, require_results)
session_check :: proc(s: ^SSH_Session) -> Error {
	if s == nil || s.conn == nil || s.client.state != .Ready {
		return .Invalid_State
	}
	return .None
}

// session_open_file opens a remote file and returns a borrowed handle slice
// valid until the next session call.
@(require_results)
session_open_file :: proc(
	s: ^SSH_Session,
	path: string,
	flags: Open_Flags,
	attrs := Attrs{},
) -> (handle: []byte, status: Status_Code, err: Error) {
	if cerr := session_check(s); cerr != .None {
		return nil, .Failure, cerr
	}
	written, request_id, werr := write_open(&s.client, s.send_buf, path, flags, attrs)
	ev, perr := session_request_probe(s, written, request_id, werr)
	if perr != .None {
		return nil, .Failure, perr
	}
	#partial switch ev.kind {
	case .Handle:
		return ev.handle, .OK, .None
	case .Status:
		return nil, ev.status, .None
	}
	return nil, .Failure, .Protocol_Error
}

// session_opendir opens a remote directory for session_readdir.
@(require_results)
session_opendir :: proc(
	s: ^SSH_Session,
	path: string,
) -> (handle: []byte, status: Status_Code, err: Error) {
	if cerr := session_check(s); cerr != .None {
		return nil, .Failure, cerr
	}
	written, request_id, werr := write_opendir(&s.client, s.send_buf, path)
	ev, perr := session_request_probe(s, written, request_id, werr)
	if perr != .None {
		return nil, .Failure, perr
	}
	#partial switch ev.kind {
	case .Handle:
		return ev.handle, .OK, .None
	case .Status:
		return nil, ev.status, .None
	}
	return nil, .Failure, .Protocol_Error
}

// session_close_handle closes a remote file or directory handle.
@(require_results)
session_close_handle :: proc(s: ^SSH_Session, handle: []byte) -> (Status_Code, Error) {
	if cerr := session_check(s); cerr != .None {
		return .Failure, cerr
	}
	written, request_id, werr := write_close(&s.client, s.send_buf, handle)
	return session_wait_status(s, written, request_id, werr)
}

// session_stat returns attrs for path following symlinks.
@(require_results)
session_stat :: proc(s: ^SSH_Session, path: string) -> (Attrs, Status_Code, Error) {
	if cerr := session_check(s); cerr != .None {
		return {}, .Failure, cerr
	}
	written, request_id, werr := write_stat(&s.client, s.send_buf, path)
	return session_wait_attrs(s, written, request_id, werr)
}

// session_lstat returns attrs for path without following symlinks.
@(require_results)
session_lstat :: proc(s: ^SSH_Session, path: string) -> (Attrs, Status_Code, Error) {
	if cerr := session_check(s); cerr != .None {
		return {}, .Failure, cerr
	}
	written, request_id, werr := write_lstat(&s.client, s.send_buf, path)
	return session_wait_attrs(s, written, request_id, werr)
}

// session_mkdir creates a remote directory.
@(require_results)
session_mkdir :: proc(s: ^SSH_Session, path: string, attrs := Attrs{}) -> (Status_Code, Error) {
	if cerr := session_check(s); cerr != .None {
		return .Failure, cerr
	}
	written, request_id, werr := write_mkdir(&s.client, s.send_buf, path, attrs)
	return session_wait_status(s, written, request_id, werr)
}

// session_rmdir removes a remote directory.
@(require_results)
session_rmdir :: proc(s: ^SSH_Session, path: string) -> (Status_Code, Error) {
	if cerr := session_check(s); cerr != .None {
		return .Failure, cerr
	}
	written, request_id, werr := write_rmdir(&s.client, s.send_buf, path)
	return session_wait_status(s, written, request_id, werr)
}

// session_remove removes a remote file.
@(require_results)
session_remove :: proc(s: ^SSH_Session, path: string) -> (Status_Code, Error) {
	if cerr := session_check(s); cerr != .None {
		return .Failure, cerr
	}
	written, request_id, werr := write_remove(&s.client, s.send_buf, path)
	return session_wait_status(s, written, request_id, werr)
}

// session_rename renames old_path to new_path on the server.
@(require_results)
session_rename :: proc(s: ^SSH_Session, old_path, new_path: string) -> (Status_Code, Error) {
	if cerr := session_check(s); cerr != .None {
		return .Failure, cerr
	}
	written, request_id, werr := write_rename(&s.client, s.send_buf, old_path, new_path)
	return session_wait_status(s, written, request_id, werr)
}

// session_readdir reads one batch of directory entries; names borrow the
// session receive buffer until the next session call.
@(require_results)
session_readdir :: proc(
	s: ^SSH_Session,
	handle: []byte,
) -> (names: Name_Iter, status: Status_Code, err: Error) {
	if cerr := session_check(s); cerr != .None {
		return names, .Failure, cerr
	}
	written, request_id, werr := write_readdir(&s.client, s.send_buf, handle)
	ev, perr := session_request_probe(s, written, request_id, werr)
	if perr != .None {
		return names, .Failure, perr
	}
	#partial switch ev.kind {
	case .Name:
		return name_iter_init(ev.names_raw), .OK, .None
	case .Status:
		return names, ev.status, .None
	}
	return names, .Failure, .Protocol_Error
}

// session_realpath returns the canonical remote path; the string borrows the
// session receive buffer until the next session call.
@(require_results)
session_realpath :: proc(
	s: ^SSH_Session,
	path: string,
) -> (canonical: string, status: Status_Code, err: Error) {
	if cerr := session_check(s); cerr != .None {
		return "", .Failure, cerr
	}
	written, request_id, werr := write_realpath(&s.client, s.send_buf, path)
	ev, perr := session_request_probe(s, written, request_id, werr)
	if perr != .None {
		return "", .Failure, perr
	}
	#partial switch ev.kind {
	case .Name:
		it := name_iter_init(ev.names_raw)
		entry, ok := name_iter_next(&it)
		if !ok {
			return "", .Failure, .Protocol_Error
		}
		return entry.filename, .OK, .None
	case .Status:
		return "", ev.status, .None
	}
	return "", .Failure, .Protocol_Error
}

// ssh_serve_fs serves the SFTP subsystem on an accepted ssh.Conn channel
// using fs until EOF or channel close.
@(require_results)
ssh_serve_fs :: proc(
	conn: ^ssh.Conn,
	ch: ssh.Channel_Handle,
	fs: ^FS_Server,
	allocator := context.allocator,
) -> Error {
	if conn == nil || fs == nil {
		return .Invalid_Argument
	}
	srv: Server
	if serr := server_init(&srv, MAX_PACKET_SIZE); serr != .None {
		return serr
	}
	sess := SSH_Session{
		conn      = conn,
		ch        = ch,
		allocator = allocator,
	}
	defer {
		session_send_close(&sess)
		if len(sess.recv_buf) > 0 {
			delete(sess.recv_buf, allocator)
		}
		if len(sess.send_buf) > 0 {
			delete(sess.send_buf, allocator)
		}
	}
	chan_max := int(conn.channels.cfg.max_packet_size)
	sess.recv_buf = make([]byte, MAX_PACKET_SIZE + 4 + chan_max + 64, allocator)
	sess.send_buf = make([]byte, MAX_PACKET_SIZE + 16, allocator)
	if sess.recv_buf == nil || sess.send_buf == nil {
		return .Out_Of_Memory
	}
	for {
		session_compact(&sess)
		consumed, written, req, has_req, ferr := server_feed(
			&srv,
			sess.recv_buf[:sess.recv_len],
			sess.send_buf,
		)
		if ferr == .Need_More_Data {
			if sess.eof || sess.closed {
				return .None
			}
			if rerr := session_channel_read(&sess); rerr != .None {
				return rerr
			}
			continue
		}
		if ferr != .None {
			return ferr
		}
		if has_req {
			answer_written, herr := fs_server_handle(fs, req, sess.send_buf)
			if herr != .None {
				return herr
			}
			sess.recv_consumed = consumed
			session_compact(&sess)
			if werr := session_send_bytes(&sess, sess.send_buf[:answer_written]); werr != .None {
				return werr
			}
			continue
		}
		sess.recv_consumed = consumed
		session_compact(&sess)
		if written > 0 {
			if werr := session_send_bytes(&sess, sess.send_buf[:written]); werr != .None {
				return werr
			}
		}
	}
}
