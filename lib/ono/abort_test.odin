package ono

import "core:net"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import "onaz:net/loop"

@(private = "file")
Gate_State :: struct {
	entered: sync.Sema,
	release: sync.Sema,
}

@(private = "file")
Fixture :: struct {
	app:    App(Gate_State),
	server: Running_Server(Gate_State),
}

// Pool_View is a snapshot taken on the loop thread, which owns the pool.
@(private = "file")
Pool_View :: struct {
	worker:      ^Loop_Worker(Gate_State),
	slots:       int,
	free:        int,
	repeated:    bool,
	connections: int,
	done:        sync.Sema,
}

@(private = "file")
view_job :: proc(l: ^loop.Loop, data: rawptr) {
	_ = l
	view := cast(^Pool_View)data
	w := view.worker
	view.slots = len(w.pending_all)
	// A slot released twice makes the free list loop, so the walk is bounded.
	for p := w.pending_free; p != nil && view.free <= view.slots; p = p.next_free {
		view.free += 1
	}
	view.repeated = view.free > view.slots
	view.connections = len(w.server.conns)
	sync.sema_post(&view.done)
}

// expect_idle_pool waits until no connection is left, then requires one slot, listed once.
@(private = "file")
expect_idle_pool :: proc(t: ^testing.T, f: ^Fixture, loc := #caller_location) {
	start_tick := time.tick_now()
	view := new(Pool_View)
	defer free(view)
	for {
		view^ = Pool_View{worker = &f.server.workers[0]}
		if loop.loop_defer(&view.worker.server.lp, view_job, view) != .None {
			testing.expect(t, false, "loop_defer failed", loc = loc)
			return
		}
		sync.sema_wait(&view.done)
		if view.connections == 0 || time.tick_since(start_tick) > 2 * time.Second {
			break
		}
		time.sleep(time.Millisecond)
	}
	testing.expect_value(t, view.connections, 0, loc = loc)
	testing.expect_value(t, view.slots, 1, loc = loc)
	testing.expect_value(t, view.free, 1, loc = loc)
	testing.expect(t, !view.repeated, "a slot is on the free list twice", loc = loc)
}

@(private = "file")
accept_handler :: proc(c: ^Ctx(Gate_State)) -> Res {
	return text(200, "ok")
}

// gated_handler answers with a large body only after the client has reset the connection.
@(private = "file")
gated_handler :: proc(c: ^Ctx(Gate_State)) -> Res {
	sync.sema_post(&c.app.entered)
	_ = sync.sema_wait_with_timeout(&c.app.release, 3 * time.Second)
	large := make([]u8, 1024 * 1024, c.arena)
	return bytes(200, "application/octet-stream", large)
}

@(private = "file")
fixture_start :: proc(t: ^testing.T, f: ^Fixture) -> bool {
	f.app = app_init(Gate_State, Gate_State{}, App_Options{max_body_bytes = 64})
	post(&f.app, "/upload", accept_handler)
	post(&f.app, "/gated", gated_handler)
	rs, err := start(&f.app, "127.0.0.1", 0)
	f.server = rs
	testing.expectf(t, err == .None, "start failed: %v", err)
	return err == .None
}

@(private = "file")
fixture_stop :: proc(f: ^Fixture) {
	stop(&f.server)
	app_destroy(&f.app)
}

@(private = "file")
CHUNKED :: "POST /upload HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: chunked\r\n\r\n"

@(private = "file")
LENGTH :: "POST /upload HTTP/1.1\r\nHost: x\r\nContent-Length: 10\r\n\r\nhello"

@(test)
test_abort_rejected_uploads :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_start(t, &f) {
		return
	}
	defer fixture_stop(&f)
	over := strings.repeat("a", 65)
	defer delete(over)
	too_large := strings.concatenate({CHUNKED, "41\r\n", over, "\r\n"})
	defer delete(too_large)
	for _ in 0 ..< 10 {
		res := raw_request(f.server.port, too_large)
		testing.expect_value(t, res.status, 413)
		res = raw_request(f.server.port, CHUNKED + "zz\r\n")
		testing.expect_value(t, res.status, 400)
	}
	expect_idle_pool(t, &f)
}

@(test)
test_abort_abandoned_uploads :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_start(t, &f) {
		return
	}
	defer fixture_stop(&f)
	// The clients stay open after ending their sending side, as a hostile one would.
	clients: [10]Socket_Client
	defer for &c in clients {
		client_close(&c)
	}
	for &c, i in clients {
		ok: bool
		c, ok = client_dial(f.server.port)
		testing.expect(t, ok && client_send_str(&c, i % 2 == 0 ? LENGTH : CHUNKED + "5\r\nhello\r\n"))
		testing.expect(t, net.shutdown(c.sock, .Send) == nil)
		_, got := client_read_byte(&c)
		testing.expect(t, !got, "an abandoned upload was answered")
		if got {
			break
		}
	}
	expect_idle_pool(t, &f)
}

@(test)
test_abort_send_error_in_handler :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_start(t, &f) {
		return
	}
	defer fixture_stop(&f)
	for _ in 0 ..< 3 {
		c, ok := client_dial(f.server.port)
		testing.expect(t, ok)
		testing.expect(t, client_send_str(&c, "POST /gated HTTP/1.1\r\nHost: x\r\nContent-Length: 5\r\n\r\nhello"))
		testing.expect(t, sync.sema_wait_with_timeout(&f.app.state.entered, 2 * time.Second))
		// A zero linger makes close send a reset, so the handler's answer fails to send.
		testing.expect(t, net.set_option(c.sock, .Linger, time.Duration(0)) == nil)
		client_close(&c)
		time.sleep(20 * time.Millisecond)
		sync.sema_post(&f.app.state.release)
		expect_idle_pool(t, &f)
	}
}
