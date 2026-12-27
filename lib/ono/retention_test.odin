package ono

import "base:runtime"
import "core:fmt"
import "core:log"
import "core:mem"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import "onaz:net/http/parse"
import "onaz:net/loop"

// Simultaneous uploads in the burst test; measurement runs raise it with -define:ONO_BURST=500.
@(private = "file")
BURST :: #config(ONO_BURST, 64)

@(private = "file")
Block :: struct {
	size: int,
	pool: bool,
}

// Meter counts requested bytes. Pool bytes are those ono's slot code asked for on a loop thread.
@(private = "file")
Meter :: struct {
	lock:        sync.Mutex,
	backing:     mem.Allocator,
	test_thread: int,
	blocks:      map[rawptr]Block,
	total:       int,
	pool:        int,
	pool_calls:  int,
	fail_size:   int,
}

@(private = "file")
meter_forget :: proc(m: ^Meter, ptr: rawptr) -> (block: Block, found: bool) {
	block, found = m.blocks[ptr]
	if found {
		delete_key(&m.blocks, ptr)
		m.total -= block.size
		if block.pool {
			m.pool -= block.size
		}
	}
	return
}

@(private = "file")
meter_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]u8, mem.Allocator_Error) {
	m := cast(^Meter)data
	sync.mutex_guard(&m.lock)
	ours := sync.current_thread_id() != m.test_thread &&
		(strings.has_suffix(loc.file_path, "/ono/server.odin") || strings.has_suffix(loc.file_path, "/ono/server_dispatch.odin") || strings.has_suffix(loc.file_path, "/ono/server_launch.odin") || strings.has_suffix(loc.file_path, "/ono/pending.odin"))
	allocates := mode == .Alloc || mode == .Alloc_Non_Zeroed || mode == .Resize || mode == .Resize_Non_Zeroed
	if allocates && ours && m.fail_size == size {
		m.fail_size = 0
		return nil, .Out_Of_Memory
	}
	result, err := m.backing.procedure(m.backing.data, mode, size, alignment, old_memory, old_size, loc)
	if err != nil {
		return result, err
	}
	if mode == .Free {
		meter_forget(m, old_memory)
	} else if allocates {
		old, found := meter_forget(m, old_memory)
		block := Block{size = size, pool = found ? old.pool : ours}
		if raw_data(result) != nil {
			m.blocks[raw_data(result)] = block
			m.total += size
			if block.pool {
				m.pool += size
				m.pool_calls += 1
			}
		}
	}
	return result, err
}

@(private = "file")
Fixture :: struct {
	meter:  Meter,
	app:    App(Test_State),
	server: Running_Server(Test_State),
}

// Snapshot is taken on the loop thread, after every earlier callback has finished.
@(private = "file")
Snapshot :: struct {
	fixture:  ^Fixture,
	total:    int,
	pool:     int,
	calls:    int,
	arena:    int,
	block:    rawptr,
	slots:    int,
	received: int,
	done:     sync.Sema,
}

@(private = "file")
snapshot_job :: proc(l: ^loop.Loop, data: rawptr) {
	_ = l
	s := cast(^Snapshot)data
	w := &s.fixture.server.workers[0]
	for block := w.arena.arena.curr_block; block != nil; block = block.prev {
		s.arena += int(block.committed)
	}
	for p in w.pending_all {
		s.received += len(p.body)
	}
	s.slots = len(w.pending_all)
	s.block = w.arena.arena.curr_block
	sync.mutex_lock(&s.fixture.meter.lock)
	s.total, s.pool, s.calls = s.fixture.meter.total, s.fixture.meter.pool, s.fixture.meter.pool_calls
	sync.mutex_unlock(&s.fixture.meter.lock)
	sync.sema_post(&s.done)
}

@(private = "file")
snapshot :: proc(t: ^testing.T, f: ^Fixture) -> (s: Snapshot) {
	job := new(Snapshot)
	defer free(job)
	job.fixture = f
	if loop.loop_defer(&f.server.workers[0].server.lp, snapshot_job, job) != .None {
		testing.expect(t, false, "loop_defer failed")
		return
	}
	sync.sema_wait(&job.done)
	return job^
}

// sweep_job runs the hook the loop calls, instead of waiting 4 seconds for the loop to do it.
@(private = "file")
sweep_job :: proc(l: ^loop.Loop, data: rawptr) {
	l.on_sweep(l, l.sweep_data)
	sync.sema_post(cast(^sync.Sema)data)
}

@(private = "file")
sweep_times :: proc(t: ^testing.T, f: ^Fixture, count: int) {
	for _ in 0 ..< count {
		done := new(sync.Sema)
		defer free(done)
		if loop.loop_defer(&f.server.workers[0].server.lp, sweep_job, done) != .None {
			testing.expect(t, false, "loop_defer failed")
			return
		}
		sync.sema_wait(done)
	}
}

@(private = "file")
length_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	return text(200, fmt.aprintf("%d", len(body(c)), allocator = c.arena))
}

// large_handler takes 600 KiB of small pieces from the request arena.
@(private = "file")
large_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	total := 0
	for _ in 0 ..< 600 {
		total += len(make([]u8, 1024, c.arena))
	}
	return text(200, total == 600 * 1024 ? "large" : "short")
}

@(private = "file")
fixture_start :: proc(t: ^testing.T, f: ^Fixture) -> bool {
	f.meter.backing = context.allocator
	f.meter.test_thread = sync.current_thread_id()
	f.meter.blocks = make(map[rawptr]Block)
	allocator := runtime.Allocator{procedure = meter_proc, data = &f.meter}
	f.app = app_init(Test_State, Test_State{}, allocator = allocator)
	post(&f.app, "/upload", length_handler)
	get(&f.app, "/large", large_handler)
	rs, err := start(&f.app, "127.0.0.1", 0)
	f.server = rs
	testing.expectf(t, err == .None, "start failed: %v", err)
	return err == .None
}

@(private = "file")
fixture_stop :: proc(f: ^Fixture) {
	stop(&f.server)
	app_destroy(&f.app)
	delete(f.meter.blocks)
}

// open_upload returns once 100 Continue shows that the request holds a slot.
@(private = "file")
open_upload :: proc(t: ^testing.T, f: ^Fixture, c: ^Socket_Client, length: int, extra := "") {
	ok: bool
	c^, ok = client_dial(f.server.port)
	testing.expect(t, ok, "dial failed")
	head := fmt.aprintf(
		"POST /upload HTTP/1.1\r\nHost: x\r\nExpect: 100-continue\r\n%sContent-Length: %d\r\n\r\n", extra, length,
	)
	defer delete(head)
	testing.expect(t, client_send_str(c, head), "send failed")
	line: [64]u8
	n, got := client_read_line(c, line[:])
	testing.expect(t, got && string(line[:n]) == "HTTP/1.1 100 Continue", "no 100 Continue")
	_, got = client_read_line(c, line[:])
	testing.expect(t, got)
}

@(private = "file")
send_body :: proc(t: ^testing.T, c: ^Socket_Client, count: int) {
	data := strings.repeat("a", count)
	defer delete(data)
	testing.expect(t, client_send_str(c, data), "send failed")
}

// read_answer reads one 200 response with the given body and leaves the connection open.
@(private = "file")
read_answer :: proc(t: ^testing.T, c: ^Socket_Client, want: string) {
	line: [128]u8
	n, ok := client_read_line(c, line[:])
	testing.expect(t, ok && string(line[:n]) == "HTTP/1.1 200 OK", "not a 200")
	for ok && n > 0 {
		n, ok = client_read_line(c, line[:])
	}
	got: [64]u8
	testing.expect(t, client_read_exact(c, got[:len(want)]), "short body")
	testing.expect_value(t, string(got[:len(want)]), want)
}

@(private = "file")
finish_upload :: proc(t: ^testing.T, c: ^Socket_Client, length: int) {
	send_body(t, c, length)
	want: [16]u8
	read_answer(t, c, fmt.bprintf(want[:], "%d", length))
	client_close(c)
}

// expect_one_starting_slot allows the ownership list its kept capacity.
@(private = "file")
expect_one_starting_slot :: proc(t: ^testing.T, got, cold: Snapshot, loc := #caller_location) {
	testing.expect_value(t, got.slots, 1, loc = loc)
	testing.expectf(
		t, got.pool <= cold.pool + POOL_LIST_KEEP * size_of(rawptr),
		"pool holds %d bytes, started with %d", got.pool, cold.pool, loc = loc,
	)
}

// request_headers builds 30 header lines, one of them 6000 bytes, which outgrow a new slot.
@(private = "file")
request_headers :: proc() -> string {
	long := strings.repeat("v", 6000)
	defer delete(long)
	b := strings.builder_make()
	fmt.sbprintf(&b, "X-Long: %s\r\n", long)
	for i in 0 ..< 29 {
		fmt.sbprintf(&b, "X-%d: y\r\n", i)
	}
	return strings.to_string(b)
}

@(private = "file")
upload :: proc(t: ^testing.T, f: ^Fixture, length: int, extra := "") {
	c: Socket_Client
	open_upload(t, f, &c, length, extra)
	finish_upload(t, &c, length)
}

// round opens every client, then finishes them all.
@(private = "file")
round :: proc(t: ^testing.T, f: ^Fixture, clients: []Socket_Client) {
	for &c in clients {
		open_upload(t, f, &c, 5)
	}
	for &c in clients {
		finish_upload(t, &c, 5)
	}
}

@(test)
test_retention_after_burst :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_start(t, &f) {
		return
	}
	defer fixture_stop(&f)
	cold := snapshot(t, &f)
	upload(t, &f, 5)
	warm := snapshot(t, &f)

	SIZE :: 100 * 1024
	clients := make([]Socket_Client, BURST)
	defer delete(clients)
	for &c in clients {
		open_upload(t, &f, &c, SIZE)
		send_body(t, &c, SIZE - 1)
	}
	peak := snapshot(t, &f)
	for peak.received < BURST * (SIZE - 1) {
		peak = snapshot(t, &f)
	}
	for &c, i in clients {
		// Every third client leaves, so slots are released by aborts too.
		if i % 3 == 0 {
			client_close(&c)
			continue
		}
		send_body(t, &c, 1)
		want: [16]u8
		read_answer(t, &c, fmt.bprintf(want[:], "%d", SIZE))
		client_close(&c)
	}
	// An upload after the last abort was seen has been answered, so every slot is free.
	time.sleep(20 * time.Millisecond)
	done := snapshot(t, &f)
	sweep_times(t, &f, 1)
	first := snapshot(t, &f)
	testing.expect_value(t, first.slots, BURST)
	sweep_times(t, &f, 1 + BURST / SWEEP_MAX_FREE)
	idle := snapshot(t, &f)
	log.infof("pool bytes: cold %d, one upload %d, peak %d, done %d, idle %d", cold.pool, warm.pool, peak.pool, done.pool, idle.pool)
	log.infof("all loop bytes: cold %d, one upload %d, peak %d, done %d, idle %d", cold.total, warm.total, peak.total, done.total, idle.total)
	expect_one_starting_slot(t, idle, cold)
	upload(t, &f, 5)
}

@(test)
test_retention_quiet_slot_returns_to_start :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_start(t, &f) {
		return
	}
	defer fixture_stop(&f)
	cold := snapshot(t, &f)
	headers := request_headers()
	defer delete(headers)
	upload(t, &f, 30000, headers)
	sweep_times(t, &f, 1)
	testing.expect(t, snapshot(t, &f).pool > cold.pool, "a slot used this interval was trimmed")
	sweep_times(t, &f, 1)
	testing.expect_value(t, snapshot(t, &f).pool, cold.pool)
	upload(t, &f, 30000, headers)
}

@(test)
test_retention_grown_requests_allocate_once :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_start(t, &f) {
		return
	}
	defer fixture_stop(&f)
	headers := request_headers()
	defer delete(headers)
	upload(t, &f, 32 * 1024, headers)
	first := snapshot(t, &f)
	for _ in 0 ..< 20 {
		upload(t, &f, 32 * 1024, headers)
		// A sweep between requests must not undo the warm slot.
		sweep_times(t, &f, 1)
	}
	testing.expect_value(t, snapshot(t, &f).calls, first.calls)
}

@(test)
test_retention_rounds_allocate_once :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_start(t, &f) {
		return
	}
	defer fixture_stop(&f)
	clients := make([]Socket_Client, 40)
	defer delete(clients)
	round(t, &f, clients)
	first := snapshot(t, &f)
	for _ in 0 ..< 5 {
		round(t, &f, clients)
		sweep_times(t, &f, 1)
	}
	last := snapshot(t, &f)
	testing.expect_value(t, last.calls, first.calls)
	testing.expect_value(t, last.slots, 40)
}

@(test)
test_retention_slot_in_use_survives_sweeps :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_start(t, &f) {
		return
	}
	defer fixture_stop(&f)
	held, other: Socket_Client
	open_upload(t, &f, &held, 40000)
	send_body(t, &held, 30000)
	open_upload(t, &f, &other, 5)
	finish_upload(t, &other, 5)
	sweep_times(t, &f, 3)
	testing.expect_value(t, snapshot(t, &f).slots, 2)
	send_body(t, &held, 10000)
	read_answer(t, &held, "40000")
	client_close(&held)
}

// fill_job builds count free slots on the loop thread, which owns the pool.
@(private = "file")
Fill :: struct {
	fixture: ^Fixture,
	count:   int,
	done:    sync.Sema,
}

@(private = "file")
fill_job :: proc(l: ^loop.Loop, data: rawptr) {
	_ = l
	fill := cast(^Fill)data
	w := &fill.fixture.server.workers[0]
	held := make([]^Pending_Req, fill.count)
	defer delete(held)
	for &p in held {
		p = worker_pending_acquire(w)
	}
	for p in held {
		worker_pending_release(w, p)
	}
	sync.sema_post(&fill.done)
}

@(test)
test_retention_sweep_is_bounded :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_start(t, &f) {
		return
	}
	defer fixture_stop(&f)
	fill := new(Fill)
	defer free(fill)
	fill.fixture = &f
	fill.count = 2 * SWEEP_MAX_FREE + 10
	testing.expect(t, loop.loop_defer(&f.server.workers[0].server.lp, fill_job, fill) == .None)
	sync.sema_wait(&fill.done)
	sweep_times(t, &f, 1)
	testing.expect_value(t, snapshot(t, &f).slots, fill.count)
	for want in ([3]int{fill.count - SWEEP_MAX_FREE, 10, 1}) {
		start_tick := time.tick_now()
		sweep_times(t, &f, 1)
		log.infof("sweep took %v", time.tick_since(start_tick))
		testing.expect_value(t, snapshot(t, &f).slots, want)
	}
	upload(t, &f, 5)
}

@(test)
test_retention_failed_trim_keeps_slot_usable :: proc(t: ^testing.T) {
	headers := request_headers()
	defer delete(headers)
	// The starting sizes of the head, header and body buffers.
	for size in ([3]int{SLOT_HEAD_BYTES, SLOT_HEADERS * size_of(parse.Header), SLOT_BODY_BYTES}) {
		f: Fixture
		if !fixture_start(t, &f) {
			return
		}
		defer fixture_stop(&f)
		upload(t, &f, 30000, headers)
		sweep_times(t, &f, 1)
		sync.mutex_lock(&f.meter.lock)
		f.meter.fail_size = size
		sync.mutex_unlock(&f.meter.lock)
		sweep_times(t, &f, 1)
		sync.mutex_lock(&f.meter.lock)
		testing.expectf(t, f.meter.fail_size == 0, "no allocation of %d bytes on trim", size)
		sync.mutex_unlock(&f.meter.lock)
		upload(t, &f, 30000, headers)
		upload(t, &f, 5)
	}
}

@(private = "file")
get_large :: proc(t: ^testing.T, f: ^Fixture) {
	res := raw_request(f.server.port, "GET /large HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	expect_ok(t, &res, 200, "large")
}

@(test)
test_retention_arena :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_start(t, &f) {
		return
	}
	defer fixture_stop(&f)
	get_large(t, &f)
	busy := snapshot(t, &f)
	testing.expect(t, busy.arena > ARENA_KEEP_BYTES, "the answer did not grow the arena")
	// Under load the block stays, through sweeps too.
	for _ in 0 ..< 3 {
		get_large(t, &f)
		sweep_times(t, &f, 1)
		now := snapshot(t, &f)
		testing.expect(t, now.block == busy.block && now.arena == busy.arena, "the arena block changed")
	}
	sweep_times(t, &f, 1)
	quiet := snapshot(t, &f)
	log.infof("arena committed: busy %d, quiet %d", busy.arena, quiet.arena)
	testing.expectf(t, quiet.arena <= ARENA_KEEP_BYTES, "arena keeps %d bytes", quiet.arena)
	get_large(t, &f)
}

// drop_job leaves the arena without a block, as a failed init after a sweep does.
@(private = "file")
drop_job :: proc(l: ^loop.Loop, data: rawptr) {
	_ = l
	fill := cast(^Fill)data
	req_arena_destroy(&fill.fixture.server.workers[0].arena.arena)
	sync.sema_post(&fill.done)
}

@(test)
test_retention_arena_without_block :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_start(t, &f) {
		return
	}
	defer fixture_stop(&f)
	fill := new(Fill)
	defer free(fill)
	fill.fixture = &f
	testing.expect(t, loop.loop_defer(&f.server.workers[0].server.lp, drop_job, fill) == .None)
	sync.sema_wait(&fill.done)
	get_large(t, &f)
}
