// Sans-I/O channel event handling: incoming CHANNEL_OPEN replies, request
// replies, data/window/EOF/close processing and packet parsing.
package ssh

// channel_accept_open confirms an incoming CHANNEL_OPEN.
@(require_results)
channel_accept_open :: proc(
	m: ^Channel_Manager,
	t: ^Transport,
	send_buf: []u8,
	h: Channel_Handle,
) -> (written: int, err: Error) {
	idx, lerr := channel_lookup(m, h)
	if lerr != .None {
		return 0, lerr
	}
	ch := &m.channels[idx]
	if !ch.incoming || ch.state != .Opening || !ch.remote_known {
		return 0, .Invalid_State
	}
	payload: [24]u8 = {}
	w: Wire_Writer
	writer_init(&w, payload[:])
	if writer_u8(&w, SSH_MSG_CHANNEL_OPEN_CONFIRMATION) != .None ||
		writer_u32(&w, ch.remote_id) != .None ||
		writer_u32(&w, ch.local_id) != .None ||
		writer_u32(&w, ch.local_window) != .None ||
		writer_u32(&w, ch.local_max_packet) != .None {
		return 0, .Output_Too_Small
	}
	n, werr := transport_write_packet(t, send_buf, payload[:writer_len(&w)])
	if werr != .None {
		return 0, werr
	}
	ch.state = .Open
	return n, .None
}

// channel_reject_open sends CHANNEL_OPEN_FAILURE and frees the incoming slot.
@(require_results)
channel_reject_open :: proc(
	m: ^Channel_Manager,
	t: ^Transport,
	send_buf: []u8,
	h: Channel_Handle,
	reason: u32 = SSH_OPEN_ADMINISTRATIVELY_PROHIBITED,
	description: string = "",
) -> (written: int, err: Error) {
	idx, lerr := channel_lookup(m, h)
	if lerr != .None {
		return 0, lerr
	}
	ch := &m.channels[idx]
	if !ch.incoming || ch.state != .Opening || !ch.remote_known {
		return 0, .Invalid_State
	}
	w: Wire_Writer
	writer_init(&w, m.scratch[:])
	if writer_u8(&w, SSH_MSG_CHANNEL_OPEN_FAILURE) != .None ||
		writer_u32(&w, ch.remote_id) != .None ||
		writer_u32(&w, reason) != .None ||
		writer_string_str(&w, description) != .None ||
		writer_string_str(&w, "") != .None {
		return 0, .Output_Too_Small
	}
	n, werr := transport_write_packet(t, send_buf, m.scratch[:writer_len(&w)])
	if werr != .None {
		return 0, werr
	}
	channel_release(m, idx)
	return n, .None
}

// channel_reply_request sends CHANNEL_SUCCESS or CHANNEL_FAILURE.
@(require_results)
channel_reply_request :: proc(
	m: ^Channel_Manager,
	t: ^Transport,
	send_buf: []u8,
	h: Channel_Handle,
	success: bool,
) -> (written: int, err: Error) {
	idx, lerr := channel_lookup(m, h)
	if lerr != .None {
		return 0, lerr
	}
	ch := &m.channels[idx]
	if !ch.remote_known || ch.state == .Free || ch.state == .Opening {
		return 0, .Invalid_State
	}
	payload: [8]u8 = {}
	w: Wire_Writer
	writer_init(&w, payload[:])
	msg := SSH_MSG_CHANNEL_SUCCESS if success else SSH_MSG_CHANNEL_FAILURE
	if writer_u8(&w, msg) != .None || writer_u32(&w, ch.remote_id) != .None {
		return 0, .Output_Too_Small
	}
	return transport_write_packet(t, send_buf, payload[:writer_len(&w)])
}


@(private, require_results)
channel_event_open :: proc(m: ^Channel_Manager, r: ^Wire_Reader, ev: ^Channel_Event) -> Error {
	open_type, terr := read_string_strict(r)
	if terr != .None {
		return terr
	}
	sender, serr := read_u32_strict(r)
	if serr != .None {
		return serr
	}
	window, werr := read_u32_strict(r)
	if werr != .None {
		return werr
	}
	max_packet, merr := read_u32_strict(r)
	if merr != .None {
		return merr
	}
	if max_packet == 0 {
		return .Protocol_Error
	}
	ev.open_type = open_type
	ev.sender_channel = sender
	switch string(open_type) {
	case "session":
		if e := read_end_strict(r); e != .None {
			return e
		}
	case "direct-tcpip":
		host, herr := read_string_strict(r)
		if herr != .None {
			return herr
		}
		port, perr := read_u32_strict(r)
		if perr != .None {
			return perr
		}
		origin_host, oherr := read_string_strict(r)
		if oherr != .None {
			return oherr
		}
		origin_port, operr := read_u32_strict(r)
		if operr != .None {
			return operr
		}
		if e := read_end_strict(r); e != .None {
			return e
		}
		ev.open_host = host
		ev.open_port = port
		ev.open_origin_host = origin_host
		ev.open_origin_port = origin_port
	case "direct-streamlocal@openssh.com":
		path, perr := read_string_strict(r)
		if perr != .None {
			return perr
		}
		_, rerr := read_string_strict(r)
		if rerr != .None {
			return rerr
		}
		if e := read_end_strict(r); e != .None {
			return e
		}
		ev.open_socket_path = path
	}
	idx, handle, aerr := channel_alloc_local(m)
	if aerr != .None {
		return aerr
	}
	ch := &m.channels[idx]
	ch.incoming = true
	ch.remote_known = true
	ch.remote_id = sender
	ch.remote_window = window
	ch.remote_max_packet = max_packet
	ev.kind = .Open_Request
	ev.handle = handle
	return .None
}

@(private, require_results)
channel_event_open_confirm :: proc(m: ^Channel_Manager, r: ^Wire_Reader, ev: ^Channel_Event) -> Error {
	recipient, aerr := read_u32_strict(r)
	if aerr != .None {
		return aerr
	}
	sender, serr := read_u32_strict(r)
	if serr != .None {
		return serr
	}
	window, werr := read_u32_strict(r)
	if werr != .None {
		return werr
	}
	max_packet, merr := read_u32_strict(r)
	if merr != .None {
		return merr
	}
	if e := read_end_strict(r); e != .None {
		return e
	}
	if max_packet == 0 {
		return .Protocol_Error
	}
	idx, ferr := channel_find_local(m, recipient)
	if ferr != .None {
		return ferr
	}
	ch := &m.channels[idx]
	if ch.state != .Opening || ch.incoming {
		return .Protocol_Error
	}
	ch.remote_id = sender
	ch.remote_window = window
	ch.remote_max_packet = max_packet
	ch.remote_known = true
	ch.state = .Open
	ev.kind = .Open_Confirm
	ev.handle = channel_make_handle(idx, ch.gen)
	ev.sender_channel = sender
	ev.window = window
	ev.max_packet = max_packet
	return .None
}

@(private, require_results)
channel_event_open_failure :: proc(m: ^Channel_Manager, r: ^Wire_Reader, ev: ^Channel_Event) -> Error {
	recipient, aerr := read_u32_strict(r)
	if aerr != .None {
		return aerr
	}
	reason, rerr := read_u32_strict(r)
	if rerr != .None {
		return rerr
	}
	description, derr := read_string_strict(r)
	if derr != .None {
		return derr
	}
	_, lerr := read_string_strict(r)
	if lerr != .None {
		return lerr
	}
	if e := read_end_strict(r); e != .None {
		return e
	}
	idx, ferr := channel_find_local(m, recipient)
	if ferr != .None {
		return ferr
	}
	ch := &m.channels[idx]
	if ch.state != .Opening || ch.incoming {
		return .Protocol_Error
	}
	ev.kind = .Open_Failure
	ev.handle = channel_make_handle(idx, ch.gen)
	ev.reason = reason
	ev.description = description
	channel_release(m, idx)
	return .None
}

@(private, require_results)
channel_event_window_adjust :: proc(m: ^Channel_Manager, r: ^Wire_Reader, ev: ^Channel_Event) -> Error {
	recipient, aerr := read_u32_strict(r)
	if aerr != .None {
		return aerr
	}
	adjust, werr := read_u32_strict(r)
	if werr != .None {
		return werr
	}
	if e := read_end_strict(r); e != .None {
		return e
	}
	idx, ferr := channel_find_local(m, recipient)
	if ferr != .None {
		return ferr
	}
	ch := &m.channels[idx]
	if ch.state != .Open {
		return .Protocol_Error
	}
	if u64(ch.remote_window) + u64(adjust) > u64(max(u32)) {
		return .Window_Exceeded
	}
	ch.remote_window += adjust
	ev.kind = .Window_Adjust
	ev.handle = channel_make_handle(idx, ch.gen)
	ev.window_bytes = adjust
	return .None
}

@(private, require_results)
channel_event_data :: proc(m: ^Channel_Manager, r: ^Wire_Reader, msg_type: u8, ev: ^Channel_Event) -> Error {
	recipient, aerr := read_u32_strict(r)
	if aerr != .None {
		return aerr
	}
	ext_type: u32 = 0
	if msg_type == SSH_MSG_CHANNEL_EXTENDED_DATA {
		et, eerr := read_u32_strict(r)
		if eerr != .None {
			return eerr
		}
		ext_type = et
	}
	data, derr := read_string_strict(r)
	if derr != .None {
		return derr
	}
	if e := read_end_strict(r); e != .None {
		return e
	}
	idx, ferr := channel_find_local(m, recipient)
	if ferr != .None {
		return ferr
	}
	ch := &m.channels[idx]
	if ch.state != .Open {
		return .Protocol_Error
	}
	if u64(len(data)) > u64(ch.local_window) {
		return .Window_Exceeded
	}
	ch.local_window -= u32(len(data))
	ev.kind = .Data if msg_type == SSH_MSG_CHANNEL_DATA else .Extended_Data
	ev.handle = channel_make_handle(idx, ch.gen)
	ev.data = data
	ev.ext_type = ext_type
	return .None
}

@(private, require_results)
channel_event_request :: proc(m: ^Channel_Manager, r: ^Wire_Reader, ev: ^Channel_Event) -> Error {
	recipient, aerr := read_u32_strict(r)
	if aerr != .None {
		return aerr
	}
	req_type, terr := read_string_strict(r)
	if terr != .None {
		return terr
	}
	want_reply, berr := read_bool_strict(r)
	if berr != .None {
		return berr
	}
	idx, ferr := channel_find_local(m, recipient)
	if ferr != .None {
		return ferr
	}
	ch := &m.channels[idx]
	if ch.state != .Open {
		return .Protocol_Error
	}
	data_start := r.pos
	if string(req_type) == "exit-status" {
		status, serr := read_u32_strict(r)
		if serr != .None {
			return serr
		}
		if e := read_end_strict(r); e != .None {
			return e
		}
		ch.exit_status = status
		ch.has_exit_status = true
		ev.exit_status = status
		ev.has_exit_status = true
		ev.request_data = r.data[data_start:r.pos]
	} else {
		ev.request_data = r.data[data_start:]
	}
	ev.kind = .Request
	ev.handle = channel_make_handle(idx, ch.gen)
	ev.request_type = req_type
	ev.want_reply = want_reply
	return .None
}

@(private, require_results)
channel_event_simple :: proc(m: ^Channel_Manager, r: ^Wire_Reader, msg_type: u8, ev: ^Channel_Event) -> Error {
	recipient, aerr := read_u32_strict(r)
	if aerr != .None {
		return aerr
	}
	if e := read_end_strict(r); e != .None {
		return e
	}
	idx, ferr := channel_find_local(m, recipient)
	if ferr != .None {
		return ferr
	}
	ch := &m.channels[idx]
	switch msg_type {
	case SSH_MSG_CHANNEL_EOF:
		if ch.state != .Open && ch.state != .Closing {
			return .Protocol_Error
		}
		ev.kind = .EOF
	case SSH_MSG_CHANNEL_CLOSE:
		if ch.state == .Free {
			return .Protocol_Error
		}
		ch.close_recv = true
		ev.kind = .Close
	case SSH_MSG_CHANNEL_SUCCESS, SSH_MSG_CHANNEL_FAILURE:
		if ch.state != .Open && ch.state != .Closing {
			return .Protocol_Error
		}
		ev.kind = .Request_Success if msg_type == SSH_MSG_CHANNEL_SUCCESS else .Request_Failure
	case:
		return .Protocol_Error
	}
	ev.handle = channel_make_handle(idx, ch.gen)
	if msg_type == SSH_MSG_CHANNEL_CLOSE && ch.close_sent {
		channel_release(m, idx)
	}
	return .None
}

// channel_handle_packet consumes one connection-protocol message payload
// (msg_type is the leading message byte, already stripped by the transport).
@(require_results)
channel_handle_packet :: proc(
	m: ^Channel_Manager,
	msg_type: u8,
	payload: []u8,
) -> (ev: Channel_Event, err: Error) {
	if m == nil || !m.initialized {
		return ev, .Invalid_State
	}
	r: Wire_Reader
	reader_init(&r, payload)
	switch msg_type {
	case SSH_MSG_GLOBAL_REQUEST, SSH_MSG_REQUEST_SUCCESS, SSH_MSG_REQUEST_FAILURE:
		return ev, .None
	case SSH_MSG_CHANNEL_OPEN:
		err = channel_event_open(m, &r, &ev)
	case SSH_MSG_CHANNEL_OPEN_CONFIRMATION:
		err = channel_event_open_confirm(m, &r, &ev)
	case SSH_MSG_CHANNEL_OPEN_FAILURE:
		err = channel_event_open_failure(m, &r, &ev)
	case SSH_MSG_CHANNEL_WINDOW_ADJUST:
		err = channel_event_window_adjust(m, &r, &ev)
	case SSH_MSG_CHANNEL_DATA, SSH_MSG_CHANNEL_EXTENDED_DATA:
		err = channel_event_data(m, &r, msg_type, &ev)
	case SSH_MSG_CHANNEL_EOF, SSH_MSG_CHANNEL_CLOSE, SSH_MSG_CHANNEL_SUCCESS, SSH_MSG_CHANNEL_FAILURE:
		err = channel_event_simple(m, &r, msg_type, &ev)
	case SSH_MSG_CHANNEL_REQUEST:
		err = channel_event_request(m, &r, &ev)
	case:
		err = .Protocol_Error
	}
	if err != .None {
		return {kind = .None}, err
	}
	return ev, .None
}
