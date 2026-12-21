package client

import abi "onaz:chain/evm/abi"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

// Typed, allocation-free ERC-721 and ERC-1155 log decoders. Fixed-size events
// decode into value structs; TransferBatch exposes a borrowed log view and an
// optional caller-buffer typed path. All decoders strictly validate topic
// count/order, address padding, canonical ABI offsets/lengths and padding.

ERC721_Transfer :: struct {
	from:     types.Address,
	to:       types.Address,
	token_id: types.U256,
}

ERC721_Approval :: struct {
	owner:    types.Address,
	approved: types.Address,
	token_id: types.U256,
}

ERC721_Approval_For_All :: struct {
	owner:    types.Address,
	operator: types.Address,
	approved: bool,
}

ERC1155_Transfer_Single :: struct {
	operator: types.Address,
	from:     types.Address,
	to:       types.Address,
	id:       types.U256,
	value:    types.U256,
}

ERC1155_Approval_For_All :: struct {
	account:  types.Address,
	operator: types.Address,
	approved: bool,
}

// ERC1155_URI borrows value from the source log data; it is valid only while
// that log.data slice stays alive and unmodified.
ERC1155_URI :: struct {
	value: string,
	id:    types.U256,
}

// ERC1155_Transfer_Batch_View borrows encoded word slices from the source log
// data after full canonical validation. Use the accessor procs below.
ERC1155_Transfer_Batch_View :: struct {
	operator:     types.Address,
	from:         types.Address,
	to:           types.Address,
	count:        int,
	ids_words:    []u8,
	values_words: []u8,
}

// ERC1155_Transfer_Batch borrows ids and values from caller destination slices
// passed to erc1155_decode_transfer_batch_log. Both slices have equal length.
ERC1155_Transfer_Batch :: struct {
	operator: types.Address,
	from:     types.Address,
	to:       types.Address,
	ids:      []types.U256,
	values:   []types.U256,
}

@(private)
NFT_EVENT_WORD_BYTES :: 32

@(private, require_results)
nft_event_read_word :: proc(data: []u8, pos: int) -> ([32]u8, Error) {
	word: [32]u8
	if pos < 0 || pos > len(data) || len(data) - pos < NFT_EVENT_WORD_BYTES {
		return word, Error(abi.Error.Input_Too_Short)
	}
	copy(word[:], data[pos:pos + NFT_EVENT_WORD_BYTES])
	return word, nil
}

@(private, require_results)
nft_event_word_u256 :: proc(word: [32]u8) -> types.U256 {
	return types.u256_from_be_bytes(word)
}

@(private, require_results)
nft_event_topic_u256 :: proc(topic: types.Hash) -> types.U256 {
	t := topic
	return types.u256_from_be_bytes(t)
}

@(private, require_results)
nft_event_word_u64 :: proc(word: [32]u8) -> (u64, bool) {
	for i in 0 ..< 24 {
		if word[i] != 0 {
			return 0, false
		}
	}
	value: u64
	for i in 24 ..< 32 {
		value = (value << 8) | u64(word[i])
	}
	return value, true
}

@(private, require_results)
nft_event_topic_address :: proc(topic: types.Hash) -> (types.Address, Error) {
	for i in 0 ..< 12 {
		if topic[i] != 0 {
			return {}, Error(abi.Error.Invalid_Padding)
		}
	}
	address: types.Address
	t := topic
	copy(address[:], t[12:32])
	return address, nil
}

@(private, require_results)
nft_event_check_topic :: proc(log: rpc.Log, want_topic: types.Hash, want_count: int) -> Error {
	if len(log.topics) != want_count {
		return Error(abi.Error.Topic_Count_Mismatch)
	}
	if log.topics[0] != want_topic {
		return Error(abi.Error.Selector_Mismatch)
	}
	return nil
}

@(require_results)
erc721_transfer_topic :: proc() -> types.Hash {
	return abi.event_topic("Transfer(address,address,uint256)")
}

@(require_results)
erc721_approval_topic :: proc() -> types.Hash {
	return abi.event_topic("Approval(address,address,uint256)")
}

@(require_results)
erc721_approval_for_all_topic :: proc() -> types.Hash {
	return abi.event_topic("ApprovalForAll(address,address,bool)")
}

@(require_results)
erc1155_transfer_single_topic :: proc() -> types.Hash {
	return abi.event_topic("TransferSingle(address,address,address,uint256,uint256)")
}

@(require_results)
erc1155_transfer_batch_topic :: proc() -> types.Hash {
	return abi.event_topic("TransferBatch(address,address,address,uint256[],uint256[])")
}

@(require_results)
erc1155_uri_topic :: proc() -> types.Hash {
	return abi.event_topic("URI(string,uint256)")
}

@(require_results)
erc1155_approval_for_all_topic :: proc() -> types.Hash {
	return abi.event_topic("ApprovalForAll(address,address,bool)")
}

// erc721_decode_transfer_log decodes indexed-only ERC-721 Transfer logs: exact
// four topics, empty data, padded from/to topics and raw tokenId topic.
@(require_results)
erc721_decode_transfer_log :: proc(log: rpc.Log) -> (ERC721_Transfer, Error) {
	if terr := nft_event_check_topic(log, erc721_transfer_topic(), 4); terr != nil {
		return {}, terr
	}
	if len(log.data) != 0 {
		return {}, Error(abi.Error.Invalid_Length)
	}
	from, ferr := nft_event_topic_address(log.topics[1])
	if ferr != nil {
		return {}, ferr
	}
	to, terr := nft_event_topic_address(log.topics[2])
	if terr != nil {
		return {}, terr
	}
	return ERC721_Transfer{
		from     = from,
		to       = to,
		token_id = nft_event_topic_u256(log.topics[3]),
	}, nil
}

// erc721_decode_approval_log decodes indexed-only ERC-721 Approval logs: exact
// four topics, empty data, padded owner/approved topics and raw tokenId topic.
@(require_results)
erc721_decode_approval_log :: proc(log: rpc.Log) -> (ERC721_Approval, Error) {
	if terr := nft_event_check_topic(log, erc721_approval_topic(), 4); terr != nil {
		return {}, terr
	}
	if len(log.data) != 0 {
		return {}, Error(abi.Error.Invalid_Length)
	}
	owner, oerr := nft_event_topic_address(log.topics[1])
	if oerr != nil {
		return {}, oerr
	}
	approved, aerr := nft_event_topic_address(log.topics[2])
	if aerr != nil {
		return {}, aerr
	}
	return ERC721_Approval{
		owner    = owner,
		approved = approved,
		token_id = nft_event_topic_u256(log.topics[3]),
	}, nil
}

// erc721_decode_approval_for_all_log decodes ERC-721 ApprovalForAll logs:
// exact three topics, padded owner/operator and one canonical bool data word.
@(require_results)
erc721_decode_approval_for_all_log :: proc(log: rpc.Log) -> (ERC721_Approval_For_All, Error) {
	if terr := nft_event_check_topic(log, erc721_approval_for_all_topic(), 3); terr != nil {
		return {}, terr
	}
	owner, oerr := nft_event_topic_address(log.topics[1])
	if oerr != nil {
		return {}, oerr
	}
	operator, operr := nft_event_topic_address(log.topics[2])
	if operr != nil {
		return {}, operr
	}
	approved, berr := nft_wire_decode_bool_word(log.data)
	if berr != nil {
		return {}, berr
	}
	return ERC721_Approval_For_All{
		owner    = owner,
		operator = operator,
		approved = approved,
	}, nil
}

// erc1155_decode_transfer_single_log decodes TransferSingle logs: exact four
// topics, padded operator/from/to and exactly two data words id/value.
@(require_results)
erc1155_decode_transfer_single_log :: proc(log: rpc.Log) -> (ERC1155_Transfer_Single, Error) {
	if terr := nft_event_check_topic(log, erc1155_transfer_single_topic(), 4); terr != nil {
		return {}, terr
	}
	if len(log.data) < 2 * NFT_EVENT_WORD_BYTES {
		return {}, Error(abi.Error.Input_Too_Short)
	}
	if len(log.data) > 2 * NFT_EVENT_WORD_BYTES {
		return {}, Error(abi.Error.Invalid_Length)
	}
	operator, operr := nft_event_topic_address(log.topics[1])
	if operr != nil {
		return {}, operr
	}
	from, ferr := nft_event_topic_address(log.topics[2])
	if ferr != nil {
		return {}, ferr
	}
	to, terr := nft_event_topic_address(log.topics[3])
	if terr != nil {
		return {}, terr
	}
	id_word, iderr := nft_event_read_word(log.data, 0)
	if iderr != nil {
		return {}, iderr
	}
	value_word, verr := nft_event_read_word(log.data, NFT_EVENT_WORD_BYTES)
	if verr != nil {
		return {}, verr
	}
	return ERC1155_Transfer_Single{
		operator = operator,
		from     = from,
		to       = to,
		id       = nft_event_word_u256(id_word),
		value    = nft_event_word_u256(value_word),
	}, nil
}

// erc1155_decode_approval_for_all_log decodes ERC-1155 ApprovalForAll logs:
// exact three topics, padded account/operator and one canonical bool data word.
@(require_results)
erc1155_decode_approval_for_all_log :: proc(log: rpc.Log) -> (ERC1155_Approval_For_All, Error) {
	if terr := nft_event_check_topic(log, erc1155_approval_for_all_topic(), 3); terr != nil {
		return {}, terr
	}
	account, aerr := nft_event_topic_address(log.topics[1])
	if aerr != nil {
		return {}, aerr
	}
	operator, oerr := nft_event_topic_address(log.topics[2])
	if oerr != nil {
		return {}, oerr
	}
	approved, berr := nft_wire_decode_bool_word(log.data)
	if berr != nil {
		return {}, berr
	}
	return ERC1155_Approval_For_All{
		account  = account,
		operator = operator,
		approved = approved,
	}, nil
}

// erc1155_decode_uri_log decodes URI(string,uint256) logs: exact two topics
// and canonical single dynamic string data. Returned value borrows log.data.
@(require_results)
erc1155_decode_uri_log :: proc(log: rpc.Log) -> (ERC1155_URI, Error) {
	if terr := nft_event_check_topic(log, erc1155_uri_topic(), 2); terr != nil {
		return {}, terr
	}
	if len(log.data) < 2 * NFT_EVENT_WORD_BYTES {
		return {}, Error(abi.Error.Input_Too_Short)
	}
	offset_word, oerr := nft_event_read_word(log.data, 0)
	if oerr != nil {
		return {}, oerr
	}
	offset, offset_ok := nft_event_word_u64(offset_word)
	if !offset_ok || offset != NFT_EVENT_WORD_BYTES {
		return {}, Error(abi.Error.Invalid_Offset)
	}
	len_word, lerr := nft_event_read_word(log.data, NFT_EVENT_WORD_BYTES)
	if lerr != nil {
		return {}, lerr
	}
	length64, length_ok := nft_event_word_u64(len_word)
	if !length_ok {
		return {}, Error(abi.Error.Invalid_Length)
	}
	data_start := 2 * NFT_EVENT_WORD_BYTES
	remaining := u64(len(log.data) - data_start)
	if length64 > remaining {
		return {}, Error(abi.Error.Input_Too_Short)
	}
	padded := length64
	if rem := length64 % NFT_EVENT_WORD_BYTES; rem != 0 {
		padded += NFT_EVENT_WORD_BYTES - rem
	}
	if padded > remaining {
		return {}, Error(abi.Error.Input_Too_Short)
	}
	length := int(length64)
	padded_int := int(padded)
	for i in data_start + length ..< data_start + padded_int {
		if log.data[i] != 0 {
			return {}, Error(abi.Error.Invalid_Padding)
		}
	}
	if data_start + padded_int != len(log.data) {
		return {}, Error(abi.Error.Invalid_Length)
	}
	return ERC1155_URI{
		value = string(log.data[data_start:data_start + length]),
		id    = nft_event_topic_u256(log.topics[1]),
	}, nil
}

// erc1155_decode_transfer_batch_view validates TransferBatch canonical layout
// and returns a zero-allocation view borrowing word slices from log.data.
@(require_results)
erc1155_decode_transfer_batch_view :: proc(
	log: rpc.Log,
) -> (ERC1155_Transfer_Batch_View, Error) {
	if terr := nft_event_check_topic(log, erc1155_transfer_batch_topic(), 4); terr != nil {
		return {}, terr
	}
	if len(log.data) < 3 * NFT_EVENT_WORD_BYTES {
		return {}, Error(abi.Error.Input_Too_Short)
	}
	operator, operr := nft_event_topic_address(log.topics[1])
	if operr != nil {
		return {}, operr
	}
	from, ferr := nft_event_topic_address(log.topics[2])
	if ferr != nil {
		return {}, ferr
	}
	to, terr := nft_event_topic_address(log.topics[3])
	if terr != nil {
		return {}, terr
	}
	ids_offset_word, iowerr := nft_event_read_word(log.data, 0)
	if iowerr != nil {
		return {}, iowerr
	}
	ids_offset, ids_offset_ok := nft_event_word_u64(ids_offset_word)
	if !ids_offset_ok || ids_offset != 2 * NFT_EVENT_WORD_BYTES {
		return {}, Error(abi.Error.Invalid_Offset)
	}
	values_offset_word, vow := nft_event_read_word(log.data, NFT_EVENT_WORD_BYTES)
	if vow != nil {
		return {}, vow
	}
	values_offset, values_offset_ok := nft_event_word_u64(values_offset_word)
	ids_len_word, ilerr := nft_event_read_word(log.data, 2 * NFT_EVENT_WORD_BYTES)
	if ilerr != nil {
		return {}, ilerr
	}
	ids_len64, ids_len_ok := nft_event_word_u64(ids_len_word)
	if !ids_len_ok || ids_len64 > u64(max(int)) {
		return {}, Error(abi.Error.Invalid_Length)
	}
	ids_start := 3 * NFT_EVENT_WORD_BYTES
	max_ids := u64(len(log.data) - ids_start) / u64(NFT_EVENT_WORD_BYTES)
	if ids_len64 > max_ids {
		return {}, Error(abi.Error.Input_Too_Short)
	}
	ids_bytes := ids_len64 * u64(NFT_EVENT_WORD_BYTES)
	expected_values_offset := u64(ids_start) + ids_bytes
	if !values_offset_ok || values_offset != expected_values_offset {
		return {}, Error(abi.Error.Invalid_Offset)
	}
	if expected_values_offset > u64(len(log.data)) ||
		u64(len(log.data)) - expected_values_offset < u64(NFT_EVENT_WORD_BYTES) {
		return {}, Error(abi.Error.Input_Too_Short)
	}
	values_head := int(expected_values_offset)
	values_len_word, vlerr := nft_event_read_word(log.data, values_head)
	if vlerr != nil {
		return {}, vlerr
	}
	values_len64, values_len_ok := nft_event_word_u64(values_len_word)
	if !values_len_ok || values_len64 > u64(max(int)) {
		return {}, Error(abi.Error.Invalid_Length)
	}
	if values_len64 != ids_len64 {
		return {}, Error(abi.Error.Invalid_Length)
	}
	values_start := values_head + NFT_EVENT_WORD_BYTES
	max_values := u64(len(log.data) - values_start) / u64(NFT_EVENT_WORD_BYTES)
	if values_len64 > max_values {
		return {}, Error(abi.Error.Input_Too_Short)
	}
	values_bytes := values_len64 * u64(NFT_EVENT_WORD_BYTES)
	if values_start + int(values_bytes) != len(log.data) {
		return {}, Error(abi.Error.Invalid_Length)
	}
	count := int(ids_len64)
	return ERC1155_Transfer_Batch_View{
		operator     = operator,
		from         = from,
		to           = to,
		count        = count,
		ids_words    = log.data[ids_start:ids_start + int(ids_bytes)],
		values_words = log.data[values_start:values_start + int(values_bytes)],
	}, nil
}

@(private, require_results)
nft_event_view_word_u256 :: proc(words: []u8, index: int) -> (types.U256, bool) {
	if index < 0 {
		return {}, false
	}
	pos := index * NFT_EVENT_WORD_BYTES
	if pos < 0 || pos > len(words) || len(words) - pos < NFT_EVENT_WORD_BYTES {
		return {}, false
	}
	word: [32]u8
	copy(word[:], words[pos:pos + NFT_EVENT_WORD_BYTES])
	return types.u256_from_be_bytes(word), true
}

// erc1155_transfer_batch_view_id decodes one borrowed batch id by index.
@(require_results)
erc1155_transfer_batch_view_id :: proc(
	view: ERC1155_Transfer_Batch_View,
	index: int,
) -> (types.U256, bool) {
	if index < 0 || index >= view.count {
		return {}, false
	}
	return nft_event_view_word_u256(view.ids_words, index)
}

// erc1155_transfer_batch_view_value decodes one borrowed batch value by index.
@(require_results)
erc1155_transfer_batch_view_value :: proc(
	view: ERC1155_Transfer_Batch_View,
	index: int,
) -> (types.U256, bool) {
	if index < 0 || index >= view.count {
		return {}, false
	}
	return nft_event_view_word_u256(view.values_words, index)
}

@(private, require_results)
nft_event_batch_outputs_alias :: proc(
	log: rpc.Log,
	ids_ptr, values_ptr: rawptr,
	write_bytes, topic_bytes: int,
) -> bool {
	if nft_wire_ranges_overlap(ids_ptr, write_bytes, values_ptr, write_bytes) {
		return true
	}
	data_ptr := raw_data(log.data)
	data_len := len(log.data)
	if nft_wire_ranges_overlap(ids_ptr, write_bytes, data_ptr, data_len) ||
		nft_wire_ranges_overlap(values_ptr, write_bytes, data_ptr, data_len) {
		return true
	}
	topics_ptr := raw_data(log.topics)
	if nft_wire_ranges_overlap(ids_ptr, write_bytes, topics_ptr, topic_bytes) ||
		nft_wire_ranges_overlap(values_ptr, write_bytes, topics_ptr, topic_bytes) {
		return true
	}
	return false
}

// erc1155_decode_transfer_batch_log validates the batch, rejects overlapping
// destination prefixes or aliases with log data/topics before writes, writes
// equal-length ids/values into caller buffers and returns views borrowing them.
@(require_results)
erc1155_decode_transfer_batch_log :: proc(
	log: rpc.Log,
	ids_dst: []types.U256,
	values_dst: []types.U256,
) -> (ERC1155_Transfer_Batch, Error) {
	view, verr := erc1155_decode_transfer_batch_view(log)
	if verr != nil {
		return {}, verr
	}
	if len(ids_dst) < view.count || len(values_dst) < view.count {
		return {}, Error(abi.Error.Buffer_Too_Small)
	}
	if view.count < 0 || view.count > max(int) / size_of(types.U256) ||
		len(log.topics) > max(int) / size_of(types.Hash) {
		return {}, Error(Client_Error.Invalid_Params)
	}
	write_bytes := view.count * size_of(types.U256)
	topic_bytes := len(log.topics) * size_of(types.Hash)
	if nft_event_batch_outputs_alias(log, raw_data(ids_dst), raw_data(values_dst), write_bytes, topic_bytes) {
		return {}, Error(Client_Error.Invalid_Params)
	}
	for i in 0 ..< view.count {
		id, id_ok := erc1155_transfer_batch_view_id(view, i)
		value, value_ok := erc1155_transfer_batch_view_value(view, i)
		if !id_ok || !value_ok {
			return {}, Error(abi.Error.Invalid_Length)
		}
		ids_dst[i] = id
		values_dst[i] = value
	}
	return ERC1155_Transfer_Batch{
		operator = view.operator,
		from     = view.from,
		to       = view.to,
		ids      = ids_dst[:view.count],
		values   = values_dst[:view.count],
	}, nil
}
