package ono

import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import server "onaz:net/http/server"
import "onaz:net/loop"

@(private = "file")
Fault_Sweep :: struct {
	lp:   ^loop.Loop,
	done: sync.Sema,
}

@(private = "file")
fault_sweep_job :: proc(l: ^loop.Loop, data: rawptr) {
	_ = l
	job := cast(^Fault_Sweep)data
	job.lp.on_sweep(job.lp, job.lp.sweep_data)
	sync.sema_post(&job.done)
}

@(private = "file")
fault_sweep :: proc(lp: ^loop.Loop) -> bool {
	job: Fault_Sweep
	job.lp = lp
	if loop.loop_defer(lp, fault_sweep_job, rawptr(&job)) != .None {
		return false
	}
	return sync.sema_wait_with_timeout(&job.done, 2 * time.Second)
}

@(private = "file")
Fault_Pool_View :: struct {
	ll:        ^Late_Loop,
	nil_count: int,
	done:      sync.Sema,
}

@(private = "file")
fault_pool_job :: proc(l: ^loop.Loop, data: rawptr) {
	_ = l
	view := cast(^Fault_Pool_View)data
	for slot in view.ll.slots {
		if slot == nil {
			view.nil_count += 1
		}
	}
	sync.sema_post(&view.done)
}

@(private = "file")
fault_pool_nils :: proc(lp: ^loop.Loop, ll: ^Late_Loop) -> int {
	view: Fault_Pool_View
	view.ll = ll
	if loop.loop_defer(lp, fault_pool_job, rawptr(&view)) != .None {
		return -1
	}
	if !sync.sema_wait_with_timeout(&view.done, 2 * time.Second) {
		return -1
	}
	return view.nil_count
}

@(private = "file")
fault_wait_at_least :: proc(value: ^int, want: int) -> bool {
	deadline := time.tick_now()
	for sync.atomic_load(value) < want {
		if time.tick_since(deadline) > 5 * time.Second {
			return false
		}
		time.sleep(time.Millisecond)
	}
	return true
}

// Fault 1: discarding free slots leaves holes and keeps the indexes of waiting slots.

@(private = "file")
Fault1_State :: struct {
	mu:       sync.Mutex,
	lates:    [300]Late(Fault1_State),
	ready:    int,
	finished: int,
}

@(private = "file")
fault1_fin :: proc(r: ^Request, status: u16, bytes: int, data: rawptr) {
	_ = r
	_ = status
	_ = bytes
	_ = sync.atomic_add(&(cast(^Fault1_State)data).finished, 1)
}

@(private = "file")
fault1_handler :: proc(c: ^Ctx(Fault1_State)) -> Res {
	id_text := param(c, "id") or_return
	id, ok := strconv.parse_int(id_text)
	if !ok || id < 0 || id >= 300 {
		return err(400, "bad id")
	}
	late, ok_late := defer_reply(c, 5)
	if !ok_late {
		return err(503, "busy")
	}
	_ = on_finish(c, fault1_fin, c.app)
	sync.mutex_lock(&c.app.mu)
	c.app.lates[id] = late
	sync.mutex_unlock(&c.app.mu)
	_ = sync.atomic_add(&c.app.ready, 1)
	return later()
}

@(private = "file")
fault_send_one :: proc(clients: []Socket_Client, opened: ^int, port, id: int) -> bool {
	c, ok := client_dial(port)
	if !ok {
		return false
	}
	clients[opened^] = c
	opened^ += 1
	buf: [128]u8
	raw := fmt.bprintf(buf[:], "GET /late/%d HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n", id)
	return client_send_str(&clients[opened^ - 1], raw)
}

@(private = "file")
fault_answer_late_run :: proc(c: ^Ctx($S), data: rawptr) -> Res {
	_ = data
	id := param(c, "id") or_return
	return text(200, strings.concatenate({"ans:", id}, c.arena))
}

@(test)
test_late_slots_keep_indexes_across_sweeps :: proc(t: ^testing.T) {
	app := app_init(Fault1_State, Fault1_State{})
	defer app_destroy(&app)
	get(&app, "/late/:id", fault1_handler)
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	clients := make([]Socket_Client, 300)
	defer delete(clients)
	opened := 0
	defer for i in 0 ..< opened {
		client_close(&clients[i])
	}
	req_buf: [128]u8
	for i in 0 ..< 300 {
		c, ok := client_dial(rs.port)
		if !testing.expect(t, ok) {
			return
		}
		clients[i] = c
		opened += 1
		raw := fmt.bprintf(req_buf[:], "GET /late/%d HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n", i)
		testing.expect(t, client_send_str(&clients[i], raw))
	}
	if !testing.expect(t, fault_wait_at_least(&app.state.ready, 300)) {
		return
	}
	for i in 0 ..< 150 {
		sync.mutex_lock(&app.state.mu)
		late := app.state.lates[i]
		sync.mutex_unlock(&app.state.mu)
		testing.expect(t, late_run(late, fault_answer_late_run))
	}
	if !testing.expect(t, fault_wait_at_least(&app.state.finished, 150)) {
		return
	}
	time.sleep(10 * time.Millisecond)
	lp := &rs.workers[0].server.lp
	testing.expect(t, fault_sweep(lp))
	testing.expect(t, fault_sweep(lp))
	testing.expect(t, fault_pool_nils(lp, rs.workers[0].late_loop) > 0, "free slots were not discarded")
	all_ok := true
	for i in 150 ..< 300 {
		sync.mutex_lock(&app.state.mu)
		late := app.state.lates[i]
		sync.mutex_unlock(&app.state.mu)
		if !late_run(late, fault_answer_late_run) {
			all_ok = false
		}
	}
	if !testing.expect(t, all_ok, "a waiting slot lost its index") {
		return
	}
	if !testing.expect(t, fault_wait_at_least(&app.state.finished, 300)) {
		return
	}
	line: [128]u8
	for i in 0 ..< 300 {
		n, ok := client_read_line(&clients[i], line[:])
		if testing.expect(t, ok) {
			testing.expect(t, strings.contains(string(line[:n]), " 200 "), "every request is answered")
		}
	}
}

// Fault 2: the generation comes from one growing loop counter.

@(private = "file")
Fault2_State :: struct {
	mu:       sync.Mutex,
	lates:    [4]Late(Fault2_State),
	ready:    int,
	finished: int,
}

@(private = "file")
fault2_fin :: proc(r: ^Request, status: u16, bytes: int, data: rawptr) {
	_ = r
	_ = status
	_ = bytes
	_ = sync.atomic_add(&(cast(^Fault2_State)data).finished, 1)
}

@(private = "file")
fault2_handler :: proc(c: ^Ctx(Fault2_State)) -> Res {
	id_text := param(c, "id") or_return
	id, ok := strconv.parse_int(id_text)
	if !ok || id < 0 || id >= 4 {
		return err(400, "bad id")
	}
	late, ok_late := defer_reply(c, 5)
	if !ok_late {
		return err(503, "busy")
	}
	_ = on_finish(c, fault2_fin, c.app)
	sync.mutex_lock(&c.app.mu)
	c.app.lates[id] = late
	sync.mutex_unlock(&c.app.mu)
	_ = sync.atomic_add(&c.app.ready, 1)
	return later()
}

@(test)
test_late_old_generation_never_matches_new_slot :: proc(t: ^testing.T) {
	app := app_init(Fault2_State, Fault2_State{})
	defer app_destroy(&app)
	get(&app, "/late/:id", fault2_handler)
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	clients: [4]Socket_Client
	opened := 0
	defer for i in 0 ..< opened {
		client_close(&clients[i])
	}
	testing.expect(t, fault_send_one(clients[:], &opened, rs.port, 0))
	testing.expect(t, fault_send_one(clients[:], &opened, rs.port, 1))
	if !testing.expect(t, fault_wait_at_least(&app.state.ready, 2)) {
		return
	}
	sync.mutex_lock(&app.state.mu)
	late_a := app.state.lates[0]
	late_b := app.state.lates[1]
	sync.mutex_unlock(&app.state.mu)
	testing.expect(t, late_run(late_a, fault_answer_late_run))
	if !testing.expect(t, fault_wait_at_least(&app.state.finished, 1)) {
		return
	}
	testing.expect(t, late_run(late_b, fault_answer_late_run))
	if !testing.expect(t, fault_wait_at_least(&app.state.finished, 2)) {
		return
	}
	time.sleep(10 * time.Millisecond)
	lp := &rs.workers[0].server.lp
	testing.expect(t, fault_sweep(lp))
	testing.expect(t, fault_sweep(lp))
	testing.expect(t, fault_pool_nils(lp, rs.workers[0].late_loop) > 0, "no slot was discarded")
	testing.expect(t, fault_send_one(clients[:], &opened, rs.port, 2))
	testing.expect(t, fault_send_one(clients[:], &opened, rs.port, 3))
	if !testing.expect(t, fault_wait_at_least(&app.state.ready, 4)) {
		return
	}
	testing.expect(t, !late_run(late_a, fault_answer_late_run), "an old Late answered a new request")
	sync.mutex_lock(&app.state.mu)
	late_c := app.state.lates[2]
	late_d := app.state.lates[3]
	sync.mutex_unlock(&app.state.mu)
	testing.expect(t, late_run(late_c, fault_answer_late_run))
	testing.expect(t, late_run(late_d, fault_answer_late_run))
	if !testing.expect(t, fault_wait_at_least(&app.state.finished, 4)) {
		return
	}
	body_buf: [64]u8
	want_buf: [16]u8
	for i in 0 ..< 4 {
		status, body, ok := wire_read_answer(&clients[i], body_buf[:])
		if testing.expect(t, ok) {
			testing.expect_value(t, status, 200)
			testing.expect_value(t, body, fmt.bprintf(want_buf[:], "ans:%d", i))
		}
	}
}

// Fault 3: an aborted slot must not write into an engine request after the abort.

@(test)
test_late_abort_does_not_touch_old_engine_request :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	client, err := test_client(&app, Test_Options{timeout_ms = 500})
	if !testing.expect_value(t, err, .None) {
		return
	}
	defer test_end(client)
	ll := client.worker.late_loop
	slot := late_slot_acquire(ll, 0)
	if !testing.expect(t, slot != nil) {
		return
	}
	slot.state = .Posted
	fake_req: server.Request
	marker: int
	fake_req.user_data = rawptr(&marker)
	slot.raw_req = &fake_req
	late_on_abort(slot)
	late_post_slot(slot, Test_State)
	testing.expect(t, fake_req.user_data == rawptr(&marker), "abort cleared another request")
}

// Fault 4: texts read from the request after defer_reply stay valid after the head is overwritten.

@(private = "file")
Fault4_State :: struct {
	mu:    sync.Mutex,
	late:  Late(Fault4_State),
	id:    string,
	h:     string,
	ready: sync.Sema,
}

@(private = "file")
fault4_handler :: proc(c: ^Ctx(Fault4_State)) -> Res {
	late, ok := defer_reply(c, 5)
	if !ok {
		return err(503, "busy")
	}
	id := param(c, "id") or_return
	h := req_header(c, "X-Test")
	sync.mutex_lock(&c.app.mu)
	c.app.late = late
	c.app.id = id
	c.app.h = h
	sync.mutex_unlock(&c.app.mu)
	sync.sema_post(&c.app.ready)
	return later()
}

@(private = "file")
fault4_other :: proc(c: ^Ctx(Fault4_State)) -> Res {
	_ = c
	return text(200, "ok")
}

@(test)
test_late_texts_read_after_defer_survive_head_overwrite :: proc(t: ^testing.T) {
	app := app_init(Fault4_State, Fault4_State{})
	defer app_destroy(&app)
	get(&app, "/items/:id", fault4_handler)
	get(&app, "/other", fault4_other)
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	c1, ok := client_dial(rs.port)
	if !testing.expect(t, ok) {
		return
	}
	defer client_close(&c1)
	testing.expect(t, client_send_str(&c1, "GET /items/AAA HTTP/1.1\r\nHost: x\r\nX-Test: h1\r\n\r\n"))
	if !testing.expect(t, sync.sema_wait_with_timeout(&app.state.ready, 2 * time.Second)) {
		return
	}
	long := strings.repeat("z", 2000)
	defer delete(long)
	second := strings.concatenate({"GET /other?q=", long, " HTTP/1.1\r\nHost: x\r\nX-Test: BBB", long, "\r\nConnection: close\r\n\r\n"})
	defer delete(second)
	res := raw_request(rs.port, second)
	testing.expect_value(t, res.status, 200)
	sync.mutex_lock(&app.state.mu)
	late := app.state.late
	sync.mutex_unlock(&app.state.mu)
	testing.expect(t, late_run(late, proc(c: ^Ctx(Fault4_State), d: rawptr) -> Res {
		_ = d
		// The state texts are read here, after the loop receive buffer was overwritten.
		return text(200, strings.concatenate({c.app.id, "|", c.app.h}, c.arena))
	}))
	body_buf: [64]u8
	status, body, aok := wire_read_answer(&c1, body_buf[:])
	if testing.expect(t, aok) {
		testing.expect_value(t, status, 200)
		testing.expect_value(t, body, "AAA|h1")
	}
}

// Fault 5: defer_reply outside the chain and late_run procedure is refused.

@(private = "file")
Fault5_State :: struct {
	ctx:     ^Ctx(Fault5_State),
	hook_ok: bool,
	err_ok:  bool,
}

@(private = "file")
fault5_hook :: proc(r: ^Request, res: ^Res, data: rawptr) {
	_ = r
	_ = res
	st := cast(^Fault5_State)data
	if st.ctx != nil {
		_, st.hook_ok = defer_reply(st.ctx, 2)
	}
}

@(private = "file")
fault5_error :: proc(c: ^Ctx(Fault5_State), e: Http_Error) -> Res {
	_, c.app.err_ok = defer_reply(c, 2)
	return text(e.status, "accepted" if c.app.err_ok else "refused")
}

@(private = "file")
fault5_hook_handler :: proc(c: ^Ctx(Fault5_State)) -> Res {
	c.app.ctx = c
	_ = on_answer(c, fault5_hook, c.app)
	return text(200, "ok")
}

@(private = "file")
fault5_error_handler :: proc(c: ^Ctx(Fault5_State)) -> Res {
	_ = c
	return err(400, "boom")
}

@(private = "file")
fault5_ok_handler :: proc(c: ^Ctx(Fault5_State)) -> Res {
	_ = c
	return text(200, "ok")
}

@(test)
test_late_defer_outside_chain_is_refused :: proc(t: ^testing.T) {
	app := app_init(Fault5_State, Fault5_State{})
	defer app_destroy(&app)
	on_error(&app, fault5_error)
	get(&app, "/hook", fault5_hook_handler)
	get(&app, "/err", fault5_error_handler)
	get(&app, "/ok", fault5_ok_handler)
	client, err := test_client(&app, Test_Options{timeout_ms = 1000})
	if !testing.expect_value(t, err, .None) {
		return
	}
	defer test_end(client)
	a := test_send(client, "GET", "/hook")
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, string(a.body), "ok")
	testing.expect(t, !app.state.hook_ok, "defer_reply in an answer hook was accepted")
	a = test_send(client, "GET", "/err")
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, a.status, 400)
	testing.expect_value(t, string(a.body), "refused")
	testing.expect(t, !app.state.err_ok, "defer_reply in an error handler was accepted")
	a = test_send(client, "GET", "/ok")
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, string(a.body), "ok")
}

