package server

import "core:net"
import "core:testing"
import "core:time"
import "onaz:net/loop"

#assert(size_of(Conn_State) <= 80)

@(private)
Peer_Test_State :: struct {
	calls:     int,
	first_ok:  bool,
	cached_ok: bool,
	second_ok: bool,
}

@(private)
peer_test_handler :: proc(srv: ^Server, req: ^Request) {
	st := cast(^Peer_Test_State)req.user_data
	addr, unix, err := response_peer_address(req.resp)
	c := cast(^Conn_State)loop.socket_ext(&srv.lp, req.sock)
	if c == nil {
		_ = response_send(req.resp, 500, nil)
		return
	}
	if st.calls == 0 {
		a4, ok4 := addr.(net.IP4_Address)
		st.first_ok = err == .None && !unix && ok4 && a4 == net.IP4_Loopback
		// Pretend another client was cached: the second question must not ask the socket again.
		c.peer_kind = .Ip4
		c.peer_addr = {8, 8, 8, 8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0}
		second_addr, _, second_err := response_peer_address(req.resp)
		a24, ok24 := second_addr.(net.IP4_Address)
		st.cached_ok = second_err == .None && ok24 && a24 == net.IP4_Address{8, 8, 8, 8}
		// Leave an old address in the extension; a reused record must not show it to a new client.
		c.peer_addr = {9, 9, 9, 9, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0}
	} else {
		a4, ok4 := addr.(net.IP4_Address)
		st.second_ok = err == .None && !unix && ok4 && a4 == net.IP4_Loopback
	}
	st.calls += 1
	_ = response_send(req.resp, 200, transmute([]u8)string("ok"))
}

@(test)
test_peer_address_is_cached_and_reset_on_reuse :: proc(t: ^testing.T) {
	st: Peer_Test_State
	ts: Test_Server
	if !start_server(t, &ts, Server_Options{
		handler = Handler{user_data = &st, on_request = peer_test_handler},
	}) {
		return
	}
	defer stop_server(&ts)
	for pass in 0 ..< 2 {
		c, ok := client_dial(t, ts.port)
		if !ok {
			return
		}
		if !testing.expect(t, client_send_str(&c, "GET / HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")) {
			client_close(&c)
			return
		}
		body: [64]u8
		status, n, rok := client_read_response(&c, body[:])
		testing.expect(t, rok && status == 200 && n == 2)
		client_close(&c)
		if pass == 0 {
			time.sleep(5 * time.Millisecond)
		}
	}
	stop_server(&ts)
	ts.thread = nil // stop_server already joined; the deferred call is a no-op.
	testing.expect_value(t, st.calls, 2)
	testing.expect(t, st.first_ok, "first answer is the loopback client")
	testing.expect(t, st.cached_ok, "second question uses the cached address")
	testing.expect(t, st.second_ok, "new connection asks the socket again")
}
