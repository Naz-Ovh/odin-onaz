package ono

import "core:fmt"
import "core:net"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"

@(private = "file")
Late_Load_State :: struct {
	mu:        sync.Mutex,
	queue:     [dynamic]Late(Late_Load_State),
	q_ready:   sync.Sema,
	started:   int,
	finished:  int,
	f_200:     int,
	f_499:     int,
	f_504:     int,
	f_other:   int,
	stop:      int,
}

@(private = "file")
late_load_fin :: proc(r: ^Request, status: u16, bytes: int, data: rawptr) {
	_ = r
	_ = bytes
	st := cast(^Late_Load_State)data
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
late_load_handler :: proc(c: ^Ctx(Late_Load_State)) -> Res {
	_ = sync.atomic_add(&c.app.started, 1)
	_ = on_finish(c, late_load_fin, c.app)
	late, ok := defer_reply(c, 1)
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
late_load_timeout_handler :: proc(c: ^Ctx(Late_Load_State)) -> Res {
	_ = sync.atomic_add(&c.app.started, 1)
	_ = on_finish(c, late_load_fin, c.app)
	if _, ok := defer_reply(c, 1); !ok {
		return err(503, "busy")
	}
	return later()
}

@(private = "file")
late_load_instant_handler :: proc(c: ^Ctx(Late_Load_State)) -> Res {
	_ = c
	return text(200, "instant")
}

@(private = "file")
late_load_worker :: proc(data: rawptr) {
	st := cast(^Late_Load_State)data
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
			_ = resize(&st.queue, n - 1)
			sync.mutex_unlock(&st.mu)
			_ = late_run(late, proc(c: ^Ctx(Late_Load_State), d: rawptr) -> Res {
				_ = d
				id := param(c, "id") or_return
				return text(200, strings.concatenate({"late:", id}, c.arena))
			})
		}
		if sync.atomic_load(&st.stop) != 0 {
			sync.mutex_lock(&st.mu)
			empty := len(st.queue) == 0
			sync.mutex_unlock(&st.mu)
			if empty {
				return
			}
		}
	}
}

@(private = "file")
Late_Load_Client :: struct {
	port:     int,
	index:    int,
	answered: int,
	abandoned: int,
	bad:      int,
}

@(private = "file")
late_load_client :: proc(data: rawptr) {
	cl := cast(^Late_Load_Client)data
	req_buf: [256]u8
	want_buf: [64]u8
	for i in 0 ..< 8 {
		kind := (cl.index + i) % 5
		switch kind {
		case 0, 4:
			raw := fmt.bprintf(req_buf[:], "GET /instant HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
			res := raw_request(cl.port, raw)
			if res.status != 200 || string(res.body[:res.body_len]) != "instant" {
				cl.bad += 1
			}
			cl.answered += 1
		case 1:
			id := cl.index * 8 + i
			raw := fmt.bprintf(req_buf[:], "GET /late/%d HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n", id)
			res := raw_request(cl.port, raw)
			want := fmt.bprintf(want_buf[:], "late:%d", id)
			if res.status != 200 || string(res.body[:res.body_len]) != want {
				cl.bad += 1
			}
			cl.answered += 1
		case 2:
			sock, err := net.dial_tcp(net.Endpoint{address = net.IP4_Loopback, port = cl.port})
			if err == nil {
				id := cl.index * 8 + i
				raw := fmt.bprintf(req_buf[:], "GET /late/%d HTTP/1.1\r\nHost: x\r\n\r\n", id)
				_, _ = net.send_tcp(sock, transmute([]u8)raw)
				_ = net.set_option(sock, .Linger, time.Duration(0))
				net.close(sock)
			}
			cl.abandoned += 1
		case 3:
			raw := "GET /timeout HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n"
			res := raw_request(cl.port, raw)
			if res.status != 504 {
				cl.bad += 1
			}
			cl.answered += 1
		}
	}
}

@(test)
test_late_load_mix_and_shutdown :: proc(t: ^testing.T) {
	app := app_init(Late_Load_State, Late_Load_State{})
	defer {
		delete(app.state.queue)
		app_destroy(&app)
	}
	get(&app, "/instant", late_load_instant_handler)
	get(&app, "/late/:id", late_load_handler)
	get(&app, "/timeout", late_load_timeout_handler)
	rs, serr := start(&app, "127.0.0.1", 0, 4)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	workers: [4]^thread.Thread
	for i in 0 ..< len(workers) {
		workers[i] = thread.create_and_start_with_data(&app.state, late_load_worker)
	}
	clients: [16]Late_Load_Client
	cthreads: [16]^thread.Thread
	for &cl, i in clients {
		cl.port = rs.port
		cl.index = i
		cthreads[i] = thread.create_and_start_with_data(&cl, late_load_client)
	}
	for th in cthreads {
		if th != nil {
			thread.join(th)
			thread.destroy(th)
		}
	}
	for &cl in clients {
		if !testing.expectf(t, cl.bad == 0, "client %d saw %d bad answers", cl.index, cl.bad) {
			break
		}
	}
	// Let every answer thread drain the queue and every waiting request finish.
	deadline := time.tick_now()
	for sync.atomic_load(&app.state.finished) < sync.atomic_load(&app.state.started) {
		if time.tick_since(deadline) > 4 * time.Second {
			break
		}
		time.sleep(time.Millisecond)
	}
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
	started := sync.atomic_load(&app.state.started)
	finished := sync.atomic_load(&app.state.finished)
	testing.expect_value(t, finished, started)
	testing.expect_value(t, sync.atomic_load(&app.state.f_other), 0)
	clean := shutdown(&rs, 5)
	testing.expect(t, clean, "shutdown did not finish cleanly")
	total_answered := 0
	total_abandoned := 0
	for cl in clients {
		total_answered += cl.answered
		total_abandoned += cl.abandoned
	}
	testing.expect(t, total_answered > 0 && total_abandoned > 0, "load mix was not exercised")
}
