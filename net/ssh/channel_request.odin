// Sans-I/O channel request writers: exec, shell, pty, env, subsystem,
// signal, exit-status and OpenSSH end-of-write on an open channel.
package ssh

@(private, require_results)
channel_request_begin :: proc(
	m: ^Channel_Manager,
	h: Channel_Handle,
	req_type: string,
	want_reply: bool,
) -> (w: Wire_Writer, idx: int, err: Error) {
	found, lerr := channel_lookup(m, h)
	if lerr != .None {
		return w, 0, lerr
	}
	ch := &m.channels[found]
	if !ch.remote_known || ch.state == .Opening || ch.state == .Free {
		return w, 0, .Invalid_State
	}
	writer_init(&w, m.scratch[:])
	if writer_u8(&w, SSH_MSG_CHANNEL_REQUEST) != .None ||
		writer_u32(&w, ch.remote_id) != .None ||
		writer_string_str(&w, req_type) != .None ||
		writer_bool(&w, want_reply) != .None {
		return w, 0, .Output_Too_Small
	}
	return w, found, .None
}

@(private, require_results)
channel_request_finish :: proc(
	m: ^Channel_Manager,
	t: ^Transport,
	send_buf: []u8,
	w: ^Wire_Writer,
) -> (int, Error) {
	return transport_write_packet(t, send_buf, m.scratch[:writer_len(w)])
}

// channel_send_exec sends an "exec" channel request.
@(require_results)
channel_send_exec :: proc(
	m: ^Channel_Manager,
	t: ^Transport,
	send_buf: []u8,
	h: Channel_Handle,
	command: string,
	want_reply: bool = true,
) -> (written: int, err: Error) {
	w, _, berr := channel_request_begin(m, h, "exec", want_reply)
	if berr != .None {
		return 0, berr
	}
	if e := writer_string_str(&w, command); e != .None {
		return 0, e
	}
	return channel_request_finish(m, t, send_buf, &w)
}

// channel_send_shell sends a "shell" channel request.
@(require_results)
channel_send_shell :: proc(
	m: ^Channel_Manager,
	t: ^Transport,
	send_buf: []u8,
	h: Channel_Handle,
	want_reply: bool = true,
) -> (written: int, err: Error) {
	w, _, berr := channel_request_begin(m, h, "shell", want_reply)
	if berr != .None {
		return 0, berr
	}
	return channel_request_finish(m, t, send_buf, &w)
}

// channel_send_pty sends a "pty-req" channel request; empty modes encodes
// the required single TTY_OP_END zero byte.
@(require_results)
channel_send_pty :: proc(
	m: ^Channel_Manager,
	t: ^Transport,
	send_buf: []u8,
	h: Channel_Handle,
	term: string,
	width_chars: u32,
	height_rows: u32,
	width_pixels: u32,
	height_pixels: u32,
	modes: []u8 = nil,
	want_reply: bool = true,
) -> (written: int, err: Error) {
	w, _, berr := channel_request_begin(m, h, "pty-req", want_reply)
	if berr != .None {
		return 0, berr
	}
	if e := writer_string_str(&w, term); e != .None {
		return 0, e
	}
	if e := writer_u32(&w, width_chars); e != .None {
		return 0, e
	}
	if e := writer_u32(&w, height_rows); e != .None {
		return 0, e
	}
	if e := writer_u32(&w, width_pixels); e != .None {
		return 0, e
	}
	if e := writer_u32(&w, height_pixels); e != .None {
		return 0, e
	}
	if len(modes) == 0 {
		end_byte: [1]u8 = {0}
		if e := writer_string(&w, end_byte[:]); e != .None {
			return 0, e
		}
	} else if e := writer_string(&w, modes); e != .None {
		return 0, e
	}
	return channel_request_finish(m, t, send_buf, &w)
}

// channel_send_env sends an "env" channel request.
@(require_results)
channel_send_env :: proc(
	m: ^Channel_Manager,
	t: ^Transport,
	send_buf: []u8,
	h: Channel_Handle,
	name: string,
	value: string,
	want_reply: bool = true,
) -> (written: int, err: Error) {
	w, _, berr := channel_request_begin(m, h, "env", want_reply)
	if berr != .None {
		return 0, berr
	}
	if e := writer_string_str(&w, name); e != .None {
		return 0, e
	}
	if e := writer_string_str(&w, value); e != .None {
		return 0, e
	}
	return channel_request_finish(m, t, send_buf, &w)
}

// channel_send_subsystem sends a "subsystem" channel request (for SFTP etc).
@(require_results)
channel_send_subsystem :: proc(
	m: ^Channel_Manager,
	t: ^Transport,
	send_buf: []u8,
	h: Channel_Handle,
	name: string,
	want_reply: bool = true,
) -> (written: int, err: Error) {
	w, _, berr := channel_request_begin(m, h, "subsystem", want_reply)
	if berr != .None {
		return 0, berr
	}
	if e := writer_string_str(&w, name); e != .None {
		return 0, e
	}
	return channel_request_finish(m, t, send_buf, &w)
}

// channel_send_signal sends a "signal" channel request.
@(require_results)
channel_send_signal :: proc(
	m: ^Channel_Manager,
	t: ^Transport,
	send_buf: []u8,
	h: Channel_Handle,
	signal_name: string,
	want_reply: bool = false,
) -> (written: int, err: Error) {
	w, _, berr := channel_request_begin(m, h, "signal", want_reply)
	if berr != .None {
		return 0, berr
	}
	if e := writer_string_str(&w, signal_name); e != .None {
		return 0, e
	}
	return channel_request_finish(m, t, send_buf, &w)
}

// channel_send_eow sends an OpenSSH "eow@openssh.com" end-of-write request.
@(require_results)
channel_send_eow :: proc(
	m: ^Channel_Manager,
	t: ^Transport,
	send_buf: []u8,
	h: Channel_Handle,
	want_reply: bool = false,
) -> (written: int, err: Error) {
	w, _, berr := channel_request_begin(m, h, "eow@openssh.com", want_reply)
	if berr != .None {
		return 0, berr
	}
	return channel_request_finish(m, t, send_buf, &w)
}

// channel_send_exit_status sends an "exit-status" channel request.
@(require_results)
channel_send_exit_status :: proc(
	m: ^Channel_Manager,
	t: ^Transport,
	send_buf: []u8,
	h: Channel_Handle,
	status: u32,
) -> (written: int, err: Error) {
	w, _, berr := channel_request_begin(m, h, "exit-status", false)
	if berr != .None {
		return 0, berr
	}
	if e := writer_u32(&w, status); e != .None {
		return 0, e
	}
	return channel_request_finish(m, t, send_buf, &w)
}

