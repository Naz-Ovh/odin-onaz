package dns

import "core:net"
import "core:testing"
import "core:thread"
import "core:time"

Local_Dns_Server :: struct {
	sock:   net.UDP_Socket,
	served: int,
	failed: bool,
}

local_dns_server_proc :: proc(srv: ^Local_Dns_Server) {
	buf: [1024]u8
	for srv.served < 2 {
		n, client, rerr := net.recv_udp(srv.sock, buf[:])
		if rerr != nil || n < 12 {
			srv.failed = true
			return
		}
		tmp: [MAX_NAME_LEN]u8
		consumed, _, derr := decode_name(buf[:n], 12, tmp[:])
		if derr != .None || 12 + consumed + 4 > n {
			srv.failed = true
			return
		}
		qtype := Record_Type(read_u16(buf[:n], 12 + consumed))
		reply_buf: [512]u8
		reply: []u8
		if qtype == .AAAA {
			ans := answer_aaaa_bytes()
			reply = build_reply_from_query(buf[:n], .No_Error, false, 1, ans[:], reply_buf[:])
		} else {
			ans := answer_a_bytes()
			reply = build_reply_from_query(buf[:n], .No_Error, false, 1, ans[:], reply_buf[:])
		}
		if len(reply) == 0 {
			srv.failed = true
			return
		}
		if _, serr := net.send_udp(srv.sock, reply, client); serr != nil {
			srv.failed = true
			return
		}
		srv.served += 1
	}
}

@(test)
test_order_addresses_happy_eyeballs :: proc(t: ^testing.T) {
	v6a := net.Address(net.IP6_Address{0, 0, 0, 0, 0, 0, 0, 1})
	v6b := net.Address(net.IP6_Address{0, 0, 0, 0, 0, 0, 0, 2})
	v4a := net.Address(net.IP4_Address{192, 0, 2, 1})
	v4b := net.Address(net.IP4_Address{192, 0, 2, 2})
	input := [4]net.Address{v4a, v6a, v4b, v6b}
	out, err := order_addresses(input[:])
	testing.expect_value(t, err, Error.None)
	defer delete(out)
	testing.expect_value(t, len(out), 4)
	testing.expect_value(t, out[0], v6a)
	testing.expect_value(t, out[1], v4a)
	testing.expect_value(t, out[2], v6b)
	testing.expect_value(t, out[3], v4b)
}

@(test)
test_resolve_ip_literal_short_circuit :: proc(t: ^testing.T) {
	addrs, err := resolve("127.0.0.1")
	testing.expect_value(t, err, Error.None)
	defer delete(addrs)
	testing.expect_value(t, len(addrs), 1)
	testing.expect_value(t, addrs[0], net.Address(net.IP4_Address{127, 0, 0, 1}))

	addrs6, err6 := resolve("::1")
	testing.expect_value(t, err6, Error.None)
	defer delete(addrs6)
	testing.expect_value(t, len(addrs6), 1)
	testing.expect_value(t, addrs6[0], net.Address(net.IP6_Loopback))
}

@(test)
test_resolve_blocking_loopback_udp_server :: proc(t: ^testing.T) {
	sock, serr := net.make_bound_udp_socket(net.IP4_Loopback, 0)
	testing.expect_value(t, serr, nil)
	ep, eperr := net.bound_endpoint(sock)
	testing.expect_value(t, eperr, nil)
	_ = net.set_option(sock, .Receive_Timeout, 2 * time.Second)
	srv := Local_Dns_Server{sock = sock}
	th := thread.create_and_start_with_poly_data(&srv, local_dns_server_proc)
	addrs, lerr := resolve_with_config("onaz-test.invalid", &Config{
		nameservers = []net.Endpoint{ep},
		timeout = time.Second,
		attempts = 1,
	})
	if th != nil {
		thread.join(th)
		thread.destroy(th)
	}
	net.close(sock)
	testing.expect_value(t, lerr, Error.None)
	testing.expect_value(t, srv.served, 2)
	testing.expect(t, !srv.failed)
	defer delete(addrs)
	testing.expect_value(t, len(addrs), 2)
	testing.expect_value(t, addrs[0], net.Address(net.IP6_Address{0x2606, 0x2800, 0x0220, 0x0001, 0x0248, 0x1893, 0x25c8, 0x1946}))
	testing.expect_value(t, addrs[1], net.Address(net.IP4_Address{93, 184, 216, 34}))
}
