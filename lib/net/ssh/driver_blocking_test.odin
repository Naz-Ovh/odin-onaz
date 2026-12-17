// Phase 2 loopback TCP tests for the blocking net/ssh driver (core:net).
package ssh

import "core:net"
import "core:testing"
import "core:thread"

@(private)
Blocking_Server_Ctx :: struct {
	listen:      net.TCP_Socket,
	host:        ^Private_Key,
	auth_ctx:    Test_Auth_Ctx,
	command:     string,
	failed:      bool,
	saw_command: bool,
}

@(private)
blk_flush :: proc(c: ^Conn, n: int, err: Error) -> bool {
	if err != .None {
		return false
	}
	if n == 0 {
		return true
	}
	return conn_flush(c, c.send_buf[:n]) == .None
}

@(private)
blk_server_auth :: proc(conn: ^Conn, ctx: ^Blocking_Server_Ctx) -> bool {
	cb := Server_Auth_Callbacks{
		user_data       = &ctx.auth_ctx,
		allow_none      = false,
		check_password  = test_check_password,
		check_pubkey    = test_check_pubkey,
		kbd_interactive = test_kbd_cb,
	}
	sa: Server_Auth
	if server_auth_init(&sa, cb) != .None {
		return false
	}
	for _ in 0 ..< 100 {
		if sa.state == .Authenticated {
			return true
		}
		ev, eerr := conn_next_event(conn)
		if eerr != .None {
			return false
		}
		#partial switch ev.kind {
		case .Packet:
			n, herr := server_auth_handle_packet(&sa, &conn.t, ev.msg_type, ev.payload, conn.send_buf[:])
			if !blk_flush(conn, n, herr) {
				return false
			}
		case .Disconnect:
			return false
		}
	}
	return false
}

@(private)
blk_send_reply :: proc(conn: ^Conn, ev: Channel_Event) -> bool {
	if !ev.want_reply {
		return true
	}
	n, err := channel_reply_request(&conn.channels, &conn.t, conn.send_buf[:], ev.handle, true)
	return blk_flush(conn, n, err)
}

@(private)
blk_send_exec_output :: proc(conn: ^Conn, ev: Channel_Event, ctx: ^Blocking_Server_Ctx) -> bool {
	rr: Wire_Reader
	reader_init(&rr, ev.request_data)
	cmd, cerr := reader_string(&rr)
	if cerr != .None || string(cmd) != ctx.command {
		return false
	}
	ctx.saw_command = true
	if !blk_send_reply(conn, ev) {
		return false
	}
	out_data := transmute([]u8)string("hello stdout")
	n, werr := channel_send_data(&conn.channels, &conn.t, conn.send_buf[:], ev.handle, out_data)
	if !blk_flush(conn, n, werr) {
		return false
	}
	err_data := transmute([]u8)string("hello stderr")
	n2, werr2 := channel_send_ext_data(&conn.channels, &conn.t, conn.send_buf[:], ev.handle, SSH_EXTENDED_DATA_STDERR, err_data)
	if !blk_flush(conn, n2, werr2) {
		return false
	}
	n3, werr3 := channel_send_exit_status(&conn.channels, &conn.t, conn.send_buf[:], ev.handle, 7)
	if !blk_flush(conn, n3, werr3) {
		return false
	}
	n4, werr4 := channel_send_eof(&conn.channels, &conn.t, conn.send_buf[:], ev.handle)
	if !blk_flush(conn, n4, werr4) {
		return false
	}
	n5, werr5 := channel_send_close(&conn.channels, &conn.t, conn.send_buf[:], ev.handle)
	return blk_flush(conn, n5, werr5)
}

@(private)
blk_server_channel :: proc(conn: ^Conn, ctx: ^Blocking_Server_Ctx) -> bool {
	for _ in 0 ..< 100 {
		ev, eerr := conn_next_event(conn)
		if eerr != .None {
			return false
		}
		#partial switch ev.kind {
		case .Packet:
			if ev.msg_type < SSH_MSG_CHANNEL_OPEN || ev.msg_type > SSH_MSG_CHANNEL_FAILURE {
				continue
			}
			cev, cerr := channel_handle_packet(&conn.channels, ev.msg_type, ev.payload)
			if cerr != .None {
				return false
			}
			#partial switch cev.kind {
			case .Open_Request:
				n, aerr := channel_accept_open(&conn.channels, &conn.t, conn.send_buf[:], cev.handle)
				if !blk_flush(conn, n, aerr) {
					return false
				}
			case .Request:
				if string(cev.request_type) == "exec" {
					return blk_send_exec_output(conn, cev, ctx)
				}
				if cev.want_reply {
					n, rerr := channel_reply_request(&conn.channels, &conn.t, conn.send_buf[:], cev.handle, false)
					if !blk_flush(conn, n, rerr) {
						return false
					}
				}
			}
		case .Disconnect:
			return false
		}
	}
	return false
}

@(private)
blk_server_thread :: proc(data: rawptr) {
	ctx := cast(^Blocking_Server_Ctx)data
	cfg := Transport_Config{role = .Server, host_key = ctx.host, max_packet_size = 35000}
	conn, err := accept_tcp(ctx.listen, cfg)
	if err != .None {
		ctx.failed = true
		return
	}
	defer conn_close(conn)
	if !blk_server_auth(conn, ctx) {
		ctx.failed = true
		return
	}
	if !blk_server_channel(conn, ctx) {
		ctx.failed = true
	}
}

@(private)
expect_run_case :: proc(
	t: ^testing.T,
	host: ^Private_Key,
	auth_ctx: Test_Auth_Ctx,
	auth: Client_Auth,
	command: string,
) {
	listen, lerr := net.listen_tcp(net.Endpoint{address = net.IP4_Address{127, 0, 0, 1}, port = 0})
	testing.expect(t, lerr == nil, "listen failed")
	defer net.close(listen)
	ep, eperr := net.bound_endpoint(listen)
	testing.expect(t, eperr == nil, "bound_endpoint failed")
	ctx := Blocking_Server_Ctx{
		listen   = listen,
		host     = host,
		auth_ctx = auth_ctx,
		command  = command,
	}
	// A nil verifier must be rejected before any connection is made.
	_, reject_err := run(ep, auth_ctx.user, auth, nil, command)
	testing.expect_value(t, reject_err, Error.Host_Key_Rejected)
	th := thread.create_and_start_with_data(rawptr(&ctx), blk_server_thread)
	res, rerr := run(ep, auth_ctx.user, auth, accept_any_host, command, context.allocator)
	thread.join(th)
	thread.destroy(th)
	testing.expect_value(t, rerr, Error.None)
	testing.expect_value(t, ctx.failed, false)
	testing.expect(t, ctx.saw_command)
	testing.expect(t, bytes_same(res.stdout, transmute([]u8)string("hello stdout")))
	testing.expect(t, bytes_same(res.stderr, transmute([]u8)string("hello stderr")))
	testing.expect(t, res.has_exit_status)
	testing.expect_value(t, res.exit_status, u32(7))
	delete(res.stdout, context.allocator)
	delete(res.stderr, context.allocator)
}

@(test)
test_blocking_driver_run_loopback :: proc(t: ^testing.T) {
	host, herr := parse_key_vec(PEM_ED_NONE, "")
	testing.expect_value(t, herr, Error.None)
	defer private_key_destroy(&host)
	client_key, kerr := parse_key_vec(PEM_EC_NONE, "")
	testing.expect_value(t, kerr, Error.None)
	defer private_key_destroy(&client_key)
	pub, perr := private_key_public(&client_key)
	testing.expect_value(t, perr, Error.None)
	pw_ctx := mem_auth_ctx("alice", "secret", nil)
	expect_run_case(
		t,
		&host,
		pw_ctx,
		Client_Auth{kind = .Password, password = "secret"},
		"echo password",
	)
	pk_ctx := mem_auth_ctx("alice", "", &pub)
	expect_run_case(
		t,
		&host,
		pk_ctx,
		Client_Auth{kind = .Public_Key, private_key = &client_key},
		"echo pubkey",
	)
}
