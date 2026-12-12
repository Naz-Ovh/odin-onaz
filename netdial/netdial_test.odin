package netdial

import "core:net"
import "core:testing"
import "core:time"

loopback_endpoint :: proc(port: int) -> net.Endpoint {
	return {address = net.IP4_Address{127, 0, 0, 1}, port = port}
}

@(test)
test_dial_success_to_listening_peer :: proc(t: ^testing.T) {
	listen, lerr := net.listen_tcp(net.Endpoint{address = net.IP4_Address{127, 0, 0, 1}, port = 0})
	testing.expect(t, lerr == nil, "listen failed")
	defer net.close(listen)
	ep, eperr := net.bound_endpoint(listen)
	testing.expect(t, eperr == nil, "bound_endpoint failed")
	sock, derr := dial_tcp_timed(loopback_endpoint(ep.port), 5 * time.Second)
	testing.expect(t, derr == .None, "dial to listening peer failed")
	if derr == .None {
		net.close(sock)
	}
}

@(test)
test_dial_refused_by_closed_port :: proc(t: ^testing.T) {
	listen, lerr := net.listen_tcp(net.Endpoint{address = net.IP4_Address{127, 0, 0, 1}, port = 0})
	testing.expect(t, lerr == nil, "listen failed")
	ep, eperr := net.bound_endpoint(listen)
	testing.expect(t, eperr == nil, "bound_endpoint failed")
	net.close(listen)
	started := time.tick_now()
	_, derr := dial_tcp_timed(loopback_endpoint(ep.port), 5 * time.Second)
	elapsed := time.tick_diff(started, time.tick_now())
	testing.expect(t, derr == .Refused, "closed loopback port must refuse")
	testing.expect(t, elapsed < 5 * time.Second, "refused dial took too long")
}

@(test)
test_dial_times_out_to_silent_peer :: proc(t: ^testing.T) {
	started := time.tick_now()
	_, derr := dial_tcp_timed({address = net.IP4_Address{192, 0, 2, 1}, port = 81}, 200 * time.Millisecond)
	elapsed := time.tick_diff(started, time.tick_now())
	// A non-routable peer either stays silent until the deadline
	// (Timed_Out) or the local stack reports no route at once
	// (Unreachable); both prove the dial did not wait out the
	// kernel connect window.
	testing.expect(t, derr == .Timed_Out || derr == .Unreachable, "silent peer must time out or be unreachable")
	testing.expect(t, elapsed < 10 * time.Second, "dial timeout took too long")
}

@(test)
test_dial_invalid_endpoint :: proc(t: ^testing.T) {
	_, derr := dial_tcp_timed({address = net.IP4_Address{127, 0, 0, 1}, port = 0}, time.Second)
	testing.expect(t, derr == .Invalid, "port 0 must be Invalid")
	_, derr2 := dial_tcp_timed({}, time.Second)
	testing.expect(t, derr2 == .Invalid, "empty endpoint must be Invalid")
}
