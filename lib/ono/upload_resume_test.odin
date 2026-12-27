package ono

import "core:net"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"

// Resume_State belongs to one upload that asks for its own resume from inside drain.
@(private = "file")
Resume_State :: struct {
	late:     Late(Resume_State),
	bytes:    int,
	drains:   int,
	resumed:  int,
	refuse:   bool,
}

// resume_piece pauses after every piece and resumes at once.
@(private = "file")
resume_piece :: proc(c: ^Ctx(Resume_State), data: []u8) -> Res {
	st := c.app
	st.bytes += len(data)
	late, ok := upload_pause(c)
	if !ok {
		return text(500, "no pause")
	}
	st.late = late
	st.drains = 0
	return nil if upload_resume(late) else text(500, "no resume")
}

// resume_drain stays paused twice; the resume for the next round comes while drain still runs.
@(private = "file")
resume_drain :: proc(c: ^Ctx(Resume_State)) -> Res {
	st := c.app
	st.drains += 1
	if st.refuse {
		return text(409, "stopped")
	}
	if st.drains > 2 {
		return nil
	}
	if !upload_resume(st.late) {
		return text(500, "the resume was refused during drain")
	}
	st.resumed += 1
	return later()
}

@(private = "file")
resume_app :: proc(refuse: bool) -> App(Resume_State) {
	app := app_init(Resume_State, Resume_State{refuse = refuse})
	_ = post_upload(&app, "/up", Upload(Resume_State){
		piece = resume_piece,
		drain = resume_drain,
		end = proc(c: ^Ctx(Resume_State)) -> Res {
			return text(200, "all" if c.app.bytes == 6 else "missing")
		},
	})
	return app
}

@(test)
test_upload_resume_during_drain_is_not_lost :: proc(t: ^testing.T) {
	app := resume_app(false)
	defer app_destroy(&app)
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	client, connected := client_dial(rs.port)
	if !testing.expect(t, connected) {
		return
	}
	defer client_close(&client)
	testing.expect(t, client_send_str(&client, "POST /up HTTP/1.1\r\nHost: x\r\nContent-Length: 6\r\n\r\nabc"))
	time.sleep(20 * time.Millisecond)
	testing.expect(t, client_send_str(&client, "def"))
	testing.expect(t, net.set_option(client.sock, .Receive_Timeout, 3 * time.Second) == nil)
	body: [64]u8
	status, answer, ok := wire_read_answer(&client, body[:])
	testing.expect(t, ok, "the upload got stuck")
	testing.expect_value(t, status, 200)
	testing.expect_value(t, answer, "all")
	testing.expect(t, app.state.resumed >= 2, "drain did not run twice")
}

@(test)
test_upload_drain_can_answer :: proc(t: ^testing.T) {
	app := resume_app(true)
	defer app_destroy(&app)
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	res := raw_request(rs.port, "POST /up HTTP/1.1\r\nHost: x\r\nContent-Length: 600\r\n\r\nabc")
	testing.expect_value(t, res.status, 409)
	testing.expect_value(t, string(res.body[:res.body_len]), "stopped")
}

// Env_Outer keeps the client address that an answer hook of the outer app saw.
@(private = "file")
Env_Outer :: struct {
	buf:  [64]u8,
	len:  int,
	done: sync.Sema,
}

@(private = "file")
env_mw :: proc(c: ^Ctx(Env_Outer)) -> Res {
	_ = on_answer(c, proc(r: ^Request, res: ^Res, data: rawptr) {
		st := cast(^Env_Outer)data
		if addr, ok := client_address(r); ok {
			st.len = copy(st.buf[:], net.address_to_string(addr, r.arena))
		}
		sync.sema_post(&st.done)
	}, c.app)
	return next(c)
}

// A mounted app that answers later must not change whom the outer hooks trust as a proxy.
@(test)
test_late_mounted_answer_keeps_outer_proxy_trust :: proc(t: ^testing.T) {
	inner := app_init(Test_State, Test_State{})
	defer app_destroy(&inner)
	get(&inner, "/items/:id", late_inline_handler)
	outer := app_init(Env_Outer, Env_Outer{}, App_Options{trusted_proxies = {"127.0.0.1"}})
	defer app_destroy(&outer)
	use(&outer, env_mw)
	if !testing.expect(t, mount(&outer, "/in", &inner)) {
		return
	}
	rs, serr := start(&outer, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	res := raw_request(rs.port, "GET /in/items/7 HTTP/1.1\r\nHost: x\r\nX-Forwarded-For: 9.9.9.9\r\nConnection: close\r\n\r\n")
	testing.expect_value(t, res.status, 200)
	testing.expect(t, strings.has_prefix(string(res.body[:res.body_len]), "7|"))
	if testing.expect(t, sync.sema_wait_with_timeout(&outer.state.done, 2 * time.Second), "no answer hook") {
		testing.expect_value(t, string(outer.state.buf[:outer.state.len]), "9.9.9.9")
	}
}

// End_State belongs to uploads whose end is resumed by another thread while end returns.
@(private = "file")
End_State :: struct {
	late:    Late(End_State),
	asked:   int, // Written with release after late, read with acquire by the resuming thread.
	waiting: bool,
	refused: int,
	stop:    bool,
}

// end_resumer resumes each paused end once, after a pause that differs from request to request.
@(private = "file")
end_resumer :: proc(data: rawptr) {
	st := cast(^End_State)data
	seen := 0
	for !sync.atomic_load(&st.stop) {
		asked := sync.atomic_load_explicit(&st.asked, .Acquire)
		if asked == seen {
			sync.cpu_relax()
			continue
		}
		seen = asked
		for _ in 0 ..< asked % 64 {
			sync.cpu_relax()
		}
		if !upload_resume(st.late) {
			sync.atomic_add(&st.refused, 1)
		}
	}
}

// A resume that arrives in the moment when end returns must never be refused.
@(test)
test_upload_resume_while_end_returns_is_not_lost :: proc(t: ^testing.T) {
	app := app_init(End_State, End_State{})
	defer app_destroy(&app)
	_ = post_upload(&app, "/up", Upload(End_State){
		end = proc(c: ^Ctx(End_State)) -> Res {
			st := c.app
			if st.waiting {
				st.waiting = false
				return text(200, "done")
			}
			late, ok := upload_pause(c)
			if !ok {
				return text(500, "no pause")
			}
			st.late = late
			st.waiting = true
			sync.atomic_add_explicit(&st.asked, 1, .Release)
			return later()
		},
	})
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	resumer := thread.create_and_start_with_data(&app.state, end_resumer)
	if !testing.expect(t, resumer != nil) {
		return
	}
	defer thread.destroy(resumer)
	defer thread.join(resumer)
	defer sync.atomic_store(&app.state.stop, true)
	client, connected := client_dial(rs.port)
	if !testing.expect(t, connected) {
		return
	}
	defer client_close(&client)
	for i in 0 ..< 3000 {
		if !testing.expect(t, client_send_str(&client, "POST /up HTTP/1.1\r\nHost: x\r\nContent-Length: 3\r\n\r\nabc")) {
			return
		}
		body: [64]u8
		status, answer, ok := wire_read_answer(&client, body[:])
		if !testing.expectf(t, ok && status == 200 && answer == "done", "upload %d got stuck", i) {
			break
		}
	}
	testing.expect_value(t, sync.atomic_load(&app.state.refused), 0)
}
