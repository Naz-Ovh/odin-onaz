package ono

import "core:strings"
import "core:testing"
import "core:thread"
import "core:time"

@(private)
Shutdown_Cli :: struct {
	cli:    Ws_Test_Cli,
	code:   int,
	got:    bool,
	thread: ^thread.Thread,
}

@(private)
shutdown_cli_run :: proc(data: rawptr) {
	j := cast(^Shutdown_Cli)data
	payload: [256]u8
	opcode, n, _, _, ok := ws_test_read_frame(&j.cli, payload[:])
	if ok && opcode == 8 {
		if n >= 2 {
			j.code = int(payload[0]) << 8 | int(payload[1])
		} else {
			j.code = 1005
		}
		j.got = true
		reply: [32]u8
		length := 2 if n >= 2 else 0
		nreply := len(ws_test_masked_frame(reply[:], .Close, payload[:length]))
		_ = ws_test_send(&j.cli, reply[:nreply])
	}
	time.sleep(30 * time.Millisecond)
	ws_test_close(&j.cli)
}

@(test)
test_ws_shutdown_sends_1001_and_waits :: proc(t: ^testing.T) {
	app := app_init(Ws_Basic_State, Ws_Basic_State{echo = true})
	defer app_destroy(&app)
	ws(&app, "/echo", ws_basic_handlers())
	rs, err := start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer stop(&rs)
	c, head, ok := ws_test_open(t, rs.port, "/echo")
	defer delete(head)
	if !ok {
		return
	}
	job := new(Shutdown_Cli, context.allocator)
	defer free(job, context.allocator)
	job.cli = c
	job.thread = thread.create_and_start_with_data(rawptr(job), shutdown_cli_run)
	if !testing.expect(t, job.thread != nil, "client thread") {
		ws_test_close(&c)
		return
	}
	began := time.tick_now()
	clean := shutdown(&rs, 5)
	elapsed := time.tick_since(began)
	thread.join(job.thread)
	thread.destroy(job.thread)
	testing.expect(t, clean, "shutdown finished before its limit")
	testing.expect(t, elapsed < 3 * time.Second, "shutdown did not wait for the limit")
	testing.expect(t, job.got, "the client got the close frame")
	testing.expect_value(t, job.code, 1001)
	testing.expect_value(t, app.state.closes, 1)
	testing.expect_value(t, app.state.last_code, u16(1001))
}

@(test)
test_ws_stop_with_open_socket_closes_once :: proc(t: ^testing.T) {
	app := app_init(Ws_Basic_State, Ws_Basic_State{echo = true})
	defer app_destroy(&app)
	ws(&app, "/echo", ws_basic_handlers())
	rs, err := start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	c, head, ok := ws_test_open(t, rs.port, "/echo")
	defer delete(head)
	if !ok {
		stop(&rs)
		return
	}
	defer ws_test_close(&c)
	buf: [64]u8
	testing.expect(t, ws_test_send(&c, ws_test_masked_text(buf[:], "hi")))
	ws_test_expect_text(t, &c, "hi")
	stop(&rs)
	testing.expect_value(t, app.state.closes, 1)
	testing.expect_value(t, app.state.last_code, u16(1006))
}

@(test)
test_ws_max_connections_per_route :: proc(t: ^testing.T) {
	app := app_init(Ws_Basic_State, Ws_Basic_State{echo = true})
	defer app_destroy(&app)
	ws(&app, "/limited", ws_basic_handlers(), Ws_Options{max_connections = 2})
	rs, err := start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer stop(&rs)
	c1, head1, ok1 := ws_test_open(t, rs.port, "/limited")
	defer delete(head1)
	c2, head2, ok2 := ws_test_open(t, rs.port, "/limited")
	defer delete(head2)
	if !ok1 || !ok2 {
		return
	}
	defer ws_test_close(&c1)
	defer ws_test_close(&c2)
	req := ws_test_upgrade_request("/limited")
	defer delete(req)
	c3, ok3 := ws_test_dial(t, rs.port)
	if !ok3 {
		return
	}
	testing.expect(t, ws_test_send_str(&c3, req))
	head_buf: [1024]u8
	head, hok := ws_test_head(&c3, head_buf[:])
	testing.expect(t, hok && strings.has_prefix(head, "HTTP/1.1 503 "), "a third connection is refused")
	ws_test_close(&c3)
	// Closing one connection frees its place.
	close_payload := []u8{0x03, 0xe8}
	close_frame: [32]u8
	testing.expect(t, ws_test_send(&c1, ws_test_masked_frame(close_frame[:], .Close, close_payload)))
	testing.expect_value(t, ws_test_expect_close(t, &c1), 1000)
	testing.expect(t, ws_basic_wait_closed(&app.state, 1), "close callback ran")
	c4, head4, ok4 := ws_test_open(t, rs.port, "/limited")
	defer delete(head4)
	if !ok4 {
		return
	}
	defer ws_test_close(&c4)
}
