package dht

import "core:net"
import "core:testing"
import bencode "onaz:bittorrent/bencode"

ipv6_contact :: proc(byte: u8, port: u16) -> Contact6 {
	id: Node_Id
	for i in 0 ..< 20 {
		id[i] = byte
	}
	return Contact6{id = id, addr = loopback_address6(port)}
}

@(test)
test_compact6_round_trip_and_lengths :: proc(t: ^testing.T) {
	contact := ipv6_contact(7, 6881)
	compact := compact_node6(contact)
	parsed, ok := parse_compact_node6(compact[:])
	testing.expect(t, ok, "compact6 node parse failed")
	testing.expect_value(t, parsed, contact)
	_, short_ok := parse_compact_node6(compact[:37])
	v4compact := compact_node(Contact{id = contact.id, addr = make_address(192, 0, 2, 1, 6881)})
	_, wrong_ok := parse_compact_node6(v4compact[:])
	peer := compact_address6(contact.addr)
	parsed_peer, peer_ok := parse_compact_address6(peer[:])
	testing.expect(t, peer_ok, "compact6 peer parse failed")
	testing.expect_value(t, parsed_peer, contact.addr)
	_, short_peer_ok := parse_compact_address6(peer[:17])
	testing.expect(t, !short_ok, "37-byte node6 accepted")
	testing.expect(t, !wrong_ok, "26-byte v4 node accepted as node6")
	testing.expect(t, !short_peer_ok, "17-byte peer6 accepted")
	bad := contact.addr
	bad.port = 0
	bad_compact := compact_address6(bad)
	_, bad_peer_ok := parse_compact_address6(bad_compact[:])
	testing.expect(t, !bad_peer_ok, "port-0 peer6 accepted")
}

@(test)
test_ipv6_validity :: proc(t: ^testing.T) {
	any6 := Address6{ip = net.IP6_Any, port = 6881}
	mc_bytes: [16]u8
	mc_bytes[0] = 0xff
	mc_bytes[1] = 0x02
	multicast := make_address6(mc_bytes, 6881)
	zero_port := loopback_address6(0)
	testing.expect(t, !valid_address6(any6), "unspecified :: accepted")
	testing.expect(t, !valid_address6(multicast), "multicast accepted")
	testing.expect(t, !valid_address6(zero_port), "port 0 accepted")
	testing.expect(t, valid_address6(loopback_address6(6881)), "loopback ::1 rejected")
	doc_bytes: [16]u8
	doc_bytes[0] = 0x20
	doc_bytes[1] = 0x01
	doc_bytes[2] = 0x0d
	doc_bytes[3] = 0xb8
	doc := make_address6(doc_bytes, 6881)
	testing.expect(t, valid_address6(doc), "documentation prefix rejected")
}

@(test)
test_nodes6_values6_response_round_trip :: proc(t: ^testing.T) {
	sender := ipv6_contact(8, 6881).id
	node6 := ipv6_contact(9, 6000)
	buf := make_buf()
	defer delete(buf)
	ok_enc := encode_response_ex(&buf, []u8{'a', 'b'}, sender, nil, []Contact6{node6}, nil, nil, nil, false, false, true, true)
	if !testing.expect(t, ok_enc, "encode nodes6 failed") {
		return
	}
	msg, ok := decode_message(buf[:])
	if testing.expect(t, ok, "decode nodes6 failed") {
		testing.expect_value(t, len(msg.response.nodes6), 1)
		if len(msg.response.nodes6) == 1 {
			testing.expect_value(t, msg.response.nodes6[0], node6)
		}
		testing.expect(t, msg.response.has_want && msg.response.want_v6 && !msg.response.want_v4, "want echo mismatch")
		message_destroy(&msg)
	}
	ok_enc6 := encode_response_ex(&buf, []u8{'a', 'b'}, sender, nil, nil, nil, []Address6{node6.addr}, []u8{'t','o','k'}, true, false, true, true)
	if !testing.expect(t, ok_enc6, "encode values6 failed") {
		return
	}
	msg6, ok6 := decode_message(buf[:])
	if testing.expect(t, ok6, "decode values6 failed") {
		testing.expect_value(t, len(msg6.response.peers6), 1)
		if len(msg6.response.peers6) == 1 {
			testing.expect_value(t, msg6.response.peers6[0], node6.addr)
		}
		message_destroy(&msg6)
	}
}

@(test)
test_want_query_round_trip :: proc(t: ^testing.T) {
	id := ipv6_contact(3, 6881).id
	hash := ipv6_contact(4, 6881).id
	buf := make_buf()
	defer delete(buf)
	queries := []Query{find_node_query_want(hash, true, true), find_node_query_want(hash, false, true), get_peers_query_want(hash, true, false), get_peers_query_want(hash, false, false)}
	for query in queries {
		if !testing.expect(t, encode_query(&buf, []u8{1}, id, query), "encode want query failed") {
			continue
		}
		msg, ok := decode_message(buf[:])
		if !testing.expect(t, ok, "decode want query failed") {
			continue
		}
		testing.expect(t, msg.query.has_want, "want presence lost")
		testing.expect_value(t, msg.query.want_v4, query.want_v4)
		testing.expect_value(t, msg.query.want_v6, query.want_v6)
		message_destroy(&msg)
	}
	legacy := find_node_query(hash)
	if testing.expect(t, encode_query(&buf, []u8{1}, id, legacy), "encode legacy query failed") {
		msg2, ok2 := decode_message(buf[:])
		if testing.expect(t, ok2, "decode legacy query failed") {
			testing.expect(t, !msg2.query.has_want, "legacy query gained want")
			message_destroy(&msg2)
		}
	}
}

@(test)
test_nodes6_values6_malformed_lengths :: proc(t: ^testing.T) {
	buf := make_buf()
	defer delete(buf)
	bad_nodes6 := make([]u8, 37, context.temp_allocator)
	for i in 0 ..< len(bad_nodes6) {
		bad_nodes6[i] = 1
	}
	testing.expect(t, build_response_packet(&buf, "nodes6", bad_nodes6), "build failed")
	_, ok := decode_message(buf[:])
	testing.expect(t, !ok, "37-byte nodes6 accepted")
	good6 := compact_address6(loopback_address6(6881))
	bad_peer := []u8{1, 2, 3, 4, 5, 6, 7}
	values := bencode.List{items = []bencode.Value{good6[:], bad_peer}}
	testing.expect(t, build_response_packet(&buf, "values", values), "build mixed values failed")
	_, mixed_ok := decode_message(buf[:])
	testing.expect(t, !mixed_ok, "bad-length values entry accepted")
	mixed_ok_values := bencode.List{items = []bencode.Value{good6[:], []u8{192, 0, 2, 1, 0x1a, 0xe1}}}
	testing.expect(t, build_response_packet(&buf, "values", mixed_ok_values), "build ok values failed")
	msg, vok := decode_message(buf[:])
	if testing.expect(t, vok, "mixed 6/18-byte values rejected") {
		testing.expect_value(t, len(msg.response.peers), 1)
		testing.expect_value(t, len(msg.response.peers6), 1)
		message_destroy(&msg)
	}
}
