package ono

import "core:mem"
import "core:sync"
import "core:testing"
import "core:time"
import "onaz:net/loop"

// Park_Fail_Alloc fails allocations of at least min_size bytes while fail is set, so the park
// copy of a large answer fails while small allocations around it still go through.
Park_Fail_Alloc :: struct {
	backing:  mem.Allocator,
	fail:     i32,
	min_size: int,
}

@(private)
park_fail_alloc_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]u8, mem.Allocator_Error) {
	fa := cast(^Park_Fail_Alloc)data
	if fa == nil {
		return nil, .Out_Of_Memory
	}
	if sync.atomic_load(&fa.fail) != 0 && size >= fa.min_size {
		#partial switch mode {
		case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
			return nil, .Out_Of_Memory
		}
	}
	return fa.backing.procedure(fa.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

// Park_State drives the park failure hooks: mode 0 fails the first park, mode 1 fails the park
// of the second hook in answer_continue, and mode 2 releases from inside the holding hook.
Park_State :: struct {
	mu:               sync.Mutex,
	timer:            loop.Timer,
	fail:             ^Park_Fail_Alloc,
	big:              []u8,
	hold:             Answer_Hold,
	hold2:            Answer_Hold,
	has_hold:         bool,
	has_hold2:        bool,
	mode:             int,
	delay_ms:         i64,
	timer_ok:         bool,
	held_ok:          bool,
	second_held_ok:   bool,
	release_ok:       bool,
	early_tried:      bool,
	early_release_ok: bool,
	early_replace_ok: bool,
	hold_calls:       int,
	second_calls:     int,
	third_calls:      int,
	fin_calls:        int,
	fin_status:       int,
	fin_done:         sync.Sema,
	order:            [32]u8,
	order_len:        int,
}

// Park_Snap is a locked copy of the counters a park test reads after the answer.
Park_Snap :: struct {
	held_ok:          bool,
	second_held_ok:   bool,
	release_ok:       bool,
	early_tried:      bool,
	early_release_ok: bool,
	early_replace_ok: bool,
	timer_ok:         bool,
	hold_calls:       int,
	second_calls:     int,
	fin_calls:        int,
	fin_status:       int,
	order:            string,
}

@(private)
park_log :: proc(st: ^Park_State, ch: u8) {
	if st.order_len < len(st.order) {
		st.order[st.order_len] = ch
		st.order_len += 1
	}
}

@(private)
park_snap :: proc(st: ^Park_State, buf: []u8) -> Park_Snap {
	sync.mutex_lock(&st.mu)
	defer sync.mutex_unlock(&st.mu)
	n := copy(buf, st.order[:st.order_len])
	return Park_Snap{
		held_ok = st.held_ok, second_held_ok = st.second_held_ok, release_ok = st.release_ok,
		early_tried = st.early_tried, early_release_ok = st.early_release_ok,
		early_replace_ok = st.early_replace_ok, timer_ok = st.timer_ok,
		hold_calls = st.hold_calls, second_calls = st.second_calls,
		fin_calls = st.fin_calls, fin_status = st.fin_status, order = string(buf[:n]),
	}
}

// park_wait_snap polls until the timer callback recorded its release, or about two seconds pass.
@(private)
park_wait_snap :: proc(st: ^Park_State, buf: []u8) -> Park_Snap {
	snap := park_snap(st, buf)
	for waited := 0; waited < 400 && !snap.release_ok; waited += 1 {
		time.sleep(5 * time.Millisecond)
		snap = park_snap(st, buf)
	}
	return snap
}

// park_set_fail turns the failing allocator of st on or off.
@(private)
park_set_fail :: proc(st: ^Park_State, on: bool) {
	if st.fail != nil {
		sync.atomic_store(&st.fail.fail, 1 if on else 0)
	}
}

// park_timer_run releases the first hold on the loop thread when the timer is due.
@(private)
park_timer_run :: proc(l: ^loop.Loop, tm: ^loop.Timer) {
	_ = l
	st := cast(^Park_State)tm.data
	sync.mutex_lock(&st.mu)
	hold := st.hold
	has := st.has_hold
	sync.mutex_unlock(&st.mu)
	if !has {
		return
	}
	released := answer_release(hold)
	sync.mutex_lock(&st.mu)
	st.release_ok = released
	sync.mutex_unlock(&st.mu)
}

// park_arm_timer starts the release timer of the current hook on its loop.
@(private)
park_arm_timer :: proc(st: ^Park_State, r: ^Request) {
	st.timer.data = rawptr(st)
	st.timer.run = park_timer_run
	terr := loop.timer_start(&r.raw_server.lp, &st.timer, st.delay_ms)
	sync.mutex_lock(&st.mu)
	st.timer_ok = terr == .None
	sync.mutex_unlock(&st.mu)
}

// park_first_hook holds every answer it sees, ahead of the second and third hooks.
@(private)
park_first_hook :: proc(r: ^Request, res: ^Res, data: rawptr) {
	_ = res
	st := cast(^Park_State)data
	_ = header(r, "X-Held", "yes")
	hold, ok := answer_hold(r)
	early_release, early_replace, tried := false, false, false
	if ok && st.mode == 2 {
		tried = true
		early_release = answer_release(hold)
		early_replace = answer_replace(hold, text(503, "early"))
	}
	sync.mutex_lock(&st.mu)
	park_log(st, 'H')
	st.hold_calls += 1
	st.held_ok = ok
	st.early_tried = tried
	st.early_release_ok = early_release
	st.early_replace_ok = early_replace
	if ok {
		st.hold = hold
		st.has_hold = true
	}
	sync.mutex_unlock(&st.mu)
	if !ok {
		return
	}
	if st.mode == 0 {
		park_set_fail(st, true)
		return
	}
	park_arm_timer(st, r)
}

// park_second_hook runs after the first hook: it holds again only in mode 1, then fails its park.
@(private)
park_second_hook :: proc(r: ^Request, res: ^Res, data: rawptr) {
	st := cast(^Park_State)data
	_ = header(r, "X-Second", "yes")
	hold2: Answer_Hold
	ok2 := false
	if st.mode == 1 {
		res^ = Body{status = 200, content_type = "text/plain; charset=utf-8", data = st.big}
		hold2, ok2 = answer_hold(r)
	}
	sync.mutex_lock(&st.mu)
	park_log(st, 'S')
	st.second_calls += 1
	st.second_held_ok = ok2
	if ok2 {
		st.hold2 = hold2
		st.has_hold2 = true
	}
	sync.mutex_unlock(&st.mu)
	if ok2 {
		park_set_fail(st, true)
	}
}

// park_third_hook runs after the second hook.
@(private)
park_third_hook :: proc(r: ^Request, res: ^Res, data: rawptr) {
	_ = res
	st := cast(^Park_State)data
	_ = header(r, "X-Third", "yes")
	sync.mutex_lock(&st.mu)
	park_log(st, 'T')
	st.third_calls += 1
	sync.mutex_unlock(&st.mu)
}

// park_finish_hook counts the finish hooks and their status.
@(private)
park_finish_hook :: proc(r: ^Request, status: u16, body_bytes: int, data: rawptr) {
	_ = r
	_ = body_bytes
	st := cast(^Park_State)data
	sync.mutex_lock(&st.mu)
	park_log(st, 'F')
	st.fin_calls += 1
	st.fin_status = int(status)
	sync.mutex_unlock(&st.mu)
	sync.sema_post(&st.fin_done)
}

// park_mw registers the park hooks, then runs the chain.
@(private)
park_mw :: proc(c: ^Ctx(Park_State)) -> Res {
	if c.app.mode == 1 {
		_ = on_answer(c, park_third_hook, c.app)
	}
	_ = on_answer(c, park_second_hook, c.app)
	_ = on_answer(c, park_first_hook, c.app)
	_ = on_finish(c, park_finish_hook, c.app)
	return next(c)
}

// park_big_handler answers with a large body that is not in the request arena.
@(private)
park_big_handler :: proc(c: ^Ctx(Park_State)) -> Res {
	return Body{status = 200, content_type = "text/plain; charset=utf-8", data = c.app.big}
}

// park_late_handler answers late with the large body.
@(private)
park_late_handler :: proc(c: ^Ctx(Park_State)) -> Res {
	late, ok := defer_reply(c, 5)
	if !ok {
		return err(503, "busy")
	}
	_ = late_run_after(late, 15, proc(c: ^Ctx(Park_State), d: rawptr) -> Res {
		_ = d
		return Body{status = 200, content_type = "text/plain; charset=utf-8", data = c.app.big}
	})
	return later()
}

// park_ok_handler answers a plain hello.
@(private)
park_ok_handler :: proc(c: ^Ctx(Park_State)) -> Res {
	_ = c
	return text(200, "hello")
}

@(private)
park_start :: proc(t: ^testing.T, app: ^App(Park_State)) -> (Running_Server(Park_State), bool) {
	rs, err := start(app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, err, .None) {
		return rs, false
	}
	return rs, true
}

// park_release_held releases one stored hold and returns what answer_release said.
@(private)
park_release_held :: proc(st: ^Park_State, second: bool) -> bool {
	sync.mutex_lock(&st.mu)
	hold := st.hold2 if second else st.hold
	sync.mutex_unlock(&st.mu)
	return answer_release(hold)
}

@(test)
test_answer_hold_park_failure_normal_500 :: proc(t: ^testing.T) {
	fa := Park_Fail_Alloc{backing = context.allocator, min_size = 32768}
	big := new([65536]u8, context.allocator)
	defer free(big)
	app := app_init(Park_State, Park_State{fail = &fa, big = big[:], mode = 0, delay_ms = 60}, App_Options{}, mem.Allocator{procedure = park_fail_alloc_proc, data = &fa})
	defer app_destroy(&app)
	use(&app, park_mw)
	get(&app, "/big", park_big_handler)
	rs, ok := park_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	res := hold_get(rs.port, "/big")
	sync.atomic_store(&fa.fail, 0)
	testing.expect(t, res.ok, "request failed")
	testing.expect_value(t, res.status, 500)
	testing.expect_value(t, string(res.body[:res.body_len]), "Internal Server Error")
	_, has_second := resp_header(&res, "X-Second")
	testing.expect(t, has_second, "the remaining hook did not run after the failed park")
	_, has_held := resp_header(&res, "X-Held")
	testing.expect(t, has_held, "the header of the holding hook was lost")
	if !testing.expect(t, sync.sema_wait_with_timeout(&app.state.fin_done, 2 * time.Second)) {
		return
	}
	buf: [32]u8
	snap := park_snap(&app.state, buf[:])
	testing.expect(t, snap.held_ok, "the first hold did not succeed")
	testing.expect_value(t, snap.order, "HSF")
	testing.expect_value(t, snap.fin_calls, 1)
	testing.expect_value(t, snap.fin_status, 500)
	testing.expect(t, !park_release_held(&app.state, false), "a release after the failed park must return false")
}

@(test)
test_answer_hold_park_failure_late_500 :: proc(t: ^testing.T) {
	fa := Park_Fail_Alloc{backing = context.allocator, min_size = 32768}
	big := new([65536]u8, context.allocator)
	defer free(big)
	app := app_init(Park_State, Park_State{fail = &fa, big = big[:], mode = 0, delay_ms = 60}, App_Options{}, mem.Allocator{procedure = park_fail_alloc_proc, data = &fa})
	defer app_destroy(&app)
	use(&app, park_mw)
	get(&app, "/late", park_late_handler)
	rs, ok := park_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	res := hold_get(rs.port, "/late")
	sync.atomic_store(&fa.fail, 0)
	testing.expect(t, res.ok, "request failed")
	testing.expect_value(t, res.status, 500)
	testing.expect_value(t, string(res.body[:res.body_len]), "Internal Server Error")
	_, has_second := resp_header(&res, "X-Second")
	testing.expect(t, has_second, "the remaining hook did not run after the failed park")
	if !testing.expect(t, sync.sema_wait_with_timeout(&app.state.fin_done, 2 * time.Second)) {
		return
	}
	buf: [32]u8
	snap := park_snap(&app.state, buf[:])
	testing.expect(t, snap.held_ok, "the late hold did not succeed")
	testing.expect_value(t, snap.order, "HSF")
	testing.expect_value(t, snap.fin_calls, 1)
	testing.expect_value(t, snap.fin_status, 500)
	testing.expect(t, !park_release_held(&app.state, false), "a release after the failed park must return false")
}

@(test)
test_answer_hold_repark_failure_continue_500 :: proc(t: ^testing.T) {
	fa := Park_Fail_Alloc{backing = context.allocator, min_size = 32768}
	big := new([65536]u8, context.allocator)
	defer free(big)
	app := app_init(Park_State, Park_State{fail = &fa, big = big[:], mode = 1, delay_ms = 40}, App_Options{}, mem.Allocator{procedure = park_fail_alloc_proc, data = &fa})
	defer app_destroy(&app)
	use(&app, park_mw)
	get(&app, "/big", park_big_handler)
	rs, ok := park_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	res := hold_get(rs.port, "/big")
	sync.atomic_store(&fa.fail, 0)
	testing.expect(t, res.ok, "request failed")
	testing.expect_value(t, res.status, 500)
	testing.expect_value(t, string(res.body[:res.body_len]), "Internal Server Error")
	_, has_third := resp_header(&res, "X-Third")
	testing.expect(t, has_third, "the hook after the second holding hook did not run")
	if !testing.expect(t, sync.sema_wait_with_timeout(&app.state.fin_done, 2 * time.Second)) {
		return
	}
	buf: [32]u8
	snap := park_wait_snap(&app.state, buf[:])
	testing.expect(t, snap.held_ok, "the first hold did not succeed")
	testing.expect(t, snap.release_ok, "the first release did not succeed")
	testing.expect(t, snap.second_held_ok, "the second hold did not succeed")
	testing.expect_value(t, snap.order, "HSTF")
	testing.expect_value(t, snap.fin_calls, 1)
	testing.expect_value(t, snap.fin_status, 500)
	testing.expect(t, !park_release_held(&app.state, false), "a stale first release must return false")
	testing.expect(t, !park_release_held(&app.state, true), "a stale second release must return false")
}

@(test)
test_answer_hold_release_before_hook_returns_refused :: proc(t: ^testing.T) {
	app := app_init(Park_State, Park_State{mode = 2, delay_ms = 40})
	defer app_destroy(&app)
	use(&app, park_mw)
	get(&app, "/ok", park_ok_handler)
	rs, ok := park_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	res := hold_get(rs.port, "/ok")
	testing.expect(t, res.ok, "request failed")
	testing.expect_value(t, res.status, 200)
	testing.expect_value(t, string(res.body[:res.body_len]), "hello")
	if !testing.expect(t, sync.sema_wait_with_timeout(&app.state.fin_done, 2 * time.Second)) {
		return
	}
	buf: [32]u8
	snap := park_wait_snap(&app.state, buf[:])
	testing.expect(t, snap.held_ok && snap.timer_ok, "the hold or its timer failed")
	testing.expect(t, snap.early_tried, "the hook did not try the early release")
	testing.expect(t, !snap.early_release_ok, "an early release must return false")
	testing.expect(t, !snap.early_replace_ok, "an early replace must return false")
	testing.expect(t, snap.release_ok, "the later release did not go through")
	testing.expect_value(t, snap.order, "HSF")
	testing.expect_value(t, snap.fin_calls, 1)
	testing.expect_value(t, snap.fin_status, 200)
}
