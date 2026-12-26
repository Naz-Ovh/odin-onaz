package ono

import "core:log"
import "core:net"
import "core:strings"
import "core:testing"
import "core:time"

@(private = "file")
pong_handler :: proc(c: ^Ctx(Empty)) -> Res {
	return text(200, "pong")
}

// has_ip6 reports whether this machine can bind the IPv6 loopback.
@(private = "file")
has_ip6 :: proc() -> bool {
	sock, err := net.listen_tcp({address = net.IP6_Loopback, port = 0})
	if err != nil {
		log.info("skipped: no IPv6 loopback on this machine")
		return false
	}
	net.close(sock)
	return true
}

@(private = "file")
expect_pong :: proc(t: ^testing.T, address: net.Address, port: int, loc := #caller_location) {
	sock, derr := net.dial_tcp(net.Endpoint{address = address, port = port})
	if derr != nil {
		testing.expectf(t, false, "dial %v: %v", address, derr, loc = loc)
		return
	}
	defer net.close(sock)
	testing.expect(t, net.set_option(sock, .Receive_Timeout, 5 * time.Second) == nil, loc = loc)
	request := "GET /ping HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n"
	_, serr := net.send_tcp(sock, transmute([]u8)request)
	testing.expect(t, serr == nil, loc = loc)
	buf: [1024]u8
	used := 0
	for used < len(buf) {
		n, rerr := net.recv_tcp(sock, buf[used:])
		if rerr != nil || n == 0 {
			break
		}
		used += n
	}
	reply := string(buf[:used])
	testing.expect(t, strings.has_prefix(reply, "HTTP/1.1 200") && strings.has_suffix(reply, "pong"), reply, loc = loc)
}

@(test)
listen_host_strings :: proc(t: ^testing.T) {
	Case :: struct {
		host:    string,
		address: net.Address,
	}
	for c in ([]Case{
		{"", net.IP4_Any},
		{"0.0.0.0", net.IP4_Any},
		{"localhost", net.IP4_Loopback},
		{"127.0.0.1", net.IP4_Loopback},
		{"::1", net.IP6_Loopback},
		{"[::1]", net.IP6_Loopback},
		{"::", net.IP6_Any},
		{"[::]", net.IP6_Any},
	}) {
		ep, ok := endpoint_from_host(c.host, 80)
		testing.expectf(t, ok && ep.address == c.address && ep.port == 80, "%q gave %v %v", c.host, ep, ok)
	}
	app := app_init(Empty, Empty{})
	defer app_destroy(&app)
	for host in ([]string{
		"[::1]:80", "[::1", "::1]", "[]", "[", "[[::1]]", "[127.0.0.1]", ":::", "1:2", "zz::1",
		"fe80::1%eth0", "example.com", " ::1",
	}) {
		rs, err := start(&app, host, 0)
		testing.expectf(t, err == .Invalid, "%q gave %v", host, err)
		stop(&rs)
	}
}

@(test)
listen_ip6_loopback :: proc(t: ^testing.T) {
	if !has_ip6() {
		return
	}
	app := app_init(Empty, Empty{})
	defer app_destroy(&app)
	get(&app, "/ping", pong_handler)
	for host in ([]string{"::1", "[::1]"}) {
		rs, err := start(&app, host, 0)
		if !testing.expect_value(t, err, .None) {
			return
		}
		expect_pong(t, net.IP6_Loopback, rs.port)
		stop(&rs)
	}
}

@(test)
listen_ip6_any_takes_both :: proc(t: ^testing.T) {
	if !has_ip6() {
		return
	}
	app := app_init(Empty, Empty{})
	defer app_destroy(&app)
	get(&app, "/ping", pong_handler)
	rs, err := start(&app, "::", 0, 2)
	if !testing.expect_value(t, err, .None) {
		return
	}
	defer stop(&rs)
	for _ in 0 ..< 8 {
		expect_pong(t, net.IP4_Loopback, rs.port)
		expect_pong(t, net.IP6_Loopback, rs.port)
	}
}

@(test)
listen_ip6_port_zero_two_loops :: proc(t: ^testing.T) {
	if !has_ip6() {
		return
	}
	app := app_init(Empty, Empty{})
	defer app_destroy(&app)
	get(&app, "/ping", pong_handler)
	rs, err := start(&app, "::1", 0, 2)
	if !testing.expect_value(t, err, .None) {
		return
	}
	defer stop(&rs)
	testing.expect(t, rs.port > 0)
	testing.expect_value(t, rs.loop_count, 2 if ODIN_OS == .Linux else 1)
	for &w in rs.workers {
		testing.expect_value(t, w.bound_port, rs.port)
	}
	for _ in 0 ..< 8 {
		expect_pong(t, net.IP6_Loopback, rs.port)
	}
}
