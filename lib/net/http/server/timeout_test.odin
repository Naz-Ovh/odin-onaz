package server

import "core:net"
import "core:testing"
import "core:time"

@(test)
test_slowloris_header_timeout :: proc (t: ^testing.T) {
	router: Router
	echo: Echo_State
	make_test_router(&router, &echo)
	defer router_destroy(&router)
	ts: Test_Server
	opts := Server_Options{
		router = &router,
		header_timeout_seconds = 1,
		idle_timeout_seconds = 30,
	}
	if !start_server(t, &ts, opts) {
		return
	}
	defer stop_server(&ts)
	c, ok := client_dial(t, ts.port)
	if !ok {
		return
	}
	defer client_close(&c)
	client_set_timeout(&c, 8 * time.Second)
	start := time.tick_now()
	testing.expect(t, client_send_str(&c, "GET / HTTP/1.1\r\nHost: x\r\n"))
	body: [64]u8
	status, _, rok := client_read_response(&c, body[:])
	elapsed := time.duration_seconds(time.tick_diff(start, time.tick_now()))
	testing.expect(t, rok && status == 408)
	testing.expectf(t, elapsed < 7.0, "slowloris timeout took %.2fs", elapsed)
}

@(test)
test_idle_keepalive_timeout :: proc (t: ^testing.T) {
	router: Router
	echo: Echo_State
	make_test_router(&router, &echo)
	defer router_destroy(&router)
	ts: Test_Server
	opts := Server_Options{
		router = &router,
		header_timeout_seconds = 30,
		idle_timeout_seconds = 1,
	}
	if !start_server(t, &ts, opts) {
		return
	}
	defer stop_server(&ts)
	c, ok := client_dial(t, ts.port)
	if !ok {
		return
	}
	defer client_close(&c)
	body: [64]u8
	testing.expect(t, client_send_str(&c, "GET / HTTP/1.1\r\nHost: x\r\n\r\n"))
	status, n, rok := client_read_response(&c, body[:])
	testing.expect(t, rok && status == 200 && n == 5)
	client_set_timeout(&c, 8 * time.Second)
	start := time.tick_now()
	buf: [1]u8
	_, err := net.recv_tcp(c.sock, buf[:])
	elapsed := time.duration_seconds(time.tick_diff(start, time.tick_now()))
	testing.expectf(t, elapsed < 7.0, "idle timeout took %.2fs (err=%v)", elapsed, err)
}
