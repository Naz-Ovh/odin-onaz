package async

import "core:mem"
import "core:sync"
import "core:testing"
import "core:time"

@(private = "file")
add0 :: proc() -> int {
	return 7
}

add1 :: proc(x: int) -> int {
	return x + 1
}

@(private = "file")
sum2 :: proc(a: int, b: int) -> int {
	return a + b
}

@(private = "file")
mix3 :: proc(a: int, b: string, c: bool) -> string {
	if c {
		return b
	}
	return "no"
}

@(private = "file")
pair4 :: proc(a: int, b: int, c: int, d: int) -> int {
	return a + b + c + d
}

@(private = "file")
pair5 :: proc(a: int, b: int, c: int, d: int, e: int) -> int {
	return a + b + c + d + e
}

@(private = "file")
pair6 :: proc(a: int, b: int, c: int, d: int, e: int, f: int) -> int {
	return a + b + c + d + e + f
}

@(private = "file")
Pair_Result :: struct {
	a: int,
	b: string,
}

@(private = "file")
make_pair :: proc(x: int) -> Pair_Result {
	return {a = x, b = "pair"}
}

@(private = "file")
void_hits: int

@(private = "file")
hit0 :: proc() {
	_ = sync.atomic_add(&void_hits, 1)
}

hit1 :: proc(p: ^int) {
	_ = sync.atomic_add(p, 1)
}

@(private = "file")
hit2 :: proc(p: ^int, n: int) {
	for _ in 0 ..< n {
		_ = sync.atomic_add(p, 1)
	}
}

sleep_id :: proc(d: time.Duration, id: int) -> int {
	sleep(d)
	return id
}

@(private = "file")
inner_task :: proc(x: int) -> int {
	yield()
	return x + 1
}

@(private = "file")
middle_task :: proc(x: int) -> int {
	t := async(inner_task, x)
	return await(t) + 1
}

outer_task :: proc(x: int) -> int {
	t := async(middle_task, x)
	sleep(2 * time.Millisecond)
	return await(t) + 1
}

@(private = "file")
await_thread_in_task :: proc(x: int) -> int {
	t := thread(add1, x)
	return await(t) + 1
}

@(private = "file")
await_in_thread :: proc(p: ^int) {
	t := async(add1, 41)
	p^ = await(t)
}

pair_awaiter :: proc(x: int) -> int {
	a := async(sleep_id, time.Millisecond, x)
	b := async(sleep_id, time.Millisecond, x + 100)
	return await(a) * 1000 + await(b)
}

@(private = "file")
Yield_State :: struct {
	result:  int,
	changes: int,
}

@(private = "file")
yield_task :: proc(s: ^Yield_State) {
	local := 0
	last := -1
	changes := 0
	for i in 0 ..< 200 {
		local += i
		w := current_worker()
		if w != nil {
			if last != -1 && w.id != last {
				changes += 1
			}
			last = w.id
		}
		yield()
	}
	s.result = local
	s.changes = changes
}

@(private = "file")
Order_State :: struct {
	mutex: sync.Mutex,
	order: [dynamic]int,
}

@(private = "file")
record_sleep :: proc(id: int, d: time.Duration, s: ^Order_State) {
	sleep(d)
	sync.mutex_lock(&s.mutex)
	_ = append(&s.order, id)
	sync.mutex_unlock(&s.mutex)
}

@(private = "file")
Temp_State :: struct {
	ok:            bool,
	expected_data: rawptr,
}

@(private = "file")
temp_task :: proc(s: ^Temp_State) {
	data := make([]int, 16, context.temp_allocator)
	for i in 0 ..< 16 {
		data[i] = i*3 + 5
	}
	ok := context.allocator.data == s.expected_data
	for _ in 0 ..< 50 {
		yield()
		for i in 0 ..< 16 {
			if data[i] != i*3 + 5 {
				ok = false
			}
		}
	}
	s.ok = ok
}

sleep_hit :: proc(d: time.Duration, p: ^int) {
	sleep(d)
	_ = sync.atomic_add(p, 1)
}

@(private = "file")
yield_hit :: proc(p: ^int) {
	for _ in 0 ..< 1000 {
		yield()
	}
	_ = sync.atomic_add(p, 1)
}

@(private = "file")
busy_hit :: proc(p: ^int) {
	start := time.tick_now()
	for time.tick_since(start) < 20 * time.Millisecond {
		_ = sync.atomic_add(p, 0)
	}
	_ = sync.atomic_add(p, 1)
}

@(private = "file")
failing_allocator :: mem.Allocator {
	procedure = failing_allocator_proc,
}

@(private = "file")
failing_allocator_proc :: proc(allocator_data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, location := #caller_location) -> ([]byte, mem.Allocator_Error) {
	_ = allocator_data
	_ = size
	_ = alignment
	_ = old_memory
	_ = old_size
	_ = location
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		return nil, .Out_Of_Memory
	case .Free, .Free_All, .Query_Info:
		return nil, .None
	case .Query_Features:
		set := (^mem.Allocator_Mode_Set)(old_memory)
		if set != nil {
			set^ = {}
		}
		return nil, .None
	}
	return nil, .None
}

@(private = "file")
Block_State :: struct {
	started:  int,
	finished: int,
}

@(private = "file")
blocked_task :: proc(s: ^Block_State) {
	_ = sync.atomic_add(&s.started, 1)
	time.sleep(300 * time.Millisecond)
	_ = sync.atomic_add(&s.finished, 1)
}

test_results_all_arities_body :: proc(t: ^testing.T) {
	defer stop()
	testing.expect_value(t, await(async(add0)), 7)
	testing.expect_value(t, await(async(add1, 41)), 42)
	testing.expect_value(t, await(async(sum2, 20, 22)), 42)
	testing.expect_value(t, await(async(mix3, 1, "yes", true)), "yes")
	testing.expect_value(t, await(async(pair4, 1, 2, 3, 4)), 10)
	testing.expect_value(t, await(async(pair5, 1, 2, 3, 4, 5)), 15)
	testing.expect_value(t, await(async(pair6, 1, 2, 3, 4, 5, 6)), 21)
	r := await(async(make_pair, 9))
	testing.expect_value(t, r.a, 9)
	testing.expect_value(t, r.b, "pair")
	before := sync.atomic_load(&void_hits)
	await(async(hit0))
	testing.expect_value(t, sync.atomic_load(&void_hits), before + 1)
	hits: int
	await(async(hit1, &hits))
	testing.expect_value(t, sync.atomic_load(&hits), 1)
	await(async(hit2, &hits, 3))
	testing.expect_value(t, sync.atomic_load(&hits), 4)
	testing.expect_value(t, await(thread(add1, 41)), 42)
	testing.expect_value(t, await(thread(sum2, 1, 2)), 3)
	await(thread(hit1, &hits))
	testing.expect_value(t, sync.atomic_load(&hits), 5)
}

test_nested_await_body :: proc(t: ^testing.T) {
	defer stop()
	testing.expect_value(t, await(async(outer_task, 40)), 43)
	testing.expect_value(t, await(async(await_thread_in_task, 41)), 43)
}

test_await_finished_running_and_in_thread_body :: proc(t: ^testing.T) {
	defer stop()
	finished := async(sleep_id, 10 * time.Millisecond, 5)
	time.sleep(40 * time.Millisecond)
	testing.expect_value(t, await(finished), 5)
	running := async(sleep_id, 20 * time.Millisecond, 6)
	testing.expect_value(t, await(running), 6)
	out: int
	testing.expect_value(t, await(thread(hit1, &out)), None{})
	testing.expect_value(t, sync.atomic_load(&out), 1)
	out2: int
	in_thread := thread(await_in_thread, &out2)
	await(in_thread)
	testing.expect_value(t, out2, 42)
}

test_two_finish_at_same_moment_body :: proc(t: ^testing.T) {
	defer stop()
	for i in 0 ..< 2000 {
		a := async(add1, i)
		b := async(add1, i + 100)
		testing.expect_value(t, await(a), i + 1)
		testing.expect_value(t, await(b), i + 101)
	}
	for i in 0 ..< 200 {
		testing.expect_value(t, await(async(pair_awaiter, i)), i*1000 + i + 100)
	}
}

test_sleep_order_body :: proc(t: ^testing.T) {
	defer stop()
	testing.expect(t, start(Options{workers = 1}))
	state := Order_State{order = make([dynamic]int, context.allocator)}
	defer delete(state.order)
	a := async(record_sleep, 3, 30 * time.Millisecond, &state)
	b := async(record_sleep, 1, 10 * time.Millisecond, &state)
	c := async(record_sleep, 2, 20 * time.Millisecond, &state)
	await(a)
	await(b)
	await(c)
	testing.expect_value(t, len(state.order), 3)
	if len(state.order) == 3 {
		testing.expect_value(t, state.order[0], 1)
		testing.expect_value(t, state.order[1], 2)
		testing.expect_value(t, state.order[2], 3)
	}
}

test_ten_thousand_yielding_tasks_body :: proc(t: ^testing.T) {
	defer stop()
	testing.expect(t, start(Options{workers = 4}))
	states := make([]Yield_State, 10_000, context.allocator)
	defer delete(states)
	handles := make([dynamic]Task(None), context.allocator)
	defer delete(handles)
	for i in 0 ..< 10_000 {
		testing.expect(t, reserve(&handles, i + 1) == nil)
		_ = append(&handles, async(yield_task, &states[i]))
	}
	for h in handles {
		await(h)
	}
	for s in states {
		testing.expect_value(t, s.result, 19900)
	}
}

test_temp_allocator_moves_body :: proc(t: ^testing.T) {
	defer stop()
	testing.expect(t, start(Options{workers = 4}))
	states := make([]Temp_State, 200, context.allocator)
	defer delete(states)
	handles := make([dynamic]Task(None), context.allocator)
	defer delete(handles)
	for i in 0 ..< 200 {
		states[i].expected_data = context.allocator.data
		_ = append(&handles, async(temp_task, &states[i]))
	}
	for h in handles {
		await(h)
	}
	for s in states {
		testing.expect(t, s.ok)
	}
}

test_detach_and_stop_body :: proc(t: ^testing.T) {
	defer stop()
	testing.expect(t, start(Options{workers = 2}))
	hits: int
	for _ in 0 ..< 20 {
		detach(async(sleep_hit, 20 * time.Millisecond, &hits))
	}
	for _ in 0 ..< 5 {
		detach(thread(sleep_hit, 20 * time.Millisecond, &hits))
	}
	stop()
	testing.expect_value(t, sync.atomic_load(&hits), 25)
}

test_stop_with_sleeping_ready_running_and_restart_body :: proc(t: ^testing.T) {
	defer stop()
	testing.expect(t, start(Options{workers = 2}))
	a, b, c: int
	detach(async(sleep_hit, 30 * time.Millisecond, &a))
	detach(async(yield_hit, &b))
	detach(async(busy_hit, &c))
	stop()
	testing.expect_value(t, sync.atomic_load(&a), 1)
	testing.expect_value(t, sync.atomic_load(&b), 1)
	testing.expect_value(t, sync.atomic_load(&c), 1)
	testing.expect(t, start(Options{workers = 1}))
	testing.expect_value(t, await(async(add1, 1)), 2)
}

test_stop_cleans_detached_tasks_body :: proc(t: ^testing.T) {
	defer stop()
	for _ in 0 ..< 50 {
		detach(async(add1, 1))
	}
	stop()
	testing.expect(t, true)
}

test_creation_failure_runs_inline_body :: proc(t: ^testing.T) {
	defer stop()
	testing.expect(t, start(Options{workers = 1}))
	hits: int
	saved := context.allocator
	context.allocator = failing_allocator
	h := async(add1, 41)
	hv := async(hit1, &hits)
	ht := thread(add1, 1)
	context.allocator = saved
	testing.expect_value(t, await(h), 42)
	await(hv)
	testing.expect_value(t, sync.atomic_load(&hits), 1)
	testing.expect_value(t, await(ht), 2)
}

test_blocked_thread_tasks_do_not_stop_others_body :: proc(t: ^testing.T) {
	defer stop()
	testing.expect(t, start(Options{workers = 2, max_threads = 16}))
	state: Block_State
	handles := make([dynamic]Task(None), context.allocator)
	defer delete(handles)
	for _ in 0 ..< 8 {
		_ = append(&handles, thread(blocked_task, &state))
	}
	started_at := time.tick_now()
	for sync.atomic_load(&state.started) < 8 && time.tick_since(started_at) < 2 * time.Second {
		time.sleep(time.Millisecond)
	}
	testing.expect_value(t, sync.atomic_load(&state.started), 8)
	quick := thread(add1, 4)
	testing.expect_value(t, await(quick), 5)
	testing.expect_value(t, sync.atomic_load(&state.finished), 0)
	testing.expect_value(t, await(async(add1, 5)), 6)
	for h in handles {
		await(h)
	}
	testing.expect_value(t, sync.atomic_load(&state.finished), 8)
}

test_sleep_and_yield_on_plain_threads_body :: proc(t: ^testing.T) {
	defer stop()
	started_at := time.tick_now()
	sleep(5 * time.Millisecond)
	testing.expectf(t, time.tick_since(started_at) >= 4 * time.Millisecond, "plain sleep took %v, want at least 4ms", time.tick_since(started_at))
	yield()
	testing.expect_value(t, await(thread(sleep_id, 5 * time.Millisecond, 9)), 9)
}

test_worker_started_counter_body :: proc(t: ^testing.T) {
	defer stop()
	testing.expect(t, start(Options{workers = 2}))
	for _ in 0 ..< 20 {
		testing.expect_value(t, await(async(add1, 1)), 2)
	}
	// Seq_Cst live load bounds the counter sum.
	live := int(sync.atomic_load_explicit(&rt.live_workers, .Seq_Cst))
	started: u64
	ended: u64
	for idx in 0 ..< live {
		w := rt.workers[idx]
		// Seq_Cst started load reads one worker's spawn count.
		started += sync.atomic_load_explicit(&w.started, .Seq_Cst)
		// Seq_Cst ended load reads one worker's finish count.
		ended += sync.atomic_load_explicit(&w.ended, .Seq_Cst)
	}
	testing.expect(t, started >= 20)
	testing.expect_value(t, started, ended)
}

test_sleep_with_shrink_option_body :: proc(t: ^testing.T) {
	defer stop()
	testing.expect(t, start(Options{workers = 1, shrink_after = time.Millisecond}))
	testing.expect_value(t, await(async(sleep_id, 20 * time.Millisecond, 3)), 3)
}

@(private = "file")
meanwhile_task :: proc(p: ^int) -> int {
	_ = sync.atomic_add(p, 1)
	return 42
}

// test_runs_meanwhile_body checks that a spawned task runs while the spawner stays busy.
test_runs_meanwhile_body :: proc(t: ^testing.T) {
	defer stop()
	testing.expect(t, start(Options{workers = 2}))
	flag: int
	a := async(meanwhile_task, &flag)
	started_at := time.tick_now()
	for sync.atomic_load(&flag) == 0 && time.tick_since(started_at) < 2 * time.Second {
		sync.cpu_relax()
	}
	testing.expectf(t, sync.atomic_load(&flag) == 1, "async task did not run while the spawner was busy")
	testing.expect_value(t, await(a), 42)
}

test_workers_one_no_extra_body :: proc(t: ^testing.T) {
	defer stop()
	testing.expect(t, start(Options{workers = 1}))
	testing.expect_value(t, await(async(outer_task, 40)), 43)
	testing.expect_value(t, await(async(pair_awaiter, 3)), 3003 + 100)
	hits: int
	detach(async(sleep_hit, 10 * time.Millisecond, &hits))
	testing.expect_value(t, await(async(sleep_id, 30 * time.Millisecond, 1)), 1)
	testing.expect_value(t, sync.atomic_load(&hits), 1)
	// Seq_Cst live load reads how many workers were created.
	live := sync.atomic_load_explicit(&rt.live_workers, .Seq_Cst)
	testing.expect_value(t, live, i32(1))
}

test_restart_100_body :: proc(t: ^testing.T) {
	defer stop()
	for _ in 0 ..< 100 {
		testing.expect(t, start(Options{workers = 2}))
		testing.expect_value(t, await(async(add1, 7)), 8)
		stop()
	}
}

test_header_size_body :: proc(t: ^testing.T) {
	testing.expectf(t, size_of(Header) <= 192, "header size is %d bytes, want at most 192", size_of(Header))
}

// test_stop_with_sleeping_tasks_body checks that stop drains sleeping tasks before teardown.
test_stop_with_sleeping_tasks_body :: proc(t: ^testing.T) {
	defer stop()
	testing.expect(t, start(Options{workers = 2}))
	hits: int
	for _ in 0 ..< 5 {
		detach(async(sleep_hit, 80 * time.Millisecond, &hits))
	}
	started_at := time.tick_now()
	stop()
	elapsed := time.tick_since(started_at)
	testing.expectf(t, sync.atomic_load(&hits) == 5, "stop returned with %d of 5 sleeping tasks done", sync.atomic_load(&hits))
	testing.expectf(t, elapsed >= 70 * time.Millisecond && elapsed < 2 * time.Second, "stop with sleepers took %v", elapsed)
}
