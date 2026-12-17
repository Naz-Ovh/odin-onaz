// Async net/loop SO_REUSEPORT server scaling: 1 loop vs N loops doing
// real SSH handshakes, password auth, channel open and 16 KiB encrypted echo.
package bench_ssh

import "core:fmt"
import "core:net"
import "core:sync"
import "core:thread"
import "core:time"
import "onaz:net/ssh"
import nloop "onaz:net/loop"

LOOP_BENCH_MS :: 2000
LOOP_PAYLOAD_BYTES :: 16384
LOOP_CLIENT_WORKERS :: 4
LOOP_SERVER_MAX_SESSIONS :: 64
LOOP_SERVER_LOOPS := [2]int{1, 4}
LOOP_USER :: "bench"
LOOP_PASSWORD :: "bench-pass"

Bench_Auth_Ctx :: struct {
	user:     string,
	password: string,
}

bench_check_password :: proc(user, password: []u8, user_data: rawptr) -> bool {
	ctx := cast(^Bench_Auth_Ctx)user_data
	return string(user) == ctx.user && string(password) == ctx.password
}

Echo_Server_State :: struct {
	accepted:    int,
	data_events: int,
	closes:      int,
	errors:      int,
	echo_failed: int,
}

bench_server_kex :: proc(s: ^ssh.Async_Session, user_data: rawptr) {}
bench_server_auth :: proc(s: ^ssh.Async_Session, user: string, user_data: rawptr) {}
bench_server_disconnect :: proc(s: ^ssh.Async_Session, code: u32, user_data: rawptr) {}

bench_server_channel :: proc(s: ^ssh.Async_Session, ev: ssh.Channel_Event, user_data: rawptr) {
	st := cast(^Echo_Server_State)user_data
	switch ev.kind {
	case .Open_Request:
		st.accepted += 1
	case .Data:
		st.data_events += 1
		if err := ssh.async_session_send_channel_data(s, ev.handle, ev.data); err != .None {
			st.echo_failed += 1
		}
	case .Extended_Data:
		st.data_events += 1
		if err := ssh.async_session_send_channel_data(s, ev.handle, ev.data); err != .None {
			st.echo_failed += 1
		}
	case .Close:
		st.closes += 1
	case .None, .Open_Confirm, .Open_Failure, .Window_Adjust, .EOF,
		 .Request, .Request_Success, .Request_Failure:
	}
}

bench_server_error :: proc(s: ^ssh.Async_Session, err: ssh.Error, user_data: rawptr) {
	(cast(^Echo_Server_State)user_data).errors += 1
}

bench_server_close :: proc(s: ^ssh.Async_Session, user_data: rawptr) {}

Server_Worker :: struct {
	ep:         net.Endpoint,
	host_key:   ^ssh.Private_Key,
	auth_ctx:   ^Bench_Auth_Ctx,
	reuse_port: bool,
	index:      int,
	l:          nloop.Loop,
	srv:        ssh.Async_Server,
	state:      Echo_Server_State,
	bound_port: i32,
	ready:      i32,
	stop:       i32,
	failed:     i32,
}

server_worker_main :: proc(data: rawptr) {
	w := cast(^Server_Worker)data
	if lerr := nloop.loop_init(&w.l, 64, 64, context.allocator); lerr != .None {
		sync.atomic_store(&w.failed, 1)
		sync.atomic_store(&w.ready, 1)
		return
	}
	defer nloop.loop_destroy(&w.l)
	acbs := ssh.Server_Auth_Callbacks{
		user_data      = w.auth_ctx,
		allow_none     = false,
		check_password = bench_check_password,
	}
	cbs := ssh.Async_Callbacks{
		on_kex_complete  = bench_server_kex,
		on_authenticated = bench_server_auth,
		on_channel_event = bench_server_channel,
		on_disconnect    = bench_server_disconnect,
		on_error         = bench_server_error,
		on_close         = bench_server_close,
		user_data        = &w.state,
	}
	if ierr := ssh.async_server_init(
		&w.srv, &w.l, w.host_key, acbs, ssh.channel_default_config(), cbs,
		LOOP_SERVER_MAX_SESSIONS, context.allocator,
	); ierr != .None {
		sync.atomic_store(&w.failed, 1)
		sync.atomic_store(&w.ready, 1)
		return
	}
	if lerr := ssh.async_server_listen_tcp(&w.srv, w.ep, w.reuse_port); lerr != .None {
		ssh.async_server_destroy(&w.srv)
		sync.atomic_store(&w.failed, 1)
		sync.atomic_store(&w.ready, 1)
		return
	}
	if w.ep.port == 0 {
		port, perr := ssh.async_server_local_port(&w.srv)
		if perr != .None || port <= 0 {
			ssh.async_server_close(&w.srv)
			ssh.async_server_destroy(&w.srv)
			sync.atomic_store(&w.failed, 1)
			sync.atomic_store(&w.ready, 1)
			return
		}
		// Release store before ready; main loads acquired ready before this port.
		sync.atomic_store(&w.bound_port, i32(port))
	}
	// Release publication of the bound listener; paired with main's acquire load.
	sync.atomic_store(&w.ready, 1)
	for sync.atomic_load(&w.stop) == 0 {
		if rerr := nloop.loop_run_once(&w.l, 10); rerr != .None {
			sync.atomic_store(&w.failed, 1)
			break
		}
	}
	ssh.async_server_close(&w.srv)
	ssh.async_server_destroy(&w.srv)
}

Client_Bench_State :: struct {
	kex:           int,
	auth:          int,
	open_confirms: int,
	errors:        int,
	got:           int,
	h:             ssh.Channel_Handle,
}

bench_client_kex :: proc(s: ^ssh.Async_Session, user_data: rawptr) {
	(cast(^Client_Bench_State)user_data).kex += 1
}

bench_client_auth :: proc(s: ^ssh.Async_Session, user: string, user_data: rawptr) {
	(cast(^Client_Bench_State)user_data).auth += 1
}

bench_client_channel :: proc(s: ^ssh.Async_Session, ev: ssh.Channel_Event, user_data: rawptr) {
	st := cast(^Client_Bench_State)user_data
	switch ev.kind {
	case .Open_Confirm:
		st.open_confirms += 1
	case .Data, .Extended_Data:
		if ev.handle == st.h {
			st.got += len(ev.data)
		}
	case .None, .Open_Request, .Open_Failure, .Window_Adjust, .EOF,
		 .Close, .Request, .Request_Success, .Request_Failure:
	}
}

bench_client_disconnect :: proc(s: ^ssh.Async_Session, code: u32, user_data: rawptr) {}

bench_client_error :: proc(s: ^ssh.Async_Session, err: ssh.Error, user_data: rawptr) {
	(cast(^Client_Bench_State)user_data).errors += 1
}

bench_client_close :: proc(s: ^ssh.Async_Session, user_data: rawptr) {}

client_pump_ge :: proc(l: ^nloop.Loop, ptr: ^int, want: int, timeout_ms: int) -> bool {
	start := time.tick_now()
	for ptr^ < want {
		if time.tick_diff(start, time.tick_now()) >= time.Duration(timeout_ms) * time.Millisecond {
			return false
		}
		if err := nloop.loop_run_once(l, 5); err != nloop.Error.None {
			return false
		}
	}
	return true
}

client_do_connection :: proc(
	l: ^nloop.Loop,
	ep: net.Endpoint,
	s: ^ssh.Async_Session,
	payload: []u8,
	st: ^Client_Bench_State,
) -> bool {
	st^ = {}
	cfg := ssh.Transport_Config{role = .Client, verify_host_key = bench_accept_host}
	cbs := ssh.Async_Callbacks{
		on_kex_complete  = bench_client_kex,
		on_authenticated = bench_client_auth,
		on_channel_event = bench_client_channel,
		on_disconnect    = bench_client_disconnect,
		on_error         = bench_client_error,
		on_close         = bench_client_close,
		user_data        = st,
	}
	if err := ssh.async_connect_tcp(s, l, ep, cfg, ssh.channel_default_config(), cbs, context.allocator); err != .None {
		return false
	}
	defer {
		ssh.async_session_close(s)
		ssh.async_session_destroy(s)
	}
	if !client_pump_ge(l, &st.kex, 1, 5000) {
		return false
	}
	if err := ssh.async_session_auth_password(s, LOOP_USER, LOOP_PASSWORD); err != .None {
		return false
	}
	if !client_pump_ge(l, &st.auth, 1, 5000) {
		return false
	}
	h, oerr := ssh.async_session_open_session(s)
	if oerr != .None {
		return false
	}
	st.h = h
	if !client_pump_ge(l, &st.open_confirms, 1, 5000) {
		return false
	}
	if err := ssh.async_session_send_channel_data(s, h, payload); err != .None {
		return false
	}
	if !client_pump_ge(l, &st.got, len(payload), 5000) {
		return false
	}
	return st.errors == 0
}

Client_Worker :: struct {
	ep:       net.Endpoint,
	deadline: time.Tick,
	index:    int,
	l:        nloop.Loop,
	conns:    i64,
	bytes:    i64,
	errors:   i64,
	failed:   i32,
}

client_worker_main :: proc(data: rawptr) {
	w := cast(^Client_Worker)data
	if lerr := nloop.loop_init(&w.l, 64, 64, context.allocator); lerr != .None {
		sync.atomic_store(&w.failed, 1)
		return
	}
	defer nloop.loop_destroy(&w.l)
	client := new(ssh.Async_Session, context.allocator)
	defer free(client, context.allocator)
	payload := make([]u8, LOOP_PAYLOAD_BYTES, context.allocator)
	defer delete(payload, context.allocator)
	fill_pattern_bytes(payload, 17)
	st := new(Client_Bench_State, context.allocator)
	defer free(st, context.allocator)
	for time.tick_diff(time.tick_now(), w.deadline) > 0 {
		if !client_do_connection(&w.l, w.ep, client, payload, st) {
			w.errors += 1
			sync.atomic_store(&w.failed, 1)
			break
		}
		w.conns += 1
		w.bytes += i64(len(payload))
	}
}

wait_worker_ready :: proc(ready: ^i32, timeout_ms: int) -> bool {
	start := time.tick_now()
	for sync.atomic_load(ready) == 0 {
		if time.tick_diff(start, time.tick_now()) >= time.Duration(timeout_ms) * time.Millisecond {
			return false
		}
		time.sleep(1 * time.Millisecond)
	}
	return true
}

Loop_Row :: struct {
	loops:       int,
	clients:     int,
	connections: i64,
	errors:      i64,
	rate:        f64,
	mbs:         f64,
	wall_s:      f64,
	peak_kib:    int,
	ok:          bool,
}

bench_loop_config :: proc(host: ^ssh.Private_Key, auth_ctx: ^Bench_Auth_Ctx, server_loops: int) -> Loop_Row {
	row := Loop_Row{loops = server_loops, clients = LOOP_CLIENT_WORKERS}
	servers := make([]Server_Worker, server_loops, context.allocator)
	defer delete(servers, context.allocator)
	server_threads := make([]^thread.Thread, server_loops, context.allocator)
	defer delete(server_threads, context.allocator)
	started_servers := 0
	ep := net.Endpoint{address = net.IP4_Loopback, port = 0}
	for i in 0 ..< server_loops {
		w := &servers[i]
		w.ep = ep
		w.host_key = host
		w.auth_ctx = auth_ctx
		w.reuse_port = true
		w.index = i
		server_threads[i] = thread.create_and_start_with_data(rawptr(w), server_worker_main)
		started_servers += 1
		if !wait_worker_ready(&w.ready, 5000) || sync.atomic_load(&w.failed) != 0 {
			break
		}
		if i == 0 {
			port := int(sync.atomic_load(&servers[0].bound_port))
			if port <= 0 {
				break
			}
			ep.port = port
		}
	}
	ok_start := started_servers == server_loops
	if ok_start {
		for i in 0 ..< server_loops {
			if sync.atomic_load(&servers[i].failed) != 0 {
				ok_start = false
				break
			}
		}
	}
	if !ok_start {
		for i in 0 ..< started_servers {
			sync.atomic_store(&servers[i].stop, 1)
		}
		for i in 0 ..< started_servers {
			thread.join(server_threads[i])
			thread.destroy(server_threads[i])
		}
		row.ok = false
		return row
	}
	clients := make([]Client_Worker, LOOP_CLIENT_WORKERS, context.allocator)
	defer delete(clients, context.allocator)
	client_threads := make([]^thread.Thread, LOOP_CLIENT_WORKERS, context.allocator)
	defer delete(client_threads, context.allocator)
	sw := time.tick_now()
	deadline := time.tick_add(sw, time.Duration(LOOP_BENCH_MS) * time.Millisecond)
	for i in 0 ..< LOOP_CLIENT_WORKERS {
		cw := &clients[i]
		cw.ep = ep
		cw.deadline = deadline
		cw.index = i
		client_threads[i] = thread.create_and_start_with_data(rawptr(cw), client_worker_main)
	}
	for i in 0 ..< LOOP_CLIENT_WORKERS {
		thread.join(client_threads[i])
		thread.destroy(client_threads[i])
	}
	wall := time.duration_seconds(time.tick_diff(sw, time.tick_now()))
	for i in 0 ..< server_loops {
		// Release stop request; server worker observes it with an acquire load.
		sync.atomic_store(&servers[i].stop, 1)
	}
	for i in 0 ..< server_loops {
		thread.join(server_threads[i])
		thread.destroy(server_threads[i])
	}
	total_conns: i64 = 0
	total_bytes: i64 = 0
	total_errors: i64 = 0
	servers_ok := true
	for i in 0 ..< LOOP_CLIENT_WORKERS {
		total_conns += clients[i].conns
		total_bytes += clients[i].bytes
		total_errors += clients[i].errors
	}
	for i in 0 ..< server_loops {
		total_errors += i64(servers[i].state.errors + servers[i].state.echo_failed)
		if sync.atomic_load(&servers[i].failed) != 0 {
			servers_ok = false
		}
	}
	row.connections = total_conns
	row.errors = total_errors
	row.wall_s = wall
	if wall > 0 && total_conns > 0 {
		row.rate = f64(total_conns) / wall
		row.mbs = f64(total_bytes) / wall / 1.0e6
	}
	row.peak_kib = current_peak_rss_kb()
	row.ok = servers_ok && total_conns > 0 && total_errors == 0 && wall > 0
	return row
}

run_loop_benchmarks :: proc() -> bool {
	host, herr := ssh.parse_openssh_private_key(transmute([]u8)string(PEM_ED_NONE), nil, context.allocator)
	if herr != .None {
		fmt.eprintln("host key parse failed for loop benchmark")
		return false
	}
	defer ssh.private_key_destroy(&host)
	auth_ctx := Bench_Auth_Ctx{user = LOOP_USER, password = LOOP_PASSWORD}
	fmt.println("")
	fmt.println("Async net/loop SO_REUSEPORT SSH echo server (4 client loops, password auth, 16 KiB encrypted echo per connection)")
	fmt.printfln(
		"%12s  %12s  %11s  %13s  %12s  %6s  %8s  %s",
		"Server loops", "Client loops", "Connections", "Handshakes/s", "Payload MB/s", "Errors", "Wall s", PEAK_COLUMN,
	)
	fmt.println("------------  ------------  -----------  -------------  ------------  ------  --------  ---------")
	all_ok := true
	for loop_count in LOOP_SERVER_LOOPS {
		reset_peak_rss()
		row := bench_loop_config(&host, &auth_ctx, loop_count)
		if !row.ok {
			all_ok = false
		}
		fmt.printfln(
			"%12d  %12d  %11d  %13.1f  %12.1f  %6d  %8.3f  %9d",
			row.loops, row.clients, row.connections, row.rate, row.mbs, row.errors, row.wall_s, row.peak_kib,
		)
	}
	return all_ok
}
