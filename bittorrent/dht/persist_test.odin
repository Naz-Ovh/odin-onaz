package dht

import "core:testing"
import bencode "onaz:bittorrent/bencode"

persist_test_state :: proc() -> Persistent_State {
	state: Persistent_State
	state.id = node_filled(42)
	state.nodes4 = make([]Contact, 2, context.temp_allocator)
	state.nodes4[0] = Contact{id = node_filled(1), addr = make_address(192, 0, 2, 1, 6881)}
	state.nodes4[1] = Contact{id = node_filled(2), addr = make_address(192, 0, 2, 2, 6881)}
	state.nodes6 = make([]Contact6, 1, context.temp_allocator)
	state.nodes6[0] = ipv6_contact(3, 6881)
	return state
}
@(test)
test_persist_round_trip :: proc(t: ^testing.T) {
	state := persist_test_state()
	blob, enc_ok := state_encode(state, context.allocator)
	if !testing.expect(t, enc_ok, "state encode failed") {
		return
	}
	defer delete(blob, context.allocator)
	decoded, dec_ok := state_decode(blob, context.allocator)
	if !testing.expect(t, dec_ok, "state decode failed") {
		return
	}
	defer state_destroy(&decoded, context.allocator)
	testing.expect_value(t, decoded.id, state.id)
	testing.expect_value(t, len(decoded.nodes4), 2)
	testing.expect_value(t, len(decoded.nodes6), 1)
	if len(decoded.nodes4) == 2 {
		testing.expect_value(t, decoded.nodes4[0], state.nodes4[0])
		testing.expect_value(t, decoded.nodes4[1], state.nodes4[1])
	}
	if len(decoded.nodes6) == 1 {
		testing.expect_value(t, decoded.nodes6[0], state.nodes6[0])
	}
	empty := Persistent_State{id = node_filled(9)}
	empty_blob, empty_ok := state_encode(empty, context.allocator)
	if testing.expect(t, empty_ok, "empty state encode failed") {
		decoded_empty, empty_dec_ok := state_decode(empty_blob, context.allocator)
		if testing.expect(t, empty_dec_ok, "empty state decode failed") {
			testing.expect_value(t, len(decoded_empty.nodes4), 0)
			state_destroy(&decoded_empty, context.allocator)
		}
		delete(empty_blob, context.allocator)
	}
}

build_state_blob :: proc(entries: []bencode.Dict_Entry, allocator := context.allocator) -> ([]u8, bool) {
	out, err := bencode.encode(bencode.Dict{entries = entries}, allocator)
	return out, err.kind == .None
}

@(test)
test_persist_corrupt_rejected :: proc(t: ^testing.T) {
	state := persist_test_state()
	blob, enc_ok := state_encode(state, context.allocator)
	if !testing.expect(t, enc_ok, "state encode failed") {
		return
	}
	defer delete(blob, context.allocator)
	_, trunc_ok := state_decode(blob[:len(blob) / 2], context.allocator)
	testing.expect(t, !trunc_ok, "truncated blob accepted")
	_, empty_ok := state_decode([]u8{}, context.allocator)
	testing.expect(t, !empty_ok, "empty blob accepted")
	id := state.id
	bad_typo_entries := []bencode.Dict_Entry{{key = bytes_of("v"), value = i64(2)}, {key = bytes_of("id"), value = id[:]}, {key = bytes_of("n4"), value = []u8{}}, {key = bytes_of("n6"), value = []u8{}}}
	bad_version, bv_ok := build_state_blob(bad_typo_entries)
	if testing.expect(t, bv_ok, "build bad-version blob failed") {
		_, rejected := state_decode(bad_version, context.allocator)
		testing.expect(t, !rejected, "version 2 blob accepted")
		delete(bad_version, context.allocator)
	}
	short_n4 := make([]u8, 25, context.temp_allocator)
	short_entries := []bencode.Dict_Entry{{key = bytes_of("v"), value = i64(1)}, {key = bytes_of("id"), value = id[:]}, {key = bytes_of("n4"), value = short_n4}, {key = bytes_of("n6"), value = []u8{}}}
	short_blob, short_built := build_state_blob(short_entries)
	if testing.expect(t, short_built, "build short-n4 blob failed") {
		_, rejected := state_decode(short_blob, context.allocator)
		testing.expect(t, !rejected, "25-byte n4 accepted")
		delete(short_blob, context.allocator)
	}
	zero_n4 := make([]u8, 26, context.temp_allocator)
	zero_entries := []bencode.Dict_Entry{{key = bytes_of("v"), value = i64(1)}, {key = bytes_of("id"), value = id[:]}, {key = bytes_of("n4"), value = zero_n4}, {key = bytes_of("n6"), value = []u8{}}}
	zero_blob, zero_built := build_state_blob(zero_entries)
	if testing.expect(t, zero_built, "build zero-n4 blob failed") {
		_, rejected := state_decode(zero_blob, context.allocator)
		testing.expect(t, !rejected, "zero-address n4 accepted")
		delete(zero_blob, context.allocator)
	}
	short6 := make([]u8, 37, context.temp_allocator)
	short6_entries := []bencode.Dict_Entry{{key = bytes_of("v"), value = i64(1)}, {key = bytes_of("id"), value = id[:]}, {key = bytes_of("n4"), value = []u8{}}, {key = bytes_of("n6"), value = short6}}
	short6_blob, short6_built := build_state_blob(short6_entries)
	if testing.expect(t, short6_built, "build short-n6 blob failed") {
		_, rejected := state_decode(short6_blob, context.allocator)
		testing.expect(t, !rejected, "37-byte n6 accepted")
		delete(short6_blob, context.allocator)
	}
	unknown_entries := []bencode.Dict_Entry{{key = bytes_of("v"), value = i64(1)}, {key = bytes_of("id"), value = id[:]}, {key = bytes_of("zz"), value = i64(7)}}
	unknown_blob, unknown_built := build_state_blob(unknown_entries)
	if testing.expect(t, unknown_built, "build unknown-key blob failed") {
		_, rejected := state_decode(unknown_blob, context.allocator)
		testing.expect(t, !rejected, "unknown-key blob accepted")
		delete(unknown_blob, context.allocator)
	}
}

@(test)
test_persist_encode_rejects_invalid :: proc(t: ^testing.T) {
	bad_addr := persist_test_state()
	bad_addr.nodes4[0].addr = make_address(0, 0, 0, 0, 6881)
	_, bad_ok := state_encode(bad_addr, context.allocator)
	testing.expect(t, !bad_ok, "encode accepted unspecified address")
	dup := persist_test_state()
	dup.nodes4[1] = dup.nodes4[0]
	_, dup_ok := state_encode(dup, context.allocator)
	testing.expect(t, !dup_ok, "encode accepted duplicate node id")
	self_ref := persist_test_state()
	self_ref.nodes6[0].id = self_ref.id
	_, self_ok := state_encode(self_ref, context.allocator)
	testing.expect(t, !self_ok, "encode accepted self-reference")
}

@(test)
test_persist_node_capture_restore :: proc(t: ^testing.T) {
	node, _ := make_test_node(t, node_filled(42))
	if node == nil {
		return
	}
	defer close_test_node(node)
	now := at_secs(0)
	verified_contact(&node.table, Contact{id = node_filled(1), addr = make_address(192, 0, 2, 1, 6881)}, now)
	captured, cap_ok := node_capture_state(node, 8, 8, context.allocator)
	if !testing.expect(t, cap_ok, "capture failed") {
		return
	}
	defer state_destroy(&captured, context.allocator)
	testing.expect_value(t, captured.id, node_filled(42))
	testing.expect_value(t, len(captured.nodes4), 1)
	other, _ := make_test_node(t, node_filled(43))
	if other == nil {
		return
	}
	defer close_test_node(other)
	testing.expect(t, node_restore_state(other, captured), "restore failed")
	testing.expect_value(t, len(other.table.buckets), 1)
	allow_stored := table_contains(&other.table, Contact{id = node_filled(1), addr = make_address(192, 0, 2, 1, 6881)})
	testing.expect(t, allow_stored, "restored contact missing")
}
