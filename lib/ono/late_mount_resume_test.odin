package ono

import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import "onaz:ono/middleware"

// A middleware of the outer app answers later and then runs a mounted app that answers later too.

@(private = "file")
Resume_Outer :: struct {
	filler: [24]u64,
	tag:    string,
}

@(private = "file")
Resume_Inner :: struct {
	name: string,
}

@(private = "file")
resume_mw :: proc(c: ^Ctx(Resume_Outer)) -> Res {
	return late_reply_inline(c, proc(c: ^Ctx(Resume_Outer), d: rawptr) -> Res {
		_ = d
		return next(c)
	})
}

@(private = "file")
resume_text :: proc(c: ^Ctx(Resume_Inner)) -> Res {
	id := param(c, "id") or_return
	return text(200, strings.concatenate({c.app.name, "|", id, "|", c.path, "|", full_path(c)}, c.arena))
}

@(private = "file")
resume_late :: proc(c: ^Ctx(Resume_Inner)) -> Res {
	return late_reply_inline(c, proc(c: ^Ctx(Resume_Inner), d: rawptr) -> Res {
		_ = d
		return resume_text(c)
	})
}

@(private = "file")
resume_fail :: proc(c: ^Ctx(Resume_Inner)) -> Res {
	return late_reply_inline(c, proc(c: ^Ctx(Resume_Inner), d: rawptr) -> Res {
		_ = d
		return Http_Error{status = 418, message = c.app.name}
	})
}

@(private = "file")
resume_error :: proc(c: ^Ctx(Resume_Outer), e: Http_Error) -> Res {
	return text(e.status, strings.concatenate({c.app.tag, ":", e.message, ":", c.path}, c.arena))
}

@(test)
test_late_resume_into_mounted_app_that_waits :: proc(t: ^testing.T) {
	inner := app_init(Resume_Inner, Resume_Inner{name = "inner"})
	defer app_destroy(&inner)
	get(&inner, "/late/:id", resume_late)
	get(&inner, "/fail/:id", resume_fail)
	get_blocking(&inner, "/block/:id", resume_text)
	outer := app_init(Resume_Outer, Resume_Outer{tag = "outer"})
	defer app_destroy(&outer)
	use(&outer, resume_mw)
	on_error(&outer, resume_error)
	if !testing.expect(t, mount(&outer, "/in", &inner)) {
		return
	}
	client, err := test_client(&outer, Test_Options{timeout_ms = 2000})
	if !testing.expect_value(t, err, .None) {
		return
	}
	defer test_end(client)
	for _ in 0 ..< 20 {
		a := test_send(client, "GET", "/in/late/7")
		testing.expect_value(t, a.status, 200)
		testing.expect_value(t, string(a.body), "inner|7|/late/7|/in/late/7")
		a = test_send(client, "GET", "/in/block/8")
		testing.expect_value(t, a.status, 200)
		testing.expect_value(t, string(a.body), "inner|8|/block/8|/in/block/8")
		a = test_send(client, "GET", "/in/fail/9")
		testing.expect_value(t, a.status, 418)
		testing.expect_value(t, string(a.body), "outer:inner:/in/fail/9")
	}
}

@(private = "file")
Resume_Busy :: struct {
	entered: sync.Sema,
	gate:    sync.Sema,
	fins:    int,
}

@(private = "file")
resume_busy_mw :: proc(c: ^Ctx(Resume_Busy)) -> Res {
	_ = on_finish(c, proc(r: ^Request, status: u16, bytes: int, data: rawptr) {
		sync.atomic_add_explicit((^int)(data), 1, .Relaxed) // Only a counter.
	}, &c.app.fins)
	return late_reply_inline(c, proc(c: ^Ctx(Resume_Busy), d: rawptr) -> Res {
		_ = d
		return next(c)
	})
}

@(private = "file")
resume_busy_handler :: proc(c: ^Ctx(Resume_Busy)) -> Res {
	sync.sema_post(&c.app.entered)
	sync.sema_wait(&c.app.gate)
	return text(200, "done")
}

// A full thread pool answers 503 once, although the slot was already in use by the late answer.
@(test)
test_late_resume_into_busy_blocking_pool :: proc(t: ^testing.T) {
	app := app_init(Resume_Busy, Resume_Busy{}, App_Options{blocking_threads = 1, blocking_waiting = 1})
	defer app_destroy(&app)
	use(&app, resume_busy_mw)
	get_blocking(&app, "/work", resume_busy_handler, middleware.Timeout{seconds = 10})
	rs, start_err := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, start_err, .None) {
		return
	}
	WORK :: "GET /work HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n"
	defer stop(&rs)
	conns: [2]Socket_Client
	for &conn, i in conns {
		ok: bool
		conn, ok = client_dial(rs.port)
		if !testing.expect(t, ok, "dial") {
			return
		}
		testing.expect(t, client_send_str(&conn, WORK))
		if i == 0 {
			testing.expect(t, sync.sema_wait_with_timeout(&app.state.entered, 2 * time.Second), "handler started")
		}
	}
	defer {
		client_close(&conns[0])
		client_close(&conns[1])
	}
	defer sync.sema_post(&app.state.gate, 2)
	time.sleep(30 * time.Millisecond)
	for _ in 0 ..< 10 {
		refused := raw_request(rs.port, WORK)
		testing.expect_value(t, refused.status, 503)
		_, has_retry := resp_header(&refused, "Retry-After")
		testing.expect(t, has_retry, "Retry-After")
	}
	deadline := time.tick_now()
	for sync.atomic_load_explicit(&app.state.fins, .Relaxed) < 10 && time.tick_since(deadline) < 2 * time.Second {
		time.sleep(time.Millisecond)
	}
	testing.expect_value(t, sync.atomic_load_explicit(&app.state.fins, .Relaxed), 10)
}
