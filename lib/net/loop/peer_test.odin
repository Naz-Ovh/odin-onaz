package loop

import "core:net"
import "core:testing"
import "core:time"

@(private)
Peer_State :: struct {
	seen: int,
	addr: net.Address,
	unix: bool,
	err:  Error,
}

@(private)
peer_on_open :: proc(l: ^Loop, s: Socket) {
	st := cast(^Peer_State)l.user_data
	st.addr, st.unix, st.err = peer_address(l, s)
	st.seen += 1
	close(l, s)
}

@(private)
peer_wait :: proc(l: ^Loop, st: ^Peer_State) {
	start := time.tick_now()
	for st.seen == 0 && time.tick_diff(start, time.tick_now()) < 10 * time.Second {
		_ = loop_run_once(l, 100)
	}
}

@(test)
test_peer_address_of_a_tcp_client :: proc(t: ^testing.T) {
	when ODIN_OS == .Linux || ODIN_OS == .Windows || ODIN_OS == .Darwin {
		l: Loop
		testing.expect_value(t, loop_init(&l, 8), .None)
		defer loop_destroy(&l)
		st: Peer_State
		l.user_data = &st
		server := Context{max_backpressure = 1024, on_open = peer_on_open}
		client := Context{max_backpressure = 1024}
		lis, err := listen(&l, &server, net.Endpoint{address = net.IP4_Address{127, 0, 0, 1}, port = 0})
		testing.expect_value(t, err, .None)
		if err != .None {
			return
		}
		port, perr := local_port(&l, lis)
		testing.expect_value(t, perr, .None)
		_, err = connect(&l, &client, net.Endpoint{address = net.IP4_Address{127, 0, 0, 1}, port = port})
		testing.expect_value(t, err, .None)
		peer_wait(&l, &st)
		testing.expect_value(t, st.seen, 1)
		testing.expect_value(t, st.err, Error.None)
		testing.expect(t, !st.unix, "a TCP peer is not a Unix peer")
		ip4, is_ip4 := st.addr.(net.IP4_Address)
		testing.expect(t, is_ip4 && ip4 == net.IP4_Address{127, 0, 0, 1}, "the peer is 127.0.0.1")
		close(&l, lis)
		for l.active > 0 {
			_ = loop_run_once(&l, 100)
		}
	}
}

@(test)
test_peer_address_of_a_closed_socket :: proc(t: ^testing.T) {
	when ODIN_OS == .Linux || ODIN_OS == .Windows || ODIN_OS == .Darwin {
		l: Loop
		testing.expect_value(t, loop_init(&l, 4), .None)
		defer loop_destroy(&l)
		_, _, err := peer_address(&l, Socket(999999))
		testing.expect_value(t, err, Error.Closed)
	}
}

@(test)
test_peer_ip6_folds_a_mapped_address :: proc(t: ^testing.T) {
	mapped := [16]u8{0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xff, 192, 0, 2, 7}
	ip4, is_ip4 := peer_ip6(mapped).(net.IP4_Address)
	testing.expect(t, is_ip4 && ip4 == net.IP4_Address{192, 0, 2, 7}, "a mapped address is IPv4")
	plain := [16]u8{0x20, 0x01, 0x0d, 0xb8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1}
	ip6, is_ip6 := peer_ip6(plain).(net.IP6_Address)
	testing.expect(t, is_ip6 && ip6[0] == 0x2001 && ip6[1] == 0x0db8 && ip6[7] == 1, "a plain IPv6 address stays")
	almost := [16]u8{0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0xff, 0xff, 1, 2, 3, 4}
	_, almost_ip4 := peer_ip6(almost).(net.IP4_Address)
	testing.expect(t, !almost_ip4, "a non-zero prefix is not folded")
}
