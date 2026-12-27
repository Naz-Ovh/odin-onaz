package realtime

import "base:runtime"
import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import "onaz:ono"

// Rc_State is the app state of the answer race tests.
Rc_State :: struct {
	mu:      sync.Mutex,
	answers: [dynamic]Answer,
	results: []int,
	done:    int,
	closes:  int,
}

// Rc_Job carries one answer attempt of the load test to a worker thread.
Rc_Job :: struct {
	answer: Answer,
	st:     ^Rc_State,
	idx:    int,
	qty:    i32,
}

// rc_store keeps one deferred answer of the race tests.
rc_store :: proc(st: ^Rc_State, a: Answer) {
	sync.mutex_lock(&st.mu)
	_, _ = append(&st.answers, a)
	sync.mutex_unlock(&st.mu)
}

// rc_answers_len returns how many deferred answers the race tests stored.
rc_answers_len :: proc(st: ^Rc_State) -> int {
	sync.mutex_lock(&st.mu)
	defer sync.mutex_unlock(&st.mu)
	return len(st.answers)
}

// rc_answer_at returns the stored deferred answer at idx of the race tests.
rc_answer_at :: proc(st: ^Rc_State, idx: int) -> Answer {
	sync.mutex_lock(&st.mu)
	defer sync.mutex_unlock(&st.mu)
	return st.answers[idx]
}

// rc_closes returns how many closes the race tests saw.
rc_closes :: proc(st: ^Rc_State) -> int {
	sync.mutex_lock(&st.mu)
	defer sync.mutex_unlock(&st.mu)
	return st.closes
}

// rc_done returns how many worker attempts finished in the load test.
rc_done :: proc(st: ^Rc_State) -> int {
	sync.mutex_lock(&st.mu)
	defer sync.mutex_unlock(&st.mu)
	return st.done
}

// rc_result returns the recorded outcome of attempt idx of the load test.
rc_result :: proc(st: ^Rc_State, idx: int) -> int {
	sync.mutex_lock(&st.mu)
	defer sync.mutex_unlock(&st.mu)
	return st.results[idx]
}

// rc_wait_answers waits until want deferred answers are stored.
rc_wait_answers :: proc(t: ^testing.T, st: ^Rc_State, want: int) {
	for _ in 0 ..< 400 {
		if rc_answers_len(st) >= want {
			return
		}
		time.sleep(5 * time.Millisecond)
	}
	testing.expectf(t, rc_answers_len(st) >= want, "answers did not reach %d", want)
}

// rc_wait_closes waits until want closes were seen.
rc_wait_closes :: proc(t: ^testing.T, st: ^Rc_State, want: int) {
	for _ in 0 ..< 400 {
		if rc_closes(st) >= want {
			return
		}
		time.sleep(5 * time.Millisecond)
	}
	testing.expectf(t, rc_closes(st) >= want, "closes did not reach %d", want)
}

// rc_open counts nothing: it only keeps the route open callback of the race tests.
rc_open :: proc(ws: ^ono.Ws(Rc_State)) {
	_ = ws
}

// rc_close counts closes of the race tests.
rc_close :: proc(ws: ^ono.Ws(Rc_State), code: u16, reason: string) {
	_ = ws
	_ = code
	_ = reason
	sync.mutex_lock(&ws.app.mu)
	ws.app.closes += 1
	sync.mutex_unlock(&ws.app.mu)
}

// rc_ask_slow takes a deferred answer and stores it for the race tests.
rc_ask_slow :: proc(ws: ^ono.Ws(Rc_State), m: Rt_Save_In) -> (Rt_Saved, Error) {
	a, ok := answer_later(ws)
	if ok {
		rc_store(ws.app, a)
	}
	return Rt_Saved{name = m.name, qty = -1}, {}
}

// rc_begin registers the slow question on app, starts it and returns the running server.
rc_begin :: proc(t: ^testing.T, app: ^ono.App(Rc_State), loops: int) -> (rs: ono.Running_Server(Rc_State), ok: bool) {
	events(app, "/live/:id", Events(Rc_State) {
		on = {ask("slow", rc_ask_slow)},
		open = rc_open,
		close = rc_close,
	}, ono.Ws_Options{})
	testing.expectf(t, ono.app_error(app) == "", "unexpected problem: %s", ono.app_error(app))
	started, err := ono.start(app, "127.0.0.1", 0, loops)
	testing.expectf(t, err == .None, "start failed: %v", err)
	rs = started
	return rs, err == .None
}

// race_t is the test of the hook that closes and reopens between claim and post.
race_t: ^testing.T
// race_st is the state of that test.
race_st: ^Rc_State
// race_port is the port of that test.
race_port: int
// race_c1 is the first client of that test, closed by the hook.
race_c1: Rt_Cli
// race_c2 is the second client of that test, opened by the hook.
race_c2: Rt_Cli
// race_fresh is the deferred answer of the second client, read by the hook.
race_fresh: Answer
// race_old_slot is the slot of the first deferred answer of that test.
race_old_slot: i32
// race_same_slot tells whether the second client reused the slot of the first.
race_same_slot: bool
// race_hook_done tells whether the hook ran.
race_hook_done: bool

// race_after_claim closes the first client, reopens the route and takes a fresh deferred answer.
race_after_claim :: proc() {
	answer_after_claim_hook = nil
	answer_hook_table = nil
	answer_hook_slot = -1
	answer_hook_generation = 0
	race_hook_done = true
	rt_close_cli(&race_c1)
	rc_wait_closes(race_t, race_st, 1)
	c2, ok2 := rt_open(race_t, race_port, "/live/2")
	race_c2 = c2
	if !ok2 {
		return
	}
	rt_send_text(race_t, &race_c2, `{"id":22,"event":"slow","data":{"name":"y","qty":1}}`)
	rc_wait_answers(race_t, race_st, 2)
	if rc_answers_len(race_st) >= 2 {
		race_fresh = rc_answer_at(race_st, 1)
	}
	race_same_slot = race_fresh.slot == race_old_slot
}

@(test)
test_realtime_answer_between_close_and_reopen :: proc(t: ^testing.T) {
	app := ono.app_init(Rc_State, Rc_State{})
	defer {
		delete(app.state.answers)
		ono.app_destroy(&app)
	}
	rs, ok := rc_begin(t, &app, 1)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	c1, cok := rt_open(t, rs.port, "/live/1")
	if !cok {
		return
	}
	race_t = t
	race_st = &app.state
	defer race_st = nil
	race_port = rs.port
	race_c1 = c1
	race_fresh = {}
	race_same_slot = false
	race_hook_done = false
	rt_send_text(t, &c1, `{"id":11,"event":"slow","data":{"name":"x","qty":1}}`)
	rc_wait_answers(t, &app.state, 1)
	old := rc_answer_at(&app.state, 0)
	race_old_slot = old.slot
	answer_hook_table = old.table
	answer_hook_slot = old.slot
	answer_hook_generation = old.generation
	answer_after_claim_hook = race_after_claim
	posted := answer(old, Rt_Saved{name = "old", qty = 11})
	testing.expect(t, race_hook_done, "hook ran between claim and post")
	testing.expect(t, !posted, "answer to the closed connection was refused")
	testing.expect(t, race_same_slot, "the next connection reused the slot")
	testing.expect(t, !answer(old, Rt_Saved{name = "old", qty = 11}), "old answer stays stale")
	testing.expect(t, answer(race_fresh, Rt_Saved{name = "new", qty = 22}), "fresh slot was left alone")
	rt_expect_text(t, &race_c2, `{"id":22,"data":{"name":"new","qty":22}}`)
	rt_close_cli(&race_c2)
	// c1 was closed by the hook and its buffers freed there; do not close the copy again.
}

// rc_msg builds one slow question text for id. The caller deletes the result.
rc_msg :: proc(id: int) -> string {
	buf: [16]u8
	text := strconv.write_int(buf[:], i64(id), 10)
	return strings.concatenate({`{"id":`, text, `,"event":"slow","data":{"name":"x","qty":1}}`})
}

// rc_want builds the expected answer frame for id of the load test. The caller deletes the result.
rc_want :: proc(id: int) -> string {
	buf_id: [16]u8
	buf_qty: [16]u8
	id_text := strconv.write_int(buf_id[:], i64(id), 10)
	qty_text := strconv.write_int(buf_qty[:], i64(id), 10)
	return strings.concatenate({`{"id":`, id_text, `,"data":{"name":"load","qty":`, qty_text, `}}`})
}

// rc_thread_answer attempts one deferred answer from a worker thread of the load test.
rc_thread_answer :: proc(data: rawptr) {
	job := cast(^Rc_Job)data
	ok := answer(job.answer, Rt_Saved{name = "load", qty = job.qty})
	sync.mutex_lock(&job.st.mu)
	job.st.results[job.idx] = 1 if ok else 0
	job.st.done += 1
	sync.mutex_unlock(&job.st.mu)
	free(job, runtime.heap_allocator())
}

@(test)
test_realtime_answers_from_threads_under_load :: proc(t: ^testing.T) {
	app := ono.app_init(Rc_State, Rc_State{})
	defer {
		delete(app.state.answers)
		ono.app_destroy(&app)
	}
	rs, ok := rc_begin(t, &app, 2)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	clients: [4]Rt_Cli
	for ci in 0 ..< 4 {
		path := fmt.aprintf("/live/%d", ci)
		c, cok := rt_open(t, rs.port, path)
		delete(path)
		clients[ci] = c
		if !cok {
			return
		}
	}
	defer {
		for ci in 1 ..< 4 {
			rt_close_cli(&clients[ci])
		}
	}
	seq := 0
	for ci in 0 ..< 4 {
		for qi in 1 ..= 8 {
			id := ci * 100 + qi
			msg := rc_msg(id)
			rt_send_text(t, &clients[ci], msg)
			delete(msg)
			seq += 1
			rc_wait_answers(t, &app.state, seq)
		}
	}
	results := make([]int, 64)
	defer delete(results)
	app.state.results = results
	// The first client leaves with eight open questions; their answers must all go stale.
	rt_close_cli(&clients[0])
	rc_wait_closes(t, &app.state, 1)
	threads := make([dynamic]^thread.Thread, 0, 64)
	defer delete(threads)
	for aidx in 0 ..< 32 {
		ans := rc_answer_at(&app.state, aidx)
		for attempt in 0 ..< 2 {
			job := new(Rc_Job, runtime.heap_allocator())
			testing.expect(t, job != nil, "job allocated")
			if job == nil {
				continue
			}
			job^ = Rc_Job{answer = ans, st = &app.state, idx = aidx * 2 + attempt, qty = i32(aidx / 8 * 100 + aidx % 8 + 1)}
			th := thread.create_and_start_with_data(rawptr(job), rc_thread_answer)
			testing.expect(t, th != nil, "worker started")
			if th != nil {
				_, _ = append(&threads, th)
			}
		}
	}
	for th in threads {
		thread.join(th)
		thread.destroy(th)
	}
	testing.expect_value(t, rc_done(&app.state), 64)
	for aidx in 0 ..< 32 {
		wins := rc_result(&app.state, aidx * 2) + rc_result(&app.state, aidx * 2 + 1)
		if aidx < 8 {
			testing.expect_value(t, wins, 0)
		} else {
			testing.expect_value(t, wins, 1)
		}
	}
	for ci in 1 ..< 4 {
		seen: [8]bool
		for _ in 0 ..< 8 {
			got := rt_next_text(t, &clients[ci])
			found := false
			for qi in 1 ..= 8 {
				if seen[qi - 1] {
					continue
				}
				id := ci * 100 + qi
				want := rc_want(id)
				match := got == want
				delete(want)
				if match {
					seen[qi - 1] = true
					found = true
					break
				}
			}
			testing.expect(t, found, "a frame reached the wrong client or repeated")
		}
	}
	c0b, cok := rt_open(t, rs.port, "/live/9")
	if !cok {
		return
	}
	rt_send_text(t, &c0b, `{"id":999,"event":"slow","data":{"name":"x","qty":1}}`)
	rc_wait_answers(t, &app.state, 33)
	fresh := rc_answer_at(&app.state, 32)
	testing.expect(t, answer(fresh, Rt_Saved{name = "load", qty = 999}), "reopened client answers")
	rt_expect_text(t, &c0b, `{"id":999,"data":{"name":"load","qty":999}}`)
	testing.expect(t, !answer(rc_answer_at(&app.state, 0), Rt_Saved{name = "load", qty = 1}), "closed answer stays stale after reopen")
	rt_close_cli(&c0b)
}
