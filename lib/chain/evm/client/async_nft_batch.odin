package client

import "core:strings"
import abi "onaz:chain/evm/abi"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

// Typed asynchronous and browser ERC-1155 balanceOfBatch reads over
// rpc.Async_Session and browser adapter descriptors. Requests borrow the
// query until begin returns; request encoding and result decoding write into
// caller buffers with no per-item allocation. The result destination receives
// the decoded values in query order and stays untouched on every error.

Async_ERC1155_Balance_Of_Batch_Query :: struct {
	token:    types.Address,
	accounts: []types.Address,
	ids:      []types.U256,
	block:    rpc.Block_Tag,
}

@(private)
ASYNC_NFT_BATCH_SELECTOR :: [4]u8{0x4e, 0x12, 0x73, 0xf4}

@(private)
ASYNC_NFT_BATCH_SELECTOR_HEX :: "4e1273f4"

@(private)
ASYNC_NFT_BATCH_WORD_BYTES :: 32

@(private)
ASYNC_NFT_BATCH_BASE_BYTES :: 4 + 2 * 32 + 2 * 32

@(private)
ASYNC_NFT_BATCH_ITEM_BYTES :: 2 * 32

// async_erc1155_balance_of_batch_required_bytes_for computes the exact
// balanceOfBatch calldata length for count pairs. Negative or overflowing
// counts return Out_Of_Range.
@(require_results)
async_erc1155_balance_of_batch_required_bytes_for :: proc(count: int) -> (int, Error) {
	if count < 0 {
		return 0, Error(abi.Error.Out_Of_Range)
	}
	ucount := u64(count)
	base := u64(ASYNC_NFT_BATCH_BASE_BYTES)
	per := u64(ASYNC_NFT_BATCH_ITEM_BYTES)
	// Bound the count before multiplying: base <= max(int) and the division
	// leaves a quotient whose product with per fits in max(int)-base, so both
	// the u64 product/addition and the final int cast cannot overflow.
	if ucount > (u64(max(int)) - base) / per {
		return 0, Error(abi.Error.Out_Of_Range)
	}
	return int(base + ucount * per), nil
}

// async_erc1155_balance_of_batch_required_bytes validates equal-length,
// non-nil arrays and returns the exact calldata size for the pair.
@(require_results)
async_erc1155_balance_of_batch_required_bytes :: proc(
	accounts: []types.Address,
	ids: []types.U256,
) -> (int, Error) {
	if len(accounts) != len(ids) {
		return 0, Error(Client_Error.Invalid_Params)
	}
	if len(accounts) > 0 && (raw_data(accounts) == nil || raw_data(ids) == nil) {
		return 0, Error(Client_Error.Invalid_Params)
	}
	return async_erc1155_balance_of_batch_required_bytes_for(len(accounts))
}

@(private, require_results)
async_nft_batch_aliases_dst :: proc(
	accounts: []types.Address,
	ids: []types.U256,
	dst: []u8,
) -> bool {
	if len(dst) == 0 {
		return false
	}
	if raw_data(dst) == nil {
		return true
	}
	dst_ptr := raw_data(dst)
	if len(accounts) > 0 {
		if nft_wire_ranges_overlap(
			raw_data(accounts),
			len(accounts) * size_of(types.Address),
			dst_ptr,
			len(dst),
		) {
			return true
		}
	}
	if len(ids) > 0 {
		if nft_wire_ranges_overlap(
			raw_data(ids),
			len(ids) * size_of(types.U256),
			dst_ptr,
			len(dst),
		) {
			return true
		}
	}
	return false
}

// async_erc1155_balance_of_batch_calldata_buf writes canonical
// balanceOfBatch(address[],uint256[]) calldata into dst and returns the
// written prefix. Unequal arrays, overflow, short destinations and aliasing
// destinations are rejected before the first write.
@(require_results)
async_erc1155_balance_of_batch_calldata_buf :: proc(
	accounts: []types.Address,
	ids: []types.U256,
	dst: []u8,
) -> ([]u8, Error) {
	total, lerr := async_erc1155_balance_of_batch_required_bytes(accounts, ids)
	if lerr != nil {
		return nil, lerr
	}
	if len(dst) < total {
		return nil, Error(abi.Error.Buffer_Too_Small)
	}
	if async_nft_batch_aliases_dst(accounts, ids, dst) {
		return nil, Error(Client_Error.Invalid_Params)
	}
	out := dst[:total]
	async_nft_write_selector(out, ASYNC_NFT_BATCH_SELECTOR)
	count := len(accounts)
	accounts_pos := 4 + 2 * ASYNC_NFT_BATCH_WORD_BYTES
	ids_pos := accounts_pos + ASYNC_NFT_BATCH_WORD_BYTES + count * ASYNC_NFT_BATCH_WORD_BYTES
	nft_wire_write_u64(out, 4, u64(2 * ASYNC_NFT_BATCH_WORD_BYTES))
	nft_wire_write_u64(out, 36, u64(ids_pos - 4))
	nft_wire_write_u64(out, accounts_pos, u64(count))
	for account, i in accounts {
		nft_wire_write_address(out, accounts_pos + 32 + i * 32, account)
	}
	nft_wire_write_u64(out, ids_pos, u64(count))
	for id, i in ids {
		nft_wire_write_u256(out, ids_pos + 32 + i * 32, id)
	}
	return out, nil
}

@(private, require_results)
async_nft_batch_prevalidated_nibble :: proc(c: u8) -> u8 {
	switch c {
	case '0' ..= '9':
		return c - '0'
	case 'a' ..= 'f':
		return c - 'a' + 10
	case 'A' ..= 'F':
		return c - 'A' + 10
	}
	// Preflight rejects every non-hex byte before this total decoder runs.
	return 0
}

@(private, require_results)
async_nft_batch_decode_word_hex :: proc(word_hex: string) -> [32]u8 {
	word: [32]u8
	// Callers preflight exact 32-byte slices and all nibbles before decoding.
	for i in 0 ..< 32 {
		hi := async_nft_batch_prevalidated_nibble(word_hex[2 * i])
		lo := async_nft_batch_prevalidated_nibble(word_hex[2 * i + 1])
		word[i] = (hi << 4) | lo
	}
	return word
}

@(private)
async_nft_batch_write_word_hex :: proc(b: ^strings.Builder, word: []u8) {
	digits := types.HEX_DIGITS_LOWER
	for value in word {
		strings.write_byte(b, digits[value >> 4])
		strings.write_byte(b, digits[value & 0x0f])
	}
}

@(private)
async_nft_batch_params :: proc(user: rawptr, b: ^strings.Builder) {
	q := (^Async_ERC1155_Balance_Of_Batch_Query)(user)
	if q == nil {
		return
	}
	if _, lerr := async_erc1155_balance_of_batch_required_bytes(q.accounts, q.ids); lerr != nil {
		return
	}
	count := len(q.accounts)
	// required_bytes validated count so 96 + count*32 fits int; cast after
	// that bound keeps the offset word computation overflow-free.
	rpc.write_param_sep(b)
	strings.write_byte(b, '{')
	rpc.write_object_key(b, "to")
	rpc.param_address(b, q.token)
	rpc.write_object_key(b, "data")
	rpc.write_param_sep(b)
	strings.write_string(b, "\"0x")
	strings.write_string(b, ASYNC_NFT_BATCH_SELECTOR_HEX)
	word: [32]u8
	nft_wire_write_u64(word[:], 0, u64(2 * ASYNC_NFT_BATCH_WORD_BYTES))
	async_nft_batch_write_word_hex(b, word[:])
	nft_wire_write_u64(word[:], 0, u64(96) + u64(count) * u64(ASYNC_NFT_BATCH_WORD_BYTES))
	async_nft_batch_write_word_hex(b, word[:])
	nft_wire_write_u64(word[:], 0, u64(count))
	async_nft_batch_write_word_hex(b, word[:])
	for account in q.accounts {
		nft_wire_write_address(word[:], 0, account)
		async_nft_batch_write_word_hex(b, word[:])
	}
	nft_wire_write_u64(word[:], 0, u64(count))
	async_nft_batch_write_word_hex(b, word[:])
	for id in q.ids {
		bytes := types.u256_to_be_bytes(id)
		async_nft_batch_write_word_hex(b, bytes[:])
	}
	strings.write_byte(b, '"')
	strings.write_byte(b, '}')
	rpc.param_block_tag(b, async_read_block_tag(q.block, .Latest))
}

// async_erc1155_balance_of_batch_request builds the balanceOfBatch eth_call
// descriptor. Equal arrays are required; q must outlive and stay unchanged
// until the begin call returns.
@(require_results)
async_erc1155_balance_of_batch_request :: proc(
	q: ^Async_ERC1155_Balance_Of_Batch_Query,
) -> Async_Read_Request {
	if q == nil {
		return {}
	}
	if _, lerr := async_erc1155_balance_of_batch_required_bytes(q.accounts, q.ids); lerr != nil {
		return {}
	}
	return Async_Read_Request{
		method = "eth_call",
		user   = q,
		build  = async_nft_batch_params,
	}
}

@(private, require_results)
async_nft_batch_result_aliases :: proc(
	q: ^Async_ERC1155_Balance_Of_Batch_Query,
	result: string,
	dst: []types.U256,
) -> bool {
	write_bytes := len(q.accounts) * size_of(types.U256)
	dst_ptr := raw_data(dst)
	if nft_wire_ranges_overlap(dst_ptr, write_bytes, rawptr(raw_data(result)), len(result)) {
		return true
	}
	if nft_wire_ranges_overlap(
		dst_ptr,
		write_bytes,
		raw_data(q.accounts),
		len(q.accounts) * size_of(types.Address),
	) {
		return true
	}
	return nft_wire_ranges_overlap(
		dst_ptr,
		write_bytes,
		raw_data(q.ids),
		len(q.ids) * size_of(types.U256),
	)
}

// async_erc1155_balance_of_batch_result strictly decodes a balanceOfBatch raw
// JSON result into caller-provided dst. The returned slice borrows dst;
// results must have canonical offset 32, exact query count, exact total byte
// length and valid hex. Plain unescaped JSON allocates nothing; escaped JSON
// uses a temporary allocation released before return. Errors leave dst
// untouched.
@(require_results)
async_erc1155_balance_of_batch_result :: proc(
	q: ^Async_ERC1155_Balance_Of_Batch_Query,
	result: string,
	dst: []types.U256,
	allocator := context.allocator,
) -> ([]types.U256, Error) {
	if q == nil {
		return nil, Error(Client_Error.Invalid_Params)
	}
	if _, lerr := async_erc1155_balance_of_batch_required_bytes(q.accounts, q.ids); lerr != nil {
		return nil, lerr
	}
	expected := len(q.accounts)
	inner, owned, jerr := async_read_json_string(result, allocator)
	if jerr != nil {
		return nil, jerr
	}
	defer if owned {
		delete(inner, allocator)
	}
	if len(inner) < 2 || inner[0] != '0' || (inner[1] != 'x' && inner[1] != 'X') {
		return nil, Error(rpc.Decode_Error.Invalid_Hex)
	}
	hexpart := inner[2:]
	if len(hexpart) % 2 != 0 {
		return nil, Error(rpc.Decode_Error.Invalid_Hex)
	}
	for i in 0 ..< len(hexpart) {
		if _, ok := types.hex_nibble(hexpart[i]); !ok {
			return nil, Error(rpc.Decode_Error.Invalid_Hex)
		}
	}
	byte_len := len(hexpart) / 2
	if byte_len < ASYNC_NFT_BATCH_WORD_BYTES {
		return nil, Error(abi.Error.Input_Too_Short)
	}
	offset_word := async_nft_batch_decode_word_hex(hexpart[:64])
	offset, oerr := abi.word_to_u64(offset_word[:], 0)
	if oerr != .None || offset != 32 {
		return nil, Error(abi.Error.Invalid_Offset)
	}
	if byte_len < 2 * ASYNC_NFT_BATCH_WORD_BYTES {
		return nil, Error(abi.Error.Input_Too_Short)
	}
	count_word := async_nft_batch_decode_word_hex(hexpart[64:128])
	count64, cerr := abi.word_to_u64(count_word[:], 0)
	if cerr != .None {
		return nil, Error(cerr)
	}
	if count64 != u64(expected) {
		return nil, Error(abi.Error.Invalid_Length)
	}
	// Query validation bounds total calldata to max(int), so expected is at
	// most (max(int)-132)/64 and expected*32 cannot overflow int.
	required := 2 * ASYNC_NFT_BATCH_WORD_BYTES + expected * ASYNC_NFT_BATCH_WORD_BYTES
	if byte_len < required {
		return nil, Error(abi.Error.Input_Too_Short)
	}
	if byte_len > required {
		return nil, Error(abi.Error.Invalid_Length)
	}
	if len(dst) < expected {
		return nil, Error(abi.Error.Buffer_Too_Small)
	}
	if expected > 0 && raw_data(dst) == nil {
		return nil, Error(Client_Error.Invalid_Params)
	}
	if expected > 0 && async_nft_batch_result_aliases(q, result, dst) {
		return nil, Error(Client_Error.Invalid_Params)
	}
	for i in 0 ..< expected {
		start := (2 * ASYNC_NFT_BATCH_WORD_BYTES + i * ASYNC_NFT_BATCH_WORD_BYTES) * 2
		word := async_nft_batch_decode_word_hex(hexpart[start:start + 64])
		dst[i] = types.u256_from_be_bytes(word)
	}
	return dst[:expected], nil
}
