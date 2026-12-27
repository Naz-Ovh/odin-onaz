package ono

import "core:fmt"
import "core:net"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import "onaz:ono/middleware"

@(private = "file")
Bld_State :: struct {
	mu:        sync.Mutex,
	queue:     [dynamic]Late(Bld_State),
	q_ready:   sync.Sema,
	started:   int,
	finished:  int,
	answered:  int,
	f_200:     int,
	f_499:     int,
	f_504:     int,
	f_other:   int,
	stop:      int,
}

@(private = "file")
bld_ans :: proc(r: ^Request, res: ^Res, data: rawptr) {
	_ = r
	_ = res
	_ = sync.atomic_add(&(cast(^Bld_State)data).answered, 1)
}

@(private = "file")
bld_fin :: proc(r: ^Request, status: u16, bytes: int, data: rawptr) {
	_ = r
	_ = bytes
	st := cast(^Bld_State)data
	switch status {
	case 200:
		_ = sync.atomic_add(&st.f_200, 1)
	case 499:
		_ = sync.atomic_add(&st.f_499, 1)
	case 504:
		_ = sync.atomic_add(&st.f_504, 1)
	case:
		_ = sync.atomic_add(&st.f_other, 1)
	}
	_ = sync.atomic_add(&st.finished, 1)
}

@(private = "file")
bld_mw :: proc(c: ^Ctx(Bld_State)) -> Res {
	_ = sync.atomic_add(&c.app.started, 1)
	_ = on_answer(c, bld_ans, c.app)
	_ = on_finish(c, bld_fin, c.app)
	return next(c)
}

@(private = "file")
bld_instant :: proc(c: ^Ctx(Bld_State)) -> Res {
	_ = c
	return text(200, "instant")
}

@(private = "file")
bld_late :: proc(c: ^Ctx(Bld_State)) -> Res {
	late, ok := defer_reply(c, 2)
	if !ok {
		return err(503, "busy")
	}
	sync.mutex_lock(&c.app.mu)
	_, aerr := append(&c.app.queue, late)
	sync.mutex_unlock(&c.app.mu)
	if aerr != nil {
		return err(500, "queue")
	}
	sync.sema_post(&c.app.q_ready)
	return later()
}

@(private = "file")
bld_late_timeout :: proc(c: ^Ctx(Bld_State)) -> Res {
	if _, ok := defer_reply(c, 1); !ok {
		return err(503, "busy")
	}
	return later()
}

@(private = "file")
bld_block :: proc(c: ^Ctx(Bld_State)) -> Res {
	id := param(c, "id") or_return
	return text(200, strings.concatenate({"block:", id}, c.arena))
}

@(private = "file")
bld_block_timeout :: proc(c: ^Ctx(Bld_State)) -> Res {
	for _ in 0 ..< 2000 {
		if cancelled(c) {
			break
		}
		time.sleep(time.Millisecond)
	}
	time.sleep(2 * time.Millisecond)
	return text(200, "too-late")
}

@(private = "file")
bld_late_worker :: proc(data: rawptr) {
	st := cast(^Bld_State)data
	for {
		if sync.atomic_load(&st.stop) != 0 {
			sync.mutex_lock(&st.mu)
			empty := len(st.queue) == 0
			sync.mutex_unlock(&st.mu)
			if empty {
				return
			}
		}
		if !sync.sema_wait_with_timeout(&st.q_ready, 5 * time.Millisecond) {
			continue
		}
		for {
			sync.mutex_lock(&st.mu)
			n := len(st.queue)
			if n == 0 {
				sync.mutex_unlock(&st.mu)
				break
			}
			late := st.queue[0]
			copy(st.queue[:n - 1], st.queue[1:n])
			if rerr := resize(&st.queue, n - 1); rerr != nil {
				// Shrink cannot fail; keep the queue valid if it did.
			}
			sync.mutex_unlock(&st.mu)
			_ = late_run(late, proc(c: ^Ctx(Bld_State), d: rawptr) -> Res {
				_ = d
				id := param(c, "id") or_return
				return text(200, strings.concatenate({"late:", id}, c.arena))
			})
		}
	}
}

@(private = "file")
Bld_Client :: struct {
	port:      int,
	index:     int,
	answered:  int,
	abandoned: int,
	bad:       int,
}

@(private = "file")
bld_leave :: proc(port: int, path: string) {
	sock, err := net.dial_tcp(net.Endpoint{address = net.IP4_Loopback, port = port})
	if err != nil {
		return
	}
	req := fmt.aprintf("GET %s HTTP/1.1\r\nHost: x\r\n\r\n", path)
	defer delete(req)
	_, _ = net.send_tcp(sock, transmute([]u8)req)
	_ = net.set_option(sock, .Linger, time.Duration(0))
	net.close(sock)
}

@(private = "file")
bld_client :: proc(data: rawptr) {
	cl := cast(^Bld_Client)data
	req_buf: [128]u8
	want_buf: [64]u8
	for i in 0 ..< 12 {
		id := cl.index * 12 + i
		switch (cl.index + i) % 6 {
		case 0:
			raw := "GET /instant HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n"
			res := raw_request(cl.port, raw)
			if res.status != 200 || string(res.body[:res.body_len]) != "instant" {
				cl.bad += 1
			}
			cl.answered += 1
		case 1:
			raw := fmt.bprintf(req_buf[:], "GET /late/%d HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n", id)
			res := raw_request(cl.port, raw)
			want := fmt.bprintf(want_buf[:], "late:%d", id)
			if res.status != 200 || string(res.body[:res.body_len]) != want {
				cl.bad += 1
			}
			cl.answered += 1
		case 2:
			raw := fmt.bprintf(req_buf[:], "GET /block/%d HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n", id)
			res := raw_request(cl.port, raw)
			want := fmt.bprintf(want_buf[:], "block:%d", id)
			if res.status != 200 || string(res.body[:res.body_len]) != want {
				cl.bad += 1
			}
			cl.answered += 1
		case 3:
			raw := fmt.bprintf(req_buf[:], "GET /btimeout/%d HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n", id)
			res := raw_request(cl.port, raw)
			if res.status != 504 || string(res.body[:res.body_len]) != "blocked slow" {
				cl.bad += 1
			}
			cl.answered += 1
		case 4:
			raw := fmt.bprintf(req_buf[:], "GET /ltimeout/%d HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n", id)
			res := raw_request(cl.port, raw)
			if res.status != 504 {
				cl.bad += 1
			}
			cl.answered += 1
		case 5:
			path := fmt.bprintf(req_buf[:], "/btimeout/%d", id)
			if i % 2 != 0 {
				path = fmt.bprintf(req_buf[:], "/late/%d", id)
			}
			bld_leave(cl.port, path)
			cl.abandoned += 1
		}
	}
}

@(private = "file")
bld_wait_at_least :: proc(value: ^int, want: int, timeout := 5 * time.Second) -> bool {
	deadline := time.tick_now()
	for sync.atomic_load(value) < want {
		if time.tick_since(deadline) > timeout {
			return false
		}
		time.sleep(time.Millisecond)
	}
	return true
}

@(test)
test_blocking_load_mix_and_shutdown :: proc(t: ^testing.T) {
	app := app_init(Bld_State, Bld_State{})
	defer {
		delete(app.state.queue)
		app_destroy(&app)
	}
	use(&app, bld_mw)
	get(&app, "/instant", bld_instant)
	get(&app, "/late/:id", bld_late)
	get(&app, "/ltimeout/:id", bld_late_timeout)
	get_blocking(&app, "/block/:id", bld_block)
	get_blocking(&app, "/btimeout/:id", bld_block_timeout, middleware.Timeout{seconds = 1, message = "blocked slow"})
	rs, serr := start(&app, "127.0.0.1", 0, 4)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	workers: [4]^thread.Thread
	for i in 0 ..< len(workers) {
		workers[i] = thread.create_and_start_with_data(&app.state, bld_late_worker)
	}
	CLIENTS :: 12
	clients: [CLIENTS]Bld_Client
	cthreads: [CLIENTS]^thread.Thread
	for &cl, i in clients {
		cl.port = rs.port
		cl.index = i
		cthreads[i] = thread.create_and_start_with_data(&cl, bld_client)
	}
	for th in cthreads {
		if th != nil {
			thread.join(th)
			thread.destroy(th)
		}
	}
	total_answered, total_abandoned := 0, 0
	for &cl in clients {
		testing.expectf(t, cl.bad == 0, "client %d saw %d bad answers", cl.index, cl.bad)
		total_answered += cl.answered
		total_abandoned += cl.abandoned
	}
	testing.expect(t, total_answered > 0 && total_abandoned > 0, "load mix was not exercised")
	started := sync.atomic_load(&app.state.started)
	testing.expect(t, bld_wait_at_least(&app.state.finished, started, 4 * time.Second), "requests did not finish")
	sync.atomic_store(&app.state.stop, 1)
	for _ in 0 ..< len(workers) {
		sync.sema_post(&app.state.q_ready)
	}
	for th in workers {
		if th != nil {
			thread.join(th)
			thread.destroy(th)
		}
	}
	clean := shutdown(&rs, 5)
	testing.expect(t, clean, "shutdown did not finish cleanly")
	finished := sync.atomic_load(&app.state.finished)
	started = sync.atomic_load(&app.state.started)
	answered := sync.atomic_load(&app.state.answered)
	f_200 := sync.atomic_load(&app.state.f_200)
	f_499 := sync.atomic_load(&app.state.f_499)
	f_504 := sync.atomic_load(&app.state.f_504)
	f_other := sync.atomic_load(&app.state.f_other)
	testing.expect_value(t, finished, started)
	testing.expect_value(t, f_other, 0)
	testing.expect_value(t, f_200 + f_499 + f_504, finished)
	testing.expectf(t, answered == f_200 + f_504, "on_answer ran %d times, sent answers %d", answered, f_200 + f_504)
	testing.expect(t, answered >= total_answered, "client answers missing")
	testing.expect(t, answered <= total_answered + total_abandoned, "too many answers")
}
