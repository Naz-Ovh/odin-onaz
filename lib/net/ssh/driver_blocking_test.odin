// Phase 2 loopback TCP tests for the blocking net/ssh driver (core:net).
package ssh

import "core:mem"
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


@(test)
test_conn_compact_preserves_remaining_bytes :: proc(t: ^testing.T) {
	buf := make([]u8, 16)
	defer delete(buf)
	c: Conn
	c.recv_buf = buf
	cases := [5][3]int{
		{16, 0, 16},
		{16, 5, 11},
		{16, 15, 1},
		{16, 16, 0},
		{10, 20, 0},
	}
	for tc in cases {
		for i in 0 ..< 16 {
			buf[i] = u8('a' + i)
		}
		c.recv_len = tc[0]
		c.recv_consumed = tc[1]
		conn_compact(&c)
		testing.expect_value(t, c.recv_len, tc[2])
		testing.expect_value(t, c.recv_consumed, 0)
		for i in 0 ..< tc[2] {
			testing.expect_value(t, buf[i], u8('a' + tc[1] + i))
		}
	}
}

@(test)
test_capture_take_buffer_ownership_and_shrink :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	allocator := mem.tracking_allocator(&track)

	// Empty buffer frees its reserved storage.
	empty := make([dynamic]u8, 0, 1024, allocator)
	out0, ok0 := capture_take_buffer(&empty, allocator)
	testing.expect(t, ok0 && len(out0) == 0 && len(empty) == 0 && cap(empty) == 0, "empty transfer")

	// Shrink grown capacity to exact length, transfer storage, then free via slice.
	grown := make([dynamic]u8, 0, 64, allocator)
	for i in 0 ..< 100 {
		append(&grown, u8(i))
	}
	testing.expect(t, cap(grown) > len(grown), "grown cap larger than len")
	out, ok := capture_take_buffer(&grown, allocator)
	testing.expect(t, ok, "grown transfer")
	testing.expect_value(t, len(out), 100)
	testing.expect_value(t, track.current_memory_allocated, i64(100))
	testing.expect(t, len(grown) == 0 && cap(grown) == 0, "dynamic detached")
	for i in 0 ..< 100 {
		testing.expect_value(t, out[i], u8(i))
	}
	delete(out, allocator)

	// Exact capacity transfers without a copy allocation.
	exact := make([dynamic]u8, 8, allocator)
	for i in 0 ..< 8 {
		exact[i] = u8(7 - i)
	}
	out2, ok2 := capture_take_buffer(&exact, allocator)
	testing.expect(t, ok2 && len(out2) == 8, "exact transfer")
	testing.expect_value(t, track.current_memory_allocated, i64(8))
	for i in 0 ..< 8 {
		testing.expect_value(t, out2[i], u8(7 - i))
	}
	delete(out2, allocator)

	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
}

@(private)
Fail_Capture_Allocator :: struct {
	backing:          mem.Allocator,
	fail_alloc:       bool,
	fail_resize:      bool,
	alloc_failures:   int,
	resize_failures:  int,
}

@(private)
fail_capture_alloc_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]byte, mem.Allocator_Error) {
	state := cast(^Fail_Capture_Allocator)data
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed:
		if state.fail_alloc {
			state.alloc_failures += 1
			return nil, .Out_Of_Memory
		}
	case .Resize, .Resize_Non_Zeroed:
		if state.fail_resize {
			state.resize_failures += 1
			return nil, .Out_Of_Memory
		}
	}
	return state.backing.procedure(state.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

@(test)
test_capture_allocation_failure_cleanup :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	state := Fail_Capture_Allocator{backing = mem.tracking_allocator(&track)}
	allocator := mem.Allocator{data = &state, procedure = fail_capture_alloc_proc}

	// Initial stdout reservation failure returns OOM before touching the connection.
	state.fail_alloc = true
	zero: Conn
	res, rerr := conn_capture_run(&zero, 0, allocator)
	testing.expect_value(t, rerr, Error.Out_Of_Memory)
	testing.expect(t, len(res.stdout) == 0 && len(res.stderr) == 0, "no partial result on initial make failure")
	testing.expect(t, state.alloc_failures > 0, "initial capture make failure injected")
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	state.fail_alloc = false

	// Lazy buffer initialization failure leaves no storage or leak.
	buf: [dynamic]u8
	state.fail_alloc = true
	chunk := [8]u8{'a', 'b', 'c', 'd', 'e', 'f', 'g', 'h'}
	aerr := capture_append(&buf, chunk[:4], 4, allocator)
	testing.expect_value(t, aerr, Error.Out_Of_Memory)
	testing.expect(t, len(buf) == 0 && cap(buf) == 0, "failed lazy make leaves empty buffer")
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	state.fail_alloc = false

	// Append growth failure is reported, never a silent truncated capture.
	testing.expect_value(t, capture_append(&buf, chunk[:4], 4, allocator), Error.None)
	testing.expect_value(t, len(buf), 4)
	state.fail_resize = true
	aerr = capture_append(&buf, chunk[:], 4, allocator)
	testing.expect_value(t, aerr, Error.Out_Of_Memory)
	testing.expect(t, state.resize_failures > 0, "append growth failure injected")
	delete(buf)
	buf = {}
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	state.fail_resize = false

	// capture_take_buffer fallback make failure frees the source buffer.
	grow_buf: [dynamic]u8
	testing.expect_value(t, capture_append(&grow_buf, chunk[:4], 4, allocator), Error.None)
	testing.expect_value(t, capture_append(&grow_buf, chunk[:4], 4, allocator), Error.None)
	testing.expect(t, cap(grow_buf) > len(grow_buf), "buffer has spare capacity")
	state.fail_resize = true
	state.fail_alloc = true
	out, ok := capture_take_buffer(&grow_buf, allocator)
	testing.expect(t, !ok && len(out) == 0, "fallback make failure rejected")
	testing.expect(t, len(grow_buf) == 0 && cap(grow_buf) == 0, "failed transfer releases source")
	testing.expect(t, state.alloc_failures > 0 && state.resize_failures > 0, "fallback allocation failure injected")
	testing.expect_value(t, track.current_memory_allocated, i64(0))

	// Resize failure with a working allocator falls back to exact copy.
	state.fail_resize = false
	state.fail_alloc = false
	copy_buf: [dynamic]u8
	testing.expect_value(t, capture_append(&copy_buf, chunk[:4], 4, allocator), Error.None)
	testing.expect_value(t, capture_append(&copy_buf, chunk[4:], 4, allocator), Error.None)
	state.fail_resize = true
	copied, cok := capture_take_buffer(&copy_buf, allocator)
	testing.expect(t, cok && len(copied) == 8, "copy fallback succeeds")
	for i in 0 ..< 8 {
		testing.expect_value(t, copied[i], chunk[i])
	}
	testing.expect_value(t, track.current_memory_allocated, i64(8))
	delete(copied, allocator)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
}
