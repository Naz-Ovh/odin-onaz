package server

import "core:testing"

@(private = "file")
upload_refusal_head :: proc(srv: ^Server, req: ^Request) {
	_ = srv
	if req.path == "/upload" {
		_ = response_send(req.resp, 401, nil)
	} else {
		_ = response_send(req.resp, 200, nil)
	}
}

// An early refusal precedes 100 Continue and leaves a bounded body to drain.
@(test)
test_upload_refusal_precedes_continue :: proc(t: ^testing.T) {
	ts: Test_Server
	if !start_server(t, &ts, Server_Options{handler = Handler{on_request = upload_refusal_head}}) {
		return
	}
	defer stop_server(&ts)
	heads := []string{
		"POST /upload HTTP/1.1\r\nHost: x\r\nExpect: 100-continue\r\nContent-Length: 4\r\n\r\n",
		"POST /upload HTTP/1.1\r\nHost: x\r\nExpect: 100-continue\r\nTransfer-Encoding: chunked\r\n\r\n",
	}
	bodies := []string{"data", "4\r\ndata\r\n0\r\n\r\n"}
	for head, i in heads {
		c, ok := client_dial(t, ts.port)
		if !ok {
			return
		}
		testing.expect(t, client_send_str(&c, head))
		buf: [32]u8
		status, _, read_ok := client_read_response(&c, buf[:])
		testing.expect(t, read_ok)
		testing.expect_value(t, status, 401)
		testing.expect(t, client_send_str(&c, bodies[i]))
		testing.expect(t, client_send_str(&c, "GET /next HTTP/1.1\r\nHost: x\r\n\r\n"))
		status, _, read_ok = client_read_response(&c, buf[:])
		testing.expect(t, read_ok)
		testing.expect_value(t, status, 200)
		client_close(&c)
	}
}
