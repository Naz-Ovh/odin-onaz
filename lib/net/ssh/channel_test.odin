// Phase 2 channel request, forwarding and data-flow tests for net/ssh.
package ssh

import "core:testing"

@(private)
chan_transfer_event :: proc(src, dst: ^Mem_Peer, n: int, werr: Error) -> (ev: Channel_Event, ok: bool) {
	if !mem_flush(src, dst, n, werr) {
		return ev, false
	}
	mt, payload, perr := mem_next_packet(dst, src)
	if perr != .None {
		return ev, false
	}
	cev, cerr := channel_handle_packet(&dst.ch, mt, payload)
	return cev, cerr == .None
}

@(test)
test_channel_exec_subsystem_env :: proc(t: ^testing.T) {
	host, herr := parse_key_vec(PEM_ED_NONE, "")
	testing.expect_value(t, herr, Error.None)
	defer private_key_destroy(&host)
	cp := new(Mem_Peer)
	sp := new(Mem_Peer)
	defer free(cp)
	defer free(sp)
	testing.expect(t, mem_authenticated_pair(t, cp, sp, &host, channel_default_config()))
	defer mem_cleanup_pair(cp, sp)
	h1, s1, ok1 := mem_open_session_pair(cp, sp)
	testing.expect(t, ok1)
	h2, s2, ok2 := mem_open_session_pair(cp, sp)
	testing.expect(t, ok2)
	// exec with success reply
	n, werr := channel_send_exec(&cp.ch, &cp.t, cp.out[:], h1, "uname -a", true)
	ev, ok := chan_transfer_event(cp, sp, n, werr)
	testing.expect(t, ok)
	testing.expect_value(t, ev.kind, Channel_Event_Kind.Request)
	testing.expect_value(t, ev.handle, s1)
	testing.expect_value(t, string(ev.request_type), "exec")
	testing.expect(t, ev.want_reply)
	rr: Wire_Reader
	reader_init(&rr, ev.request_data)
	cmd, cerr := reader_string(&rr)
	testing.expect_value(t, cerr, Error.None)
	testing.expect_value(t, string(cmd), "uname -a")
	testing.expect_value(t, reader_expect_end(&rr), Error.None)
	rn, rerr := channel_reply_request(&sp.ch, &sp.t, sp.out[:], ev.handle, true)
	cev, cok := chan_transfer_event(sp, cp, rn, rerr)
	testing.expect(t, cok)
	testing.expect_value(t, cev.kind, Channel_Event_Kind.Request_Success)
	testing.expect_value(t, cev.handle, h1)
	// subsystem with success reply
	n2, werr2 := channel_send_subsystem(&cp.ch, &cp.t, cp.out[:], h2, "sftp", true)
	ev2, ok2r := chan_transfer_event(cp, sp, n2, werr2)
	testing.expect(t, ok2r)
	testing.expect_value(t, ev2.kind, Channel_Event_Kind.Request)
	testing.expect_value(t, ev2.handle, s2)
	testing.expect_value(t, string(ev2.request_type), "subsystem")
	rr2: Wire_Reader
	reader_init(&rr2, ev2.request_data)
	sub, suberr := reader_string(&rr2)
	testing.expect_value(t, suberr, Error.None)
	testing.expect_value(t, string(sub), "sftp")
	rn2, rerr2 := channel_reply_request(&sp.ch, &sp.t, sp.out[:], ev2.handle, true)
	cev2, cok2 := chan_transfer_event(sp, cp, rn2, rerr2)
	testing.expect(t, cok2)
	testing.expect_value(t, cev2.kind, Channel_Event_Kind.Request_Success)
	testing.expect_value(t, cev2.handle, h2)
	// env request
	n3, werr3 := channel_send_env(&cp.ch, &cp.t, cp.out[:], h2, "LANG", "C.UTF-8", false)
	ev3, ok3 := chan_transfer_event(cp, sp, n3, werr3)
	testing.expect(t, ok3)
	testing.expect_value(t, string(ev3.request_type), "env")
	testing.expect(t, !ev3.want_reply)
	rr3: Wire_Reader
	reader_init(&rr3, ev3.request_data)
	name, nerr := reader_string(&rr3)
	val, verr := reader_string(&rr3)
	testing.expect_value(t, nerr, Error.None)
	testing.expect_value(t, verr, Error.None)
	testing.expect_value(t, string(name), "LANG")
	testing.expect_value(t, string(val), "C.UTF-8")
	// shell request rejected
	n4, werr4 := channel_send_shell(&cp.ch, &cp.t, cp.out[:], h1, true)
	ev4, ok4 := chan_transfer_event(cp, sp, n4, werr4)
	testing.expect(t, ok4)
	testing.expect_value(t, string(ev4.request_type), "shell")
	rn4, rerr4 := channel_reply_request(&sp.ch, &sp.t, sp.out[:], ev4.handle, false)
	cev4, cok4 := chan_transfer_event(sp, cp, rn4, rerr4)
	testing.expect(t, cok4)
	testing.expect_value(t, cev4.kind, Channel_Event_Kind.Request_Failure)
	testing.expect_value(t, cev4.handle, h1)
}

@(test)
test_channel_pty_signal_data_exit_close :: proc(t: ^testing.T) {
	host, herr := parse_key_vec(PEM_ED_NONE, "")
	testing.expect_value(t, herr, Error.None)
	defer private_key_destroy(&host)
	cp := new(Mem_Peer)
	sp := new(Mem_Peer)
	defer free(cp)
	defer free(sp)
	testing.expect(t, mem_authenticated_pair(t, cp, sp, &host, channel_default_config()))
	defer mem_cleanup_pair(cp, sp)
	h, s, opened := mem_open_session_pair(cp, sp)
	testing.expect(t, opened)
	n, werr := channel_send_pty(&cp.ch, &cp.t, cp.out[:], h, "xterm", 80, 24, 0, 0, nil, false)
	ev, ok := chan_transfer_event(cp, sp, n, werr)
	testing.expect(t, ok)
	testing.expect_value(t, string(ev.request_type), "pty-req")
	rr: Wire_Reader
	reader_init(&rr, ev.request_data)
	term, terr := reader_string(&rr)
	cols, cerr := reader_u32(&rr)
	rows, rerr := reader_u32(&rr)
	pxw, pwerr := reader_u32(&rr)
	pxh, pherr := reader_u32(&rr)
	modes, merr := reader_string(&rr)
	testing.expect_value(t, terr, Error.None)
	testing.expect_value(t, cerr, Error.None)
	testing.expect_value(t, rerr, Error.None)
	testing.expect_value(t, pwerr, Error.None)
	testing.expect_value(t, pherr, Error.None)
	testing.expect_value(t, merr, Error.None)
	testing.expect_value(t, string(term), "xterm")
	testing.expect_value(t, cols, u32(80))
	testing.expect_value(t, rows, u32(24))
	testing.expect_value(t, pxw, u32(0))
	testing.expect_value(t, pxh, u32(0))
	testing.expect_value(t, len(modes), 1)
	testing.expect_value(t, modes[0], u8(0))
	n2, werr2 := channel_send_signal(&cp.ch, &cp.t, cp.out[:], h, "TERM")
	ev2, ok2 := chan_transfer_event(cp, sp, n2, werr2)
	testing.expect(t, ok2)
	testing.expect_value(t, string(ev2.request_type), "signal")
	rr2: Wire_Reader
	reader_init(&rr2, ev2.request_data)
	sig, sigerr := reader_string(&rr2)
	testing.expect_value(t, sigerr, Error.None)
	testing.expect_value(t, string(sig), "TERM")
	n3, werr3 := channel_send_eow(&cp.ch, &cp.t, cp.out[:], h)
	ev3, ok3 := chan_transfer_event(cp, sp, n3, werr3)
	testing.expect(t, ok3)
	testing.expect_value(t, string(ev3.request_type), "eow@openssh.com")
	// server -> client stdout, stderr, EOF, exit-status, close
	out_seg := transmute([]u8)string("hello out")
	n4, werr4 := channel_send_data(&sp.ch, &sp.t, sp.out[:], s, out_seg)
	dev, dok := chan_transfer_event(sp, cp, n4, werr4)
	testing.expect(t, dok)
	testing.expect_value(t, dev.kind, Channel_Event_Kind.Data)
	testing.expect_value(t, dev.handle, h)
	testing.expect(t, bytes_same(dev.data, out_seg))
	err_seg := transmute([]u8)string("err!")
	n5, werr5 := channel_send_ext_data(&sp.ch, &sp.t, sp.out[:], s, SSH_EXTENDED_DATA_STDERR, err_seg)
	eev, eok := chan_transfer_event(sp, cp, n5, werr5)
	testing.expect(t, eok)
	testing.expect_value(t, eev.kind, Channel_Event_Kind.Extended_Data)
	testing.expect_value(t, eev.ext_type, SSH_EXTENDED_DATA_STDERR)
	testing.expect(t, bytes_same(eev.data, err_seg))
	n6, werr6 := channel_send_eof(&sp.ch, &sp.t, sp.out[:], s)
	eof_ev, eof_ok := chan_transfer_event(sp, cp, n6, werr6)
	testing.expect(t, eof_ok)
	testing.expect_value(t, eof_ev.kind, Channel_Event_Kind.EOF)
	n7, werr7 := channel_send_exit_status(&sp.ch, &sp.t, sp.out[:], s, 42)
	xev, xok := chan_transfer_event(sp, cp, n7, werr7)
	testing.expect(t, xok)
	testing.expect_value(t, xev.kind, Channel_Event_Kind.Request)
	testing.expect_value(t, string(xev.request_type), "exit-status")
	testing.expect(t, xev.has_exit_status)
	testing.expect_value(t, xev.exit_status, u32(42))
	n8, werr8 := channel_send_close(&sp.ch, &sp.t, sp.out[:], s)
	cev, cok := chan_transfer_event(sp, cp, n8, werr8)
	testing.expect(t, cok)
	testing.expect_value(t, cev.kind, Channel_Event_Kind.Close)
	testing.expect_value(t, cev.handle, h)
	n9, werr9 := channel_send_close(&cp.ch, &cp.t, cp.out[:], h)
	sev, sok := chan_transfer_event(cp, sp, n9, werr9)
	testing.expect(t, sok)
	testing.expect_value(t, sev.kind, Channel_Event_Kind.Close)
	testing.expect_value(t, sev.handle, s)
	_, gone_err := channel_get_info(&sp.ch, s)
	testing.expect_value(t, gone_err, Error.Channel_Closed)
}

@(private)
chan_open_direct_tcpip_pair :: proc(cp, sp: ^Mem_Peer) -> (client_h: Channel_Handle, server_h: Channel_Handle, ev: Channel_Event, ok: bool) {
	h, n, oerr := channel_open_direct_tcpip(&cp.ch, &cp.t, cp.out[:], "example.com", 22, "127.0.0.1", 5555)
	if !mem_flush(cp, sp, n, oerr) {
		return 0, 0, ev, false
	}
	mt, payload, perr := mem_next_packet(sp, cp)
	if perr != .None || mt != SSH_MSG_CHANNEL_OPEN {
		return 0, 0, ev, false
	}
	cev, herr := channel_handle_packet(&sp.ch, mt, payload)
	if herr != .None || cev.kind != .Open_Request {
		return 0, 0, ev, false
	}
	return h, cev.handle, cev, true
}

@(private)
expect_global_tcpip_request :: proc(t: ^testing.T, cp, sp: ^Mem_Peer, cancel: bool, want_addr: string, want_port: u32) {
	n: int
	werr: Error
	if cancel {
		n, werr = global_request_cancel_tcpip_forward(&cp.t, cp.out[:], want_addr, want_port, true)
	} else {
		n, werr = global_request_tcpip_forward(&cp.t, cp.out[:], want_addr, want_port, true)
	}
	testing.expect(t, mem_flush(cp, sp, n, werr))
	mt, payload, perr := mem_next_packet(sp, cp)
	testing.expect_value(t, perr, Error.None)
	testing.expect_value(t, mt, SSH_MSG_GLOBAL_REQUEST)
	r: Wire_Reader
	reader_init(&r, payload)
	req_type, terr := reader_string(&r)
	want_reply, berr := reader_bool(&r)
	got_addr, aerr := reader_string(&r)
	got_port, porterr := reader_u32(&r)
	testing.expect_value(t, terr, Error.None)
	testing.expect_value(t, berr, Error.None)
	testing.expect_value(t, aerr, Error.None)
	testing.expect_value(t, porterr, Error.None)
	testing.expect_value(t, reader_expect_end(&r), Error.None)
	expected_type := "cancel-tcpip-forward" if cancel else "tcpip-forward"
	testing.expect_value(t, string(req_type), expected_type)
	testing.expect(t, want_reply)
	testing.expect_value(t, string(got_addr), want_addr)
	testing.expect_value(t, got_port, want_port)
}

@(test)
test_forwarding_opens_and_global_requests :: proc(t: ^testing.T) {
	host, herr := parse_key_vec(PEM_ED_NONE, "")
	testing.expect_value(t, herr, Error.None)
	defer private_key_destroy(&host)
	cp := new(Mem_Peer)
	sp := new(Mem_Peer)
	defer free(cp)
	defer free(sp)
	testing.expect(t, mem_authenticated_pair(t, cp, sp, &host, channel_default_config()))
	defer mem_cleanup_pair(cp, sp)
	// direct-tcpip open, inspect fields and accept
	h, sh, ev, ok := chan_open_direct_tcpip_pair(cp, sp)
	testing.expect(t, ok)
	testing.expect_value(t, string(ev.open_type), "direct-tcpip")
	testing.expect_value(t, string(ev.open_host), "example.com")
	testing.expect_value(t, ev.open_port, u32(22))
	testing.expect_value(t, string(ev.open_origin_host), "127.0.0.1")
	testing.expect_value(t, ev.open_origin_port, u32(5555))
	sn, serr := channel_accept_open(&sp.ch, &sp.t, sp.out[:], sh)
	cev, cok := chan_transfer_event(sp, cp, sn, serr)
	testing.expect(t, cok)
	testing.expect_value(t, cev.kind, Channel_Event_Kind.Open_Confirm)
	testing.expect_value(t, cev.handle, h)
	// direct-streamlocal open then reject
	_, n, werr := channel_open_direct_streamlocal(&cp.ch, &cp.t, cp.out[:], "/tmp/onaz.sock")
	testing.expect(t, mem_flush(cp, sp, n, werr))
	mt, payload, perr := mem_next_packet(sp, cp)
	testing.expect_value(t, perr, Error.None)
	sev, sherr := channel_handle_packet(&sp.ch, mt, payload)
	testing.expect_value(t, sherr, Error.None)
	testing.expect_value(t, sev.kind, Channel_Event_Kind.Open_Request)
	testing.expect_value(t, string(sev.open_type), "direct-streamlocal@openssh.com")
	testing.expect_value(t, string(sev.open_socket_path), "/tmp/onaz.sock")
	rn, rerr := channel_reject_open(&sp.ch, &sp.t, sp.out[:], sev.handle, SSH_OPEN_CONNECT_FAILED, "refused")
	rev, rok := chan_transfer_event(sp, cp, rn, rerr)
	testing.expect(t, rok)
	testing.expect_value(t, rev.kind, Channel_Event_Kind.Open_Failure)
	testing.expect_value(t, rev.reason, SSH_OPEN_CONNECT_FAILED)
	testing.expect_value(t, string(rev.description), "refused")
	_, gone := channel_get_info(&cp.ch, rev.handle)
	testing.expect_value(t, gone, Error.Channel_Closed)
	// global tcpip forward + cancel
	expect_global_tcpip_request(t, cp, sp, false, "0.0.0.0", 2222)
	expect_global_tcpip_request(t, cp, sp, true, "0.0.0.0", 2222)
}
