// Sans-I/O SSH server userauth state machine: service request handling,
// none/password/publickey/keyboard-interactive verification and replies.
package ssh

// server_auth_init prepares server userauth state with caller callbacks.
@(require_results)
server_auth_init :: proc(sa: ^Server_Auth, callbacks: Server_Auth_Callbacks) -> Error {
	if sa == nil {
		return .Invalid_Argument
	}
	sa^ = {}
	sa.callbacks = callbacks
	sa.state = .Idle
	sa.initialized = true
	return .None
}

@(private)
append_allowed_method :: proc(buf: []u8, pos: ^int, name: string) {
	if pos^ > 0 && pos^ < len(buf) {
		buf[pos^] = ','
		pos^ += 1
	}
	if pos^ + len(name) <= len(buf) {
		copy(buf[pos^:pos^ + len(name)], transmute([]u8)name)
		pos^ += len(name)
	}
}

@(private, require_results)
server_auth_write_failure :: proc(sa: ^Server_Auth, t: ^Transport, send_buf: []u8) -> (written: int, err: Error) {
	methods_buf: [128]u8 = {}
	pos := 0
	if sa.callbacks.allow_none {
		append_allowed_method(methods_buf[:], &pos, "none")
	}
	if sa.callbacks.check_pubkey != nil {
		append_allowed_method(methods_buf[:], &pos, "publickey")
	}
	if sa.callbacks.check_password != nil {
		append_allowed_method(methods_buf[:], &pos, "password")
	}
	if sa.callbacks.kbd_interactive != nil {
		append_allowed_method(methods_buf[:], &pos, "keyboard-interactive")
	}
	payload: [256]u8 = {}
	w: Wire_Writer
	writer_init(&w, payload[:])
	writer_u8(&w, SSH_MSG_USERAUTH_FAILURE) or_return
	writer_name_list(&w, methods_buf[:pos]) or_return
	writer_bool(&w, false) or_return
	return transport_write_packet(t, send_buf, payload[:writer_len(&w)])
}

@(private, require_results)
server_auth_write_success :: proc(t: ^Transport, send_buf: []u8) -> (written: int, err: Error) {
	payload: [1]u8 = {SSH_MSG_USERAUTH_SUCCESS}
	return transport_write_packet(t, send_buf, payload[:])
}

@(private, require_results)
server_auth_write_info_request :: proc(
	t: ^Transport,
	send_buf: []u8,
	req: Kbd_Interactive_Request,
) -> (written: int, err: Error) {
	if len(req.prompts) > MAX_AUTH_PROMPTS {
		return 0, .Invalid_Argument
	}
	payload: [4096]u8 = {}
	w: Wire_Writer
	writer_init(&w, payload[:])
	writer_u8(&w, SSH_MSG_USERAUTH_INFO_REQUEST) or_return
	writer_string_str(&w, req.name) or_return
	writer_string_str(&w, req.instruction) or_return
	writer_string_str(&w, "") or_return
	writer_u32(&w, u32(len(req.prompts))) or_return
	for p in req.prompts {
		writer_string_str(&w, p.text) or_return
		writer_bool(&w, p.echo) or_return
	}
	return transport_write_packet(t, send_buf, payload[:writer_len(&w)])
}

@(private, require_results)
server_auth_verify_pubkey :: proc(
	t: ^Transport,
	user: []u8,
	service: []u8,
	alg: []u8,
	key_blob: []u8,
	sig_blob: []u8,
	pub: ^Public_Key,
) -> bool {
	signed: [8192]u8 = {}
	sw: Wire_Writer
	writer_init(&sw, signed[:])
	if e := writer_string(&sw, t.session_id[:t.session_id_len]); e != .None {
		return false
	}
	if e := writer_u8(&sw, SSH_MSG_USERAUTH_REQUEST); e != .None {
		return false
	}
	if e := writer_string(&sw, user); e != .None {
		return false
	}
	if e := writer_string(&sw, service); e != .None {
		return false
	}
	if e := writer_string_str(&sw, "publickey"); e != .None {
		return false
	}
	if e := writer_bool(&sw, true); e != .None {
		return false
	}
	if e := writer_string(&sw, alg); e != .None {
		return false
	}
	if e := writer_string(&sw, key_blob); e != .None {
		return false
	}
	ok, err := verify(pub, string(alg), signed[:writer_len(&sw)], sig_blob)
	return err == .None && ok
}

@(private, require_results)
server_auth_handle_pubkey :: proc(
	sa: ^Server_Auth,
	t: ^Transport,
	r: ^Wire_Reader,
	user, service: []u8,
	send_buf: []u8,
) -> (written: int, err: Error) {
	has_sig, b_err := read_bool_strict(r)
	if b_err != .None {
		return 0, b_err
	}
	alg, a_err := read_string_strict(r)
	if a_err != .None {
		return 0, a_err
	}
	key_blob, k_err := read_string_strict(r)
	if k_err != .None {
		return 0, k_err
	}
	if !has_sig {
		if e := read_end_strict(r); e != .None {
			return 0, e
		}
	}
	pub, perr := public_key_from_blob(key_blob)
	if perr != .None || !pubkey_alg_matches_kind(string(alg), pub.kind) {
		return server_auth_write_failure(sa, t, send_buf)
	}
	allowed := sa.callbacks.check_pubkey != nil &&
		sa.callbacks.check_pubkey(user, &pub, sa.callbacks.user_data)
	if !has_sig {
		if !allowed {
			return server_auth_write_failure(sa, t, send_buf)
		}
		payload: [MAX_PUBLIC_KEY_BLOB + 512]u8 = {}
		w: Wire_Writer
		writer_init(&w, payload[:])
		writer_u8(&w, SSH_MSG_USERAUTH_PK_OK) or_return
		writer_string(&w, alg) or_return
		writer_string(&w, key_blob) or_return
		return transport_write_packet(t, send_buf, payload[:writer_len(&w)])
	}
	sig_blob, s_err := read_string_strict(r)
	if s_err != .None {
		return 0, s_err
	}
	if e := read_end_strict(r); e != .None {
		return 0, e
	}
	if !allowed || !server_auth_verify_pubkey(t, user, service, alg, key_blob, sig_blob, &pub) {
		return server_auth_write_failure(sa, t, send_buf)
	}
	sa.state = .Authenticated
	return server_auth_write_success(t, send_buf)
}

@(private, require_results)
server_auth_handle_request :: proc(
	sa: ^Server_Auth,
	t: ^Transport,
	payload: []u8,
	send_buf: []u8,
) -> (written: int, err: Error) {
	r: Wire_Reader
	reader_init(&r, payload)
	user, uerr := read_string_strict(&r)
	if uerr != .None {
		return 0, uerr
	}
	if len(user) > len(sa.user_buf) {
		return 0, .Protocol_Error
	}
	service, serr := read_string_strict(&r)
	if serr != .None {
		return 0, serr
	}
	method, merr := read_string_strict(&r)
	if merr != .None {
		return 0, merr
	}
	if string(service) != AUTH_SERVICE_CONNECTION {
		return 0, .Protocol_Error
	}
	copy(sa.user_buf[:len(user)], user)
	sa.user_len = len(user)
	sa.state = .Authenticating
	switch string(method) {
	case "none":
		if e := read_end_strict(&r); e != .None {
			return 0, e
		}
		if sa.callbacks.allow_none {
			sa.state = .Authenticated
			return server_auth_write_success(t, send_buf)
		}
		return server_auth_write_failure(sa, t, send_buf)
	case "password":
		change, c_err := read_bool_strict(&r)
		if c_err != .None {
			return 0, c_err
		}
		password, p_err := read_string_strict(&r)
		if p_err != .None {
			return 0, p_err
		}
		if change {
			_, n_err := read_string_strict(&r)
			if n_err != .None {
				return 0, n_err
			}
		}
		if e := read_end_strict(&r); e != .None {
			return 0, e
		}
		ok := !change && sa.callbacks.check_password != nil &&
			sa.callbacks.check_password(user, password, sa.callbacks.user_data)
		if ok {
			sa.state = .Authenticated
			return server_auth_write_success(t, send_buf)
		}
		return server_auth_write_failure(sa, t, send_buf)
	case "publickey":
		return server_auth_handle_pubkey(sa, t, &r, user, service, send_buf)
	case "keyboard-interactive":
		_, l_err := read_string_strict(&r)
		if l_err != .None {
			return 0, l_err
		}
		_, sm_err := read_string_strict(&r)
		if sm_err != .None {
			return 0, sm_err
		}
		if e := read_end_strict(&r); e != .None {
			return 0, e
		}
		if sa.callbacks.kbd_interactive == nil {
			return server_auth_write_failure(sa, t, send_buf)
		}
		action, req := sa.callbacks.kbd_interactive(user, nil, sa.callbacks.user_data)
		switch action {
		case .Success:
			sa.state = .Authenticated
			return server_auth_write_success(t, send_buf)
		case .More:
			n, werr := server_auth_write_info_request(t, send_buf, req)
			if werr == .None {
				sa.kbd_active = true
			}
			return n, werr
		case .Fail:
			return server_auth_write_failure(sa, t, send_buf)
		}
		return server_auth_write_failure(sa, t, send_buf)
	case:
		return server_auth_write_failure(sa, t, send_buf)
	}
}

@(private, require_results)
server_auth_handle_kbd_response :: proc(
	sa: ^Server_Auth,
	t: ^Transport,
	payload: []u8,
	send_buf: []u8,
) -> (written: int, err: Error) {
	r: Wire_Reader
	reader_init(&r, payload)
	count, cerr := read_u32_strict(&r)
	if cerr != .None {
		return 0, cerr
	}
	if count > MAX_AUTH_KBD_RESPONSES {
		return 0, .Protocol_Error
	}
	responses: [MAX_AUTH_KBD_RESPONSES][]u8 = {}
	for i in 0 ..< int(count) {
		s, serr := read_string_strict(&r)
		if serr != .None {
			return 0, serr
		}
		responses[i] = s
	}
	if e := read_end_strict(&r); e != .None {
		return 0, e
	}
	if sa.callbacks.kbd_interactive == nil {
		sa.kbd_active = false
		return server_auth_write_failure(sa, t, send_buf)
	}
	user := sa.user_buf[:sa.user_len]
	action, req := sa.callbacks.kbd_interactive(user, responses[:int(count)], sa.callbacks.user_data)
	switch action {
	case .Success:
		sa.kbd_active = false
		sa.state = .Authenticated
		return server_auth_write_success(t, send_buf)
	case .More:
		n, werr := server_auth_write_info_request(t, send_buf, req)
		if werr != .None {
			sa.kbd_active = false
		}
		return n, werr
	case .Fail:
		sa.kbd_active = false
		return server_auth_write_failure(sa, t, send_buf)
	}
	sa.kbd_active = false
	return server_auth_write_failure(sa, t, send_buf)
}

// server_auth_handle_packet advances server userauth with one transport
// message and writes the reply packet (if any) into send_buf.
@(require_results)
server_auth_handle_packet :: proc(
	sa: ^Server_Auth,
	t: ^Transport,
	msg_type: u8,
	payload: []u8,
	send_buf: []u8,
) -> (written: int, err: Error) {
	if sa == nil || !sa.initialized || t == nil || !t.initialized {
		return 0, .Invalid_State
	}
	if sa.state == .Authenticated {
		return 0, .Protocol_Error
	}
	if sa.state == .Idle {
		if msg_type != SSH_MSG_SERVICE_REQUEST {
			return 0, .Protocol_Error
		}
		r: Wire_Reader
		reader_init(&r, payload)
		service, serr := read_string_strict(&r)
		if serr != .None {
			return 0, serr
		}
		if e := read_end_strict(&r); e != .None {
			return 0, e
		}
		if string(service) != AUTH_SERVICE_USERAUTH {
			return 0, .Protocol_Error
		}
		reply: [256]u8 = {}
		w: Wire_Writer
		writer_init(&w, reply[:])
		writer_u8(&w, SSH_MSG_SERVICE_ACCEPT) or_return
		writer_string(&w, service) or_return
		n, werr := transport_write_packet(t, send_buf, reply[:writer_len(&w)])
		if werr != .None {
			return 0, werr
		}
		sa.state = .Service_Requested
		return n, .None
	}
	if sa.kbd_active && msg_type == SSH_MSG_USERAUTH_INFO_RESPONSE {
		return server_auth_handle_kbd_response(sa, t, payload, send_buf)
	}
	if msg_type != SSH_MSG_USERAUTH_REQUEST {
		return 0, .Protocol_Error
	}
	sa.kbd_active = false
	return server_auth_handle_request(sa, t, payload, send_buf)
}
