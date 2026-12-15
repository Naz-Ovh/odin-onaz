package dns

import "core:net"
import "core:testing"
import "core:time"

@(private = "package")
ns_endpoint :: proc(last: u8) -> net.Endpoint {
	return net.Endpoint{address = net.IP4_Address{192, 0, 2, last}, port = 53}
}

@(private = "package")
answer_a_bytes :: proc() -> [16]u8 {
	return [16]u8{
		0xc0, 0x0c, 0x00, 0x01, 0x00, 0x01,
		0x00, 0x00, 0x00, 0x3c, 0x00, 0x04,
		0x5d, 0xb8, 0xd8, 0x22,
	}
}

@(private = "package")
answer_aaaa_bytes :: proc() -> [28]u8 {
	return [28]u8{
		0xc0, 0x0c, 0x00, 0x1c, 0x00, 0x01,
		0x00, 0x00, 0x00, 0x3c, 0x00, 0x10,
		0x26, 0x06, 0x28, 0x00, 0x02, 0x20, 0x00, 0x01,
		0x02, 0x48, 0x18, 0x93, 0x25, 0xc8, 0x19, 0x46,
	}
}

@(private = "package")
build_reply_from_query :: proc(
	query_packet: []u8,
	rcode: Rcode,
	tc: bool,
	ancount: u16,
	answers: []u8,
	out: []u8,
) -> []u8 {
	tmp: [MAX_NAME_LEN]u8
	consumed, _, err := decode_name(query_packet, 12, tmp[:])
	if err != .None || consumed < 0 {
		return nil
	}
	qend := 12 + consumed + 4
	if qend + len(answers) > len(out) {
		return nil
	}
	for i in 0 ..< 12 {
		out[i] = 0
	}
	out[0] = query_packet[0]
	out[1] = query_packet[1]
	out[2] = 0x81
	if tc {
		out[2] |= 0x02
	}
	out[3] = 0x80 | u8(rcode)
	write_u16(out, 4, 1)
	write_u16(out, 6, ancount)
	copy(out[12:qend], query_packet[12:qend])
	if len(answers) > 0 {
		copy(out[qend:qend + len(answers)], answers)
	}
	return out[:qend + len(answers)]
}

@(private = "package")
query_name_is :: proc(packet: []u8, want: string) -> bool {
	m: Parsed_Message
	if parse_message(packet, &m) != .None {
		return false
	}
	return names_equal(message_question_name(&m), want)
}

@(test)
test_state_parallel_a_aaaa_replies :: proc(t: ^testing.T) {
	ns := [2]net.Endpoint{ns_endpoint(1), ns_endpoint(2)}
	conf := Config{nameservers = ns[:], ndots = 1, timeout = 2 * time.Second, attempts = 2}
	q: Query
	q = query_begin(&q, "example.com", FAMILY_BOTH, &conf)
	testing.expect_value(t, q.err, Error.None)
	defer _ = q

	packet_a: [MAX_QUERY_PACKET]u8
	packet_aaaa: [MAX_QUERY_PACKET]u8
	server, pkt, transport, deadline := query_next_send(&q)
	testing.expect_value(t, server, ns[0])
	testing.expect_value(t, transport, Transport.UDP)
	testing.expect(t, len(pkt) > 12 && deadline != {})
	na := copy(packet_a[:], pkt)
	server2, pkt2, transport2, deadline2 := query_next_send(&q)
	testing.expect_value(t, server2, ns[0])
	testing.expect_value(t, transport2, Transport.UDP)
	testing.expect(t, deadline2 != {})
	nb := copy(packet_aaaa[:], pkt2)
	ma: Parsed_Message
	testing.expect_value(t, parse_message(packet_a[:na], &ma), Error.None)
	mb: Parsed_Message
	testing.expect_value(t, parse_message(packet_aaaa[:nb], &mb), Error.None)
	testing.expect_value(t, ma.question_type, Record_Type.A)
	testing.expect_value(t, mb.question_type, Record_Type.AAAA)
	testing.expect(t, ma.header.id != mb.header.id)
	_, nilpkt, _, _ := query_next_send(&q)
	testing.expect_value(t, len(nilpkt), 0)

	a_ans := answer_a_bytes()
	reply_buf: [512]u8
	reply_a := build_reply_from_query(packet_a[:na], .No_Error, false, 1, a_ans[:], reply_buf[:])
	st1, _ := query_on_reply(&q, reply_a)
	testing.expect_value(t, st1, Status.Pending)

	aaaa_ans := answer_aaaa_bytes()
	reply_buf2: [512]u8
	reply_aaaa := build_reply_from_query(packet_aaaa[:nb], .No_Error, false, 1, aaaa_ans[:], reply_buf2[:])
	st2, ans := query_on_reply(&q, reply_aaaa)
	testing.expect_value(t, st2, Status.Answered)
	testing.expect_value(t, len(ans.records), 2)
	testing.expect_value(t, ans.records[0].address, net.Address(net.IP4_Address{93, 184, 216, 34}))
	testing.expect_value(t, ans.records[1].address, net.Address(net.IP6_Address{0x2606, 0x2800, 0x0220, 0x0001, 0x0248, 0x1893, 0x25c8, 0x1946}))
	testing.expect_value(t, ans.min_ttl, u32(60))
}

@(test)
test_state_timeout_failover_and_attempts :: proc(t: ^testing.T) {
	ns := [2]net.Endpoint{ns_endpoint(1), ns_endpoint(2)}
	conf := Config{nameservers = ns[:], timeout = time.Second, attempts = 2}
	q: Query
	q = query_begin(&q, "example.com", FAMILY_IP4, &conf)
	testing.expect_value(t, q.err, Error.None)
	packet: [MAX_QUERY_PACKET]u8
	server, pkt, _, _ := query_next_send(&q)
	testing.expect_value(t, server, ns[0])
	n := copy(packet[:], pkt)
	id := read_u16(packet[:n], 0)

	testing.expect_value(t, query_on_timeout(&q), Status.Pending)
	server2, pkt2, _, _ := query_next_send(&q)
	testing.expect_value(t, server2, ns[1])
	testing.expect_value(t, read_u16(pkt2, 0), id)

	testing.expect_value(t, query_on_timeout(&q), Status.Pending)
	server3, pkt3, _, _ := query_next_send(&q)
	testing.expect_value(t, server3, ns[0])
	testing.expect_value(t, read_u16(pkt3, 0), id)

	testing.expect_value(t, query_on_timeout(&q), Status.Pending)
	server4, pkt4, _, _ := query_next_send(&q)
	testing.expect_value(t, server4, ns[1])
	testing.expect_value(t, read_u16(pkt4, 0), id)

	testing.expect_value(t, query_on_timeout(&q), Status.Failed)
	testing.expect_value(t, query_error(&q), Error.Timed_Out)
	_, done_pkt, _, _ := query_next_send(&q)
	testing.expect_value(t, len(done_pkt), 0)
}

@(test)
test_state_server_rcode_failover :: proc(t: ^testing.T) {
	ns := [2]net.Endpoint{ns_endpoint(1), ns_endpoint(2)}
	conf := Config{nameservers = ns[:], timeout = time.Second, attempts = 1}
	q: Query
	_ = query_begin(&q, "example.com", FAMILY_IP4, &conf)
	packet: [MAX_QUERY_PACKET]u8
	server, pkt, _, _ := query_next_send(&q)
	testing.expect_value(t, server, ns[0])
	n := copy(packet[:], pkt)
	// Replace the recorded packet with one matching this query's ID and question.
	reply_buf: [512]u8
	sf_reply := build_reply_from_query(packet[:n], .Server_Failure, false, 0, nil, reply_buf[:])
	st, _ := query_on_reply(&q, sf_reply)
	testing.expect_value(t, st, Status.Pending)
	server2, pkt2, _, _ := query_next_send(&q)
	testing.expect_value(t, server2, ns[1])
	_ = pkt2
	a_ans := answer_a_bytes()
	reply_buf2: [512]u8
	ok_reply := build_reply_from_query(packet[:n], .No_Error, false, 1, a_ans[:], reply_buf2[:])
	st2, ans := query_on_reply(&q, ok_reply)
	testing.expect_value(t, st2, Status.Answered)
	testing.expect_value(t, len(ans.records), 1)
}

@(test)
test_state_tcp_fallback_on_truncated :: proc(t: ^testing.T) {
	ns := [2]net.Endpoint{ns_endpoint(1), ns_endpoint(2)}
	conf := Config{nameservers = ns[:], timeout = time.Second, attempts = 1}
	q: Query
	_ = query_begin(&q, "example.com", FAMILY_IP4, &conf)
	packet: [MAX_QUERY_PACKET]u8
	server, pkt, transport, _ := query_next_send(&q)
	testing.expect_value(t, server, ns[0])
	testing.expect_value(t, transport, Transport.UDP)
	n := copy(packet[:], pkt)
	reply_buf: [512]u8
	tc_reply := build_reply_from_query(packet[:n], .No_Error, true, 0, nil, reply_buf[:])
	st, _ := query_on_reply(&q, tc_reply)
	testing.expect_value(t, st, Status.Pending)
	server_tcp, pkt_tcp, transport_tcp, _ := query_next_send(&q)
	testing.expect_value(t, server_tcp, ns[0])
	testing.expect_value(t, transport_tcp, Transport.TCP)
	testing.expect_value(t, read_u16(pkt_tcp, 0), read_u16(packet[:n], 0))
	// A truncated TCP answer fails over to the next server over UDP.
	reply_buf2: [512]u8
	tc_tcp := build_reply_from_query(packet[:n], .No_Error, true, 0, nil, reply_buf2[:])
	st2, _ := query_on_reply(&q, tc_tcp)
	testing.expect_value(t, st2, Status.Pending)
	server_next, _, transport_next, _ := query_next_send(&q)
	testing.expect_value(t, server_next, ns[1])
	testing.expect_value(t, transport_next, Transport.UDP)
}

@(test)
test_state_search_list_and_ndots :: proc(t: ^testing.T) {
	search := [2]string{"corp.example", "example.com"}
	ns := [1]net.Endpoint{ns_endpoint(1)}
	conf := Config{nameservers = ns[:], search = search[:], ndots = 1, timeout = time.Second, attempts = 1}

	q: Query
	_ = query_begin(&q, "host", FAMILY_IP4, &conf)
	packet: [MAX_QUERY_PACKET]u8
	_, pkt, _, _ := query_next_send(&q)
	n := copy(packet[:], pkt)
	testing.expect(t, query_name_is(packet[:n], "host.corp.example"))
	reply_buf: [512]u8
	nx := build_reply_from_query(packet[:n], .Name_Error, false, 0, nil, reply_buf[:])
	st_nx, _ := query_on_reply(&q, nx)
	testing.expect_value(t, st_nx, Status.Pending)
	_, pkt2, _, _ := query_next_send(&q)
	n2 := copy(packet[:], pkt2)
	testing.expect(t, query_name_is(packet[:n2], "host.example.com"))
	reply_buf2: [512]u8
	nx2 := build_reply_from_query(packet[:n2], .Name_Error, false, 0, nil, reply_buf2[:])
	st_nx2, _ := query_on_reply(&q, nx2)
	testing.expect_value(t, st_nx2, Status.Pending)
	_, pkt3, _, _ := query_next_send(&q)
	n3 := copy(packet[:], pkt3)
	testing.expect(t, query_name_is(packet[:n3], "host"))
	reply_buf3: [512]u8
	nx3 := build_reply_from_query(packet[:n3], .Name_Error, false, 0, nil, reply_buf3[:])
	st_nx3, _ := query_on_reply(&q, nx3)
	testing.expect_value(t, st_nx3, Status.NotFound)
	testing.expect_value(t, query_error(&q), Error.Host_Not_Found)

	// Enough dots for ndots: the absolute name is tried first.
	q2: Query
	_ = query_begin(&q2, "a.b.example", FAMILY_IP4, &conf)
	_, p2, _, _ := query_next_send(&q2)
	n4 := copy(packet[:], p2)
	testing.expect(t, query_name_is(packet[:n4], "a.b.example"))
	reply_buf4: [512]u8
	nx4 := build_reply_from_query(packet[:n4], .Name_Error, false, 0, nil, reply_buf4[:])
	st_nx4, _ := query_on_reply(&q2, nx4)
	testing.expect_value(t, st_nx4, Status.Pending)
	_, p3, _, _ := query_next_send(&q2)
	n5 := copy(packet[:], p3)
	testing.expect(t, query_name_is(packet[:n5], "a.b.example.corp.example"))

	// A trailing dot forces a single absolute candidate.
	q3: Query
	_ = query_begin(&q3, "host.", FAMILY_IP4, &conf)
	_, p4, _, _ := query_next_send(&q3)
	n6 := copy(packet[:], p4)
	testing.expect(t, query_name_is(packet[:n6], "host"))
	reply_buf5: [512]u8
	nx5 := build_reply_from_query(packet[:n6], .Name_Error, false, 0, nil, reply_buf5[:])
	st_nx5, _ := query_on_reply(&q3, nx5)
	testing.expect_value(t, st_nx5, Status.NotFound)
}

@(test)
test_state_a_nodata_aaaa_success :: proc(t: ^testing.T) {
	ns := [1]net.Endpoint{ns_endpoint(1)}
	conf := Config{nameservers = ns[:], timeout = time.Second, attempts = 1}
	q: Query
	_ = query_begin(&q, "example.com", FAMILY_BOTH, &conf)
	packet_a: [MAX_QUERY_PACKET]u8
	packet_aaaa: [MAX_QUERY_PACKET]u8
	_, p1, _, _ := query_next_send(&q)
	na := copy(packet_a[:], p1)
	_, p2, _, _ := query_next_send(&q)
	nb := copy(packet_aaaa[:], p2)
	reply_buf: [512]u8
	nodata := build_reply_from_query(packet_a[:na], .No_Error, false, 0, nil, reply_buf[:])
	st1, _ := query_on_reply(&q, nodata)
	testing.expect_value(t, st1, Status.Pending)
	aaaa_ans := answer_aaaa_bytes()
	reply_buf2: [512]u8
	reply_aaaa := build_reply_from_query(packet_aaaa[:nb], .No_Error, false, 1, aaaa_ans[:], reply_buf2[:])
	st2, ans := query_on_reply(&q, reply_aaaa)
	testing.expect_value(t, st2, Status.Answered)
	testing.expect_value(t, len(ans.records), 1)
}

@(test)
test_state_cname_chain_answer :: proc(t: ^testing.T) {
	ns := [1]net.Endpoint{ns_endpoint(1)}
	conf := Config{nameservers = ns[:], timeout = time.Second, attempts = 1}
	q: Query
	_ = query_begin(&q, "www.example.com", FAMILY_IP4, &conf)
	packet: [MAX_QUERY_PACKET]u8
	_, pkt, _, _ := query_next_send(&q)
	n := copy(packet[:], pkt)
	recorded := response_cname_packet()
	reply_buf: [512]u8
	reply := build_reply_from_query(packet[:n], .No_Error, false, 3, recorded[33:82], reply_buf[:])
	st, ans := query_on_reply(&q, reply)
	testing.expect_value(t, st, Status.Answered)
	testing.expect_value(t, len(ans.records), 1)
	testing.expect_value(t, ans.records[0].address, net.Address(net.IP4_Address{93, 184, 216, 34}))
	testing.expect_value(t, ans.records[0].ttl, u32(60))
}

@(test)
test_state_ignores_mismatched_reply :: proc(t: ^testing.T) {
	ns := [1]net.Endpoint{ns_endpoint(1)}
	conf := Config{nameservers = ns[:], timeout = time.Second, attempts = 1}
	q: Query
	_ = query_begin(&q, "example.com", FAMILY_IP4, &conf)
	packet: [MAX_QUERY_PACKET]u8
	_, pkt, _, _ := query_next_send(&q)
	n := copy(packet[:], pkt)
	a_ans := answer_a_bytes()
	reply_buf: [512]u8
	bad_id := build_reply_from_query(packet[:n], .No_Error, false, 1, a_ans[:], reply_buf[:])
	bad_id[1] ~= 0x55
	_, ans0 := query_on_reply(&q, bad_id)
	testing.expect_value(t, len(ans0.records), 0)
	// Mismatched question name.
	fake_query: [MAX_QUERY_PACKET]u8
	fake_pkt, _ := encode_query(fake_query[:], read_u16(packet[:n], 0), "other.com", .A)
	reply_buf2: [512]u8
	bad_q := build_reply_from_query(fake_pkt, .No_Error, false, 1, a_ans[:], reply_buf2[:])
	_, ans1 := query_on_reply(&q, bad_q)
	testing.expect_value(t, len(ans1.records), 0)
	reply_buf3: [512]u8
	good := build_reply_from_query(packet[:n], .No_Error, false, 1, a_ans[:], reply_buf3[:])
	st, ans2 := query_on_reply(&q, good)
	testing.expect_value(t, st, Status.Answered)
	testing.expect_value(t, len(ans2.records), 1)
}

@(test)
test_query_begin_errors :: proc(t: ^testing.T) {
	empty: Config
	q: Query
	_ = query_begin(&q, "example.com", FAMILY_BOTH, &empty)
	testing.expect_value(t, q.status, Status.Failed)
	testing.expect_value(t, q.err, Error.No_Nameservers)

	ns := [1]net.Endpoint{ns_endpoint(1)}
	conf := Config{nameservers = ns[:]}
	_ = query_begin(&q, "", FAMILY_BOTH, &conf)
	testing.expect_value(t, q.err, Error.Invalid_Name)
	_ = query_begin(&q, "example.com", {}, &conf)
	testing.expect_value(t, q.err, Error.Invalid_Config)
}
