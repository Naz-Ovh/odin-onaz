// Phase 2 tests for onaz:net/ssh: in-memory userauth, multiplexed
// channels, flow control, forwarding requests, agent codec, corrupt-input
// fuzzing and loopback blocking-driver sessions.
package ssh

import "core:testing"

@(private)
MEM_BUF_SIZE :: 65536

@(private)
Mem_Peer :: struct {
	t:             Transport,
	ch:            Channel_Manager,
	sa:            Server_Auth,
	recv:          [MEM_BUF_SIZE]u8,
	recv_len:      int,
	out:           [MEM_BUF_SIZE]u8,
	payload:       [MEM_BUF_SIZE]u8,
	payload_len:   int,
	packet_type:   u8,
	has_packet:    bool,
	kex_done:      bool,
	disconnected:  bool,
	auth_ctx:      Test_Auth_Ctx,
}

@(private)
Test_Auth_Ctx :: struct {
	user:         string,
	password:     string,
	expected_pub: Public_Key,
	have_pub:     bool,
	prompts:      [1]Kbd_Prompt,
}

@(private)
test_check_password :: proc(user, password: []u8, user_data: rawptr) -> bool {
	ctx := cast(^Test_Auth_Ctx)user_data
	return string(user) == ctx.user && string(password) == ctx.password
}

@(private)
test_check_pubkey :: proc(user: []u8, pub: ^Public_Key, user_data: rawptr) -> bool {
	ctx := cast(^Test_Auth_Ctx)user_data
	if string(user) != ctx.user || !ctx.have_pub {
		return false
	}
	return public_key_equal(pub, &ctx.expected_pub)
}

@(private)
test_kbd_cb :: proc(
	user: []u8,
	responses: [][]u8,
	user_data: rawptr,
) -> (Kbd_Action, Kbd_Interactive_Request) {
	ctx := cast(^Test_Auth_Ctx)user_data
	req: Kbd_Interactive_Request
	if len(responses) == 0 {
		req.name = "test"
		req.instruction = "answer the prompt"
		req.prompts = ctx.prompts[:]
		return .More, req
	}
	if string(user) == ctx.user && len(responses) == 1 && string(responses[0]) == ctx.password {
		return .Success, req
	}
	return .Fail, req
}

@(private)
test_methods_include :: proc(methods: []u8, wanted: string) -> bool {
	start := 0
	for i in 0 ..= len(methods) {
		if i == len(methods) || methods[i] == ',' {
			if string(methods[start:i]) == wanted {
				return true
			}
			start = i + 1
		}
	}
	return false
}

@(private)
mem_flush_bytes :: proc(dst: ^Mem_Peer, data: []u8) -> bool {
	if dst.recv_len + len(data) > len(dst.recv) {
		return false
	}
	copy(dst.recv[dst.recv_len:dst.recv_len + len(data)], data)
	dst.recv_len += len(data)
	return true
}

@(private)
mem_consume :: proc(p: ^Mem_Peer, consumed: int) {
	rem := p.recv_len - consumed
	for i in 0 ..< rem {
		p.recv[i] = p.recv[consumed + i]
	}
	p.recv_len = rem
}

@(private)
mem_step :: proc(p: ^Mem_Peer, other: ^Mem_Peer) -> (err: Error, progress: bool) {
	if p.recv_len == 0 {
		return .Need_More_Data, false
	}
	consumed, written, ev, ferr := transport_feed(&p.t, p.recv[:p.recv_len], p.out[:])
	if written > 0 {
		if !mem_flush_bytes(other, p.out[:written]) {
			return .Output_Too_Small, true
		}
	}
	if consumed > 0 {
		mem_consume(p, consumed)
		progress = true
	}
	if ev.kind == .KEX_Complete {
		p.kex_done = true
	} else if ev.kind == .Packet {
		if len(ev.payload) > len(p.payload) {
			return .Output_Too_Small, progress
		}
		copy(p.payload[:len(ev.payload)], ev.payload)
		p.payload_len = len(ev.payload)
		p.packet_type = ev.msg_type
		p.has_packet = true
	} else if ev.kind == .Disconnect {
		p.disconnected = true
	}
	return ferr, progress
}

@(private)
mem_pump_kex :: proc(cp, sp: ^Mem_Peer) -> bool {
	for _ in 0 ..< 500 {
		if cp.kex_done && sp.kex_done {
			return true
		}
		e1, g1 := mem_step(sp, cp)
		if e1 != .None && e1 != .Need_More_Data {
			return false
		}
		if cp.kex_done && sp.kex_done {
			return true
		}
		e2, g2 := mem_step(cp, sp)
		if e2 != .None && e2 != .Need_More_Data {
			return false
		}
		if !g1 && !g2 && sp.recv_len == 0 && cp.recv_len == 0 {
			return false
		}
	}
	return false
}

@(private)
mem_start_pair :: proc(
	cp, sp: ^Mem_Peer,
	host: ^Private_Key,
	cfg: Channel_Config,
	callbacks: Server_Auth_Callbacks,
) -> bool {
	cp^ = {}
	sp^ = {}
	ccfg := Transport_Config{
		role            = .Client,
		ident           = "SSH-2.0-OnazClient_1.0",
		verify_host_key = accept_any_host,
		max_packet_size = 35000,
	}
	scfg := Transport_Config{
		role            = .Server,
		ident           = "SSH-2.0-OnazServer_1.0",
		host_key        = host,
		max_packet_size = 35000,
	}
	if transport_init(&cp.t, ccfg) != .None || transport_init(&sp.t, scfg) != .None {
		return false
	}
	if channel_manager_init(&cp.ch, cfg, context.allocator) != .None {
		return false
	}
	if channel_manager_init(&sp.ch, cfg, context.allocator) != .None {
		return false
	}
	if server_auth_init(&sp.sa, callbacks) != .None {
		return false
	}
	cn, ce := transport_start(&cp.t, cp.out[:])
	if ce != .None || !mem_flush_bytes(sp, cp.out[:cn]) {
		return false
	}
	sn, se := transport_start(&sp.t, sp.out[:])
	if se != .None || !mem_flush_bytes(cp, sp.out[:sn]) {
		return false
	}
	return mem_pump_kex(cp, sp)
}

@(private)
mem_cleanup_pair :: proc(cp, sp: ^Mem_Peer) {
	channel_manager_destroy(&cp.ch)
	channel_manager_destroy(&sp.ch)
	transport_reset(&cp.t)
	transport_reset(&sp.t)
}

@(private)
mem_next_packet :: proc(p: ^Mem_Peer, other: ^Mem_Peer) -> (msg_type: u8, payload: []u8, err: Error) {
	for {
		if p.has_packet {
			p.has_packet = false
			return p.packet_type, p.payload[:p.payload_len], .None
		}
		if p.disconnected {
			return 0, nil, .Protocol_Error
		}
		if p.recv_len == 0 {
			return 0, nil, .Need_More_Data
		}
		e, prog := mem_step(p, other)
		if e != .None && e != .Need_More_Data {
			return 0, nil, e
		}
		if p.has_packet {
			p.has_packet = false
			return p.packet_type, p.payload[:p.payload_len], .None
		}
		if !prog {
			return 0, nil, e
		}
	}
}

@(private)
mem_flush :: proc(src, dst: ^Mem_Peer, n: int, err: Error) -> bool {
	if err != .None {
		return false
	}
	if n == 0 {
		return true
	}
	return mem_flush_bytes(dst, src.out[:n])
}

@(private)
mem_service :: proc(cp, sp: ^Mem_Peer) -> bool {
	n, werr := auth_request_service(&cp.t, cp.out[:])
	if !mem_flush(cp, sp, n, werr) {
		return false
	}
	mt, payload, perr := mem_next_packet(sp, cp)
	if perr != .None || mt != SSH_MSG_SERVICE_REQUEST {
		return false
	}
	sn, serr := server_auth_handle_packet(&sp.sa, &sp.t, mt, payload, sp.out[:])
	if !mem_flush(sp, cp, sn, serr) {
		return false
	}
	cmt, _, cerr := mem_next_packet(cp, sp)
	return cerr == .None && cmt == SSH_MSG_SERVICE_ACCEPT
}

@(private)
mem_none_auth :: proc(cp, sp: ^Mem_Peer, user: string) -> bool {
	if !mem_service(cp, sp) {
		return false
	}
	n, werr := auth_try_none(&cp.t, cp.out[:], user)
	if !mem_flush(cp, sp, n, werr) {
		return false
	}
	mt, payload, perr := mem_next_packet(sp, cp)
	if perr != .None {
		return false
	}
	sn, serr := server_auth_handle_packet(&sp.sa, &sp.t, mt, payload, sp.out[:])
	if !mem_flush(sp, cp, sn, serr) {
		return false
	}
	cmt, cpayload, cerr := mem_next_packet(cp, sp)
	if cerr != .None {
		return false
	}
	reply: Auth_Reply
	if auth_parse_reply(cmt, cpayload, &reply) != .None {
		return false
	}
	return reply.kind == .Success
}

@(private)
mem_open_session_pair :: proc(cp, sp: ^Mem_Peer) -> (client_h: Channel_Handle, server_h: Channel_Handle, ok: bool) {
	h, n, oerr := channel_open_session(&cp.ch, &cp.t, cp.out[:])
	if !mem_flush(cp, sp, n, oerr) {
		return 0, 0, false
	}
	mt, payload, perr := mem_next_packet(sp, cp)
	if perr != .None || mt != SSH_MSG_CHANNEL_OPEN {
		return 0, 0, false
	}
	ev, herr := channel_handle_packet(&sp.ch, mt, payload)
	if herr != .None || ev.kind != .Open_Request {
		return 0, 0, false
	}
	sn, serr := channel_accept_open(&sp.ch, &sp.t, sp.out[:], ev.handle)
	if !mem_flush(sp, cp, sn, serr) {
		return 0, 0, false
	}
	mt2, payload2, perr2 := mem_next_packet(cp, sp)
	if perr2 != .None {
		return 0, 0, false
	}
	ev2, herr2 := channel_handle_packet(&cp.ch, mt2, payload2)
	if herr2 != .None || ev2.kind != .Open_Confirm || ev2.handle != h {
		return 0, 0, false
	}
	return h, ev.handle, true
}

@(private)
mem_auth_ctx :: proc(user, password: string, pub: ^Public_Key) -> Test_Auth_Ctx {
	ctx := Test_Auth_Ctx{user = user, password = password}
	if pub != nil {
		ctx.expected_pub = pub^
		ctx.have_pub = true
	}
	ctx.prompts[0] = Kbd_Prompt{text = "Password:", echo = false}
	return ctx
}

@(private)
auth_case_pubkey :: proc(
	t: ^testing.T,
	host: ^Private_Key,
	client_key: ^Private_Key,
	pub: ^Public_Key,
	callbacks: Server_Auth_Callbacks,
) {
	cp := new(Mem_Peer)
	sp := new(Mem_Peer)
	defer free(cp)
	defer free(sp)
	testing.expect(t, mem_start_pair(cp, sp, host, channel_default_config(), callbacks))
	defer mem_cleanup_pair(cp, sp)
	testing.expect(t, mem_service(cp, sp))
	n, werr := auth_try_pubkey_query(&cp.t, cp.out[:], "alice", pub)
	testing.expect(t, mem_flush(cp, sp, n, werr))
	mt, payload, perr := mem_next_packet(sp, cp)
	testing.expect_value(t, perr, Error.None)
	sn, serr := server_auth_handle_packet(&sp.sa, &sp.t, mt, payload, sp.out[:])
	testing.expect(t, mem_flush(sp, cp, sn, serr))
	cmt, cpayload, cerr := mem_next_packet(cp, sp)
	testing.expect_value(t, cerr, Error.None)
	reply: Auth_Reply
	testing.expect_value(t, auth_parse_reply(cmt, cpayload, &reply), Error.None)
	testing.expect_value(t, reply.kind, Auth_Reply_Kind.Public_Key_OK)
	n2, werr2 := auth_try_pubkey_sign(&cp.t, cp.out[:], "alice", client_key)
	testing.expect(t, mem_flush(cp, sp, n2, werr2))
	mt2, payload2, perr2 := mem_next_packet(sp, cp)
	testing.expect_value(t, perr2, Error.None)
	sn2, serr2 := server_auth_handle_packet(&sp.sa, &sp.t, mt2, payload2, sp.out[:])
	testing.expect(t, mem_flush(sp, cp, sn2, serr2))
	cmt2, cpayload2, cerr2 := mem_next_packet(cp, sp)
	testing.expect_value(t, cerr2, Error.None)
	reply2: Auth_Reply
	testing.expect_value(t, auth_parse_reply(cmt2, cpayload2, &reply2), Error.None)
	testing.expect_value(t, reply2.kind, Auth_Reply_Kind.Success)
	testing.expect_value(t, sp.sa.state, Auth_State.Authenticated)
}

@(private)
auth_case_password :: proc(t: ^testing.T, host: ^Private_Key, callbacks: Server_Auth_Callbacks) {
	cp := new(Mem_Peer)
	sp := new(Mem_Peer)
	defer free(cp)
	defer free(sp)
	testing.expect(t, mem_start_pair(cp, sp, host, channel_default_config(), callbacks))
	defer mem_cleanup_pair(cp, sp)
	testing.expect(t, mem_service(cp, sp))
	n, werr := auth_try_password(&cp.t, cp.out[:], "alice", "wrong")
	testing.expect(t, mem_flush(cp, sp, n, werr))
	mt, payload, perr := mem_next_packet(sp, cp)
	testing.expect_value(t, perr, Error.None)
	sn, serr := server_auth_handle_packet(&sp.sa, &sp.t, mt, payload, sp.out[:])
	testing.expect(t, mem_flush(sp, cp, sn, serr))
	cmt, cpayload, cerr := mem_next_packet(cp, sp)
	testing.expect_value(t, cerr, Error.None)
	reply: Auth_Reply
	testing.expect_value(t, auth_parse_reply(cmt, cpayload, &reply), Error.None)
	testing.expect_value(t, reply.kind, Auth_Reply_Kind.Failure)
	testing.expect(t, test_methods_include(reply.methods, "password"))
	n2, werr2 := auth_try_password(&cp.t, cp.out[:], "alice", "secret")
	testing.expect(t, mem_flush(cp, sp, n2, werr2))
	mt2, payload2, perr2 := mem_next_packet(sp, cp)
	testing.expect_value(t, perr2, Error.None)
	sn2, serr2 := server_auth_handle_packet(&sp.sa, &sp.t, mt2, payload2, sp.out[:])
	testing.expect(t, mem_flush(sp, cp, sn2, serr2))
	cmt2, cpayload2, cerr2 := mem_next_packet(cp, sp)
	testing.expect_value(t, cerr2, Error.None)
	reply2: Auth_Reply
	testing.expect_value(t, auth_parse_reply(cmt2, cpayload2, &reply2), Error.None)
	testing.expect_value(t, reply2.kind, Auth_Reply_Kind.Success)
}

@(private)
auth_case_kbd :: proc(t: ^testing.T, host: ^Private_Key, callbacks: Server_Auth_Callbacks) {
	cp := new(Mem_Peer)
	sp := new(Mem_Peer)
	defer free(cp)
	defer free(sp)
	testing.expect(t, mem_start_pair(cp, sp, host, channel_default_config(), callbacks))
	defer mem_cleanup_pair(cp, sp)
	testing.expect(t, mem_service(cp, sp))
	n, werr := auth_try_keyboard_interactive(&cp.t, cp.out[:], "alice")
	testing.expect(t, mem_flush(cp, sp, n, werr))
	mt, payload, perr := mem_next_packet(sp, cp)
	testing.expect_value(t, perr, Error.None)
	sn, serr := server_auth_handle_packet(&sp.sa, &sp.t, mt, payload, sp.out[:])
	testing.expect(t, mem_flush(sp, cp, sn, serr))
	cmt, cpayload, cerr := mem_next_packet(cp, sp)
	testing.expect_value(t, cerr, Error.None)
	reply: Auth_Reply
	testing.expect_value(t, auth_parse_reply(cmt, cpayload, &reply), Error.None)
	testing.expect_value(t, reply.kind, Auth_Reply_Kind.Info_Request)
	testing.expect_value(t, reply.prompt_count, 1)
	answers := [1]string{"secret"}
	n2, werr2 := auth_reply_kbd_interactive(&cp.t, cp.out[:], answers[:])
	testing.expect(t, mem_flush(cp, sp, n2, werr2))
	mt2, payload2, perr2 := mem_next_packet(sp, cp)
	testing.expect_value(t, perr2, Error.None)
	sn2, serr2 := server_auth_handle_packet(&sp.sa, &sp.t, mt2, payload2, sp.out[:])
	testing.expect(t, mem_flush(sp, cp, sn2, serr2))
	cmt2, cpayload2, cerr2 := mem_next_packet(cp, sp)
	testing.expect_value(t, cerr2, Error.None)
	reply2: Auth_Reply
	testing.expect_value(t, auth_parse_reply(cmt2, cpayload2, &reply2), Error.None)
	testing.expect_value(t, reply2.kind, Auth_Reply_Kind.Success)
}

@(private)
auth_case_none :: proc(t: ^testing.T, host: ^Private_Key) {
	none_ctx: Test_Auth_Ctx = mem_auth_ctx("alice", "", nil)
	none_cb := Server_Auth_Callbacks{user_data = &none_ctx, allow_none = true}
	cp := new(Mem_Peer)
	sp := new(Mem_Peer)
	defer free(cp)
	defer free(sp)
	testing.expect(t, mem_start_pair(cp, sp, host, channel_default_config(), none_cb))
	defer mem_cleanup_pair(cp, sp)
	testing.expect(t, mem_none_auth(cp, sp, "alice"))
	testing.expect_value(t, sp.sa.state, Auth_State.Authenticated)
}

@(test)
test_auth_pubkey_password_kbd_none :: proc(t: ^testing.T) {
	host, herr := parse_key_vec(PEM_ED_NONE, "")
	testing.expect_value(t, herr, Error.None)
	defer private_key_destroy(&host)
	client_key, kerr := parse_key_vec(PEM_EC_NONE, "")
	testing.expect_value(t, kerr, Error.None)
	defer private_key_destroy(&client_key)
	pub, perr := private_key_public(&client_key)
	testing.expect_value(t, perr, Error.None)
	ctx := mem_auth_ctx("alice", "secret", &pub)
	callbacks := Server_Auth_Callbacks{
		user_data       = &ctx,
		allow_none      = false,
		check_password  = test_check_password,
		check_pubkey    = test_check_pubkey,
		kbd_interactive = test_kbd_cb,
	}
	auth_case_pubkey(t, &host, &client_key, &pub, callbacks)
	auth_case_password(t, &host, callbacks)
	auth_case_kbd(t, &host, callbacks)
	auth_case_none(t, &host)
}

@(private)
mem_authenticated_pair :: proc(
	t: ^testing.T,
	cp, sp: ^Mem_Peer,
	host: ^Private_Key,
	cfg: Channel_Config,
) -> bool {
	sp.auth_ctx = mem_auth_ctx("alice", "secret", nil)
	cb := Server_Auth_Callbacks{user_data = &sp.auth_ctx, allow_none = true}
	if !mem_start_pair(cp, sp, host, cfg, cb) {
		return false
	}
	if !mem_none_auth(cp, sp, "alice") {
		return false
	}
	return true
}

@(test)
test_channels_flow_control_multiplex :: proc(t: ^testing.T) {
	host, herr := parse_key_vec(PEM_ED_NONE, "")
	testing.expect_value(t, herr, Error.None)
	defer private_key_destroy(&host)
	cfg := Channel_Config{max_channels = 8, initial_window = 100, max_packet_size = 64}
	cp := new(Mem_Peer)
	sp := new(Mem_Peer)
	defer free(cp)
	defer free(sp)
	testing.expect(t, mem_authenticated_pair(t, cp, sp, &host, cfg))
	defer mem_cleanup_pair(cp, sp)
	h1, s1, ok1 := mem_open_session_pair(cp, sp)
	testing.expect(t, ok1)
	h2, s2, ok2 := mem_open_session_pair(cp, sp)
	testing.expect(t, ok2)
	testing.expect(t, h1 != h2 && s1 != s2)
	info1, ierr := channel_get_info(&cp.ch, h1)
	testing.expect_value(t, ierr, Error.None)
	testing.expect_value(t, info1.remote_window, u32(100))
	testing.expect_value(t, info1.remote_max_packet, u32(64))
	big: [65]u8 = {}
	_, berr := channel_send_data(&cp.ch, &cp.t, cp.out[:], h1, big[:])
	testing.expect_value(t, berr, Error.Window_Exceeded)
	chunk: [60]u8 = {}
	for &b in chunk {
		b = 'a'
	}
	n, werr := channel_send_data(&cp.ch, &cp.t, cp.out[:], h1, chunk[:])
	testing.expect(t, mem_flush(cp, sp, n, werr))
	mt, payload, perr := mem_next_packet(sp, cp)
	testing.expect_value(t, perr, Error.None)
	ev, eerr := channel_handle_packet(&sp.ch, mt, payload)
	testing.expect_value(t, eerr, Error.None)
	testing.expect_value(t, ev.kind, Channel_Event_Kind.Data)
	testing.expect_value(t, ev.handle, s1)
	testing.expect_value(t, len(ev.data), 60)
	info2, _ := channel_get_info(&cp.ch, h1)
	testing.expect_value(t, info2.remote_window, u32(40))
	extra: [50]u8 = {}
	_, xerr := channel_send_data(&cp.ch, &cp.t, cp.out[:], h1, extra[:])
	testing.expect_value(t, xerr, Error.Window_Exceeded)
	info3, _ := channel_get_info(&cp.ch, h1)
	testing.expect_value(t, info3.remote_window, u32(40))
	small: [40]u8 = {}
	n2, werr2 := channel_send_data(&cp.ch, &cp.t, cp.out[:], h1, small[:])
	testing.expect(t, mem_flush(cp, sp, n2, werr2))
	mt2, payload2, perr2 := mem_next_packet(sp, cp)
	testing.expect_value(t, perr2, Error.None)
	ev2, eerr2 := channel_handle_packet(&sp.ch, mt2, payload2)
	testing.expect_value(t, eerr2, Error.None)
	testing.expect_value(t, ev2.handle, s1)
	sinfo, _ := channel_get_info(&sp.ch, s1)
	testing.expect_value(t, sinfo.local_window, u32(0))
	one: [1]u8 = {'z'}
	_, oerr := channel_send_data(&cp.ch, &cp.t, cp.out[:], h1, one[:])
	testing.expect_value(t, oerr, Error.Window_Exceeded)
	// interleave on second channel
	n3, werr3 := channel_send_data(&cp.ch, &cp.t, cp.out[:], h2, one[:])
	testing.expect(t, mem_flush(cp, sp, n3, werr3))
	mt3, payload3, perr3 := mem_next_packet(sp, cp)
	testing.expect_value(t, perr3, Error.None)
	ev3, eerr3 := channel_handle_packet(&sp.ch, mt3, payload3)
	testing.expect_value(t, eerr3, Error.None)
	testing.expect_value(t, ev3.handle, s2)
	testing.expect_value(t, len(ev3.data), 1)
	// server refills its receive window; client consumes adjustment.
	n4, werr4 := channel_send_window_adjust(&sp.ch, &sp.t, sp.out[:], s1, 100)
	testing.expect(t, mem_flush(sp, cp, n4, werr4))
	mt4, payload4, perr4 := mem_next_packet(cp, sp)
	testing.expect_value(t, perr4, Error.None)
	ev4, eerr4 := channel_handle_packet(&cp.ch, mt4, payload4)
	testing.expect_value(t, eerr4, Error.None)
	testing.expect_value(t, ev4.kind, Channel_Event_Kind.Window_Adjust)
	testing.expect_value(t, ev4.handle, h1)
	testing.expect_value(t, ev4.window_bytes, u32(100))
	info4, _ := channel_get_info(&cp.ch, h1)
	testing.expect_value(t, info4.remote_window, u32(100))
	n5, werr5 := channel_send_data(&cp.ch, &cp.t, cp.out[:], h1, one[:])
	testing.expect(t, mem_flush(cp, sp, n5, werr5))
	// overflow guard on incoming WINDOW_ADJUST
	cidx, _ := channel_lookup(&cp.ch, h1)
	c_local_id := cp.ch.channels[cidx].local_id
	sp_out_payload: [9]u8 = {}
	sp_out_payload[0] = SSH_MSG_CHANNEL_WINDOW_ADJUST
	write_u32_be(sp_out_payload[1:5], c_local_id)
	write_u32_be(sp_out_payload[5:9], 0xffffffff)
	rn, rerr := transport_write_packet(&sp.t, sp.out[:], sp_out_payload[:])
	testing.expect(t, mem_flush(sp, cp, rn, rerr))
	mt5, payload5, perr5 := mem_next_packet(cp, sp)
	testing.expect_value(t, perr5, Error.None)
	_, ov_err := channel_handle_packet(&cp.ch, mt5, payload5)
	testing.expect_value(t, ov_err, Error.Window_Exceeded)
}

@(test)
test_agent_protocol_roundtrip :: proc(t: ^testing.T) {
	req: [16]u8 = {}
	rn, rerr := agent_write_request_identities(req[:])
	testing.expect_value(t, rerr, Error.None)
	testing.expect_value(t, rn, 5)
	testing.expect_value(t, req[0], u8(0))
	testing.expect_value(t, req[3], u8(1))
	testing.expect_value(t, req[4], SSH_AGENTC_REQUEST_IDENTITIES)
	// identities answer
	body_buf: [512]u8 = {}
	bw: Wire_Writer
	writer_init(&bw, body_buf[:])
	_ = writer_u8(&bw, SSH_AGENT_IDENTITIES_ANSWER)
	_ = writer_u32(&bw, 2)
	_ = writer_string_str(&bw, "blob-one")
	_ = writer_string_str(&bw, "comment one")
	_ = writer_string_str(&bw, "blob-two")
	_ = writer_string_str(&bw, "")
	body_len := writer_len(&bw)
	ans_buf: [520]u8 = {}
	aw: Wire_Writer
	writer_init(&aw, ans_buf[:])
	_ = writer_u32(&aw, u32(body_len))
	_ = writer_bytes(&aw, body_buf[:body_len])
	identities: Agent_Identities
	ierr := agent_parse_identities_answer(ans_buf[:writer_len(&aw)], &identities)
	testing.expect_value(t, ierr, Error.None)
	testing.expect_value(t, identities.count, 2)
	testing.expect(t, bytes_same(identities.identities[0].key_blob, transmute([]u8)string("blob-one")))
	testing.expect(t, bytes_same(identities.identities[0].comment, transmute([]u8)string("comment one")))
	testing.expect(t, bytes_same(identities.identities[1].key_blob, transmute([]u8)string("blob-two")))
	// agent failure answer
	fail_msg: [5]u8 = {0, 0, 0, 1, SSH_AGENT_FAILURE}
	testing.expect_value(t, agent_parse_identities_answer(fail_msg[:], &identities), Error.Agent_Error)
	// sign request
	blob_bytes := transmute([]u8)string("public-key-blob")
	sign_data := transmute([]u8)string("payload-to-sign")
	req2: [128]u8 = {}
	sn, serr := agent_write_sign_request(req2[:], blob_bytes, sign_data, SSH_AGENT_RSA_SHA2_512)
	testing.expect_value(t, serr, Error.None)
	testing.expect(t, sn > 20)
	sr: Wire_Reader
	reader_init(&sr, req2[:sn])
	mlen, mlerr := reader_u32(&sr)
	testing.expect_value(t, mlerr, Error.None)
	testing.expect_value(t, int(mlen), sn - 4)
	mt, mterr := reader_u8(&sr)
	testing.expect_value(t, mterr, Error.None)
	testing.expect_value(t, mt, SSH_AGENTC_SIGN_REQUEST)
	kb, kberr := reader_string(&sr)
	testing.expect_value(t, kberr, Error.None)
	testing.expect(t, bytes_same(kb, blob_bytes))
	dt, dterr := reader_string(&sr)
	testing.expect_value(t, dterr, Error.None)
	testing.expect(t, bytes_same(dt, sign_data))
	fl, flerr := reader_u32(&sr)
	testing.expect_value(t, flerr, Error.None)
	testing.expect_value(t, fl, SSH_AGENT_RSA_SHA2_512)
	testing.expect_value(t, reader_expect_end(&sr), Error.None)
	// sign response
	sb: [256]u8 = {}
	sw: Wire_Writer
	writer_init(&sw, sb[:])
	_ = writer_u8(&sw, SSH_AGENT_SIGN_RESPONSE)
	_ = writer_string_str(&sw, "sig-blob")
	sl := writer_len(&sw)
	msg_buf: [264]u8 = {}
	mw: Wire_Writer
	writer_init(&mw, msg_buf[:])
	_ = writer_u32(&mw, u32(sl))
	_ = writer_bytes(&mw, sb[:sl])
	sig, sig_err := agent_parse_sign_response(msg_buf[:writer_len(&mw)])
	testing.expect_value(t, sig_err, Error.None)
	testing.expect(t, bytes_same(sig, transmute([]u8)string("sig-blob")))
	_, fail_sig_err := agent_parse_sign_response(fail_msg[:])
	testing.expect_value(t, fail_sig_err, Error.Agent_Error)
}

@(test)
test_fuzz_corrupt_auth_channel_agent :: proc(t: ^testing.T) {
	host, herr := parse_key_vec(PEM_ED_NONE, "")
	testing.expect_value(t, herr, Error.None)
	defer private_key_destroy(&host)
	state: u64 = 0x9e3779b97f4a7c15
	payload: [512]u8 = {}
	tr: Transport
	scfg := Transport_Config{role = .Server, ident = DEFAULT_IDENT, host_key = &host, max_packet_size = 35000}
	testing.expect_value(t, transport_init(&tr, scfg), Error.None)
	defer transport_reset(&tr)
	out: [8192]u8 = {}
	_, _ = transport_start(&tr, out[:])
	ctx := mem_auth_ctx("alice", "secret", nil)
	cb := Server_Auth_Callbacks{
		user_data       = &ctx,
		check_password  = test_check_password,
		check_pubkey    = test_check_pubkey,
		kbd_interactive = test_kbd_cb,
	}
	sa: Server_Auth
	testing.expect_value(t, server_auth_init(&sa, cb), Error.None)
	// Prime the server auth state past the service request.
	w: Wire_Writer
	writer_init(&w, payload[:])
	_ = writer_u8(&w, SSH_MSG_SERVICE_REQUEST)
	_ = writer_string_str(&w, AUTH_SERVICE_USERAUTH)
	sn, serr := server_auth_handle_packet(&sa, &tr, SSH_MSG_SERVICE_REQUEST, payload[1:writer_len(&w)], out[:])
	testing.expect_value(t, serr, Error.None)
	testing.expect(t, sn > 0)
	methods := []string{"none", "password", "publickey", "keyboard-interactive", "bogus"}
	for iter in 0 ..< 250 {
		n := int(test_rand_next(&state) % u64(len(payload)))
		for i in 0 ..< n {
			payload[i] = u8(test_rand_next(&state))
		}
		mt := u8(test_rand_next(&state) & 0xff)
		_, _ = server_auth_handle_packet(&sa, &tr, mt, payload[:n], out[:])
		reply: Auth_Reply
		_ = auth_parse_reply(mt, payload[:n], &reply)
		if iter % 2 == 0 {
			w2: Wire_Writer
			writer_init(&w2, payload[:])
			_ = writer_string_str(&w2, "alice")
			_ = writer_string_str(&w2, AUTH_SERVICE_CONNECTION)
			_ = writer_string_str(&w2, methods[iter % len(methods)])
			base := writer_len(&w2)
			extra := int(test_rand_next(&state) % u64(64))
			for i in 0 ..< extra {
				if base + i < len(payload) {
					payload[base + i] = u8(test_rand_next(&state))
				}
			}
			end := min(len(payload), base + extra)
			_, _ = server_auth_handle_packet(&sa, &tr, SSH_MSG_USERAUTH_REQUEST, payload[:end], out[:])
		}
	}
	// Channel manager parser fuzzing on a live open session.
	cp := new(Mem_Peer)
	sp := new(Mem_Peer)
	defer free(cp)
	defer free(sp)
	testing.expect(t, mem_authenticated_pair(t, cp, sp, &host, channel_default_config()))
	defer mem_cleanup_pair(cp, sp)
	_, _, opened := mem_open_session_pair(cp, sp)
	testing.expect(t, opened)
	for _ in 0 ..< 350 {
		n := int(test_rand_next(&state) % 128)
		for i in 0 ..< n {
			payload[i] = u8(test_rand_next(&state))
		}
		mt := u8(int(SSH_MSG_CHANNEL_OPEN) + int(test_rand_next(&state) % 11))
		_, _ = channel_handle_packet(&sp.ch, mt, payload[:n])
		afcp: Channel_Manager
		if channel_manager_init(&afcp, channel_default_config(), context.allocator) == .None {
			_, _ = channel_handle_packet(&afcp, u8(test_rand_next(&state) & 0xff), payload[:n])
			channel_manager_destroy(&afcp)
		}
	}
	// Agent parsers on corrupt frames.
	identities: Agent_Identities
	for _ in 0 ..< 120 {
		n := int(test_rand_next(&state) % 64)
		for i in 0 ..< n {
			payload[i] = u8(test_rand_next(&state))
		}
		_ = agent_parse_identities_answer(payload[:n], &identities)
		_, _ = agent_parse_sign_response(payload[:n])
	}
}
