// Nonblocking async SSH packet, auth and channel send helpers.
package ssh

// async_session_send_packet frames and sends one complete SSH message payload.
@(require_results)
async_session_send_packet :: proc(s: ^Async_Session, payload: []u8) -> Error {
	if !_async_session_can_send(s) {
		return .Invalid_State
	}
	n, err := transport_write_packet(&s.t, s.send_buf, payload)
	if err != .None {
		return err
	}
	return _async_session_commit(s, n)
}

// async_session_auth_password sends a password userauth request.
@(require_results)
async_session_auth_password :: proc(s: ^Async_Session, user, password: string) -> Error {
	if !_async_session_can_send(s) || s.role != .Client {
		return .Invalid_State
	}
	if uerr := _async_session_store_user(s, user); uerr != .None {
		return uerr
	}
	if serr := _async_session_ensure_service(s); serr != .None {
		return serr
	}
	if !_async_session_active(s) {
		return .IO_Error
	}
	n, err := auth_try_password(&s.t, s.send_buf, user, password)
	if err != .None {
		return err
	}
	return _async_session_commit(s, n)
}

// async_session_auth_pubkey sends a signed publickey userauth request.
@(require_results)
async_session_auth_pubkey :: proc(
	s: ^Async_Session,
	user: string,
	key: ^Private_Key,
	algorithm: string = "",
) -> Error {
	if !_async_session_can_send(s) || s.role != .Client {
		return .Invalid_State
	}
	if uerr := _async_session_store_user(s, user); uerr != .None {
		return uerr
	}
	if serr := _async_session_ensure_service(s); serr != .None {
		return serr
	}
	if !_async_session_active(s) {
		return .IO_Error
	}
	n, err := auth_try_pubkey_sign(&s.t, s.send_buf, user, key, algorithm)
	if err != .None {
		return err
	}
	return _async_session_commit(s, n)
}

// async_session_open_session sends a session channel open and returns its handle.
@(require_results)
async_session_open_session :: proc(s: ^Async_Session) -> (handle: Channel_Handle, err: Error) {
	if !_async_session_can_send(s) {
		return 0, .Invalid_State
	}
	h, n, oerr := channel_open_session(&s.channels, &s.t, s.send_buf)
	if oerr != .None {
		return 0, oerr
	}
	if werr := _async_session_commit(s, n); werr != .None {
		return 0, werr
	}
	return h, .None
}

// async_session_send_channel_data sends data in window-sized channel packets.
@(require_results)
async_session_send_channel_data :: proc(s: ^Async_Session, h: Channel_Handle, data: []u8) -> Error {
	if !_async_session_can_send(s) {
		return .Invalid_State
	}
	if len(data) == 0 {
		return .None
	}
	info, ierr := channel_get_info(&s.channels, h)
	if ierr != .None {
		return ierr
	}
	if info.state != .Open {
		return .Channel_Closed
	}
	if u64(len(data)) > u64(info.remote_window) {
		return .Window_Exceeded
	}
	max_chunk := min(int(info.remote_max_packet), len(s.channels.scratch) - 9)
	if max_chunk <= 0 {
		return .Invalid_State
	}
	off := 0
	for off < len(data) {
		chunk := min(len(data) - off, max_chunk)
		n, werr := channel_send_data(&s.channels, &s.t, s.send_buf, h, data[off:off + chunk])
		if werr != .None {
			return werr
		}
		if ferr := _async_session_commit(s, n); ferr != .None {
			return ferr
		}
		off += chunk
	}
	return .None
}

// async_session_send_exec sends an exec channel request.
@(require_results)
async_session_send_exec :: proc(
	s: ^Async_Session,
	h: Channel_Handle,
	command: string,
	want_reply := true,
) -> Error {
	if !_async_session_can_send(s) {
		return .Invalid_State
	}
	n, err := channel_send_exec(&s.channels, &s.t, s.send_buf, h, command, want_reply)
	if err != .None {
		return err
	}
	return _async_session_commit(s, n)
}

// async_session_send_channel_ext_data sends extended channel data.
@(require_results)
async_session_send_channel_ext_data :: proc(
	s: ^Async_Session,
	h: Channel_Handle,
	ext_type: u32,
	data: []u8,
) -> Error {
	if !_async_session_can_send(s) {
		return .Invalid_State
	}
	n, err := channel_send_ext_data(&s.channels, &s.t, s.send_buf, h, ext_type, data)
	if err != .None {
		return err
	}
	return _async_session_commit(s, n)
}

// async_session_send_channel_eof sends CHANNEL_EOF.
@(require_results)
async_session_send_channel_eof :: proc(s: ^Async_Session, h: Channel_Handle) -> Error {
	if !_async_session_can_send(s) {
		return .Invalid_State
	}
	n, err := channel_send_eof(&s.channels, &s.t, s.send_buf, h)
	if err != .None {
		return err
	}
	return _async_session_commit(s, n)
}

// async_session_send_channel_close sends CHANNEL_CLOSE.
@(require_results)
async_session_send_channel_close :: proc(s: ^Async_Session, h: Channel_Handle) -> Error {
	if !_async_session_can_send(s) {
		return .Invalid_State
	}
	n, err := channel_send_close(&s.channels, &s.t, s.send_buf, h)
	if err != .None {
		return err
	}
	return _async_session_commit(s, n)
}

// async_session_send_channel_exit_status sends an exit-status request.
@(require_results)
async_session_send_channel_exit_status :: proc(
	s: ^Async_Session,
	h: Channel_Handle,
	status: u32,
) -> Error {
	if !_async_session_can_send(s) {
		return .Invalid_State
	}
	n, err := channel_send_exit_status(&s.channels, &s.t, s.send_buf, h, status)
	if err != .None {
		return err
	}
	return _async_session_commit(s, n)
}

// async_session_reply_request sends success or failure for a channel request.
@(require_results)
async_session_reply_request :: proc(s: ^Async_Session, h: Channel_Handle, success: bool) -> Error {
	if !_async_session_can_send(s) {
		return .Invalid_State
	}
	n, err := channel_reply_request(&s.channels, &s.t, s.send_buf, h, success)
	if err != .None {
		return err
	}
	return _async_session_commit(s, n)
}

// async_session_accept_channel confirms an incoming channel open request.
@(require_results)
async_session_accept_channel :: proc(s: ^Async_Session, h: Channel_Handle) -> Error {
	if !_async_session_can_send(s) {
		return .Invalid_State
	}
	n, err := channel_accept_open(&s.channels, &s.t, s.send_buf, h)
	if err != .None {
		return err
	}
	return _async_session_commit(s, n)
}

