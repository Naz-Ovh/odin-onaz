package dht

import "core:net"
import "core:testing"
import "core:time"

@(test)
test_bep42_vectors :: proc(t: ^testing.T) {
	// BEP 42 test vectors: IP, rand byte, first three ID bytes.
	Vec :: struct { ip: net.IP4_Address, rand: u8, prefix: [3]u8 }
	vecs: [5]Vec
	vecs[0] = Vec{ip = net.IP4_Address{124, 31, 75, 21}, rand = 1, prefix = [3]u8{0x5f, 0xbf, 0xbf}}
	vecs[1] = Vec{ip = net.IP4_Address{21, 75, 31, 124}, rand = 86, prefix = [3]u8{0x5a, 0x3c, 0xe9}}
	vecs[2] = Vec{ip = net.IP4_Address{65, 23, 51, 170}, rand = 22, prefix = [3]u8{0xa5, 0xd4, 0x32}}
	vecs[3] = Vec{ip = net.IP4_Address{84, 124, 73, 14}, rand = 65, prefix = [3]u8{0x1b, 0x03, 0x21}}
	vecs[4] = Vec{ip = net.IP4_Address{43, 213, 53, 83}, rand = 90, prefix = [3]u8{0xe5, 0x6f, 0x6c}}
	tail: [17]u8
	for v in vecs {
		id := bep42_node_id4(v.ip, v.rand, tail)
		testing.expect_value(t, id[0], v.prefix[0])
		testing.expect_value(t, id[1], v.prefix[1])
		// Only the top 5 bits of byte 2 come from the CRC.
		testing.expect_value(t, id[2] & 0xf8, v.prefix[2] & 0xf8)
		testing.expect_value(t, id[19], v.rand)
		testing.expect(t, bep42_validate4(id, v.ip), "generated ID does not validate")
		testing.expect(t, !bep42_validate4(id, net.IP4_Address{1, 2, 3, 4}), "ID validated for wrong IP")
	}
}

@(test)
test_bep42_private_exempt_and_generate :: proc(t: ^testing.T) {
	id := node_filled(7)
	privates: [5]net.IP4_Address
	privates[0] = net.IP4_Address{10, 1, 2, 3}
	privates[1] = net.IP4_Address{172, 20, 0, 9}
	privates[2] = net.IP4_Address{192, 168, 1, 1}
	privates[3] = net.IP4_Address{169, 254, 5, 5}
	privates[4] = net.IP4_Address{127, 0, 0, 1}
	for ip in privates {
		testing.expect(t, bep42_validate4(id, ip), "private address not exempt")
		testing.expect(t, bep42_is_private4(ip), "private check failed")
	}
	testing.expect(t, !bep42_is_private4(net.IP4_Address{172, 32, 0, 1}), "172.32 wrongly private")
	testing.expect(t, !bep42_is_private4(net.IP4_Address{8, 8, 8, 8}), "public IP wrongly private")
	gen := bep42_generate4(net.IP4_Address{8, 8, 8, 8})
	testing.expect(t, bep42_validate4(gen, net.IP4_Address{8, 8, 8, 8}), "generated ID invalid")
	gen6 := bep42_generate6(net.IP6_Loopback)
	testing.expect(t, bep42_validate6(gen6, net.IP6_Loopback), "generated IPv6 ID invalid (loopback)")
	public6 := bep42_generate6(public6_addr())
	testing.expect(t, bep42_validate6(public6, public6_addr()), "generated IPv6 ID invalid")
}

public6_addr :: proc() -> net.IP6_Address {
	raw: [16]u8
	raw[0] = 0x20
	raw[1] = 0x01
	raw[2] = 0x0d
	raw[3] = 0xb8
	raw[4] = 0x12
	raw[5] = 0x34
	raw[6] = 0x56
	raw[7] = 0x78
	return transmute(net.IP6_Address)raw
}

reporter4 :: proc(a, b, c, d: u8) -> Node_Address {
	return node_address_of4(make_address(a, b, c, d, 6881))
}

@(test)
test_bep42_external_ip_majority :: proc(t: ^testing.T) {
	a := net.IP4_Address{203, 0, 113, 7}
	b := net.IP4_Address{198, 51, 100, 9}
	r1 := net.IP4_Address{8, 8, 8, 1}
	r2 := net.IP4_Address{8, 8, 8, 2}
	r3 := net.IP4_Address{8, 8, 8, 3}
	votes: Ext_Ip_Votes
	_, ok1 := ext_ip_votes_observe(&votes, r1, a)
	_, ok2 := ext_ip_votes_observe(&votes, r2, a)
	_, ok3 := ext_ip_votes_observe(&votes, r3, b)
	testing.expect(t, !ok1 && !ok2 && !ok3, "majority declared before 3 distinct reporters agree")
	// r3 changes its latest report: now 3 distinct reporters back a.
	best, ok4 := ext_ip_votes_observe(&votes, r3, a)
	if testing.expect(t, ok4, "majority not declared at 3 distinct reporters") {
		testing.expect_value(t, best, a)
	}
}

@(test)
test_bep42_one_reporter_never_changes_id :: proc(t: ^testing.T) {
	// One reporter repeating a bogus IP 10 times is still one vote.
	votes: Ext_Ip_Votes
	bogus := net.IP4_Address{203, 0, 113, 99}
	reporter := net.IP4_Address{9, 9, 9, 9}
	for _ in 0 ..< 10 {
		_, ok := ext_ip_votes_observe(&votes, reporter, bogus)
		testing.expect(t, !ok, "single reporter reached majority")
	}
	testing.expect_value(t, votes.len, 1)
	node, _ := make_test_node(t, node_filled(3))
	if node == nil { return }
	defer close_test_node(node)
	before := node.id
	for _ in 0 ..< 10 {
		changed := node_observe_external_ip(node, reporter4(9, 9, 9, 9), bogus)
		testing.expect(t, !changed, "single reporter changed node ID")
	}
	testing.expect_value(t, node.id, before)
	_, has_ext := node_external_ip(node)
	testing.expect(t, !has_ext, "external IP recorded from a single reporter")
}

@(test)
test_bep42_node_id_regenerates_on_majority :: proc(t: ^testing.T) {
	node, _ := make_test_node(t, node_filled(3))
	if node == nil {
		return
	}
	defer close_test_node(node)
	ext := net.IP4_Address{203, 0, 113, 7}
	before := node.id
	testing.expect(t, !node_observe_external_ip(node, reporter4(8, 8, 8, 1), ext), "changed on first reporter")
	testing.expect(t, !node_observe_external_ip(node, reporter4(8, 8, 8, 2), ext), "changed on second reporter")
	testing.expect(t, node_observe_external_ip(node, reporter4(8, 8, 8, 3), ext), "did not change at 3 distinct reporters")
	testing.expect(t, node.id != before, "node ID unchanged after majority")
	testing.expect(t, bep42_validate4(node.id, ext), "regenerated ID invalid for external IP")
	testing.expect(t, !node_observe_external_ip(node, reporter4(8, 8, 8, 1), ext), "regenerated again on same majority")
	ip, ok := node_external_ip(node)
	if testing.expect(t, ok, "external IP not recorded") {
		testing.expect_value(t, ip, ext)
	}
}

@(test)
test_bep42_distinct_bogus_reporters_keep_majority :: proc(t: ^testing.T) {
	// 20 distinct new reporters (each backing a different bogus
	// candidate) neither wipe the table nor replace an established
	// majority: storage stays bounded and the node ID is kept.
	node, _ := make_test_node(t, node_filled(3))
	if node == nil { return }
	defer close_test_node(node)
	ext := net.IP4_Address{203, 0, 113, 7}
	_ = node_observe_external_ip(node, reporter4(8, 8, 8, 1), ext)
	_ = node_observe_external_ip(node, reporter4(8, 8, 8, 2), ext)
	if !testing.expect(t, node_observe_external_ip(node, reporter4(8, 8, 8, 3), ext), "majority not established") { return }
	established_id := node.id
	for i in 0 ..< 20 {
		bogus := net.IP4_Address{203, 0, u8(i), u8(50 + i)}
		reporter_ip := net.IP4_Address{7, 7, u8(i), u8(60 + i)}
		changed := node_observe_external_ip(node, node_address_of4(Address{ip = reporter_ip, port = 6881}), bogus)
		testing.expect(t, !changed, "bogus flood changed node ID")
	}
	testing.expect_value(t, node.ext_votes.len, EXT_IP_MAX_REPORTERS)
	testing.expect_value(t, node.id, established_id)
	ip, ok := node_external_ip(node)
	if testing.expect(t, ok, "established majority lost") {
		testing.expect_value(t, ip, ext)
	}
}

@(test)
test_bep42_routing_marks_secure_and_insecure :: proc(t: ^testing.T) {
	table: Table
	defer table_destroy(&table)
	now := time.tick_now()
	if !testing.expect(t, table_init(&table, node_filled(1), now), "table init failed") {
		return
	}
	tail: [17]u8
	secure_ip := net.IP4_Address{8, 8, 8, 8}
	secure_contact := Contact{id = bep42_node_id4(secure_ip, 42, tail), addr = Address{ip = secure_ip, port = 6881}}
	insecure_contact := Contact{id = node_filled(9), addr = make_address(8, 8, 4, 4, 6881)}
	testing.expect(t, contact_is_secure(secure_contact), "secure contact misjudged")
	testing.expect(t, !contact_is_secure(insecure_contact), "insecure contact misjudged")
	verified_contact(&table, secure_contact, now)
	verified_contact(&table, insecure_contact, now)
	secure_found := false
	insecure_found := false
	for bucket in table.buckets {
		b := bucket
		for j in 0 ..< b.len {
			if b.entries[j].contact.id == secure_contact.id {
				secure_found = b.entries[j].secure
			}
			if b.entries[j].contact.id == insecure_contact.id {
				insecure_found = true
				testing.expect(t, !b.entries[j].secure, "insecure entry marked secure")
			}
		}
	}
	testing.expect(t, secure_found, "secure entry not marked/stored")
	testing.expect(t, insecure_found, "insecure entry dropped outright")
}
