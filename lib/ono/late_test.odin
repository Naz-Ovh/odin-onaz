package ono

import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"

@(private = "file")
Late_T_State :: struct {
	mu:    sync.Mutex,
	late:  Late(Late_T_State),
	has:   bool,
	ready: sync.Sema,
	done:  sync.Sema,
}

@(private = "file")
late_t_handler :: proc(c: ^Ctx(Late_T_State)) -> Res {
	late, ok := defer_reply(c, 2)
	if !ok {
		_ = header(c, "Retry-After", "1")
		return err(503, "busy")
	}
	sync.mutex_lock(&c.app.mu)
	c.app.late = late
	c.app.has = true
	sync.mutex_unlock(&c.app.mu)
	sync.sema_post(&c.app.ready)
	return later()
}

@(private = "file")
Late_Worker :: struct {
	state: ^Late_T_State,
}

@(private = "file")
late_t_thread :: proc(data: rawptr) {
	w := cast(^Late_Worker)data
	if !sync.sema_wait_with_timeout(&w.state.ready, 2 * time.Second) {
		sync.sema_post(&w.state.done)
		return
	}
	sync.mutex_lock(&w.state.mu)
	late := w.state.late
	sync.mutex_unlock(&w.state.mu)
	_ = late_run(late, proc(c: ^Ctx(Late_T_State), d: rawptr) -> Res {
		_ = d
		id := param(c, "id") or_return
		x := req_header(c, "X-Test")
		return text(200, strings.concatenate({"late:", id, ":", x, ":", c.path}, c.arena))
	})
	sync.sema_post(&w.state.done)
}

@(test)
test_late_basic_from_thread :: proc(t: ^testing.T) {
	app := app_init(Late_T_State, Late_T_State{})
	defer app_destroy(&app)
	get(&app, "/items/:id", late_t_handler)
	rs, serr := start(&app, "127.0.0.1", 0)
	if !testing.expectf(t, serr == .None, "start: %v", serr) {
		return
	}
	defer stop(&rs)
	w := Late_Worker{state = &app.state}
	th := thread.create_and_start_with_data(rawptr(&w), late_t_thread)
	defer {
		thread.join(th)
		thread.destroy(th)
	}
	res := raw_request(rs.port, "GET /items/42?q=1 HTTP/1.1\r\nHost: x\r\nX-Test: abc\r\nConnection: close\r\n\r\n")
	testing.expect_value(t, res.status, 200)
	testing.expect_value(t, string(res.body[:res.body_len]), "late:42:abc:/items/42")
	sync.sema_wait_with_timeout(&app.state.done, 2 * time.Second)
}
