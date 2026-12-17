package dht

import "core:testing"
import bencode "onaz:bittorrent/bencode"

make_buf :: proc() -> [dynamic]u8 {
	return make([dynamic]u8, 0, context.allocator)
}

@(test)
test_all_queries_round_trip :: proc(t: ^testing.T) {
	id := Node_Id{0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff}
	hash := Node_Id{}
	token_arr := [7]u8{0, 0xff, 't', 'o', 'k', 'e', 'n'}
	queries := [5]Query{
		ping_query(),
		find_node_query(hash),
		get_peers_query(hash),
		announce_peer_query(hash, 6881, false, token_arr[:]),
		announce_peer_query(hash, 0, true, token_arr[:]),
	}
	buf := make_buf()
	defer delete(buf)
	for expected in queries {
		testing.expect(t, encode_query(&buf, []u8{0, 0xff}, id, expected), "encode failed")
		msg, ok := decode_message(buf[:])
		if !testing.expect(t, ok, "decode failed") {
			continue
		}
		testing.expect(t, msg.kind == .Query_Message, "not a query")
		testing.expect(t, slice_equal(msg.tx, []u8{0, 0xff}), "tx mismatch")
		testing.expect_value(t, msg.sender, id)
		testing.expect_value(t, msg.query.kind, expected.kind)
		testing.expect_value(t, msg.query.target, expected.target)
		testing.expect_value(t, msg.query.hash, expected.hash)
		testing.expect_value(t, msg.query.port, expected.port)
		testing.expect_value(t, msg.query.implied_port, expected.implied_port)
		if expected.kind == .Announce_Peer {
			testing.expect(t, slice_equal(msg.query.token, token_arr[:]), "token mismatch")
		}
		testing.expect(t, !msg.read_only, "read_only set")
		message_destroy(&msg)
		for end in 0 ..< len(buf) {
			_, trunc_ok := decode_message(buf[:end])
			testing.expect(t, !trunc_ok, "truncated packet decoded")
		}
	}
}

slice_equal :: proc(a, b: []u8) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

@(test)
test_bep_ping_fixture_and_unknown :: proc(t: ^testing.T) {
	packet := bytes_of("d1:ad2:id20:abcdefghij0123456789e1:q4:ping1:t2:aa1:y1:qe")
	msg, ok := decode_message(packet)
	if testing.expect(t, ok, "fixture decode failed") {
		testing.expect_value(t, msg.query.kind, Query_Kind.Ping)
		testing.expect(t, slice_equal(msg.tx, []u8{'a', 'a'}), "tx mismatch")
		message_destroy(&msg)
	}
	packet2 := bytes_of("d1:ad2:id20:abcdefghij0123456789e1:q4:xxxx1:t2:aa1:y1:qe")
	msg2, ok2 := decode_message(packet2)
	if testing.expect(t, ok2, "unknown decode failed") {
		testing.expect_value(t, msg2.query.kind, Query_Kind.Unknown)
		message_destroy(&msg2)
	}
}

@(test)
test_response_compact_nodes_peers_and_error :: proc(t: ^testing.T) {
	contact_id: Node_Id
	for i in 0 ..< 20 {
		contact_id[i] = 7
	}
	contact := Contact{id = contact_id, addr = make_address(192, 0, 2, 4, 6000)}
	sender: Node_Id
	for i in 0 ..< 20 {
		sender[i] = 8
	}
	buf := make_buf()
	defer delete(buf)
	testing.expect(t, encode_response(&buf, []u8{'a', 'b'}, sender, []Contact{contact}, nil, []u8{'o', 'p', 'a', 'q', 'u', 'e'}, true), "encode response failed")
	msg, ok := decode_message(buf[:])
	if testing.expect(t, ok, "decode response failed") {
		testing.expect_value(t, len(msg.response.nodes), 1)
		if len(msg.response.nodes) == 1 {
			testing.expect_value(t, msg.response.nodes[0], contact)
		}
		testing.expect(t, slice_equal(msg.response.token, []u8{'o', 'p', 'a', 'q', 'u', 'e'}), "token mismatch")
		message_destroy(&msg)
	}
	testing.expect(t, encode_response(&buf, []u8{'a', 'b'}, sender, nil, []Address{contact.addr}, []u8{'t', 'o', 'k', 'e', 'n'}, true), "encode peers failed")
	msg2, ok2 := decode_message(buf[:])
	if testing.expect(t, ok2, "decode peers failed") {
		testing.expect_value(t, len(msg2.response.peers), 1)
		if len(msg2.response.peers) == 1 {
			testing.expect_value(t, msg2.response.peers[0], contact.addr)
		}
		message_destroy(&msg2)
	}
	testing.expect(t, encode_error(&buf, []u8{'a', 'b'}, 203, "Invalid token"), "encode error failed")
	msg3, ok3 := decode_message(buf[:])
	if testing.expect(t, ok3, "decode error failed") {
		testing.expect_value(t, msg3.kind, Message_Kind.Error_Message)
		testing.expect_value(t, msg3.error_code, i64(203))
		message_destroy(&msg3)
	}
}

// build_response_packet wraps raw `r` entries in a KRPC response packet.
build_response_packet :: proc(buf: ^[dynamic]u8, key: string, value: bencode.Value) -> bool {
	id_bytes := make([]u8, 20, context.temp_allocator)
	for i in 0 ..< 20 {
		id_bytes[i] = 1
	}
	r_entries: [2]bencode.Dict_Entry
	r_entries[0] = bencode.Dict_Entry{key = bytes_of("id"), value = id_bytes}
	r_entries[1] = bencode.Dict_Entry{key = bytes_of(key), value = value}
	outer: [3]bencode.Dict_Entry
	outer[0] = bencode.Dict_Entry{key = bytes_of("r"), value = bencode.Dict{entries = r_entries[:]}}
	outer[1] = bencode.Dict_Entry{key = bytes_of("t"), value = bytes_of("aa")}
	outer[2] = bencode.Dict_Entry{key = bytes_of("y"), value = bytes_of("r")}
	clear(buf)
	err := bencode.encode_into(buf, bencode.Dict{entries = outer[:]}, context.allocator)
	return err.kind == .None
}

@(test)
test_malformed_bounds_never_panic :: proc(t: ^testing.T) {
	buf := make_buf()
	defer delete(buf)
	raw_cases := [][]u8{[]u8{'x'}, bytes_of("12345")}
	for raw in raw_cases {
		testing.expect(t, build_response_packet(&buf, "nodes", raw), "build failed")
		_, ok := decode_message(buf[:])
		testing.expect(t, !ok, "bad nodes length decoded")
	}
	zero26 := make([]u8, 26, context.temp_allocator)
	testing.expect(t, build_response_packet(&buf, "nodes", zero26), "build failed")
	msg, ok := decode_message(buf[:])
	if testing.expect(t, ok, "26 zero bytes should decode (invalid addr skipped)") {
		testing.expect_value(t, len(msg.response.nodes), 0)
		message_destroy(&msg)
	}
	oversize := make([]u8, MAX_PACKET + 1, context.allocator)
	defer delete(oversize)
	for i in 0 ..< len(oversize) {
		oversize[i] = 'l'
	}
	_, over_ok := decode_message(oversize[:])
	testing.expect(t, !over_ok, "oversize packet decoded")
	deep: [130]u8
	for i in 0 ..< 65 {
		deep[i] = 'l'
		deep[65 + i] = 'e'
	}
	_, deep_ok := decode_message(deep[:])
	testing.expect(t, !deep_ok, "deep nesting decoded")
	_, type_ok := decode_message(bytes_of("d1:ti1e1:y1:re"))
	testing.expect(t, !type_ok, "int tx decoded")
	bad_addrs := []Address{
		make_address(0, 0, 0, 0, 1),
		make_address(224, 0, 0, 1, 1),
		make_address(255, 255, 255, 255, 1),
		make_address(127, 0, 0, 1, 0),
	}
	for bad in bad_addrs {
		compact := compact_address(bad)
		_, addr_ok := parse_compact_address(compact[:])
		testing.expect(t, !addr_ok, "invalid compact address accepted")
	}
}

@(test)
test_response_optional_fields_require_correct_types :: proc(t: ^testing.T) {
	buf := make_buf()
	defer delete(buf)
	keys := []string{"nodes", "token", "values"}
	for key in keys {
		testing.expect(t, build_response_packet(&buf, key, i64(7)), "build failed")
		_, ok := decode_message(buf[:])
		testing.expect(t, !ok, "wrong-typed optional field decoded")
	}
}

@(test)
test_implied_port_ignores_supplied_port :: proc(t: ^testing.T) {
	buf := make_buf()
	defer delete(buf)
	id_bytes := make([]u8, 20, context.temp_allocator)
	hash_bytes := make([]u8, 20, context.temp_allocator)
	for i in 0 ..< 20 {
		id_bytes[i] = 1
		hash_bytes[i] = 2
	}
	args: [5]bencode.Dict_Entry
	args[0] = bencode.Dict_Entry{key = bytes_of("id"), value = id_bytes}
	args[1] = bencode.Dict_Entry{key = bytes_of("implied_port"), value = i64(1)}
	args[2] = bencode.Dict_Entry{key = bytes_of("info_hash"), value = hash_bytes}
	args[3] = bencode.Dict_Entry{key = bytes_of("port"), value = i64(-500)}
	args[4] = bencode.Dict_Entry{key = bytes_of("token"), value = bytes_of("opaque")}
	outer: [4]bencode.Dict_Entry
	outer[0] = bencode.Dict_Entry{key = bytes_of("a"), value = bencode.Dict{entries = args[:]}}
	outer[1] = bencode.Dict_Entry{key = bytes_of("q"), value = bytes_of("announce_peer")}
	outer[2] = bencode.Dict_Entry{key = bytes_of("t"), value = bytes_of("aa")}
	outer[3] = bencode.Dict_Entry{key = bytes_of("y"), value = bytes_of("q")}
	err := bencode.encode_into(&buf, bencode.Dict{entries = outer[:]}, context.allocator)
	testing.expect(t, err.kind == .None, "build failed")
	msg, ok := decode_message(buf[:])
	if testing.expect(t, ok, "decode failed") {
		testing.expect(t, msg.query.implied_port, "implied not set")
		testing.expect_value(t, msg.query.port, u16(0))
		message_destroy(&msg)
	}
}

@(test)
test_compact_codec :: proc(t: ^testing.T) {
	contact_id: Node_Id
	contact_id[0] = 1
	contact_id[1] = 2
	contact_id[2] = 3
	contact := Contact{id = contact_id, addr = make_address(192, 0, 2, 4, 6000)}
	compact := compact_node(contact)
	parsed, ok := parse_compact_node(compact[:])
	testing.expect(t, ok, "compact node parse failed")
	testing.expect_value(t, parsed, contact)
	_, short_ok := parse_compact_node(compact[:25])
	testing.expect(t, !short_ok, "short compact node accepted")
}

@(test)
test_response_bad_value_frees_peers :: proc(t: ^testing.T) {
	// values[0] is a valid compact peer, values[1] is short: decoding
	// must fail without leaking the peers slice (tracking allocator).
	id_bytes := make([]u8, 20, context.allocator)
	defer delete(id_bytes, context.allocator)
	good := []u8{192, 0, 2, 1, 0x1a, 0xe1}
	bad := []u8{1, 2, 3}
	values := bencode.List{items = []bencode.Value{good, bad}}
	r_dict := bencode.Dict{entries = []bencode.Dict_Entry{{key = bytes_of("id"), value = id_bytes}, {key = bytes_of("values"), value = values}}}
	outer := bencode.Dict{entries = []bencode.Dict_Entry{{key = bytes_of("r"), value = r_dict}, {key = bytes_of("t"), value = []u8{'x'}}, {key = bytes_of("y"), value = bytes_of("r")}}}
	packet, berr := bencode.encode(outer)
	testing.expect(t, berr.kind == .None, "encode failed")
	defer delete(packet, context.allocator)
	_, ok := decode_message(packet)
	testing.expect(t, !ok, "response with short peer value accepted")
}