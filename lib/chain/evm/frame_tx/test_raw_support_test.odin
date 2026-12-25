package evm_frame_tx

import types "onaz:chain/evm/types"

// Test-only raw RLP construction helpers. They reuse the package's unchecked
// Writer because callers always provide an exact or oversized stack buffer.

@(private)
test_write_u64_item :: proc(out: []u8, v: u64) -> []u8 {
	w := Writer{buf = out}
	w_u64(&w, v)
	return out[:w.pos]
}

@(private)
test_write_bytes_item :: proc(out: []u8, data: []u8) -> []u8 {
	w := Writer{buf = out}
	w_rlp_bytes(&w, data)
	return out[:w.pos]
}

@(private)
test_write_list_raw :: proc(out: []u8, items: [][]u8) -> []u8 {
	payload := 0
	for item in items {
		payload += len(item)
	}
	w := Writer{buf = out}
	w_header(&w, true, payload)
	for item in items {
		w_bytes_raw(&w, item)
	}
	return out[:w.pos]
}

@(private)
test_write_frame_item :: proc(
	out: []u8,
	mode_raw: u8,
	flags_raw: u8,
	target_bytes: []u8,
	execution: u64,
	state: u64,
	value_item: []u8,
	data: []u8,
) -> []u8 {
	payload_buf: [512]u8 = ---
	pw := Writer{buf = payload_buf[:]}
	w_u8(&pw, mode_raw)
	w_u8(&pw, flags_raw)
	w_rlp_bytes(&pw, target_bytes)
	limits_payload := u64_enc_len(execution) + u64_enc_len(state)
	w_header(&pw, true, limits_payload)
	w_u64(&pw, execution)
	w_u64(&pw, state)
	w_bytes_raw(&pw, value_item)
	w_rlp_bytes(&pw, data)
	out_w := Writer{buf = out}
	w_header(&out_w, true, pw.pos)
	w_bytes_raw(&out_w, payload_buf[:pw.pos])
	return out[:out_w.pos]
}

@(private)
test_compose_typed_tx :: proc(items: [][]u8, allocator := context.allocator) -> []u8 {
	payload := 0
	for item in items {
		payload += len(item)
	}
	total := 1 + header_byte_len(payload) + payload
	out, oerr := make([]u8, total, allocator)
	if oerr != nil {
		return nil
	}
	w := Writer{buf = out}
	w_byte(&w, FRAME_TX_TYPE)
	w_header(&w, true, payload)
	for item in items {
		w_bytes_raw(&w, item)
	}
	return out
}

@(private)
Raw_Parts :: struct {
	chain:      []u8,
	nonce_keys: []u8,
	nonce:      []u8,
	sender:     []u8,
	frames:     []u8,
	fees:       []u8,
	blobs:      []u8,
}

@(private)
test_raw_from_parts :: proc(parts: Raw_Parts, allocator := context.allocator) -> []u8 {
	chain_buf: [9]u8 = ---
	nonce_buf: [9]u8 = ---
	sender_bytes: [20]u8
	sender_buf: [22]u8 = ---
	empty_list := [1]u8{0xc0}
	fee0_buf: [9]u8 = ---
	fee1_buf: [9]u8 = ---
	fees_list_buf: [12]u8 = ---
	fee_items := [2][]u8{test_write_u64_item(fee0_buf[:], 0), test_write_u64_item(fee1_buf[:], 0)}
	chain_item := parts.chain if len(parts.chain) > 0 else test_write_u64_item(chain_buf[:], 1)
	nonce_keys_item := parts.nonce_keys if len(parts.nonce_keys) > 0 else empty_list[:]
	nonce_item := parts.nonce if len(parts.nonce) > 0 else test_write_u64_item(nonce_buf[:], 0)
	sender_item := parts.sender if len(parts.sender) > 0 else test_write_bytes_item(sender_buf[:], sender_bytes[:])
	frames_item := parts.frames if len(parts.frames) > 0 else empty_list[:]
	fees_item := parts.fees if len(parts.fees) > 0 else test_write_list_raw(fees_list_buf[:], fee_items[:])
	blobs_item := parts.blobs if len(parts.blobs) > 0 else empty_list[:]
	return test_compose_typed_tx(
		[][]u8{chain_item, nonce_keys_item, nonce_item, sender_item, frames_item, fees_item, blobs_item},
		allocator,
	)
}

@(private)
test_minimal_tx_raw :: proc(frames_item, blobs_item: []u8, allocator := context.allocator) -> []u8 {
	return test_raw_from_parts(Raw_Parts{frames = frames_item, blobs = blobs_item}, allocator)
}

@(private)
test_minimal_frame_bytes :: proc() -> [9]u8 {
	return [9]u8{0xc8, 0x80, 0x80, 0x80, 0xc2, 0x80, 0x80, 0x80, 0x80}
}

@(private)
test_one_blob_list :: proc(out: []u8, hash: []u8) -> []u8 {
	item_buf: [34]u8 = ---
	item := test_write_bytes_item(item_buf[:], hash)
	return test_write_list_raw(out, [][]u8{item})
}

@(private, require_results)
test_valid_decode_raw :: proc(allocator := context.allocator) -> []u8 {
	frame_bytes := test_minimal_frame_bytes()
	frame_list_buf: [16]u8 = ---
	frames := test_write_list_raw(frame_list_buf[:], [][]u8{frame_bytes[:]})
	hash: [32]u8
	hash[0] = VERSIONED_HASH_VERSION_KZG
	hash[31] = 7
	blobs_buf: [40]u8 = ---
	blobs := test_one_blob_list(blobs_buf[:], hash[:])
	return test_minimal_tx_raw(frames, blobs, allocator)
}

@(private)
test_value_item_u256 :: proc(out: []u8, v: types.U256) -> []u8 {
	w := Writer{buf = out}
	w_u256(&w, v)
	return out[:w.pos]
}
