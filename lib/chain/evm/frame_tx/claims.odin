package evm_frame_tx

import types "onaz:chain/evm/types"

// Proof claim helpers. A claim is k (1 byte) || m (1 byte) || key (k bytes)
// || msg (m bytes); proof bytes follow it in a proof frame's data.

// claim_length validates the claim prefix of data and returns its byte
// length, so len(data) - claim_length(data) is the proof length.
@(require_results)
claim_length :: proc(data: []u8) -> (int, Error) {
	if len(data) < CLAIM_LENGTH_BYTES {
		return 0, .Claim_Too_Short
	}
	k := int(data[0])
	m := int(data[1])
	if k < CLAIM_KEY_MIN || k > CLAIM_KEY_MAX {
		return 0, .Claim_Key_Length
	}
	if m < CLAIM_MSG_MIN || m > CLAIM_MSG_MAX {
		return 0, .Claim_Msg_Length
	}
	end := CLAIM_LENGTH_BYTES + k + m
	if len(data) < end {
		return 0, .Claim_Truncated
	}
	nonzero := false
	for b in data[CLAIM_LENGTH_BYTES:CLAIM_LENGTH_BYTES + k] {
		if b != 0 {
			nonzero = true
			break
		}
	}
	if !nonzero {
		return 0, .Claim_Zero_Key
	}
	return end, .None
}

// claim_resolve_buf writes the resolved claim of data into out and returns
// its length. A msg of 32 or 40 zero bytes is replaced by the matching prefix
// of wide_sig_hash; every other msg is literal.
@(require_results)
claim_resolve_buf :: proc(data: []u8, wide_sig_hash: [WIDE_SIG_HASH_LEN]u8, out: []u8) -> (int, Error) {
	end, err := claim_length(data)
	if err != .None {
		return 0, err
	}
	if len(out) < end {
		return 0, .Buffer_Too_Small
	}
	copy(out[:end], data[:end])
	k := int(data[0])
	m := int(data[1])
	msg_start := CLAIM_LENGTH_BYTES + k
	all_zero := true
	for b in data[msg_start:end] {
		if b != 0 {
			all_zero = false
			break
		}
	}
	if all_zero && (m == SIG_HASH_LEN || m == WIDE_SIG_HASH_LEN) {
		wide := wide_sig_hash
		copy(out[msg_start:end], wide[:m])
	}
	return end, .None
}

// claim_resolve allocates and returns the resolved claim bytes.
@(require_results)
claim_resolve :: proc(data: []u8, wide_sig_hash: [WIDE_SIG_HASH_LEN]u8, allocator := context.allocator) -> ([]u8, Error) {
	end, err := claim_length(data)
	if err != .None {
		return nil, err
	}
	out, oerr := make([]u8, end, allocator)
	if oerr != nil {
		return nil, .Alloc_Failed
	}
	_, rerr := claim_resolve_buf(data, wide_sig_hash, out)
	if rerr != .None {
		delete(out, allocator)
		return nil, rerr
	}
	return out, .None
}

// claim_address_key returns the 32-byte left-padded key of an address.
claim_address_key :: proc(addr: types.Address) -> [32]u8 {
	key: [32]u8
	a := addr
	copy(key[12:], a[:])
	return key
}

// proof_data_reserve allocates a proof frame data slice with room for key,
// msg and a zero-filled proof of exactly proof_len bytes. Write the proof
// later with set_proof; the returned slice is owned by the caller.
@(require_results)
proof_data_reserve :: proc(key, msg: []u8, proof_len: int, allocator := context.allocator) -> ([]u8, Error) {
	if len(key) < CLAIM_KEY_MIN || len(key) > CLAIM_KEY_MAX {
		return nil, .Claim_Key_Length
	}
	if len(msg) < CLAIM_MSG_MIN || len(msg) > CLAIM_MSG_MAX {
		return nil, .Claim_Msg_Length
	}
	nonzero := false
	for b in key {
		if b != 0 {
			nonzero = true
			break
		}
	}
	if !nonzero {
		return nil, .Claim_Zero_Key
	}
	if proof_len < 0 || u64(proof_len) > MAX_PROOF_LEN {
		return nil, .Proof_Too_Large
	}
	claim_len := CLAIM_LENGTH_BYTES + len(key) + len(msg)
	if claim_len > max(int) - proof_len {
		return nil, .Overflow
	}
	total := claim_len + proof_len
	out, oerr := make([]u8, total, allocator)
	if oerr != nil {
		return nil, .Alloc_Failed
	}
	out[0] = u8(len(key))
	out[1] = u8(len(msg))
	copy(out[CLAIM_LENGTH_BYTES:], key)
	copy(out[CLAIM_LENGTH_BYTES + len(key):], msg)
	return out, .None
}

// set_proof writes proof into a proof frame's reserved trailing bytes. The
// length must equal the reserved length; the signature hash does not change.
@(require_results)
set_proof :: proc(tx: ^Frame_Tx, frame_index: int, proof: []u8) -> Error {
	if tx == nil || frame_index < 0 || frame_index >= len(tx.frames) {
		return .Frame_Index_Out_Of_Range
	}
	frame := &tx.frames[frame_index]
	if frame.mode != .Proof {
		return .Not_Proof_Frame
	}
	claim_len, cerr := claim_length(frame.data)
	if cerr != .None {
		return cerr
	}
	reserved := len(frame.data) - claim_len
	if len(proof) != reserved {
		return .Proof_Length_Mismatch
	}
	copy(frame.data[claim_len:], proof)
	return .None
}
