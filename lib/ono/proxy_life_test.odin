package ono

import "core:net"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import "onaz:net/loop"
import "onaz:ono/middleware"

// Lifecycle, client leave, shutdown and stop tests of the proxy.

@(private)
Proxy_Life_State :: struct {
	finish_status: int,
	finish_count:  int,
}

@(private)
proxy_life_finish :: proc(r: ^Request, status: u16, bytes: int, data: rawptr) {
	_ = r
	_ = bytes
	st := cast(^Proxy_Life_State)data
	sync.atomic_store(&st.finish_status, int(status))
	_ = sync.atomic_add(&st.finish_count, 1)
}

@(private)
proxy_life_mw :: proc(c: ^Ctx(Proxy_Life_State)) -> Res {
	_ = on_finish(c, proxy_life_finish, c.app)
	return next(c)
}

@(private)
proxy_wait_int :: proc(value: ^int, want: int) -> bool {
	deadline := time.tick_now()
	for sync.atomic_load(value) < want {
		if time.tick_since(deadline) > 3 * time.Second {
			return false
		}
		time.sleep(time.Millisecond)
	}
	return true
}

@(test)
test_proxy_client_leave_closes_the_target_request :: proc(t: ^testing.T) {
	f: Proxy_Fake
	if !proxy_fake_start(t, &f) {
		return
	}
	defer proxy_fake_stop(&f)
	buf: [64]u8
	cfg := middleware.Proxy{targets = []string{proxy_fake_url(&f, buf[:])}, strip_prefix = "/api"}
	app := app_init(Proxy_Life_State, Proxy_Life_State{})
	defer app_destroy(&app)
	use(&app, proxy_life_mw)
	all(&app, "/api/*", cfg)
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, loop.Error.None) {
		return
	}
	stopped := false
	defer if !stopped {
		stop(&rs)
	}
	c, ok := client_dial(rs.port)
	if !testing.expect(t, ok) {
		return
	}
	testing.expect(t, client_send_str(&c, "GET /api/silent HTTP/1.1\r\nHost: x\r\n\r\n"))
	if !testing.expect(t, proxy_wait_int(&f.heads, 1), "target did not see the request") {
		client_close(&c)
		return
	}
	_ = net.set_option(c.sock, .Linger, time.Duration(0))
	client_close(&c)
	testing.expect(t, proxy_wait_int(&f.closed, 1), "the target connection must close when the client leaves")
	testing.expect(t, proxy_wait_int(&app.state.finish_count, 1), "finish hook")
	testing.expect_value(t, sync.atomic_load(&app.state.finish_status), 499)
	stop(&rs)
	stopped = true
}

@(private)
Proxy_Shutdown_Client :: struct {
	port: int,
	res:  Test_Response,
}

@(private)
proxy_shutdown_client_run :: proc(data: rawptr) {
	out := cast(^Proxy_Shutdown_Client)data
	out.res = raw_request(out.port, "GET /api/delay/100 HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
}

@(test)
test_proxy_shutdown_waits_for_the_answer :: proc(t: ^testing.T) {
	f: Proxy_Fake
	if !proxy_fake_start(t, &f) {
		return
	}
	defer proxy_fake_stop(&f)
	buf: [64]u8
	cfg := middleware.Proxy{targets = []string{proxy_fake_url(&f, buf[:])}, strip_prefix = "/api"}
	app := app_init(Proxy_Test_State, Proxy_Test_State{})
	defer app_destroy(&app)
	all(&app, "/api/*", cfg)
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, loop.Error.None) {
		return
	}
	client := Proxy_Shutdown_Client{port = rs.port}
	th := thread.create_and_start_with_data(&client, proxy_shutdown_client_run)
	if !testing.expect(t, th != nil) {
		stop(&rs)
		return
	}
	if !testing.expect(t, proxy_wait_int(&f.heads, 1), "target did not see the request") {
		stop(&rs)
		thread.join(th)
		thread.destroy(th)
		return
	}
	clean := shutdown(&rs, 2)
	thread.join(th)
	thread.destroy(th)
	testing.expect(t, clean, "shutdown must wait for the proxy answer")
	testing.expect_value(t, client.res.status, 200)
	testing.expect_value(t, string(client.res.body[:client.res.body_len]), "hello")
}

@(test)
test_proxy_stop_cuts_the_target_request :: proc(t: ^testing.T) {
	f: Proxy_Fake
	if !proxy_fake_start(t, &f) {
		return
	}
	defer proxy_fake_stop(&f)
	buf: [64]u8
	cfg := middleware.Proxy{targets = []string{proxy_fake_url(&f, buf[:])}, strip_prefix = "/api"}
	app := app_init(Proxy_Life_State, Proxy_Life_State{})
	defer app_destroy(&app)
	use(&app, proxy_life_mw)
	all(&app, "/api/*", cfg)
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, loop.Error.None) {
		return
	}
	c, ok := client_dial(rs.port)
	if !testing.expect(t, ok) {
		stop(&rs)
		return
	}
	testing.expect(t, client_send_str(&c, "GET /api/silent HTTP/1.1\r\nHost: x\r\n\r\n"))
	if !testing.expect(t, proxy_wait_int(&f.heads, 1), "target did not see the request") {
		client_close(&c)
		stop(&rs)
		return
	}
	stop(&rs)
	client_close(&c)
	testing.expect(t, proxy_wait_int(&f.closed, 1), "stop must cut the target connection")
	testing.expect_value(t, sync.atomic_load(&app.state.finish_status), 503)
}

@(test)
test_proxy_response_hop_headers_are_removed :: proc(t: ^testing.T) {
	f: Proxy_Fake
	if !proxy_fake_start(t, &f) {
		return
	}
	defer proxy_fake_stop(&f)
	buf: [64]u8
	cfg := middleware.Proxy{targets = []string{proxy_fake_url(&f, buf[:])}, strip_prefix = "/api"}
	rig, rok := proxy_rig_start(t, cfg)
	if !rok {
		return
	}
	defer proxy_rig_end(&rig)
	a := test_send(rig.client, "GET", "/api/hop")
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, a.status, 200)
	testing.expect_value(t, string(a.body), "ok")
	for gone in ([]string{"X-Secret", "Keep-Alive", "Proxy-Authenticate", "Connection"}) {
		_, has := test_header(&a, gone)
		testing.expectf(t, !has, "%s must be removed", gone)
	}
}

@(test)
test_proxy_drops_expect_continue_before_target :: proc(t: ^testing.T) {
	tg, tok := proxy_target_start(t)
	if !tok {
		return
	}
	defer proxy_target_stop(&tg)
	cfg := middleware.Proxy{
		targets = []string{tg.url},
		strip_prefix = "/api",
		on_request = proc(r: ^Request, up: ^middleware.Proxy_Request) {
			_ = r
			append(&up.headers, Header_Pair{name = "Expect", value = "100-continue"})
		},
	}
	rig, rok := proxy_rig_start(t, cfg)
	if !rok {
		return
	}
	defer proxy_rig_end(&rig)
	a := test_send(rig.client, "GET", "/api/echo", nil, []Header_Pair{
		{name = "Expect", value = "100-continue"},
	})
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, a.status, 200)
	body := string(a.body)
	testing.expect(t, strings.has_prefix(body, "GET|/echo|\n"), body)
	testing.expect(t, !strings.contains(body, "Expect"), body)
	testing.expect(t, !strings.contains(body, "100-continue"), body)
}

@(test)
test_proxy_refuses_too_many_connection_names :: proc(t: ^testing.T) {
	tg, tok := proxy_target_start(t)
	if !tok {
		return
	}
	defer proxy_target_stop(&tg)
	app := app_init(Proxy_Test_State, Proxy_Test_State{})
	defer app_destroy(&app)
	all(&app, "/api/*", middleware.Proxy{targets = []string{tg.url}, strip_prefix = "/api"})
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, loop.Error.None) {
		return
	}
	defer stop(&rs)
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	strings.write_string(&b, "GET /api/echo HTTP/1.1\r\nHost: x\r\nConnection: ")
	for i in 0 ..= PROXY_CONN_MAX {
		if i > 0 {
			strings.write_string(&b, ", ")
		}
		strings.write_string(&b, "x")
		strings.write_int(&b, i)
	}
	strings.write_string(&b, "\r\n\r\n")
	res := raw_request(rs.port, strings.to_string(b))
	testing.expect_value(t, res.status, 400)
}

@(test)
test_proxy_too_many_connections_answers_503_retry_after :: proc(t: ^testing.T) {
	tg, tok := proxy_target_start(t)
	if !tok {
		return
	}
	defer proxy_target_stop(&tg)
	app := app_init(Proxy_Test_State, Proxy_Test_State{}, App_Options{capacity = 2})
	defer app_destroy(&app)
	all(&app, "/api/*", middleware.Proxy{targets = []string{tg.url}, strip_prefix = "/api"})
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, loop.Error.None) {
		return
	}
	defer stop(&rs)
	res := raw_request(rs.port, "GET /api/echo HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	testing.expect_value(t, res.status, 503)
	retry, has_retry := resp_header(&res, "Retry-After")
	testing.expect(t, has_retry && retry == "1", "Retry-After must be 1")
}

@(test)
test_proxy_client_connection_cannot_remove_proxy_headers :: proc(t: ^testing.T) {
	tg, tok := proxy_target_start(t)
	if !tok {
		return
	}
	defer proxy_target_stop(&tg)
	app := app_init(Proxy_Test_State, Proxy_Test_State{})
	defer app_destroy(&app)
	all(&app, "/api/*", middleware.Proxy{targets = []string{tg.url}, strip_prefix = "/api"})
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, loop.Error.None) {
		return
	}
	defer stop(&rs)
	raw := "GET /api/echo HTTP/1.1\r\nHost: client\r\nConnection: X-Forwarded-For\r\nX-Forwarded-For: 6.6.6.6\r\n\r\n"
	res := raw_request(rs.port, raw)
	testing.expect_value(t, res.status, 200)
	body := string(res.body[:res.body_len])
	testing.expect(t, strings.contains(body, "X-Forwarded-For: 127.0.0.1\n"), body)
	testing.expect(t, !strings.contains(body, "6.6.6.6"), body)
	testing.expect(t, strings.contains(body, "X-Forwarded-Host: client\n"), body)
	testing.expect(t, strings.contains(body, "X-Forwarded-Proto: http\n"), body)
}
