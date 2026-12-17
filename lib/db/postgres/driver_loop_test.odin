// Async net/loop driver and per-loop Async_Pool loopback tests.
package postgres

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
	ready:         bool,
	ready_count:   int,
	closed:        bool,
	close_count:   int,
	errors:        int,
	last_error:    Error,
	rows:          int,
	row_value:     [16]u8,
	row_value_len: int,
	completes:     int,
	readies:       int,
	last_tag:      [32]u8,
	last_tag_len:  int,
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
	if ev.kind == .Data_Row {
		st.rows += 1
		if len(ev.fields) > 0 && !ev.fields[0].is_null {
			n := min(len(ev.fields[0].data), len(st.row_value))
			copy(st.row_value[:n], ev.fields[0].data[:n])
			st.row_value_len = n
		}
	} else if ev.kind == .Command_Complete {
		st.completes += 1
		n := min(len(ev.tag), len(st.last_tag))
		copy(st.last_tag[:n], transmute([]u8)ev.tag[:n])
		st.last_tag_len = n
	} else if ev.kind == .Ready {
		st.readies += 1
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
cond_client_done :: proc(ud: rawptr) -> bool {
	return (cast(^Client_State)ud).completes > 0
}

@(private)
cond_pipeline_done :: proc(ud: rawptr) -> bool {
	return (cast(^Client_State)ud).completes >= 100
}

@(private)
cond_flag :: proc(ud: rawptr) -> bool {
	return (cast(^bool)ud)^
}

@(private)
cond_pool_idle :: proc(ud: rawptr) -> bool {
	return (cast(^Async_Pool)ud).pool.idle_len > 0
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
test_cfg :: proc() -> Core_Config {
	return Core_Config{
		user = "user",
		database = "db",
		password = "pencil",
	}
}

@(test)
test_loop_async_tcp_startup_scram_query :: proc(t: ^testing.T) {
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
	testing.expect_value(t, async_conn_init(&c, &l, test_cfg(), nil, client_cbs(&st), alloc), Error.None)
	testing.expect_value(t, async_conn_connect_tcp(&c, ep), Error.None)
	pump_until(t, &l, cond_client_ready, &st)
	testing.expect(t, st.ready, "ready")
	testing.expect_value(t, st.ready_count, 1)
	testing.expect(t, srv.scram_ok, "server verified SCRAM proof")
	testing.expect_value(t, async_conn_query(&c, "SELECT 42"), Error.None)
	pump_until(t, &l, cond_client_done, &st)
	pump_until(t, &l, cond_flag, &st.rows)
	testing.expect_value(t, st.completes, 1)
	testing.expect_value(t, string(st.last_tag[:st.last_tag_len]), "SELECT 1")
	testing.expect_value(t, string(st.row_value[:st.row_value_len]), "42")
	testing.expect_value(t, srv.queries, 1)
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
	path := "/tmp/onaz-pg-loop-test.sock"
	_ = os.remove(path)
	defer _ = os.remove(path)
	srv: Mock_Server
	if !Mock_Start_Unix(t, &srv, &l, path) {
		testing.expect(t, false, "unix listen failed")
		return
	}
	st: Client_State
	c: Async_Conn
	testing.expect_value(t, async_conn_init(&c, &l, test_cfg(), nil, client_cbs(&st), alloc), Error.None)
	testing.expect_value(t, async_conn_connect_unix(&c, path), Error.None)
	pump_until(t, &l, cond_client_ready, &st)
	testing.expect(t, st.ready && srv.scram_ok, "unix ready")
	testing.expect_value(t, async_conn_query(&c, "SELECT 1"), Error.None)
	pump_until(t, &l, cond_client_done, &st)
	testing.expect_value(t, st.completes, 1)
	testing.expect_value(t, srv.queries, 1)
	async_conn_destroy(&c)
	Mock_Close_Server(t, &srv, &l, path)
}

@(test)
test_loop_async_pipeline_100_queries :: proc(t: ^testing.T) {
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
	testing.expect_value(t, async_conn_init(&c, &l, test_cfg(), nil, client_cbs(&st), alloc), Error.None)
	testing.expect_value(t, async_conn_connect_tcp(&c, ep), Error.None)
	pump_until(t, &l, cond_client_ready, &st)
	wire := make([]u8, 100 * 16, alloc)
	defer delete(wire, alloc)
	offset := 0
	for _ in 0 ..< 100 {
		n, werr := write_simple_query(wire[offset:], "SELECT 1")
		testing.expect_value(t, werr, Error.None)
		offset += n
	}
	testing.expect_value(t, async_conn_send_raw(&c, wire[:offset]), Error.None)
	pump_until(t, &l, cond_pipeline_done, &st)
	testing.expect_value(t, st.completes, 100)
	testing.expect_value(t, st.readies, 101)
	testing.expect_value(t, srv.queries, 100)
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
	server:     ^Mock_Server,
	woke_after_reset: bool,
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
	st.errors += 1
	st.last_error = err
}

@(private)
pool_cb :: proc(st: ^Pool_Test_State) -> Async_Pool_Callback {
	return Async_Pool_Callback{on_acquired = Pool_Acquired, on_error = Pool_Error, user_data = st}
}

@(test)
test_loop_async_pool_lifo_waiter_reset :: proc(t: ^testing.T) {
	l: nloop.Loop
	alloc := test_loop_setup(t, &l)
	defer test_loop_teardown(t, &l, alloc)
	srv: Mock_Server
	ep := net.Endpoint{address = net.IP4_Loopback, port = 0}
	testing.expect(t, Mock_Start(t, &srv, &l, ep), "mock listen")
	port, perr := nloop.local_port(&l, srv.sock)
	test_must(t, perr)
	ep.port = port
	pcfg := DEFAULT_POOL_CONFIG
	pcfg.max_size = 1
	pcfg.jitter_seed = 7
	pc: Async_Pool_Config
	pc.pool = pcfg
	pc.startup = test_cfg()
	pc.endpoint = ep
	pc.user_data = t
	pool: Async_Pool
	testing.expect_value(t, async_pool_init(&pool, &l, pc, alloc), Error.None)
	st1: Pool_Test_State
	testing.expect_value(t, async_pool_acquire(&pool, 1, pool_cb(&st1)), Error.None)
	cond1 := false
	_ = cond1
	for st1.acquired == 0 {
		test_must(t, nloop.loop_run_once(&l, 10))
	}
	testing.expect(t, st1.conn != nil, "first conn")
	// Second caller queues as FIFO waiter while max_size=1 is checked out.
	st2: Pool_Test_State
	testing.expect_value(t, async_pool_acquire(&pool, 2, pool_cb(&st2)), Error.None)
	testing.expect_value(t, st2.acquired, 0)
	testing.expect_value(t, async_pool_release(&pool, st1.handle, 3), Error.None)
	// Waiter receives the connection only after DISCARD ALL completed.
	start := time.tick_now()
	for st2.acquired == 0 && time.tick_diff(start, time.tick_now()) < 5 * time.Second {
		test_must(t, nloop.loop_run_once(&l, 10))
	}
	testing.expect_value(t, st2.acquired, 1)
	testing.expect(t, st2.conn == st1.conn, "same slot reused")
	testing.expect(t, srv.discards >= 1, "DISCARD ALL observed")
	testing.expect_value(t, st2.last_error, Error.None)
	testing.expect_value(t, async_pool_release(&pool, st2.handle, 4), Error.None)
	pump_until(t, &l, cond_pool_idle, &pool)
	testing.expect(t, srv.discards >= 2, "second DISCARD ALL")
	// Idle slot can be checked out again synchronously without connect.
	st3: Pool_Test_State
	testing.expect_value(t, async_pool_acquire(&pool, 5, pool_cb(&st3)), Error.None)
	testing.expect_value(t, st3.acquired, 1)
	testing.expect(t, st3.conn == st2.conn, "idle reuse")
	testing.expect_value(t, async_pool_release(&pool, st3.handle, 6), Error.None)
	pump_until(t, &l, cond_pool_idle, &pool)
	testing.expect(t, srv.discards >= 3, "third DISCARD ALL")
	testing.expect_value(t, async_pool_sweep(&pool, 7), Error.None)
	async_pool_destroy(&pool)
	Mock_Close_Server(t, &srv, &l)
}
