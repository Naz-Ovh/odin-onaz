// Async net/loop client/server peer driver tests: TCP and AF_UNIX loopback,
// password and pubkey auth, multiplexed echo, window refill, SO_REUSEPORT
// multi-loop serving and leak-checked teardown.
package ssh

import "core:mem"
import "core:net"
import "core:os"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import nloop "onaz:net/loop"

@(private)
Client_State :: struct {
	kex:            int,
	auth:           int,
	errors:         int,
	disconnects:    int,
	closed:         int,
	authenticated:  bool,
	last_error:     Error,
	last_disconnect: u32,
	auth_user:      [32]u8,
	auth_user_len:  int,
	open_confirms:  int,
	window_adjusts: int,
	request_success: int,
	channel_closes: int,
	h1:             Channel_Handle,
	h2:             Channel_Handle,
	got1:           [32]u8,
	got1_len:       int,
	got2:           [70000]u8,
	got2_len:       int,
}

@(private)
Server_State :: struct {
	kex:             int,
	auth:            int,
	errors:          int,
	closed:          int,
	accepted:        int,
	open_requests:   int,
	request_events:  int,
	data_events:     int,
	channel_closes:  int,
	authenticated:   bool,
	echo:            bool,
	last_error:      Error,
	auth_user:       [32]u8,
	auth_user_len:   int,
}

@(private)
at_client_kex :: proc(s: ^Async_Session, ud: rawptr) {
	st := cast(^Client_State)ud
	st.kex += 1
}

@(private)
at_client_auth :: proc(s: ^Async_Session, user: string, ud: rawptr) {
	st := cast(^Client_State)ud
	st.auth += 1
	st.authenticated = true
	n := min(len(user), len(st.auth_user))
	copy(st.auth_user[:n], transmute([]u8)user[:n])
	st.auth_user_len = n
}

@(private)
at_client_channel :: proc(s: ^Async_Session, ev: Channel_Event, ud: rawptr) {
	st := cast(^Client_State)ud
	switch ev.kind {
	case .Open_Confirm:
		st.open_confirms += 1
	case .Data, .Extended_Data:
		if ev.handle == st.h1 && ev.handle != 0 {
			n := min(len(ev.data), len(st.got1) - st.got1_len)
			copy(st.got1[st.got1_len:st.got1_len + n], ev.data[:n])
			st.got1_len += n
		} else if ev.handle == st.h2 && ev.handle != 0 {
			n := min(len(ev.data), len(st.got2) - st.got2_len)
			copy(st.got2[st.got2_len:st.got2_len + n], ev.data[:n])
			st.got2_len += n
		}
	case .Window_Adjust:
		st.window_adjusts += 1
	case .Request_Success:
		st.request_success += 1
	case .Close:
		st.channel_closes += 1
	case .None, .Open_Request, .Open_Failure, .EOF, .Request, .Request_Failure:
	}
}

@(private)
at_client_error :: proc(s: ^Async_Session, err: Error, ud: rawptr) {
	st := cast(^Client_State)ud
	st.errors += 1
	st.last_error = err
}

@(private)
at_client_disconnect :: proc(s: ^Async_Session, code: u32, ud: rawptr) {
	st := cast(^Client_State)ud
	st.disconnects += 1
	st.last_disconnect = code
}

@(private)
at_client_close :: proc(s: ^Async_Session, ud: rawptr) {
	(cast(^Client_State)ud).closed += 1
}

@(private)
at_server_kex :: proc(s: ^Async_Session, ud: rawptr) {
	(cast(^Server_State)ud).kex += 1
}

@(private)
at_server_auth :: proc(s: ^Async_Session, user: string, ud: rawptr) {
	st := cast(^Server_State)ud
	st.auth += 1
	st.authenticated = true
	n := min(len(user), len(st.auth_user))
	copy(st.auth_user[:n], transmute([]u8)user[:n])
	st.auth_user_len = n
}

@(private)
at_server_channel :: proc(s: ^Async_Session, ev: Channel_Event, ud: rawptr) {
	st := cast(^Server_State)ud
	switch ev.kind {
	case .Open_Request:
		st.open_requests += 1
		st.accepted += 1
	case .Request:
		st.request_events += 1
	case .Data, .Extended_Data:
		st.data_events += 1
		if st.echo && len(ev.data) > 0 {
			_ = async_session_send_channel_data(s, ev.handle, ev.data)
		}
	case .Close:
		st.channel_closes += 1
	case .None, .Open_Confirm, .Open_Failure, .Window_Adjust, .EOF,
	     .Request_Success, .Request_Failure:
	}
}

@(private)
at_server_error :: proc(s: ^Async_Session, err: Error, ud: rawptr) {
	st := cast(^Server_State)ud
	st.errors += 1
	st.last_error = err
}

@(private)
at_server_disconnect :: proc(s: ^Async_Session, code: u32, ud: rawptr) {}

@(private)
at_server_close :: proc(s: ^Async_Session, ud: rawptr) {
	(cast(^Server_State)ud).closed += 1
}

@(private)
at_client_callbacks :: proc(st: ^Client_State) -> Async_Callbacks {
	return Async_Callbacks{
		on_kex_complete = at_client_kex,
		on_authenticated = at_client_auth,
		on_channel_event = at_client_channel,
		on_disconnect = at_client_disconnect,
		on_error = at_client_error,
		on_close = at_client_close,
		user_data = st,
	}
}

@(private)
at_server_callbacks :: proc(st: ^Server_State) -> Async_Callbacks {
	return Async_Callbacks{
		on_kex_complete = at_server_kex,
		on_authenticated = at_server_auth,
		on_channel_event = at_server_channel,
		on_disconnect = at_server_disconnect,
		on_error = at_server_error,
		on_close = at_server_close,
		user_data = st,
	}
}

@(private)
at_loop_setup :: proc(t: ^testing.T, l: ^nloop.Loop, capacity: int) -> mem.Allocator {
	track := new(mem.Tracking_Allocator, context.allocator)
	mem.tracking_allocator_init(track, context.allocator)
	alloc := mem.tracking_allocator(track)
	testing.expect_value(t, nloop.loop_init(l, capacity, 64, alloc), nloop.Error.None)
	return alloc
}

@(private)
at_loop_teardown :: proc(t: ^testing.T, l: ^nloop.Loop, alloc: mem.Allocator) {
	nloop.loop_destroy(l)
	track := cast(^mem.Tracking_Allocator)alloc.data
	testing.expect_value(t, len(track.bad_free_array), 0)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	mem.tracking_allocator_destroy(track)
	free(track, context.allocator)
}

@(private)
at_cond_ge :: proc(ud: rawptr) -> bool {
	c := cast(^At_Cond_Ge)ud
	return c.ptr^ >= c.want
}

@(private)
At_Cond_Ge :: struct {
	ptr:  ^int,
	want: int,
}

@(private)
at_pump_until :: proc(t: ^testing.T, l: ^nloop.Loop, cond: proc(ud: rawptr) -> bool, ud: rawptr, label := "condition") {
	start := time.tick_now()
	for !cond(ud) {
		if time.tick_diff(start, time.tick_now()) >= 5000 * time.Millisecond {
			testing.expectf(t, false, "loop pump timed out: %s", label)
			return
		}
		if err := nloop.loop_run_once(l, 10); err != .None {
			testing.expectf(t, false, "loop_run_once failed: %v", err)
			return
		}
	}
}

@(private)
at_pump_ge :: proc(t: ^testing.T, l: ^nloop.Loop, ptr: ^int, want: int, label := "field") {
	c := At_Cond_Ge{ptr = ptr, want = want}
	at_pump_until(t, l, at_cond_ge, &c, label)
}

@(private)
at_server_auth_cbs :: proc(ctx: ^Test_Auth_Ctx, password, pubkey: bool) -> Server_Auth_Callbacks {
	return Server_Auth_Callbacks{
		user_data      = ctx,
		allow_none     = false,
		check_password = test_check_password if password else nil,
		check_pubkey   = test_check_pubkey if pubkey else nil,
		kbd_interactive = test_kbd_cb,
	}
}

@(private)
at_fill_pattern :: proc(buf: []u8, seed: int) {
	for i in 0 ..< len(buf) {
		buf[i] = u8((i * 17 + seed) & 0xff)
	}
}

@(private)
at_pump_echo_window :: proc(
	t: ^testing.T,
	l: ^nloop.Loop,
	client: ^Async_Session,
	h: Channel_Handle,
	payload: []u8,
	st: ^Client_State,
) -> int {
	start := time.tick_now()
	sent := 0
	for st.got2_len < len(payload) {
		if time.tick_diff(start, time.tick_now()) >= 5000 * time.Millisecond {
			testing.expect(t, false, "window echo timed out")
			return sent
		}
		info, ierr := channel_get_info(&client.channels, h)
		if ierr != .None {
			testing.expect_value(t, ierr, Error.None)
			return sent
		}
		if sent < len(payload) && info.remote_window > 0 && info.remote_max_packet > 0 {
			chunk := min(len(payload) - sent, int(info.remote_window), int(info.remote_max_packet), 4096)
			if chunk > 0 {
				if err := async_session_send_channel_data(client, h, payload[sent:sent + chunk]); err != .None {
					testing.expect_value(t, err, Error.None)
					return sent
				}
				sent += chunk
			}
		}
		if err := nloop.loop_run_once(l, 10); err != .None {
			testing.expect(t, false, "loop_run_once failed")
			return sent
		}
	}
	return sent
}

@(private)
at_run_tcp_password_window_test :: proc(t: ^testing.T) {
	l: nloop.Loop
	alloc := at_loop_setup(t, &l, 64)
	defer at_loop_teardown(t, &l, alloc)
	host, herr := parse_key_vec(PEM_ED_NONE, "")
	testing.expect_value(t, herr, Error.None)
	defer private_key_destroy(&host)
	auth_ctx := mem_auth_ctx("alice", "secret", nil)
	srv_state := Server_State{echo = true}
	srv: Async_Server
	ep := net.Endpoint{address = net.IP4_Loopback, port = 0}
	cb_err := async_server_init(
		&srv,
		&l,
		&host,
		at_server_auth_cbs(&auth_ctx, true, false),
		channel_default_config(),
		at_server_callbacks(&srv_state),
		4,
		alloc,
	)
	testing.expect_value(t, cb_err, Error.None)
	testing.expect_value(t, async_server_listen_tcp(&srv, ep, false), Error.None)
	port, perr := async_server_local_port(&srv)
	testing.expect_value(t, perr, Error.None)
	ep.port = port
	cli_state: Client_State
	client: Async_Session
	cfg := Transport_Config{role = .Client, verify_host_key = accept_any_host}
	testing.expect_value(
		t,
		async_connect_tcp(&client, &l, ep, cfg, channel_default_config(), at_client_callbacks(&cli_state), alloc),
		Error.None,
	)
	at_pump_ge(t, &l, &cli_state.kex, 1, "client kex")
	at_pump_ge(t, &l, &srv_state.kex, 1, "server kex")
	testing.expect(t, cli_state.kex == 1 && srv_state.kex == 1, "kex callbacks")
	testing.expect_value(t, async_session_auth_password(&client, "alice", "secret"), Error.None)
	at_pump_ge(t, &l, &cli_state.auth, 1, "client auth")
	at_pump_ge(t, &l, &srv_state.auth, 1, "server auth")
	testing.expect_value(t, string(cli_state.auth_user[:cli_state.auth_user_len]), "alice")
	testing.expect_value(t, string(srv_state.auth_user[:srv_state.auth_user_len]), "alice")
	h1, e1 := async_session_open_session(&client)
	testing.expect_value(t, e1, Error.None)
	cli_state.h1 = h1
	h2, e2 := async_session_open_session(&client)
	testing.expect_value(t, e2, Error.None)
	cli_state.h2 = h2
	at_pump_ge(t, &l, &cli_state.open_confirms, 2, "open confirms")
	testing.expect_value(t, srv_state.open_requests, 2)
	small := transmute([]u8)string("one")
	testing.expect_value(t, async_session_send_channel_data(&client, h1, small), Error.None)
	testing.expect_value(t, async_session_send_exec(&client, h1, "echo hi"), Error.None)
	at_pump_ge(t, &l, &cli_state.request_success, 1, "exec success")
	at_pump_ge(t, &l, &srv_state.request_events, 1, "server request")
	payload: [65536]u8
	at_fill_pattern(payload[:], 3)
	sent := at_pump_echo_window(t, &l, &client, h2, payload[:], &cli_state)
	testing.expect_value(t, sent, len(payload))
	testing.expect_value(t, cli_state.got1_len, len(small))
	testing.expect(t, bytes_same(cli_state.got1[:cli_state.got1_len], small), "channel 1 echo")
	testing.expect_value(t, cli_state.got2_len, len(payload))
	testing.expect(t, bytes_same(cli_state.got2[:cli_state.got2_len], payload[:]), "channel 2 echo")
	testing.expect(t, cli_state.window_adjusts > 0, "window adjust events")
	async_session_close(&client)
	at_pump_ge(t, &l, &srv_state.closed, 1, "server close")
	testing.expect_value(t, cli_state.closed, 1)
	testing.expect_value(t, srv_state.errors, 0)
	testing.expect_value(t, cli_state.errors, 0)
	async_session_destroy(&client)
	async_server_close(&srv)
	async_server_destroy(&srv)
}

@(test)
test_async_loop_tcp_password_echo_window :: proc(t: ^testing.T) {
	at_run_tcp_password_window_test(t)
}

@(private)
at_run_unix_pubkey_test :: proc(t: ^testing.T) {
	when ODIN_OS == .Windows {
		return
	}
	l: nloop.Loop
	alloc := at_loop_setup(t, &l, 32)
	defer at_loop_teardown(t, &l, alloc)
	host, herr := parse_key_vec(PEM_ED_NONE, "")
	testing.expect_value(t, herr, Error.None)
	defer private_key_destroy(&host)
	client_key, kerr := parse_key_vec(PEM_EC_NONE, "")
	testing.expect_value(t, kerr, Error.None)
	defer private_key_destroy(&client_key)
	pub, perr := private_key_public(&client_key)
	testing.expect_value(t, perr, Error.None)
	auth_ctx := mem_auth_ctx("alice", "", &pub)
	srv_state := Server_State{echo = true}
	srv: Async_Server
	path := "/tmp/onaz-ssh-loop-unix.sock"
	_ = os.remove(path)
	defer _ = os.remove(path)
	cb_err := async_server_init(
		&srv,
		&l,
		&host,
		at_server_auth_cbs(&auth_ctx, false, true),
		channel_default_config(),
		at_server_callbacks(&srv_state),
		4,
		alloc,
	)
	testing.expect_value(t, cb_err, Error.None)
	testing.expect_value(t, async_server_listen_unix(&srv, path), Error.None)
	cli_state: Client_State
	client: Async_Session
	cfg := Transport_Config{role = .Client, verify_host_key = accept_any_host}
	cerr := async_connect_unix(&client, &l, path, cfg, channel_default_config(), at_client_callbacks(&cli_state), alloc)
	testing.expect_value(t, cerr, Error.None)
	at_pump_ge(t, &l, &cli_state.kex, 1, "unix client kex")
	at_pump_ge(t, &l, &srv_state.kex, 1, "unix server kex")
	testing.expect_value(t, async_session_auth_pubkey(&client, "alice", &client_key, ""), Error.None)
	at_pump_ge(t, &l, &cli_state.auth, 1, "unix client auth")
	at_pump_ge(t, &l, &srv_state.auth, 1, "unix server auth")
	h, oerr := async_session_open_session(&client)
	testing.expect_value(t, oerr, Error.None)
	cli_state.h1 = h
	at_pump_ge(t, &l, &cli_state.open_confirms, 1, "unix open confirm")
	msg := transmute([]u8)string("unix-pubkey-echo")
	testing.expect_value(t, async_session_send_channel_data(&client, h, msg), Error.None)
	at_pump_ge(t, &l, &cli_state.got1_len, len(msg), "unix echo data")
	testing.expect(t, bytes_same(cli_state.got1[:cli_state.got1_len], msg), "unix echo bytes")
	testing.expect_value(t, cli_state.errors, 0)
	testing.expect_value(t, srv_state.errors, 0)
	async_session_close(&client)
	at_pump_ge(t, &l, &srv_state.closed, 1, "unix server close")
	async_session_destroy(&client)
	async_server_close(&srv)
	async_server_destroy(&srv)
}

@(test)
test_async_loop_unix_pubkey_echo :: proc(t: ^testing.T) {
	at_run_unix_pubkey_test(t)
}

@(private)
Reuse_Worker :: struct {
	ep:       net.Endpoint,
	host_key: ^Private_Key,
	auth_ctx: ^Test_Auth_Ctx,
	l:        nloop.Loop,
	srv:      Async_Server,
	state:    Server_State,
	ready:    i32,
	stop:     i32,
	done:     i32,
	failed:   i32,
}

@(private)
at_reuse_worker_main :: proc(data: rawptr) {
	w := cast(^Reuse_Worker)data
	defer sync.atomic_store(&w.done, 1)
	if lerr := nloop.loop_init(&w.l, 16, 64, context.allocator); lerr != .None {
		sync.atomic_store(&w.failed, 1)
		sync.atomic_store(&w.ready, 1)
		return
	}
	defer nloop.loop_destroy(&w.l)
	w.state.echo = true
	auth_cbs := at_server_auth_cbs(w.auth_ctx, true, false)
	if ierr := async_server_init(
		&w.srv,
		&w.l,
		w.host_key,
		auth_cbs,
		channel_default_config(),
		at_server_callbacks(&w.state),
		16,
		context.allocator,
	); ierr != .None {
		sync.atomic_store(&w.failed, 1)
		sync.atomic_store(&w.ready, 1)
		return
	}
	if lerr := async_server_listen_tcp(&w.srv, w.ep, true); lerr != .None {
		sync.atomic_store(&w.failed, 1)
		sync.atomic_store(&w.ready, 1)
		return
	}
	sync.atomic_store(&w.ready, 1)
	for sync.atomic_load(&w.stop) == 0 {
		if rerr := nloop.loop_run_once(&w.l, 10); rerr != .None {
			sync.atomic_store(&w.failed, 1)
			break
		}
	}
	async_server_close(&w.srv)
}

@(private)
at_reuse_client_once :: proc(t: ^testing.T, l: ^nloop.Loop, ep: net.Endpoint, alloc: mem.Allocator) {
	cli_state: Client_State
	client := new(Async_Session, alloc)
	if client == nil {
		testing.expect(t, false, "client allocation")
		return
	}
	defer free(client, alloc)
	cfg := Transport_Config{role = .Client, verify_host_key = accept_any_host}
	cerr := async_connect_tcp(client, l, ep, cfg, channel_default_config(), at_client_callbacks(&cli_state), alloc)
	testing.expect_value(t, cerr, Error.None)
	at_pump_ge(t, l, &cli_state.kex, 1, "reuse kex")
	testing.expect_value(t, async_session_auth_password(client, "alice", "secret"), Error.None)
	at_pump_ge(t, l, &cli_state.auth, 1, "reuse auth")
	h, oerr := async_session_open_session(client)
	testing.expect_value(t, oerr, Error.None)
	cli_state.h1 = h
	at_pump_ge(t, l, &cli_state.open_confirms, 1, "reuse open")
	msg := transmute([]u8)string("reuse")
	testing.expect_value(t, async_session_send_channel_data(client, h, msg), Error.None)
	at_pump_ge(t, l, &cli_state.got1_len, len(msg), "reuse echo")
	testing.expect(t, bytes_same(cli_state.got1[:cli_state.got1_len], msg), "reuse echo bytes")
	testing.expect_value(t, cli_state.errors, 0)
	async_session_close(client)
	testing.expect_value(t, cli_state.closed, 1)
	async_session_destroy(client)
}

@(private)
at_run_reuse_port_test :: proc(t: ^testing.T) {
	when ODIN_OS == .Windows {
		return
	}
	l: nloop.Loop
	alloc := at_loop_setup(t, &l, 64)
	defer at_loop_teardown(t, &l, alloc)
	host, herr := parse_key_vec(PEM_ED_NONE, "")
	testing.expect_value(t, herr, Error.None)
	defer private_key_destroy(&host)
	auth_ctx := mem_auth_ctx("alice", "secret", nil)
	srv_state := Server_State{echo = true}
	srv: Async_Server
	ep := net.Endpoint{address = net.IP4_Loopback, port = 0}
	ierr := async_server_init(
		&srv,
		&l,
		&host,
		at_server_auth_cbs(&auth_ctx, true, false),
		channel_default_config(),
		at_server_callbacks(&srv_state),
		16,
		alloc,
	)
	testing.expect_value(t, ierr, Error.None)
	defer if srv.initialized {
		async_server_close(&srv)
		async_server_destroy(&srv)
	}
	testing.expect_value(t, async_server_listen_tcp(&srv, ep, true), Error.None)
	port, perr := async_server_local_port(&srv)
	testing.expect_value(t, perr, Error.None)
	ep.port = port
	worker: Reuse_Worker
	worker.ep = ep
	worker.host_key = &host
	worker.auth_ctx = &auth_ctx
	th := thread.create_and_start_with_data(rawptr(&worker), at_reuse_worker_main)
	start := time.tick_now()
	for sync.atomic_load(&worker.ready) == 0 &&
	      time.tick_diff(start, time.tick_now()) < 5 * time.Second {
		testing.expect_value(t, nloop.loop_run_once(&l, 10), nloop.Error.None)
	}
	testing.expect(t, sync.atomic_load(&worker.ready) == 1, "worker ready")
	testing.expect_value(t, sync.atomic_load(&worker.failed), i32(0))
	conns :: 16
	if sync.atomic_load(&worker.failed) == 0 {
		for _ in 0 ..< conns {
			at_reuse_client_once(t, &l, ep, alloc)
		}
	}
	sync.atomic_store(&worker.stop, 1)
	thread.join(th)
	thread.destroy(th)
	// Drain any server-side disconnect processing before closing both servers.
	for _ in 0 ..< 50 {
		if err := nloop.loop_run_once(&l, 10); err != .None {
			break
		}
	}
	async_server_close(&srv)
	accepted := srv_state.accepted + worker.state.accepted
	main_closed := srv_state.closed
	worker_closed := worker.state.closed
	async_server_destroy(&srv)
	testing.expect_value(t, accepted, conns)
	testing.expect_value(t, main_closed + worker_closed, conns)
	testing.expect(t, srv_state.errors == 0 && worker.state.errors == 0, "reuse errors")
	testing.expect(t, sync.atomic_load(&worker.failed) == 0, "worker failure")
	testing.expect(t, srv_state.accepted > 0 && worker.state.accepted > 0, "both listeners used")
}

@(test)
test_async_loop_reuse_port_multicore :: proc(t: ^testing.T) {
	at_run_reuse_port_test(t)
}
