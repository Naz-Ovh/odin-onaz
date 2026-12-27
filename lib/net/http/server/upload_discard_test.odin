package server

import "core:testing"
import "core:net"

@(private = "file")
discard_test_head :: proc(srv: ^Server, req: ^Request) {
	_ = srv
	if !response_send(req.resp, 401, nil) {
		return
	}
	_ = response_discard_body(req.resp, 4)
}

@(test)
test_discard_after_refusal :: proc(t: ^testing.T) {
	ts: Test_Server
	if !start_server(t, &ts, Server_Options{handler = Handler{on_request = discard_test_head}}) {
		return
	}
	defer stop_server(&ts)
	c, ok := client_dial(t, ts.port)
	if !ok {
		return
	}
	defer client_close(&c)
	testing.expect(t, client_send_str(&c, "POST / HTTP/1.1\r\nHost: x\r\nContent-Length: 100\r\nExpect: 100-continue\r\n\r\n"))
	body: [32]u8
	status, _, read_ok := client_read_response(&c, body[:])
	testing.expect(t, read_ok)
	testing.expect_value(t, status, 401)
	testing.expect(t, client_send_str(&c, "1234"))
	probe: [1]u8
	n, err := net.recv_tcp(c.sock, probe[:])
	testing.expect(t, n == 0 && err == nil)
}
