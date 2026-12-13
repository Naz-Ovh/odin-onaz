package dht

import "core:testing"
import bencode "onaz:bittorrent/bencode"

@(test)
test_bep42_ip_field_decodes :: proc(t: ^testing.T) {
	buf := make_buf()
	defer delete(buf)
	id_bytes := make([]u8, 20, context.allocator)
	defer delete(id_bytes)
	for i in 0 ..< 20 { id_bytes[i] = 7 }
	recipient := make_address(203, 0, 113, 7, 6881)
	compact := compact_address(recipient)
	r_entries: [1]bencode.Dict_Entry
	r_entries[0] = bencode.Dict_Entry{key = bytes_of("id"), value = id_bytes}
	outer: [4]bencode.Dict_Entry
	outer[0] = bencode.Dict_Entry{key = bytes_of("r"), value = bencode.Dict{entries = r_entries[:]}}
	outer[1] = bencode.Dict_Entry{key = bytes_of("t"), value = bytes_of("aa")}
	outer[2] = bencode.Dict_Entry{key = bytes_of("y"), value = bytes_of("r")}
	outer[3] = bencode.Dict_Entry{key = bytes_of("ip"), value = compact[:]}
	err := bencode.encode_into(&buf, bencode.Dict{entries = outer[:]}, context.allocator)
	if !testing.expect(t, err.kind == .None, "build failed") { return }
	msg, ok := decode_message(buf[:])
	if testing.expect(t, ok, "decode failed") {
		defer message_destroy(&msg)
		testing.expect(t, msg.has_ip, "ip field missing")
		testing.expect_value(t, msg.ip, recipient)
	}
}
@(test)
test_krpc44_put_get_round_trip :: proc(t: ^testing.T) {
	buf := make_buf()
	defer delete(buf)
	id := node_filled(5)
	seed := bep44_seed_bytes(t)
	defer delete(seed)
	value := bytes_of("12:Hello World!")
	pubkey, _ := mutable_item_pubkey(seed)
	sig, _ := mutable_item_sign(seed, nil, 3, value)
	token := bytes_of("toktok")
	query := put_item_query_mutable(value, token, pubkey, nil, 3, sig, 2, true)
	if !testing.expect(t, encode_query_any(&buf, []u8{9, 9}, id, query), "encode put failed") { return }
	msg, ok := decode_message(buf[:])
	if testing.expect(t, ok, "decode put failed") {
		defer message_destroy(&msg)
		testing.expect_value(t, msg.query.kind, Query_Kind.Put_Item)
		testing.expect(t, slice_bytes_equal(msg.query.value, value), "put value mismatch")
		testing.expect_value(t, msg.query.pubkey, pubkey)
		testing.expect_value(t, msg.query.seq, i64(3))
		testing.expect_value(t, msg.query.cas, i64(2))
		testing.expect(t, msg.query.has_cas && msg.query.has_pubkey && msg.query.has_sig, "put flags missing")
	}
	for end in 0 ..< len(buf) {
		_, trunc_ok := decode_message(buf[:end])
		testing.expect(t, !trunc_ok, "truncated put decoded")
	}
	target := node_filled(8)
	get_q := get_item_query_seq(target, 5)
	if !testing.expect(t, encode_query_any(&buf, []u8{1}, id, get_q), "encode get failed") { return }
	msg2, ok2 := decode_message(buf[:])
	if testing.expect(t, ok2, "decode get failed") {
		defer message_destroy(&msg2)
		testing.expect_value(t, msg2.query.kind, Query_Kind.Get_Item)
		testing.expect_value(t, msg2.query.target, target)
		testing.expect_value(t, msg2.query.seq, i64(5))
	}
}

build_query_packet :: proc(buf: ^[dynamic]u8, qname: string, args: []bencode.Dict_Entry) -> bool {
	outer: [3]bencode.Dict_Entry
	outer[0] = bencode.Dict_Entry{key = bytes_of("a"), value = bencode.Dict{entries = args}}
	outer[1] = bencode.Dict_Entry{key = bytes_of("q"), value = bytes_of(qname)}
	outer[2] = bencode.Dict_Entry{key = bytes_of("t"), value = bytes_of("aa")}
	clear(buf)
	err := bencode.encode_into(buf, bencode.Dict{entries = outer[:]}, context.allocator)
	return err.kind == .None
}

@(test)
test_krpc44_malformed_packets_rejected :: proc(t: ^testing.T) {
	buf := make_buf()
	defer delete(buf)
	id_bytes := make([]u8, 20, context.allocator)
	defer delete(id_bytes)
	for i in 0 ..< 20 { id_bytes[i] = 1 }
	short_target := make([]u8, 19, context.allocator)
	defer delete(short_target)
	args1: [2]bencode.Dict_Entry
	args1[0] = bencode.Dict_Entry{key = bytes_of("id"), value = id_bytes}
	args1[1] = bencode.Dict_Entry{key = bytes_of("target"), value = short_target}
	testing.expect(t, build_query_packet(&buf, "get", args1[:]), "build get failed")
	_, ok1 := decode_message(buf[:])
	testing.expect(t, !ok1, "short target get decoded")
	short_k := make([]u8, 31, context.allocator)
	defer delete(short_k)
	sig63 := make([]u8, 63, context.allocator)
	defer delete(sig63)
	args2: [6]bencode.Dict_Entry
	args2[0] = bencode.Dict_Entry{key = bytes_of("id"), value = id_bytes}
	args2[1] = bencode.Dict_Entry{key = bytes_of("token"), value = bytes_of("tok")}
	args2[2] = bencode.Dict_Entry{key = bytes_of("v"), value = bytes_of("i1e")}
	args2[3] = bencode.Dict_Entry{key = bytes_of("k"), value = short_k}
	args2[4] = bencode.Dict_Entry{key = bytes_of("seq"), value = i64(1)}
	args2[5] = bencode.Dict_Entry{key = bytes_of("sig"), value = sig63}
	testing.expect(t, build_query_packet(&buf, "put", args2[:]), "build put failed")
	_, ok2 := decode_message(buf[:])
	testing.expect(t, !ok2, "31-byte k put decoded")
	args3: [2]bencode.Dict_Entry
	args3[0] = bencode.Dict_Entry{key = bytes_of("id"), value = id_bytes}
	args3[1] = bencode.Dict_Entry{key = bytes_of("token"), value = bytes_of("tok")}
	testing.expect(t, build_query_packet(&buf, "put", args3[:]), "build put2 failed")
	_, ok3 := decode_message(buf[:])
	testing.expect(t, !ok3, "valueless put decoded")
	bad_samples := make([]u8, 21, context.allocator)
	defer delete(bad_samples)
	testing.expect(t, build_response_packet(&buf, "samples", bad_samples), "build sample failed")
	_, ok4 := decode_message(buf[:])
	testing.expect(t, !ok4, "21-byte samples decoded")
	for i in 0 ..< len(buf) {
		_ = i
	}
}

@(test)
test_krpc44_sample_response_round_trip :: proc(t: ^testing.T) {
	buf := make_buf()
	defer delete(buf)
	id := node_filled(6)
	samples := make([]u8, 40, context.allocator)
	defer delete(samples)
	for i in 0 ..< 40 { samples[i] = u8(i) }
	extra := Response_Extra{interval = 900, has_interval = true, num = 77, has_num = true, samples = samples, has_samples = true}
	ok_enc := encode_response_full(&buf, []u8{3, 3}, id, nil, nil, nil, nil, nil, false, false, false, false, extra, nil)
	if !testing.expect(t, ok_enc, "encode sample response failed") { return }
	msg, ok := decode_message(buf[:])
	if testing.expect(t, ok, "decode sample response failed") {
		defer message_destroy(&msg)
		testing.expect(t, msg.response.has_samples, "samples missing")
		testing.expect(t, slice_bytes_equal(msg.response.samples, samples), "samples mismatch")
		testing.expect_value(t, msg.response.num, i64(77))
		testing.expect_value(t, msg.response.interval, i64(900))
	}
}
