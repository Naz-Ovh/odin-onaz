package dns

import "core:net"
import "core:testing"

// Static captured-style response packets (header + question + answer) used by
// the offline codec tests. They follow real wire layouts including compression.
@(private = "package")
response_a_packet :: proc() -> [45]u8 {
	return [45]u8{
		0xab, 0xcd, 0x81, 0x80, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00,
		0x07, 'e', 'x', 'a', 'm', 'p', 'l', 'e',
		0x03, 'c', 'o', 'm', 0x00,
		0x00, 0x01, 0x00, 0x01,
		0xc0, 0x0c, // owner: pointer to question name at 12
		0x00, 0x01, 0x00, 0x01, 0x00, 0x00, 0x01, 0x2c, 0x00, 0x04,
		0x5d, 0xb8, 0xd8, 0x22, // 93.184.216.34
	}
}

@(private = "package")
response_aaaa_packet :: proc() -> [57]u8 {
	return [57]u8{
		0xab, 0xce, 0x81, 0x80, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00,
		0x07, 'e', 'x', 'a', 'm', 'p', 'l', 'e',
		0x03, 'c', 'o', 'm', 0x00,
		0x00, 0x1c, 0x00, 0x01,
		0xc0, 0x0c,
		0x00, 0x1c, 0x00, 0x01, 0x00, 0x00, 0x01, 0x2c, 0x00, 0x10,
		0x26, 0x06, 0x28, 0x00, 0x02, 0x20, 0x00, 0x01,
		0x02, 0x48, 0x18, 0x93, 0x25, 0xc8, 0x19, 0x46,
	}
}

@(private = "package")
response_cname_packet :: proc() -> [82]u8 {
	return [82]u8{
		0xab, 0xcf, 0x81, 0x80, 0x00, 0x01, 0x00, 0x03, 0x00, 0x00, 0x00, 0x00,
		0x03, 'w', 'w', 'w', 0x07, 'e', 'x', 'a', 'm', 'p', 'l', 'e',
		0x03, 'c', 'o', 'm', 0x00,
		0x00, 0x01, 0x00, 0x01,
		// www.example.com CNAME edge.example.com (edge label + pointer to example.com)
		0xc0, 0x0c, 0x00, 0x05, 0x00, 0x01, 0x00, 0x00, 0x00, 0x64, 0x00, 0x07,
		0x04, 'e', 'd', 'g', 'e', 0xc0, 0x10,
		// edge.example.com CNAME example.com
		0xc0, 0x2d, 0x00, 0x05, 0x00, 0x01, 0x00, 0x00, 0x00, 0x64, 0x00, 0x02,
		0xc0, 0x10,
		// example.com A 93.184.216.34
		0xc0, 0x10, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00, 0x00, 0x3c, 0x00, 0x04,
		0x5d, 0xb8, 0xd8, 0x22,
	}
}

@(private = "package")
response_nxdomain_packet :: proc() -> [29]u8 {
	return [29]u8{
		0xab, 0xd0, 0x81, 0x83, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
		0x07, 'e', 'x', 'a', 'm', 'p', 'l', 'e',
		0x03, 'c', 'o', 'm', 0x00,
		0x00, 0x01, 0x00, 0x01,
	}
}

@(private = "package")
response_servfail_packet :: proc() -> [29]u8 {
	return [29]u8{
		0xab, 0xd1, 0x81, 0x82, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
		0x07, 'e', 'x', 'a', 'm', 'p', 'l', 'e',
		0x03, 'c', 'o', 'm', 0x00,
		0x00, 0x01, 0x00, 0x01,
	}
}

@(test)
test_build_query_edns_and_parse_header :: proc(t: ^testing.T) {
	buf: [MAX_QUERY_PACKET]u8
	packet, err := encode_query(buf[:], 0x1234, "www.example.com", .A)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, len(packet), 44)
	h, herr := parse_header(packet)
	testing.expect_value(t, herr, Error.None)
	testing.expect_value(t, h.id, u16(0x1234))
	testing.expect(t, !h.is_response && h.recursion_desired)
	testing.expect_value(t, h.question_count, u16(1))
	testing.expect_value(t, h.additional_count, u16(1))
	testing.expect_value(t, read_u16(packet, 12 + 17 + 4 + 3), u16(EDNS0_UDP_SIZE))
	m: Parsed_Message
	perr := parse_message(packet, &m)
	testing.expect_value(t, perr, Error.None)
	testing.expect(t, !response_matches_raw(packet, h, 0x1234, "www.example.com", .A))
	testing.expect_value(t, message_question_name(&m), "www.example.com")

	alloc_packet, id, berr := build_query("example.com", .AAAA)
	testing.expect_value(t, berr, Error.None)
	testing.expect(t, len(alloc_packet) > 12)
	ph, pherr := parse_header(alloc_packet)
	testing.expect_value(t, pherr, Error.None)
	testing.expect_value(t, ph.id, id)
	testing.expect_value(t, ph.additional_count, u16(1))
	delete(alloc_packet)
}

@(test)
test_parse_recorded_a_and_aaaa :: proc(t: ^testing.T) {
	pa := response_a_packet()
	packet := pa[:]
	msg: Parsed_Message
	testing.expect_value(t, parse_message(packet, &msg), Error.None)
	h, _ := parse_header(packet)
	testing.expect(t, response_matches(&msg, h.id, "example.com", .A))
	testing.expect_value(t, msg.answer_count, 1)
	rec := msg.answers[0]
	testing.expect_value(t, rec.rtype, Record_Type.A)
	testing.expect_value(t, rec.ttl, u32(300))
	testing.expect_value(t, rec.address, net.Address(net.IP4_Address{93, 184, 216, 34}))
	testing.expect_value(t, message_record_name(&msg, 0), "example.com")

	aaa := response_aaaa_packet()
	aaaa := aaa[:]
	msg2: Parsed_Message
	testing.expect_value(t, parse_message(aaaa, &msg2), Error.None)
	ah, _ := parse_header(aaaa)
	testing.expect(t, response_matches(&msg2, ah.id, "example.com", .AAAA))
	testing.expect_value(t, msg2.answer_count, 1)
	testing.expect_value(t, msg2.answers[0].rtype, Record_Type.AAAA)
	addr6 := msg2.answers[0].address.(net.IP6_Address)
	testing.expect_value(t, addr6[0], u16be(0x2606))
	testing.expect_value(t, addr6[1], u16be(0x2800))
	testing.expect_value(t, addr6[7], u16be(0x1946))
}

@(test)
test_parse_cname_chain_and_compression :: proc(t: ^testing.T) {
	pc := response_cname_packet()
	packet := pc[:]
	msg: Parsed_Message
	testing.expect_value(t, parse_message(packet, &msg), Error.None)
	testing.expect_value(t, msg.answer_count, 3)
	testing.expect_value(t, msg.answers[0].rtype, Record_Type.CNAME)
	testing.expect_value(t, message_record_target(&msg, 0), "edge.example.com")
	testing.expect_value(t, message_record_name(&msg, 0), "www.example.com")
	testing.expect_value(t, message_record_target(&msg, 1), "example.com")
	testing.expect_value(t, message_record_name(&msg, 1), "edge.example.com")
	testing.expect_value(t, msg.answers[2].rtype, Record_Type.A)
	testing.expect_value(t, msg.answers[2].ttl, u32(60))
	testing.expect_value(t, message_record_name(&msg, 2), "example.com")
}

@(test)
test_parse_rcodes_and_truncated_flag :: proc(t: ^testing.T) {
	nxa := response_nxdomain_packet()
	nx := nxa[:]
	mn: Parsed_Message
	testing.expect_value(t, parse_message(nx, &mn), Error.None)
	testing.expect_value(t, mn.header.rcode, Rcode.Name_Error)

	sfa := response_servfail_packet()
	sf := sfa[:]
	ms: Parsed_Message
	testing.expect_value(t, parse_message(sf, &ms), Error.None)
	testing.expect_value(t, ms.header.rcode, Rcode.Server_Failure)

	tca := response_a_packet()
	tc := tca[:]
	tc[2] = 0x83 // QR + TC + RD
	tc[3] = 0x80
	mt: Parsed_Message
	testing.expect_value(t, parse_message(tc, &mt), Error.None)
	testing.expect(t, mt.header.truncated)
}

@(test)
test_name_decode_rejects_loops_and_bounds :: proc(t: ^testing.T) {
	// Self-referential compression pointer at the question offset.
	loop := []u8{
		0, 0, 0x81, 0x80, 0, 1, 0, 0, 0, 0, 0, 0,
		0xc0, 0x0c, 0, 1, 0, 1,
	}
	out: [MAX_NAME_LEN]u8
	_, _, lerr := decode_name(loop, 12, out[:])
	testing.expect_value(t, lerr, Error.Compression_Loop)
	m: Parsed_Message
	testing.expect_value(t, parse_message(loop, &m), Error.Compression_Loop)

	// Mutual two-node pointer loop (12 -> 14 -> 12).
	mutual := []u8{
		0, 0, 0x81, 0x80, 0, 1, 0, 0, 0, 0, 0, 0,
		0xc0, 0x0e, 0xc0, 0x0c,
	}
	_, _, merr := decode_name(mutual, 12, out[:])
	testing.expect_value(t, merr, Error.Compression_Loop)

	// Pointer past end of packet.
	oob := []u8{
		0, 0, 0x81, 0x80, 0, 1, 0, 0, 0, 0, 0, 0,
		0xc0, 0xff,
	}
	_, _, oerr := decode_name(oob, 12, out[:])
	testing.expect_value(t, oerr, Error.Compression_Bounds)

	// Label claiming 63 bytes with no payload.
	short_label := []u8{
		0, 0, 0x81, 0x80, 0, 1, 0, 0, 0, 0, 0, 0,
		0x3f, 'a', 'b',
	}
	_, _, serr := decode_name(short_label, 12, out[:])
	testing.expect_value(t, serr, Error.Truncated)

	// Reserved label bits (01xxxxxx).
	bad_label := []u8{
		0, 0, 0x81, 0x80, 0, 1, 0, 0, 0, 0, 0, 0,
		0x40, 0, 0, 1, 0, 1,
	}
	_, _, berr := decode_name(bad_label, 12, out[:])
	testing.expect_value(t, berr, Error.Bad_Label)
}

@(test)
test_parse_rejects_out_of_bounds_lengths :: proc(t: ^testing.T) {
	// RDATA length claims four bytes but the packet ends early.
	truncated_arr := response_a_packet()
	truncated := truncated_arr[:]
	trunc := truncated[:len(truncated) - 1]
	m: Parsed_Message
	testing.expect_value(t, parse_message(trunc, &m), Error.Truncated)

	// Answer count larger than actual records.
	count_bad_arr := response_nxdomain_packet()
	count_bad := count_bad_arr[:]
	count_bad[7] = 5
	testing.expect_value(t, parse_message(count_bad, &m), Error.Truncated)

	// Header shorter than 12 bytes.
	_, herr := parse_header(count_bad[:5])
	testing.expect_value(t, herr, Error.Truncated)

	// A record with wrong RDLENGTH.
	bad_a_arr := response_a_packet()
	bad_a := bad_a_arr[:]
	bad_a[40] = 3
	testing.expect_value(t, parse_message(bad_a, &m), Error.Bad_Record)

	// Question name does not fit into a too-small destination.
	small: [4]u8
	src_arr := response_a_packet()
	_, _, derr := decode_name(src_arr[:], 12, small[:])
	testing.expect_value(t, derr, Error.Buffer_Too_Small)
}

@(test)
test_response_matching_checks_id_and_question :: proc(t: ^testing.T) {
	mpa := response_a_packet()
	packet := mpa[:]
	m: Parsed_Message
	testing.expect_value(t, parse_message(packet, &m), Error.None)
	h, _ := parse_header(packet)
	testing.expect(t, response_matches(&m, h.id, "EXAMPLE.COM", .A))
	testing.expect(t, !response_matches(&m, h.id + 1, "example.com", .A))
	testing.expect(t, !response_matches(&m, h.id, "other.com", .A))
	testing.expect(t, !response_matches(&m, h.id, "example.com", .AAAA))
	testing.expect(t, !response_matches_raw(packet, h, h.id, "other.com", .A))
}

@(test)
test_encode_name_validation :: proc(t: ^testing.T) {
	buf: [MAX_QUERY_PACKET]u8
	_, e1 := encode_query(buf[:], 1, "a..b", .A)
	testing.expect_value(t, e1, Error.Invalid_Name)
	long_label := "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.com"
	_, e2 := encode_query(buf[:], 1, long_label, .A)
	testing.expect_value(t, e2, Error.Label_Too_Long)
	root, rerr := encode_query(buf[:], 1, ".", .A)
	testing.expect_value(t, rerr, Error.None)
	testing.expect(t, len(root) > 12)
}
