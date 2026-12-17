package main

import "core:fmt"
import "core:net"
import "core:time"
import "onaz:net/dns"

print_address :: proc(addr: net.Address) {
	#partial switch a in addr {
	case net.IP4_Address:
		fmt.printf("%d.%d.%d.%d\n", a[0], a[1], a[2], a[3])
	case net.IP6_Address:
		fmt.printf("%x:%x:%x:%x:%x:%x:%x:%x\n", u16(a[0]), u16(a[1]), u16(a[2]), u16(a[3]), u16(a[4]), u16(a[5]), u16(a[6]), u16(a[7]))
	}
}

main :: proc() {
	// High-level: an IP literal short-circuits the network entirely.
	addrs, err := dns.resolve("127.0.0.1")
	if err != .None {
		fmt.eprintln("resolve failed:", err)
		return
	}
	defer delete(addrs)
	fmt.print("high-level resolve: ")
	print_address(addrs[0])

	// Low-level: drive the state machine with a synthetic reply packet.
	conf := dns.Config{
		nameservers = []net.Endpoint{{address = net.IP4_Address{192, 0, 2, 1}, port = 53}},
		ndots = 1,
		timeout = time.Second,
		attempts = 1,
	}
	q: dns.Query
	_ = dns.query_begin(&q, "example.com", dns.FAMILY_IP4, &conf)
	_, query_packet, transport, _ := dns.query_next_send(&q)
	if len(query_packet) == 0 || transport != .UDP {
		fmt.eprintln("no query to send")
		return
	}
	name_tmp: [dns.MAX_NAME_LEN]u8
	consumed, _, derr := dns.decode_name(query_packet, 12, name_tmp[:])
	if derr != .None {
		fmt.eprintln("bad query name")
		return
	}
	qend := 12 + consumed + 4
	reply_buf: [512]u8
	for i in 0 ..< 12 {
		reply_buf[i] = 0
	}
	reply_buf[0] = query_packet[0]
	reply_buf[1] = query_packet[1]
	reply_buf[2] = 0x81
	reply_buf[3] = 0x80
	reply_buf[4] = 0
	reply_buf[5] = 1
	reply_buf[6] = 0
	reply_buf[7] = 1
	copy(reply_buf[12:qend], query_packet[12:qend])
	answer := [16]u8{
		0xc0, 0x0c, 0x00, 0x01, 0x00, 0x01,
		0x00, 0x00, 0x00, 0x3c, 0x00, 0x04,
		127, 0, 0, 1,
	}
	copy(reply_buf[qend:qend + len(answer)], answer[:])
	status, ans := dns.query_on_reply(&q, reply_buf[:qend + len(answer)])
	if status != .Answered || len(ans.records) == 0 {
		fmt.eprintln("state machine did not answer")
		return
	}
	fmt.print("low-level state machine: ")
	print_address(ans.records[0].address)
}
