package ono

import "core:net"
import "core:strings"
import "core:testing"
import "core:time"
import "onaz:net/loop"

@(private = "file")
CLIENTS :: 48

@(private = "file")
pong :: proc(c: ^Ctx(Empty)) -> Res {
	return text(200, "pong")
}

// capacity_serve dials every client first, so that far more of them wait than the loops have slots.
// Then each one asks for a page. All must be answered.
@(private = "file")
capacity_serve :: proc(t: ^testing.T, rs: ^Running_Server(Empty)) {
	socks: [CLIENTS]net.TCP_Socket
	open: [CLIENTS]bool
	dialed := 0
	defer for i in 0 ..< dialed {
		if open[i] {
			net.close(socks[i])
		}
	}
	for dialed < CLIENTS {
		sock, derr := net.dial_tcp(net.Endpoint{address = net.IP4_Loopback, port = rs.port})
		if !testing.expect(t, derr == nil, "dial failed") {
			return
		}
		testing.expect(t, net.set_option(sock, .Receive_Timeout, 5 * time.Second) == nil)
		socks[dialed] = sock
		open[dialed] = true
		dialed += 1
	}
	request := "GET /ping HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n"
	for sock in socks {
		_, serr := net.send_tcp(sock, transmute([]u8)request)
		testing.expect(t, serr == nil, "send failed")
	}
	// A client that has its answer hangs up, which frees a slot for the next one.
	for sock, i in socks {
		buf: [512]u8
		used := 0
		for used < len(buf) {
			n, rerr := net.recv_tcp(sock, buf[used:])
			if rerr != nil || n == 0 {
				break
			}
			used += n
		}
		reply := string(buf[:used])
		testing.expect(t, strings.has_prefix(reply, "HTTP/1.1 200") && strings.has_suffix(reply, "pong"), reply)
		net.close(sock)
		open[i] = false
	}
	testing.expect_value(t, server_error(rs), loop.Error.None)
}

// A server with 8 slots per loop answers every one of 48 waiting clients.
@(test)
listen_small_capacity_answers_all :: proc(t: ^testing.T) {
	app := app_init(Empty, Empty{}, App_Options{capacity = 8})
	defer app_destroy(&app)
	get(&app, "/ping", pong)
	rs, err := start(&app, "127.0.0.1", 0)
	if !testing.expect_value(t, err, loop.Error.None) {
		return
	}
	defer stop(&rs)
	capacity_serve(t, &rs)
}

// The same with two loops, which a kernel with SO_REUSEPORT shares the clients between.
@(test)
listen_small_capacity_two_loops :: proc(t: ^testing.T) {
	app := app_init(Empty, Empty{}, App_Options{capacity = 8})
	defer app_destroy(&app)
	get(&app, "/ping", pong)
	rs, err := start(&app, "127.0.0.1", 0, 2)
	if !testing.expect_value(t, err, loop.Error.None) {
		return
	}
	defer stop(&rs)
	capacity_serve(t, &rs)
}
