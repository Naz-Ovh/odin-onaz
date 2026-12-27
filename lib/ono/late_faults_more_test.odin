package ono

import "core:net"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"

// Fault 6: a late Http_Error from a mounted app reaches the outer error handler.

@(private = "file")
Fault6_Outer :: struct {
	tag: string,
}

@(private = "file")
Fault6_Inner :: struct {
	name: string,
}

@(private = "file")
fault6_inner_handler :: proc(c: ^Ctx(Fault6_Inner)) -> Res {
	return late_reply_inline(c, proc(c: ^Ctx(Fault6_Inner), d: rawptr) -> Res {
		_ = c
		_ = d
		return Http_Error{status = 418, message = "late-fail"}
	})
}

@(private = "file")
fault6_outer_error :: proc(c: ^Ctx(Fault6_Outer), e: Http_Error) -> Res {
	return text(e.status, strings.concatenate({"outer:", e.message, ":", c.path, ":", c.app.tag}, c.arena))
}

@(test)
test_late_mounted_error_reaches_outer_handler :: proc(t: ^testing.T) {
	inner := app_init(Fault6_Inner, Fault6_Inner{name = "inner"})
	defer app_destroy(&inner)
	get(&inner, "/fail/:id", fault6_inner_handler)
	outer := app_init(Fault6_Outer, Fault6_Outer{tag = "outer"})
	defer app_destroy(&outer)
	on_error(&outer, fault6_outer_error)
	if !testing.expect(t, mount(&outer, "/blog", &inner)) {
		return
	}
	client, err := test_client(&outer, Test_Options{timeout_ms = 1000})
	if !testing.expect_value(t, err, .None) {
		return
	}
	defer test_end(client)
	a := test_send(client, "GET", "/blog/fail/5")
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, a.status, 418)
	testing.expect_value(t, string(a.body), "outer:late-fail:/blog/fail/5:outer")
}

// Fault 7: loop.user_data belongs to the application.

@(test)
test_late_keeps_application_loop_user_data :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	get(&app, "/items/:id", late_inline_handler)
	client, err := test_client(&app, Test_Options{timeout_ms = 1000})
	if !testing.expect_value(t, err, .None) {
		return
	}
	defer test_end(client)
	marker: int
	lp := &client.worker.server.lp
	lp.user_data = rawptr(&marker)
	a := test_send(client, "GET", "/items/7")
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, string(a.body), "7||/items/7")
	testing.expect(t, lp.user_data == rawptr(&marker), "loop.user_data was changed")
}

// Fault 8: late_run_after has its own timer that stops on abort and release.

@(private = "file")
Fault8_State :: struct {
	mu:         sync.Mutex,
	late:       Late(Fault8_State),
	ready:      sync.Sema,
	fin_done:   sync.Sema,
	fin_status: u16,
	run_count:  int,
}

@(private = "file")
fault8_fin :: proc(r: ^Request, status: u16, bytes: int, data: rawptr) {
	_ = r
	_ = bytes
	st := cast(^Fault8_State)data
	st.fin_status = status
	sync.sema_post(&st.fin_done)
}

@(private = "file")
fault8_handler :: proc(c: ^Ctx(Fault8_State)) -> Res {
	late, ok := defer_reply(c, 5)
	if !ok {
		return err(503, "busy")
	}
	_ = on_finish(c, fault8_fin, c.app)
	sync.mutex_lock(&c.app.mu)
	c.app.late = late
	sync.mutex_unlock(&c.app.mu)
	if !late_run_after(late, 100, proc(c: ^Ctx(Fault8_State), d: rawptr) -> Res {
		_ = d
		_ = sync.atomic_add(&c.app.run_count, 1)
		return text(200, "too late")
	}) {
		return err(500, "timer")
	}
	sync.sema_post(&c.app.ready)
	return later()
}

@(test)
test_late_run_after_stops_when_client_leaves :: proc(t: ^testing.T) {
	app := app_init(Fault8_State, Fault8_State{})
	defer app_destroy(&app)
	get(&app, "/wait", fault8_handler)
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	c, ok := client_dial(rs.port)
	if !testing.expect(t, ok) {
		return
	}
	testing.expect(t, client_send_str(&c, "GET /wait HTTP/1.1\r\nHost: x\r\n\r\n"))
	if !testing.expect(t, sync.sema_wait_with_timeout(&app.state.ready, 2 * time.Second)) {
		client_close(&c)
		return
	}
	_ = net.set_option(c.sock, .Linger, time.Duration(0))
	client_close(&c)
	if !testing.expect(t, sync.sema_wait_with_timeout(&app.state.fin_done, 2 * time.Second)) {
		return
	}
	testing.expect_value(t, app.state.fin_status, 499)
	time.sleep(150 * time.Millisecond)
	testing.expect_value(t, sync.atomic_load(&app.state.run_count), 0)
}

@(private = "file")
Fault8_Ok_State :: struct {
	late: Late(Fault8_Ok_State),
}

@(private = "file")
fault8_ok_handler :: proc(c: ^Ctx(Fault8_Ok_State)) -> Res {
	late, ok := defer_reply(c, 5)
	if !ok {
		return err(503, "busy")
	}
	if !late_run_after(late, 20, proc(c: ^Ctx(Fault8_Ok_State), d: rawptr) -> Res {
		_ = c
		_ = d
		return text(200, "after")
	}) {
		return err(500, "timer")
	}
	return later()
}

@(test)
test_late_run_after_answers_later :: proc(t: ^testing.T) {
	app := app_init(Fault8_Ok_State, Fault8_Ok_State{})
	defer app_destroy(&app)
	get(&app, "/after", fault8_ok_handler)
	client, err := test_client(&app, Test_Options{timeout_ms = 1000})
	if !testing.expect_value(t, err, .None) {
		return
	}
	defer test_end(client)
	a := test_send(client, "GET", "/after")
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, a.status, 200)
	testing.expect_value(t, string(a.body), "after")
}
