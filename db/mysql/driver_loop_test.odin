// Async net/loop driver and per-loop Async_Pool loopback tests.
package mysql

import "core:mem"
import "core:net"
import "core:os"
import "core:testing"
import "core:time"
import nloop "onaz:net/loop"

@(private)
test_must :: proc(t: ^testing.T, err: nloop.Error, loc := #caller_location) {
	testing.expect_value(t, err, nloop.Error.None, loc)
}

@(private)
Client_State :: struct {
	ready:          bool,
	ready_count:    int,
	closed:         bool,
	close_count:    int,
	errors:         int,
	last_error:     Error,
	rows:           int,
	row_text:       [16]u8,
	row_text_len:   int,
	binary_rows:    int,
	binary_value:   i64,
	prepare_count:  int,
	prepare_stmt:   u32,
	oks:            int,
	result_ends:    int,
}

@(private)
Client_Ready :: proc(c: ^Async_Conn, ud: rawptr) {
	st := cast(^Client_State)ud
	st.ready = true
	st.ready_count += 1
}

@(private)
Client_Event :: proc(c: ^Async_Conn, ev: Event, ud: rawptr) {
	st := cast(^Client_State)ud
	switch ev.kind {
	case .Text_Row:
		st.rows += 1
		if len(ev.values) > 0 && ev.values[0].kind == .Bytes {
			n := min(len(ev.values[0].bytes), len(st.row_text))
			copy(st.row_text[:n], ev.values[0].bytes[:n])
			st.row_text_len = n
		}
	case .Binary_Row:
		st.binary_rows += 1
		if len(ev.values) > 0 {
			v := ev.values[0]
			if v.kind == .Int {
				st.binary_value = v.i
			} else if v.kind == .Uint {
				st.binary_value = i64(v.u)
			}
		}
	case .Prepare_OK:
		st.prepare_count += 1
		st.prepare_stmt = ev.prepare_ok.statement_id
	case .OK:
		st.oks += 1
	case .Result_Set_End:
		st.result_ends += 1
	case .None, .Need_Flush, .Need_TLS, .Ready, .ERR, .EOF, .Column_Def:
	}
}

@(private)
Client_Error :: proc(c: ^Async_Conn, err: Error, ud: rawptr) {
	st := cast(^Client_State)ud
	st.errors += 1
	st.last_error = err
}

@(private)
Client_Close :: proc(c: ^Async_Conn, ud: rawptr) {
	st := cast(^Client_State)ud
	st.closed = true
	st.close_count += 1
}

@(private)
client_cbs :: proc(st: ^Client_State) -> Async_Conn_Callbacks {
	return Async_Conn_Callbacks{
		on_ready = Client_Ready,
		on_event = Client_Event,
		on_error = Client_Error,
		on_close = Client_Close,
		user_data = st,
	}
}

@(private)
cond_client_ready :: proc(ud: rawptr) -> bool {
	return (cast(^Client_State)ud).ready
}

@(private)
cond_rows :: proc(ud: rawptr) -> bool {
	return (cast(^Client_State)ud).rows > 0
}

@(private)
cond_oks :: proc(ud: rawptr) -> bool {
	st := cast(^Client_State)ud
	return st.oks >= 2
}

@(private)
cond_ping_ok :: proc(ud: rawptr) -> bool {
	return (cast(^Client_State)ud).oks >= 1
}

@(private)
cond_prepared :: proc(ud: rawptr) -> bool {
	st := cast(^Client_State)ud
	return st.prepare_count > 0 && st.result_ends >= 1
}

@(private)
cond_binary :: proc(ud: rawptr) -> bool {
	st := cast(^Client_State)ud
	return st.binary_rows > 0 && st.result_ends >= 2
}

@(private)
cond_pool_idle :: proc(ud: rawptr) -> bool {
	return (cast(^Async_Pool)ud).pool.idle_count > 0
}

@(private)
pump_until :: proc(t: ^testing.T, l: ^nloop.Loop, cond: proc(ud: rawptr) -> bool, ud: rawptr) {
	start := time.tick_now()
	for !cond(ud) {
		if time.tick_diff(start, time.tick_now()) >= 5000 * time.Millisecond {
			testing.expectf(t, false, "loop pump timed out")
			return
		}
		test_must(t, nloop.loop_run_once(l, 10))
	}
}

@(private)
test_loop_setup :: proc(t: ^testing.T, l: ^nloop.Loop) -> mem.Allocator {
	track := new(mem.Tracking_Allocator, context.allocator)
	mem.tracking_allocator_init(track, context.allocator)
	alloc := mem.tracking_allocator(track)
	testing.expect_value(t, nloop.loop_init(l, 64, 64, alloc), nloop.Error.None)
	return alloc
}

@(private)
test_loop_teardown :: proc(t: ^testing.T, l: ^nloop.Loop, alloc: mem.Allocator) {
	nloop.loop_destroy(l)
	track := cast(^mem.Tracking_Allocator)alloc.data
	testing.expect_value(t, len(track.bad_free_array), 0)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	mem.tracking_allocator_destroy(track)
	free(track, context.allocator)
}

@(private)
test_cfg :: proc() -> Client_Config {
	return Client_Config{user = "user", password = "pencil", database = "db"}
}

@(test)
test_loop_async_tcp_auth_text_query_ping_reset :: proc(t: ^testing.T) {
	l: nloop.Loop
	alloc := test_loop_setup(t, &l)
	defer test_loop_teardown(t, &l, alloc)
	srv: Mock_Server
	ep := net.Endpoint{address = net.IP4_Loopback, port = 0}
	testing.expect(t, Mock_Start(t, &srv, &l, ep), "mock listen")
	port, perr := nloop.local_port(&l, srv.sock)
	test_must(t, perr)
	ep.port = port
	st: Client_State
	c: Async_Conn
	testing.expect_value(t, async_conn_init(&c, &l, test_cfg(), client_cbs(&st), alloc), Error.None)
	testing.expect_value(t, async_conn_connect_tcp(&c, ep), Error.None)
	pump_until(t, &l, cond_client_ready, &st)
	testing.expect(t, st.ready, "ready")
	testing.expect_value(t, st.ready_count, 1)
	testing.expect(t, srv.auth_ok, "server verified caching_sha2 fast auth")
	testing.expect_value(t, async_conn_query(&c, "SELECT 42"), Error.None)
	pump_until(t, &l, cond_rows, &st)
	testing.expect_value(t, st.rows, 1)
	testing.expect_value(t, string(st.row_text[:st.row_text_len]), "42")
	testing.expect_value(t, srv.queries, 1)
	testing.expect_value(t, async_conn_ping(&c), Error.None)
	pump_until(t, &l, cond_ping_ok, &st)
	testing.expect_value(t, srv.pings, 1)
	testing.expect_value(t, async_conn_reset_connection(&c), Error.None)
	pump_until(t, &l, cond_oks, &st)
	testing.expect_value(t, srv.resets, 1)
	testing.expect_value(t, st.errors, 0)
	async_conn_close(&c)
	testing.expect(t, st.closed, "closed")
	testing.expect_value(t, st.close_count, 1)
	async_conn_destroy(&c)
	Mock_Close_Server(t, &srv, &l)
}

@(test)
test_loop_async_unix_socket_query :: proc(t: ^testing.T) {
	when ODIN_OS == .Windows {
		return
	}
	l: nloop.Loop
	alloc := test_loop_setup(t, &l)
	defer test_loop_teardown(t, &l, alloc)
	path := "/tmp/onaz-mysql-loop-test.sock"
	_ = os.remove(path)
	defer _ = os.remove(path)
	srv: Mock_Server
	if !Mock_Start_Unix(t, &srv, &l, path) {
		testing.expect(t, false, "unix listen failed")
		return
	}
	st: Client_State
	c: Async_Conn
	testing.expect_value(t, async_conn_init(&c, &l, test_cfg(), client_cbs(&st), alloc), Error.None)
	testing.expect_value(t, async_conn_connect_unix(&c, path), Error.None)
	pump_until(t, &l, cond_client_ready, &st)
	testing.expect(t, st.ready && srv.auth_ok, "unix ready")
	testing.expect_value(t, async_conn_query(&c, "SELECT 42"), Error.None)
	pump_until(t, &l, cond_rows, &st)
	testing.expect_value(t, st.rows, 1)
	testing.expect_value(t, srv.queries, 1)
	async_conn_destroy(&c)
	Mock_Close_Server(t, &srv, &l, path)
}

@(test)
test_loop_async_prepared_binary_result :: proc(t: ^testing.T) {
	l: nloop.Loop
	alloc := test_loop_setup(t, &l)
	defer test_loop_teardown(t, &l, alloc)
	srv: Mock_Server
	ep := net.Endpoint{address = net.IP4_Loopback, port = 0}
	testing.expect(t, Mock_Start(t, &srv, &l, ep), "mock listen")
	port, perr := nloop.local_port(&l, srv.sock)
	test_must(t, perr)
	ep.port = port
	st: Client_State
	c: Async_Conn
	testing.expect_value(t, async_conn_init(&c, &l, test_cfg(), client_cbs(&st), alloc), Error.None)
	testing.expect_value(t, async_conn_connect_tcp(&c, ep), Error.None)
	pump_until(t, &l, cond_client_ready, &st)
	testing.expect_value(t, async_conn_stmt_prepare(&c, "SELECT ?"), Error.None)
	pump_until(t, &l, cond_prepared, &st)
	testing.expect_value(t, st.prepare_count, 1)
	testing.expect_value(t, st.prepare_stmt, u32(7))
	testing.expect_value(t, srv.prepares, 1)
	params := [1]Param{Param{kind = .Int, i = 42}}
	testing.expect_value(t, async_conn_stmt_execute(&c, 7, params[:]), Error.None)
	pump_until(t, &l, cond_binary, &st)
	testing.expect_value(t, st.binary_rows, 1)
	testing.expect_value(t, st.binary_value, i64(42))
	testing.expect_value(t, srv.executes, 1)
	async_conn_destroy(&c)
	Mock_Close_Server(t, &srv, &l)
}

@(private)
Pool_Test_State :: struct {
	acquired:   int,
	errors:     int,
	last_error: Error,
	handle:     Pool_Handle,
	conn:       ^Async_Conn,
}

@(private)
Pool_Acquired :: proc(p: ^Async_Pool, handle: Pool_Handle, conn: ^Async_Conn, ud: rawptr) {
	st := cast(^Pool_Test_State)ud
	_ = p
	st.acquired += 1
	st.handle = handle
	st.conn = conn
}

@(private)
Pool_Error :: proc(p: ^Async_Pool, err: Error, ud: rawptr) {
	st := cast(^Pool_Test_State)ud
	_ = p
	st.errors += 1
	st.last_error = err
}

@(private)
pool_cb :: proc(st: ^Pool_Test_State) -> Async_Pool_Callback {
	return Async_Pool_Callback{on_acquired = Pool_Acquired, on_error = Pool_Error, user_data = st}
}

@(private)
cond_pool_acquired :: proc(ud: rawptr) -> bool {
	return (cast(^Pool_Test_State)ud).acquired > 0
}

@(test)
test_loop_async_pool_lifo_waiter_reset_sweep :: proc(t: ^testing.T) {
	l: nloop.Loop
	alloc := test_loop_setup(t, &l)
	defer test_loop_teardown(t, &l, alloc)
	srv: Mock_Server
	ep := net.Endpoint{address = net.IP4_Loopback, port = 0}
	testing.expect(t, Mock_Start(t, &srv, &l, ep), "mock listen")
	port, perr := nloop.local_port(&l, srv.sock)
	test_must(t, perr)
	ep.port = port
	pcfg := Pool_Config{
		max_size = 1,
		lifetime_ms = 1000,
		idle_timeout_ms = 1_000_000,
		check_delay_ms = 30_000,
		query_wait_timeout_ms = 10_000,
		jitter_percent = 1,
		jitter_seed = 7,
	}
	pc := Async_Pool_Config{pool = pcfg, startup = test_cfg(), endpoint = ep}
	pool: Async_Pool
	testing.expect_value(t, async_pool_init(&pool, &l, pc, alloc), Error.None)
	st1: Pool_Test_State
	testing.expect_value(t, async_pool_acquire(&pool, 1, pool_cb(&st1)), Error.None)
	pump_until(t, &l, cond_pool_acquired, &st1)
	testing.expect(t, st1.conn != nil, "first conn")
	testing.expect(t, srv.auth_ok, "pool auth")
	st2: Pool_Test_State
	testing.expect_value(t, async_pool_acquire(&pool, 2, pool_cb(&st2)), Error.None)
	testing.expect_value(t, st2.acquired, 0)
	testing.expect_value(t, async_pool_release(&pool, st1.handle, 3), Error.None)
	pump_until(t, &l, cond_pool_acquired, &st2)
	testing.expect_value(t, st2.acquired, 1)
	testing.expect(t, st2.conn == st1.conn, "same slot reused")
	testing.expect_value(t, st2.handle, st1.handle)
	testing.expect(t, srv.resets >= 1, "reset on release before waiter wake")
	testing.expect_value(t, async_pool_release(&pool, st2.handle, 4), Error.None)
	pump_until(t, &l, cond_pool_idle, &pool)
	testing.expect(t, srv.resets >= 2, "second reset on release")
	st3: Pool_Test_State
	testing.expect_value(t, async_pool_acquire(&pool, 5, pool_cb(&st3)), Error.None)
	testing.expect_value(t, st3.acquired, 1)
	testing.expect(t, st3.conn == st2.conn, "idle LIFO reuse")
	testing.expect_value(t, async_pool_release(&pool, st3.handle, 6), Error.None)
	pump_until(t, &l, cond_pool_idle, &pool)
	testing.expect(t, srv.resets >= 3, "third reset on release")
	testing.expect_value(t, async_pool_sweep(&pool, 5000), Error.None)
	testing.expect_value(t, pool_in_use_count(&pool.pool), 0)
	async_pool_destroy(&pool)
	Mock_Close_Server(t, &srv, &l)
}

@(test)
test_loop_async_pool_waiter_timeout :: proc(t: ^testing.T) {
	l: nloop.Loop
	alloc := test_loop_setup(t, &l)
	defer test_loop_teardown(t, &l, alloc)
	srv: Mock_Server
	ep := net.Endpoint{address = net.IP4_Loopback, port = 0}
	testing.expect(t, Mock_Start(t, &srv, &l, ep), "mock listen")
	port, perr := nloop.local_port(&l, srv.sock)
	test_must(t, perr)
	ep.port = port
	pcfg := Pool_Config{
		max_size = 1,
		lifetime_ms = 1_000_000,
		idle_timeout_ms = 1_000_000,
		query_wait_timeout_ms = 500,
		jitter_seed = 9,
	}
	pc := Async_Pool_Config{pool = pcfg, startup = test_cfg(), endpoint = ep}
	pool: Async_Pool
	testing.expect_value(t, async_pool_init(&pool, &l, pc, alloc), Error.None)
	st1: Pool_Test_State
	testing.expect_value(t, async_pool_acquire(&pool, 100, pool_cb(&st1)), Error.None)
	pump_until(t, &l, cond_pool_acquired, &st1)
	st2: Pool_Test_State
	testing.expect_value(t, async_pool_acquire(&pool, 110, pool_cb(&st2)), Error.None)
	testing.expect_value(t, st2.acquired, 0)
	testing.expect_value(t, async_pool_sweep(&pool, 610), Error.None)
	testing.expect_value(t, st2.errors, 1)
	testing.expect_value(t, st2.last_error, Error.Pool_Wait_Timeout)
	testing.expect_value(t, async_pool_release(&pool, st1.handle, 700), Error.None)
	pump_until(t, &l, cond_pool_idle, &pool)
	testing.expect(t, srv.resets >= 1, "reset after timeout")
	async_pool_destroy(&pool)
	Mock_Close_Server(t, &srv, &l)
}
