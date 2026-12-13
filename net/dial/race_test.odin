package dial

import "core:net"
import "core:testing"
import "core:thread"
import "core:time"

blackhole_endpoint :: proc() -> net.Endpoint {
	// TEST-NET-1 (192.0.2.0/24): unroutable, SYNs stay silent until
	// the attempt deadline on a normal stack.
	return net.Endpoint{address = net.IP4_Address{192, 0, 2, 1}, port = 81}
}

listening_loopback :: proc(t: ^testing.T) -> (net.TCP_Socket, int) {
	listen, lerr := net.listen_tcp(net.Endpoint{address = net.IP4_Address{127, 0, 0, 1}, port = 0})
	testing.expect(t, lerr == nil, "listen failed")
	ep, eperr := net.bound_endpoint(listen)
	testing.expect(t, eperr == nil, "bound_endpoint failed")
	return listen, ep.port
}

closed_loopback_port :: proc(t: ^testing.T) -> int {
	listen, port := listening_loopback(t)
	net.close(listen)
	return port
}

Cancel_After :: struct {
	tok:   ^Cancel_Token,
	delay: time.Duration,
}

cancel_after_thread :: proc(data: rawptr) {
	ca := (^Cancel_After)(data)
	time.sleep(ca.delay)
	cancel_token_cancel(ca.tok)
}

@(test)
test_interleave_families_ipv6_first :: proc(t: ^testing.T) {
	v6 := []net.Endpoint{
		{address = net.IP6_Address{0, 0, 0, 0, 0, 0, 0, 1}, port = 80},
		{address = net.IP6_Address{0, 0, 0, 0, 0, 0, 0, 2}, port = 80},
	}
	v4 := []net.Endpoint{
		{address = net.IP4_Address{127, 0, 0, 1}, port = 80},
		{address = net.IP4_Address{127, 0, 0, 2}, port = 80},
	}
	out: [4]net.Endpoint
	written := interleave_endpoints(v6, v4, out[:])
	testing.expect_value(t, written, 4)
	testing.expect(t, out[0].address == v6[0].address, "first must be IPv6")
	testing.expect(t, out[1].address == v4[0].address, "second must be IPv4")
	testing.expect(t, out[2].address == v6[1].address, "third must be IPv6")
	testing.expect(t, out[3].address == v4[1].address, "fourth must be IPv4")
	one: [3]net.Endpoint
	testing.expect_value(t, interleave_endpoints(v6, v4, one[:]), 3)
	testing.expect(t, one[2].address == v6[1].address, "truncated interleave keeps order")
}

@(test)
test_race_picks_fast_address_over_blackhole :: proc(t: ^testing.T) {
	listen, port := listening_loopback(t)
	defer net.close(listen)
	endpoints := []net.Endpoint{blackhole_endpoint(), loopback_endpoint(port)}
	options := Dial_Options{overall_timeout = 5 * time.Second, attempt_timeout = 3 * time.Second, stagger = 100 * time.Millisecond}
	started := time.tick_now()
	sock, derr := dial_endpoints(endpoints, options)
	elapsed := time.tick_diff(started, time.tick_now())
	testing.expect(t, derr == .None, "race must succeed on the loopback address")
	testing.expect(t, elapsed < 2 * time.Second, "race waited too long for the blackhole")
	if derr == .None {
		net.close(sock)
	}
}

@(test)
test_race_cancel_aborts_promptly :: proc(t: ^testing.T) {
	tok: Cancel_Token
	ca := Cancel_After{tok = &tok, delay = 100 * time.Millisecond}
	th := thread.create_and_start_with_data(rawptr(&ca), cancel_after_thread)
	defer {
		thread.join(th)
		thread.destroy(th)
	}
	endpoints := []net.Endpoint{blackhole_endpoint()}
	options := Dial_Options{overall_timeout = 10 * time.Second, attempt_timeout = 10 * time.Second, cancel = &tok}
	started := time.tick_now()
	_, derr := dial_endpoints(endpoints, options)
	elapsed := time.tick_diff(started, time.tick_now())
	testing.expect(t, derr == .Cancelled, "cancelled race must report Cancelled")
	testing.expect(t, elapsed < 2 * time.Second, "cancel took too long to abort the dial")
}

@(test)
test_race_all_fail_returns_error :: proc(t: ^testing.T) {
	port_a := closed_loopback_port(t)
	port_b := closed_loopback_port(t)
	endpoints := []net.Endpoint{loopback_endpoint(port_a), loopback_endpoint(port_b)}
	options := Dial_Options{overall_timeout = 5 * time.Second, attempt_timeout = 2 * time.Second, stagger = 50 * time.Millisecond}
	started := time.tick_now()
	_, derr := dial_endpoints(endpoints, options)
	elapsed := time.tick_diff(started, time.tick_now())
	testing.expect(t, derr == .Refused, "all-refused race must report Refused")
	testing.expect(t, elapsed < 4 * time.Second, "refused race took too long")
	silent := []net.Endpoint{blackhole_endpoint(), blackhole_endpoint()}
	silent_options := Dial_Options{overall_timeout = 5 * time.Second, attempt_timeout = 300 * time.Millisecond, stagger = 50 * time.Millisecond}
	_, derr2 := dial_endpoints(silent, silent_options)
	testing.expect(t, derr2 == .Timed_Out || derr2 == .Unreachable, "all-silent race must report the attempt failure")
}

@(test)
test_race_overall_deadline :: proc(t: ^testing.T) {
	endpoints := []net.Endpoint{blackhole_endpoint()}
	options := Dial_Options{overall_timeout = 250 * time.Millisecond, attempt_timeout = 5 * time.Second}
	started := time.tick_now()
	_, derr := dial_endpoints(endpoints, options)
	elapsed := time.tick_diff(started, time.tick_now())
	testing.expect(t, derr == .Timed_Out, "overall expiry must report Timed_Out")
	testing.expect(t, elapsed < 2 * time.Second, "overall deadline was not honoured")
}

@(test)
test_dial_host_loopback_and_localhost :: proc(t: ^testing.T) {
	listen, port := listening_loopback(t)
	defer net.close(listen)
	options := Dial_Options{overall_timeout = 5 * time.Second, attempt_timeout = 5 * time.Second}
	sock, derr := dial_host("127.0.0.1", port, options)
	testing.expect(t, derr == .None, "dial_host to a literal must succeed")
	if derr == .None {
		net.close(sock)
	}
	sock6, derr6 := dial_host("localhost", port, options)
	testing.expect(t, derr6 == .None, "dial_host to localhost must succeed")
	if derr6 == .None {
		net.close(sock6)
	}
	_, derr7 := dial_host("nonexistent.invalid.", port, Dial_Options{overall_timeout = 2 * time.Second, attempt_timeout = 2 * time.Second})
	testing.expect(t, derr7 == .Resolve_Failed, "unresolvable host must report Resolve_Failed")
}

@(test)
test_dial_endpoints_empty_is_invalid :: proc(t: ^testing.T) {
	_, derr := dial_endpoints(nil, Dial_Options{})
	testing.expect(t, derr == .Invalid, "no endpoints must be Invalid")
	_, derr2 := dial_host("", 80, Dial_Options{})
	testing.expect(t, derr2 == .Invalid, "empty host must be Invalid")
	_, derr3 := dial_host("127.0.0.1", 0, Dial_Options{})
	testing.expect(t, derr3 == .Invalid, "port 0 must be Invalid")
}
