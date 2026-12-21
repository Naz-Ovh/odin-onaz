package client

import "base:runtime"
import "core:mem"
import "core:testing"
import abi "onaz:chain/evm/abi"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

NFT_TEST_WORD :: 32

NFT_TEST_ADDR_A_HEX :: "0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266"
NFT_TEST_ADDR_B_HEX :: "0x70997970c51812dc3a010c7d01b50e0d17dc79c8"
NFT_TEST_ADDR_C_HEX :: "0x3c44cdddb6a900fa2b585dd299e03d12fa4293bc"

@(private, require_results)
nft_test_addr :: proc(hex: string) -> types.Address {
	addr, err := rpc.parse_data_address(hex)
	assert(err == nil)
	return addr
}

@(private, require_results)
nft_test_hash :: proc(hex: string) -> types.Hash {
	hash, err := rpc.parse_data_hash(hex)
	assert(err == nil)
	return hash
}

@(private, require_results)
nft_test_topic_addr :: proc(addr: types.Address) -> types.Hash {
	hash: types.Hash
	a := addr
	copy(hash[12:], a[:])
	return hash
}

@(private)
nft_test_write_word :: proc(dst: []u8, pos: int, word: [32]u8) {
	w := word
	copy(dst[pos:pos + 32], w[:])
}

@(private)
nft_test_write_u64 :: proc(dst: []u8, pos: int, value: u64) {
	for i in 0 ..< 32 {
		dst[pos + i] = 0
	}
	v := value
	for i in 0 ..< 8 {
		dst[pos + 31 - i] = u8(v & 0xff)
		v >>= 8
	}
}

@(private)
nft_test_bool_word :: proc(value: bool) -> [32]u8 {
	word: [32]u8
	if value {
		word[31] = 1
	}
	return word
}

@(private, require_results)
nft_test_u256_word :: proc(value: types.U256) -> [32]u8 {
	return types.u256_to_be_bytes(value)
}

@(private, require_results)
nft_test_topic_u256 :: proc(topic: types.Hash) -> types.U256 {
	t := topic
	return types.u256_from_be_bytes(t)
}

@(private)
nft_test_expect_error :: proc(t: ^testing.T, err: Error, want: abi.Error) {
	e, ok := err.(abi.Error)
	testing.expect(t, ok && e == want)
}

@(private)
nft_test_expect_client_error :: proc(t: ^testing.T, err: Error, want: Client_Error) {
	e, ok := err.(Client_Error)
	testing.expect(t, ok && e == want)
}

@(private)
nft_test_track_start :: proc(track: ^mem.Tracking_Allocator) -> runtime.Allocator {
	old := context.allocator
	mem.tracking_allocator_init(track, old)
	context.allocator = mem.tracking_allocator(track)
	return old
}

@(private)
nft_test_track_stop :: proc(t: ^testing.T, track: ^mem.Tracking_Allocator, old: runtime.Allocator) {
	context.allocator = old
	testing.expect_value(t, track.total_allocation_count, 0)
	testing.expect_value(t, len(track.allocation_map), 0)
	mem.tracking_allocator_destroy(track)
}

@(test)
test_nft_event_topics_and_erc20_overlap :: proc(t: ^testing.T) {
	a := nft_test_addr(NFT_TEST_ADDR_A_HEX)
	b := nft_test_addr(NFT_TEST_ADDR_B_HEX)
	transfer_topic := nft_test_hash("0xddf252ad1be2c89b69c2b068fc378daa952ba7f163c4a11628f55a4df523b3ef")
	approval_topic := nft_test_hash("0x8c5be1e5ebec7d5bd14f71427d1e84f3dd0314c0f7b2291e5b200ac8c7c3b925")
	approval_all_topic := nft_test_hash("0x17307eab39ab6107e8899845ad3d59bd9653f200f220920489ca2b5937696c31")
	single_topic := nft_test_hash("0xc3d58168c5ae7397731d063d5bbf3d657854427343f4c083240f7aacaa2d0f62")
	batch_topic := nft_test_hash("0x4a39dc06d4c0dbc64b70af90fd698a233a518aa5d07e595d983b8c0526c8f7fb")
	uri_topic := nft_test_hash("0x6bb7ff708619ba0610cba295a58592e0451dee2622938c8755667688daf3529b")
	testing.expect_value(t, erc721_transfer_topic(), transfer_topic)
	testing.expect_value(t, erc721_approval_topic(), approval_topic)
	testing.expect_value(t, erc721_approval_for_all_topic(), approval_all_topic)
	testing.expect_value(t, erc1155_transfer_single_topic(), single_topic)
	testing.expect_value(t, erc1155_transfer_batch_topic(), batch_topic)
	testing.expect_value(t, erc1155_uri_topic(), uri_topic)
	testing.expect_value(t, erc1155_approval_for_all_topic(), approval_all_topic)
	testing.expect_value(t, erc721_transfer_topic(), erc20_transfer_topic())
	testing.expect_value(t, erc721_approval_topic(), erc20_approval_topic())

	erc20_transfer_topics := [3]types.Hash{
		erc20_transfer_topic(),
		nft_test_topic_addr(a),
		nft_test_topic_addr(b),
	}
	value_data: [32]u8
	nft_test_write_u64(value_data[:], 0, 7)
	erc20_transfer_log := rpc.Log{topics = erc20_transfer_topics[:], data = value_data[:]}
	_, terr := erc721_decode_transfer_log(erc20_transfer_log)
	nft_test_expect_error(t, terr, .Topic_Count_Mismatch)

	erc20_approval_topics := [3]types.Hash{
		erc20_approval_topic(),
		nft_test_topic_addr(a),
		nft_test_topic_addr(b),
	}
	erc20_approval_log := rpc.Log{topics = erc20_approval_topics[:], data = value_data[:]}
	_, aerr := erc721_decode_approval_log(erc20_approval_log)
	nft_test_expect_error(t, aerr, .Topic_Count_Mismatch)

	erc20_topics_4 := [4]types.Hash{
		erc20_transfer_topic(),
		nft_test_topic_addr(a),
		nft_test_topic_addr(b),
		nft_test_topic_addr(a),
	}
	erc20_overlap := rpc.Log{topics = erc20_topics_4[:], data = value_data[:]}
	_, oerr := erc721_decode_transfer_log(erc20_overlap)
	nft_test_expect_error(t, oerr, .Invalid_Length)

	four_topic_overlap := rpc.Log{topics = erc20_topics_4[:], data = value_data[:]}
	_, serr := erc1155_decode_transfer_single_log(four_topic_overlap)
	nft_test_expect_error(t, serr, .Selector_Mismatch)
}

@(test)
test_nft_event_erc721_goldens :: proc(t: ^testing.T) {
	a := nft_test_addr(NFT_TEST_ADDR_A_HEX)
	b := nft_test_addr(NFT_TEST_ADDR_B_HEX)
	c := nft_test_addr(NFT_TEST_ADDR_C_HEX)
	token_id_topic := nft_test_hash("0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
	token_id := nft_test_topic_u256(token_id_topic)
	transfer_topics := [4]types.Hash{
		erc721_transfer_topic(),
		nft_test_topic_addr(a),
		nft_test_topic_addr(b),
		token_id_topic,
	}
	approval_topics := [4]types.Hash{
		erc721_approval_topic(),
		nft_test_topic_addr(a),
		nft_test_topic_addr(c),
		token_id_topic,
	}
	empty_data: [0]u8
	bool_word := nft_test_bool_word(true)
	approval_all_topics := [3]types.Hash{
		erc721_approval_for_all_topic(),
		nft_test_topic_addr(a),
		nft_test_topic_addr(c),
	}
	transfer_log := rpc.Log{topics = transfer_topics[:], data = empty_data[:]}
	approval_log := rpc.Log{topics = approval_topics[:], data = empty_data[:]}
	approval_all_log := rpc.Log{topics = approval_all_topics[:], data = bool_word[:]}

	track: mem.Tracking_Allocator
	old := nft_test_track_start(&track)
	transfer, terr := erc721_decode_transfer_log(transfer_log)
	approval, aerr := erc721_decode_approval_log(approval_log)
	approval_all, ferr := erc721_decode_approval_for_all_log(approval_all_log)
	nft_test_track_stop(t, &track, old)
	testing.expect(t, terr == nil && aerr == nil && ferr == nil)
	testing.expect_value(t, transfer.from, a)
	testing.expect_value(t, transfer.to, b)
	testing.expect_value(t, transfer.token_id, token_id)
	testing.expect_value(t, approval.owner, a)
	testing.expect_value(t, approval.approved, c)
	testing.expect_value(t, approval.token_id, token_id)
	testing.expect_value(t, approval_all.owner, a)
	testing.expect_value(t, approval_all.operator, c)
	testing.expect(t, approval_all.approved)

	false_word := nft_test_bool_word(false)
	approval_all_log.data = false_word[:]
	_, ferr2 := erc721_decode_approval_for_all_log(approval_all_log)
	testing.expect(t, ferr2 == nil)
}

@(test)
test_nft_event_erc721_malformed :: proc(t: ^testing.T) {
	a := nft_test_addr(NFT_TEST_ADDR_A_HEX)
	b := nft_test_addr(NFT_TEST_ADDR_B_HEX)
	c := nft_test_addr(NFT_TEST_ADDR_C_HEX)
	token_id_topic := nft_test_hash("0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
	transfer_topics := [4]types.Hash{
		erc721_transfer_topic(),
		nft_test_topic_addr(a),
		nft_test_topic_addr(b),
		token_id_topic,
	}
	approval_topics := [4]types.Hash{
		erc721_approval_topic(),
		nft_test_topic_addr(a),
		nft_test_topic_addr(c),
		token_id_topic,
	}
	empty_data: [0]u8
	bool_word := nft_test_bool_word(true)
	approval_all_topics := [3]types.Hash{
		erc721_approval_for_all_topic(),
		nft_test_topic_addr(a),
		nft_test_topic_addr(c),
	}

	bad_count_3 := rpc.Log{topics = transfer_topics[:3], data = empty_data[:]}
	_, e1 := erc721_decode_transfer_log(bad_count_3)
	nft_test_expect_error(t, e1, .Topic_Count_Mismatch)
	bad_count_5 := rpc.Log{topics = []types.Hash{
		erc721_transfer_topic(),
		nft_test_topic_addr(a),
		nft_test_topic_addr(b),
		token_id_topic,
		token_id_topic,
	}, data = empty_data[:]}
	_, e2 := erc721_decode_transfer_log(bad_count_5)
	nft_test_expect_error(t, e2, .Topic_Count_Mismatch)
	wrong_selector_topics := transfer_topics
	wrong_selector_topics[0] = erc721_approval_topic()
	_, e3 := erc721_decode_transfer_log(rpc.Log{topics = wrong_selector_topics[:], data = empty_data[:]})
	nft_test_expect_error(t, e3, .Selector_Mismatch)
	nonempty_transfer := rpc.Log{topics = transfer_topics[:], data = bool_word[:]}
	_, e4 := erc721_decode_transfer_log(nonempty_transfer)
	nft_test_expect_error(t, e4, .Invalid_Length)

	bad_padding_topics := transfer_topics
	bad_padding_topics[1][0] = 1
	_, e5 := erc721_decode_transfer_log(rpc.Log{topics = bad_padding_topics[:], data = empty_data[:]})
	nft_test_expect_error(t, e5, .Invalid_Padding)
	bad_padding_topics = transfer_topics
	bad_padding_topics[2][11] = 1
	_, e6 := erc721_decode_transfer_log(rpc.Log{topics = bad_padding_topics[:], data = empty_data[:]})
	nft_test_expect_error(t, e6, .Invalid_Padding)
	bad_approval_padding := approval_topics
	bad_approval_padding[2][0] = 1
	_, e7 := erc721_decode_approval_log(rpc.Log{topics = bad_approval_padding[:], data = empty_data[:]})
	nft_test_expect_error(t, e7, .Invalid_Padding)
	bad_approval_count := rpc.Log{topics = approval_topics[:3], data = empty_data[:]}
	_, e8 := erc721_decode_approval_log(bad_approval_count)
	nft_test_expect_error(t, e8, .Topic_Count_Mismatch)
	bad_approval_data := rpc.Log{topics = approval_topics[:], data = bool_word[:]}
	_, e9 := erc721_decode_approval_log(bad_approval_data)
	nft_test_expect_error(t, e9, .Invalid_Length)

	bad_all_count := rpc.Log{topics = approval_all_topics[:2], data = bool_word[:]}
	_, e10 := erc721_decode_approval_for_all_log(bad_all_count)
	nft_test_expect_error(t, e10, .Topic_Count_Mismatch)
	bad_all_pad := approval_all_topics
	bad_all_pad[1][0] = 1
	_, e11 := erc721_decode_approval_for_all_log(rpc.Log{topics = bad_all_pad[:], data = bool_word[:]})
	nft_test_expect_error(t, e11, .Invalid_Padding)
	short_bool: [31]u8
	_, e12 := erc721_decode_approval_for_all_log(rpc.Log{topics = approval_all_topics[:], data = short_bool[:]})
	nft_test_expect_error(t, e12, .Input_Too_Short)
	trailing_bool: [33]u8
	_, e13 := erc721_decode_approval_for_all_log(rpc.Log{topics = approval_all_topics[:], data = trailing_bool[:]})
	nft_test_expect_error(t, e13, .Invalid_Length)
	bad_bool := bool_word
	bad_bool[0] = 1
	_, e14 := erc721_decode_approval_for_all_log(rpc.Log{topics = approval_all_topics[:], data = bad_bool[:]})
	nft_test_expect_error(t, e14, .Invalid_Padding)
	bad_bool = bool_word
	bad_bool[31] = 2
	_, e15 := erc721_decode_approval_for_all_log(rpc.Log{topics = approval_all_topics[:], data = bad_bool[:]})
	nft_test_expect_error(t, e15, .Invalid_Bool)
}

@(test)
test_nft_event_erc1155_goldens_and_malformed :: proc(t: ^testing.T) {
	operator := nft_test_addr(NFT_TEST_ADDR_A_HEX)
	from := nft_test_addr(NFT_TEST_ADDR_B_HEX)
	to := nft_test_addr(NFT_TEST_ADDR_C_HEX)
	single_topics := [4]types.Hash{
		erc1155_transfer_single_topic(),
		nft_test_topic_addr(operator),
		nft_test_topic_addr(from),
		nft_test_topic_addr(to),
	}
	id := types.u256_from_u64(0x1234)
	value := types.u256_from_u64(0x5678)
	single_data: [64]u8
	id_word := nft_test_u256_word(id)
	value_word := nft_test_u256_word(value)
	nft_test_write_word(single_data[:], 0, id_word)
	nft_test_write_word(single_data[:], 32, value_word)
	bool_word := nft_test_bool_word(true)
	approval_topics := [3]types.Hash{
		erc1155_approval_for_all_topic(),
		nft_test_topic_addr(operator),
		nft_test_topic_addr(from),
	}
	single_log := rpc.Log{topics = single_topics[:], data = single_data[:]}
	approval_log := rpc.Log{topics = approval_topics[:], data = bool_word[:]}

	track: mem.Tracking_Allocator
	old := nft_test_track_start(&track)
	single, serr := erc1155_decode_transfer_single_log(single_log)
	approval, aerr := erc1155_decode_approval_for_all_log(approval_log)
	nft_test_track_stop(t, &track, old)
	testing.expect(t, serr == nil && aerr == nil)
	testing.expect_value(t, single.operator, operator)
	testing.expect_value(t, single.from, from)
	testing.expect_value(t, single.to, to)
	testing.expect_value(t, single.id, id)
	testing.expect_value(t, single.value, value)
	testing.expect_value(t, approval.account, operator)
	testing.expect_value(t, approval.operator, from)
	testing.expect(t, approval.approved)

	bad_topics := single_topics
	bad_topics[0] = erc721_transfer_topic()
	_, e1 := erc1155_decode_transfer_single_log(rpc.Log{topics = bad_topics[:], data = single_data[:]})
	nft_test_expect_error(t, e1, .Selector_Mismatch)
	bad_pad := single_topics
	bad_pad[1][0] = 1
	_, e2 := erc1155_decode_transfer_single_log(rpc.Log{topics = bad_pad[:], data = single_data[:]})
	nft_test_expect_error(t, e2, .Invalid_Padding)
	bad_pad = single_topics
	bad_pad[2][0] = 1
	_, e3 := erc1155_decode_transfer_single_log(rpc.Log{topics = bad_pad[:], data = single_data[:]})
	nft_test_expect_error(t, e3, .Invalid_Padding)
	bad_pad = single_topics
	bad_pad[3][0] = 1
	_, e4 := erc1155_decode_transfer_single_log(rpc.Log{topics = bad_pad[:], data = single_data[:]})
	nft_test_expect_error(t, e4, .Invalid_Padding)
	count3 := rpc.Log{topics = single_topics[:3], data = single_data[:]}
	_, e5 := erc1155_decode_transfer_single_log(count3)
	nft_test_expect_error(t, e5, .Topic_Count_Mismatch)
	count5 := rpc.Log{topics = []types.Hash{
		erc1155_transfer_single_topic(),
		nft_test_topic_addr(operator),
		nft_test_topic_addr(from),
		nft_test_topic_addr(to),
		nft_test_topic_addr(to),
	}, data = single_data[:]}
	_, e6 := erc1155_decode_transfer_single_log(count5)
	nft_test_expect_error(t, e6, .Topic_Count_Mismatch)
	truncated := rpc.Log{topics = single_topics[:], data = single_data[:63]}
	_, e7 := erc1155_decode_transfer_single_log(truncated)
	nft_test_expect_error(t, e7, .Input_Too_Short)
	extra_data: [65]u8
	_, e8 := erc1155_decode_transfer_single_log(rpc.Log{topics = single_topics[:], data = extra_data[:]})
	nft_test_expect_error(t, e8, .Invalid_Length)
	bad_bool := bool_word
	bad_bool[31] = 2
	_, e9 := erc1155_decode_approval_for_all_log(rpc.Log{topics = approval_topics[:], data = bad_bool[:]})
	nft_test_expect_error(t, e9, .Invalid_Bool)
}

@(test)
test_nft_event_erc1155_uri_golden_borrow_and_malformed :: proc(t: ^testing.T) {
	id_topic := nft_test_hash("0xbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")
	id := nft_test_topic_u256(id_topic)
	topics := [2]types.Hash{erc1155_uri_topic(), id_topic}
	payload := "ipfs://nft/1"
	uri_data: [96]u8
	nft_test_write_u64(uri_data[:], 0, 32)
	nft_test_write_u64(uri_data[:], 32, u64(len(payload)))
	copy(uri_data[64:64 + len(payload)], payload)
	log := rpc.Log{topics = topics[:], data = uri_data[:]}
	track: mem.Tracking_Allocator
	old := nft_test_track_start(&track)
	uri, uerr := erc1155_decode_uri_log(log)
	nft_test_track_stop(t, &track, old)
	testing.expect(t, uerr == nil)
	testing.expect_value(t, uri.value, payload)
	testing.expect_value(t, uri.id, id)
	uri_data[64] = 'I'
	testing.expect_value(t, uri.value, "Ipfs://nft/1")

	empty_data: [64]u8
	empty_topics := topics
	empty_data[0] = 0
	nft_test_write_u64(empty_data[:], 0, 32)
	nft_test_write_u64(empty_data[:], 32, 0)
	empty, eerr := erc1155_decode_uri_log(rpc.Log{topics = empty_topics[:], data = empty_data[:]})
	testing.expect(t, eerr == nil && empty.value == "" && empty.id == id)

	_, e1 := erc1155_decode_uri_log(rpc.Log{topics = topics[:1], data = uri_data[:]})
	nft_test_expect_error(t, e1, .Topic_Count_Mismatch)
	bad_selector := topics
	bad_selector[0] = erc721_transfer_topic()
	_, e2 := erc1155_decode_uri_log(rpc.Log{topics = bad_selector[:], data = uri_data[:]})
	nft_test_expect_error(t, e2, .Selector_Mismatch)
	short_data: [63]u8
	_, e3 := erc1155_decode_uri_log(rpc.Log{topics = topics[:], data = short_data[:]})
	nft_test_expect_error(t, e3, .Input_Too_Short)
	bad_offset: [96]u8
	copy(bad_offset[:], uri_data[:])
	nft_test_write_u64(bad_offset[:], 0, 64)
	_, e4 := erc1155_decode_uri_log(rpc.Log{topics = topics[:], data = bad_offset[:]})
	nft_test_expect_error(t, e4, .Invalid_Offset)
	nft_test_write_u64(bad_offset[:], 0, 33)
	_, e5 := erc1155_decode_uri_log(rpc.Log{topics = topics[:], data = bad_offset[:]})
	nft_test_expect_error(t, e5, .Invalid_Offset)
	bad_offset[0] = 1
	nft_test_write_u64(bad_offset[:], 0, 32)
	bad_offset[0] = 1
	_, e6 := erc1155_decode_uri_log(rpc.Log{topics = topics[:], data = bad_offset[:]})
	nft_test_expect_error(t, e6, .Invalid_Offset)

	bad_len: [96]u8
	copy(bad_len[:], uri_data[:])
	bad_len[32] = 1
	nft_test_write_u64(bad_len[:], 32, u64(len(payload)))
	bad_len[32] = 1
	_, e7 := erc1155_decode_uri_log(rpc.Log{topics = topics[:], data = bad_len[:]})
	nft_test_expect_error(t, e7, .Invalid_Length)
	too_long: [96]u8
	copy(too_long[:], uri_data[:])
	nft_test_write_u64(too_long[:], 32, 33)
	_, e8 := erc1155_decode_uri_log(rpc.Log{topics = topics[:], data = too_long[:]})
	nft_test_expect_error(t, e8, .Input_Too_Short)
	no_padded: [64]u8
	copy(no_padded[:], uri_data[:64])
	nft_test_write_u64(no_padded[:], 32, 1)
	_, e9 := erc1155_decode_uri_log(rpc.Log{topics = topics[:], data = no_padded[:]})
	nft_test_expect_error(t, e9, .Input_Too_Short)
	bad_padding: [96]u8
	copy(bad_padding[:], uri_data[:])
	bad_padding[64 + len(payload)] = 1
	_, e10 := erc1155_decode_uri_log(rpc.Log{topics = topics[:], data = bad_padding[:]})
	nft_test_expect_error(t, e10, .Invalid_Padding)
	trailing: [128]u8
	copy(trailing[:], uri_data[:])
	_, e11 := erc1155_decode_uri_log(rpc.Log{topics = topics[:], data = trailing[:]})
	nft_test_expect_error(t, e11, .Invalid_Length)
}

@(private)
nft_test_build_batch_data :: proc(dst: []u8, ids, values: []types.U256) {
	ids_bytes := len(ids) * NFT_TEST_WORD
	values_offset := 64 + 32 + ids_bytes
	nft_test_write_u64(dst, 0, 64)
	nft_test_write_u64(dst, 32, u64(values_offset))
	nft_test_write_u64(dst, 64, u64(len(ids)))
	for id, i in ids {
		word := nft_test_u256_word(id)
		nft_test_write_word(dst, 96 + i * NFT_TEST_WORD, word)
	}
	values_head := values_offset
	nft_test_write_u64(dst, values_head, u64(len(values)))
	for value, i in values {
		word := nft_test_u256_word(value)
		nft_test_write_word(dst, values_head + 32 + i * NFT_TEST_WORD, word)
	}
}

@(test)
test_nft_event_erc1155_batch_golden_and_borrowed :: proc(t: ^testing.T) {
	operator := nft_test_addr(NFT_TEST_ADDR_A_HEX)
	from := nft_test_addr(NFT_TEST_ADDR_B_HEX)
	to := nft_test_addr(NFT_TEST_ADDR_C_HEX)
	topics := [4]types.Hash{
		erc1155_transfer_batch_topic(),
		nft_test_topic_addr(operator),
		nft_test_topic_addr(from),
		nft_test_topic_addr(to),
	}
	ids := [2]types.U256{types.u256_from_u64(1), types.u256_from_u64(0x9999)}
	values := [2]types.U256{types.u256_from_u64(10), types.u256_from_u64(20)}
	batch_data: [256]u8
	nft_test_build_batch_data(batch_data[:], ids[:], values[:])
	log := rpc.Log{topics = topics[:], data = batch_data[:]}
	ids_dst: [3]types.U256
	values_dst: [3]types.U256
	sentinel := types.u256_from_u64(777)
	ids_dst[2] = sentinel
	values_dst[2] = sentinel

	track: mem.Tracking_Allocator
	old := nft_test_track_start(&track)
	view, verr := erc1155_decode_transfer_batch_view(log)
	view_id0, id0_ok := erc1155_transfer_batch_view_id(view, 0)
	view_id1, id1_ok := erc1155_transfer_batch_view_id(view, 1)
	view_value0, val0_ok := erc1155_transfer_batch_view_value(view, 0)
	view_value1, val1_ok := erc1155_transfer_batch_view_value(view, 1)
	_, oob := erc1155_transfer_batch_view_id(view, 2)
	batch, berr := erc1155_decode_transfer_batch_log(log, ids_dst[:], values_dst[:])
	nft_test_track_stop(t, &track, old)
	testing.expect(t, verr == nil && berr == nil && id0_ok && id1_ok && val0_ok && val1_ok)
	testing.expect(t, !oob)
	testing.expect_value(t, view.operator, operator)
	testing.expect_value(t, view.from, from)
	testing.expect_value(t, view.to, to)
	testing.expect_value(t, view.count, 2)
	testing.expect_value(t, view_id0, ids[0])
	testing.expect_value(t, view_id1, ids[1])
	testing.expect_value(t, view_value0, values[0])
	testing.expect_value(t, view_value1, values[1])
	testing.expect_value(t, len(batch.ids), 2)
	testing.expect_value(t, len(batch.values), 2)
	testing.expect_value(t, batch.ids[0], ids[0])
	testing.expect_value(t, batch.ids[1], ids[1])
	testing.expect_value(t, batch.values[0], values[0])
	testing.expect_value(t, batch.values[1], values[1])
	testing.expect_value(t, ids_dst[2], sentinel)
	testing.expect_value(t, values_dst[2], sentinel)

	empty_data: [128]u8
	nft_test_write_u64(empty_data[:], 0, 64)
	nft_test_write_u64(empty_data[:], 32, 96)
	nft_test_write_u64(empty_data[:], 64, 0)
	nft_test_write_u64(empty_data[:], 96, 0)
	empty_log := rpc.Log{topics = topics[:], data = empty_data[:]}
	empty_view, everr := erc1155_decode_transfer_batch_view(empty_log)
	empty_buf: [0]types.U256
	empty_batch, eb_err := erc1155_decode_transfer_batch_log(empty_log, empty_buf[:], empty_buf[:])
	testing.expect(t, everr == nil && eb_err == nil)
	testing.expect_value(t, empty_view.count, 0)
	testing.expect_value(t, len(empty_batch.ids), 0)
	testing.expect_value(t, len(empty_batch.values), 0)

	small_ids: [1]types.U256
	small_values: [1]types.U256
	small_ids[0] = sentinel
	small_values[0] = sentinel
	_, small_err := erc1155_decode_transfer_batch_log(log, small_ids[:], values_dst[:])
	nft_test_expect_error(t, small_err, .Buffer_Too_Small)
	testing.expect_value(t, small_ids[0], sentinel)
	testing.expect_value(t, values_dst[0], values[0])
}

@(test)
test_nft_event_erc1155_batch_malformed :: proc(t: ^testing.T) {
	operator := nft_test_addr(NFT_TEST_ADDR_A_HEX)
	from := nft_test_addr(NFT_TEST_ADDR_B_HEX)
	to := nft_test_addr(NFT_TEST_ADDR_C_HEX)
	topics := [4]types.Hash{
		erc1155_transfer_batch_topic(),
		nft_test_topic_addr(operator),
		nft_test_topic_addr(from),
		nft_test_topic_addr(to),
	}
	ids := [2]types.U256{types.u256_from_u64(1), types.u256_from_u64(2)}
	values := [2]types.U256{types.u256_from_u64(3), types.u256_from_u64(4)}
	good_data: [256]u8
	nft_test_build_batch_data(good_data[:], ids[:], values[:])
	ids_dst: [2]types.U256
	values_dst: [2]types.U256
	sentinel := types.u256_from_u64(909)
	ids_dst[0] = sentinel
	values_dst[0] = sentinel

	bad_pad := topics
	bad_pad[2][0] = 1
	_, e1 := erc1155_decode_transfer_batch_view(rpc.Log{topics = bad_pad[:], data = good_data[:]})
	nft_test_expect_error(t, e1, .Invalid_Padding)
	_, e2 := erc1155_decode_transfer_batch_view(rpc.Log{topics = topics[:3], data = good_data[:]})
	nft_test_expect_error(t, e2, .Topic_Count_Mismatch)
	short_data := rpc.Log{topics = topics[:], data = good_data[:95]}
	_, e3 := erc1155_decode_transfer_batch_view(short_data)
	nft_test_expect_error(t, e3, .Input_Too_Short)
	bad_offset: [256]u8
	copy(bad_offset[:], good_data[:])
	nft_test_write_u64(bad_offset[:], 0, 32)
	_, e4 := erc1155_decode_transfer_batch_view(rpc.Log{topics = topics[:], data = bad_offset[:]})
	nft_test_expect_error(t, e4, .Invalid_Offset)
	copy(bad_offset[:], good_data[:])
	nft_test_write_u64(bad_offset[:], 32, 128)
	_, e5 := erc1155_decode_transfer_batch_view(rpc.Log{topics = topics[:], data = bad_offset[:]})
	nft_test_expect_error(t, e5, .Invalid_Offset)
	copy(bad_offset[:], good_data[:])
	bad_offset[0] = 1
	_, e6 := erc1155_decode_transfer_batch_view(rpc.Log{topics = topics[:], data = bad_offset[:]})
	nft_test_expect_error(t, e6, .Invalid_Offset)

	bad_len: [256]u8
	copy(bad_len[:], good_data[:])
	bad_len[64] = 1
	_, e7 := erc1155_decode_transfer_batch_view(rpc.Log{topics = topics[:], data = bad_len[:]})
	nft_test_expect_error(t, e7, .Invalid_Length)
	copy(bad_len[:], good_data[:])
	nft_test_write_u64(bad_len[:], 64, 20)
	_, e8 := erc1155_decode_transfer_batch_view(rpc.Log{topics = topics[:], data = bad_len[:]})
	nft_test_expect_error(t, e8, .Input_Too_Short)

	unequal: [256]u8
	nft_test_build_batch_data(unequal[:], ids[:], values[:1])
	// Point values offset canonically for ids[2] but encode one values item.
	nft_test_write_u64(unequal[:], 32, 160)
	_, e9 := erc1155_decode_transfer_batch_log(rpc.Log{topics = topics[:], data = unequal[:]}, ids_dst[:], values_dst[:])
	nft_test_expect_error(t, e9, .Invalid_Length)
	testing.expect_value(t, ids_dst[0], sentinel)
	testing.expect_value(t, values_dst[0], sentinel)

	truncated_values: [224]u8
	copy(truncated_values[:], good_data[:])
	_, e10 := erc1155_decode_transfer_batch_view(rpc.Log{topics = topics[:], data = truncated_values[:]})
	nft_test_expect_error(t, e10, .Input_Too_Short)
	trailing: [288]u8
	copy(trailing[:], good_data[:])
	_, e11 := erc1155_decode_transfer_batch_view(rpc.Log{topics = topics[:], data = trailing[:]})
	nft_test_expect_error(t, e11, .Invalid_Length)
}

@(test)
test_nft_event_erc1155_batch_rejects_aliases :: proc(t: ^testing.T) {
	operator := nft_test_addr(NFT_TEST_ADDR_A_HEX)
	from := nft_test_addr(NFT_TEST_ADDR_B_HEX)
	to := nft_test_addr(NFT_TEST_ADDR_C_HEX)
	topics := [4]types.Hash{
		erc1155_transfer_batch_topic(),
		nft_test_topic_addr(operator),
		nft_test_topic_addr(from),
		nft_test_topic_addr(to),
	}
	ids := [2]types.U256{types.u256_from_u64(11), types.u256_from_u64(22)}
	values := [2]types.U256{types.u256_from_u64(33), types.u256_from_u64(44)}
	data_buf: [256]u8
	nft_test_build_batch_data(data_buf[:], ids[:], values[:])
	log := rpc.Log{topics = topics[:], data = data_buf[:]}
	sentinel := types.u256_from_u64(999)

	overlap: [3]types.U256
	for &entry in overlap {
		entry = sentinel
	}
	_, oerr := erc1155_decode_transfer_batch_log(log, overlap[:2], overlap[1:])
	nft_test_expect_client_error(t, oerr, .Invalid_Params)
	for entry in overlap {
		testing.expect_value(t, entry, sentinel)
	}

	data_words: [8]types.U256
	nft_test_build_batch_data(([^]u8)(rawptr(&data_words[0]))[:256], ids[:], values[:])
	data_snapshot := data_words
	ids_dst: [2]types.U256
	values_dst: [2]types.U256
	ids_dst[0] = sentinel
	ids_dst[1] = sentinel
	values_dst[0] = sentinel
	values_dst[1] = sentinel
	data_view := ([^]u8)(rawptr(&data_words[0]))[:256]
	data_log := rpc.Log{topics = topics[:], data = data_view}
	_, derr := erc1155_decode_transfer_batch_log(data_log, data_words[:2], values_dst[:])
	nft_test_expect_client_error(t, derr, .Invalid_Params)
	testing.expect_value(t, data_words, data_snapshot)
	testing.expect_value(t, values_dst[0], sentinel)
	testing.expect_value(t, values_dst[1], sentinel)

	topic_words: [4]types.U256
	topic_view := ([^]types.Hash)(rawptr(&topic_words[0]))[:4]
	for i in 0 ..< 4 {
		topic_view[i] = topics[i]
	}
	topic_snapshot := topic_words
	topic_log := rpc.Log{topics = topic_view, data = data_buf[:]}
	_, terr := erc1155_decode_transfer_batch_log(topic_log, ids_dst[:], topic_words[:2])
	nft_test_expect_client_error(t, terr, .Invalid_Params)
	testing.expect_value(t, topic_words, topic_snapshot)
	testing.expect_value(t, ids_dst[0], sentinel)
	testing.expect_value(t, ids_dst[1], sentinel)

	_, eerr := erc1155_decode_transfer_batch_log(data_log, ids_dst[:], data_words[6:8])
	nft_test_expect_client_error(t, eerr, .Invalid_Params)
	testing.expect_value(t, data_words, data_snapshot)
	testing.expect_value(t, ids_dst[0], sentinel)
	testing.expect_value(t, ids_dst[1], sentinel)
}
