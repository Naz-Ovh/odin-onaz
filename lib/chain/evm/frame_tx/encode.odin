package evm_frame_tx

// EIP-8141 payload encoding: type byte 0x06 followed by canonical RLP of
// [chain_id, nonce_keys, nonce, sender, frames, fees, blob_versioned_hashes].
// encoded_len makes one checked size pass; encode_buf writes without
// allocating; encode makes one exact-size allocation.

@(private)
Encode_Layout :: struct {
	total:                int,
	payload_len:          int,
	frames_payload_len:   int,
	fees_payload_len:     int,
	blobs_payload_len:    int,
}

@(private)
Frame_Plan :: struct {
	payload_len: int,
	data_len:    int,
	flags_raw:   u8,
	claim_len:   int,
	proof_len:   int,
	elided:      bool,
}

@(private, require_results)
plan_frame :: proc(frame: ^Frame, eliding: bool) -> (plan: Frame_Plan, err: Error) {
	plan.flags_raw = flags_raw(frame.flags)
	plan.data_len = len(frame.data)
	proof_mode := frame.mode == .Proof
	already_elided := (plan.flags_raw & ELIDED_FLAG) != 0
	if eliding && proof_mode && !already_elided {
		claim_len, cerr := claim_length(frame.data)
		if cerr != .None {
			return plan, cerr
		}
		proof_len := len(frame.data) - claim_len
		if u64(proof_len) > MAX_PROOF_LEN {
			return plan, .Proof_Too_Large
		}
		plan.claim_len = claim_len
		plan.proof_len = proof_len
		plan.flags_raw |= ELIDED_FLAG
		plan.elided = true
		plan.data_len = claim_len + 4
	}
	payload := 0
	len_accum(&payload, u64_enc_len(u64(u8(frame.mode)))) or_return
	len_accum(&payload, u64_enc_len(u64(plan.flags_raw))) or_return
	len_accum(&payload, 1 if frame.target == nil else 21) or_return
	limits_payload := u64_enc_len(frame.limits.execution) + u64_enc_len(frame.limits.state)
	limits_len, lerr := checked_list_len(limits_payload)
	if lerr != .None {
		return plan, lerr
	}
	len_accum(&payload, limits_len) or_return
	len_accum(&payload, u256_enc_len(frame.value)) or_return
	data_len: int
	if plan.elided {
		data_len, lerr = checked_raw_bytes_len(plan.data_len)
	} else {
		data_len, lerr = checked_bytes_len(frame.data)
	}
	if lerr != .None {
		return plan, lerr
	}
	len_accum(&payload, data_len) or_return
	plan.payload_len = payload
	return plan, .None
}

@(private, require_results)
layout_tx :: proc(tx: ^Frame_Tx, eliding: bool) -> (l: Encode_Layout, err: Error) {
	if tx == nil {
		return l, .Invalid_Rlp
	}
	payload := 0
	len_accum(&payload, u256_enc_len(tx.chain_id)) or_return
	len_accum(&payload, 1) or_return // empty nonce_keys list
	len_accum(&payload, u64_enc_len(tx.nonce)) or_return
	len_accum(&payload, 21) or_return // 20-byte sender bytestring
	frames_payload := 0
	for frame in tx.frames {
		f := frame
		plan, perr := plan_frame(&f, eliding)
		if perr != .None {
			return l, perr
		}
		item_len, ierr := checked_list_len(plan.payload_len)
		if ierr != .None {
			return l, ierr
		}
		len_accum(&frames_payload, item_len) or_return
	}
	l.frames_payload_len = frames_payload
	frames_len, ferr := checked_list_len(frames_payload)
	if ferr != .None {
		return l, ferr
	}
	len_accum(&payload, frames_len) or_return
	l.fees_payload_len = u256_enc_len(tx.max_fee) + u256_enc_len(tx.max_priority_fee_per_gas)
	fees_len, feerr := checked_list_len(l.fees_payload_len)
	if feerr != .None {
		return l, feerr
	}
	len_accum(&payload, fees_len) or_return
	if len(tx.blob_versioned_hashes) > max(int) / 33 {
		return l, .Overflow
	}
	l.blobs_payload_len = len(tx.blob_versioned_hashes) * 33
	blobs_len, berr := checked_list_len(l.blobs_payload_len)
	if berr != .None {
		return l, berr
	}
	len_accum(&payload, blobs_len) or_return
	l.payload_len = payload
	body, cerr := checked_list_len(payload)
	if cerr != .None {
		return l, cerr
	}
	total, terr := add_len(1, body)
	if terr != .None {
		return l, terr
	}
	l.total = total
	return l, .None
}

@(private, require_results)
frame_payload_len_full :: proc(frame: ^Frame) -> int {
	payload := u64_enc_len(u64(u8(frame.mode)))
	payload += u64_enc_len(u64(flags_raw(frame.flags)))
	payload += 1 if frame.target == nil else 21
	limits_payload := u64_enc_len(frame.limits.execution) + u64_enc_len(frame.limits.state)
	payload += limits_payload + header_byte_len(limits_payload)
	payload += u256_enc_len(frame.value)
	if len(frame.data) == 1 && frame.data[0] < 0x80 {
		payload += 1
	} else {
		payload += len(frame.data) + header_byte_len(len(frame.data))
	}
	return payload
}

@(private)
write_frame_full :: proc(w: ^Writer, frame: ^Frame) {
	payload_len := frame_payload_len_full(frame)
	w_header(w, true, payload_len)
	w_u8(w, u8(frame.mode))
	w_u8(w, flags_raw(frame.flags))
	if addr, ok := frame.target.?; ok {
		a := addr
		w_rlp_bytes(w, a[:])
	} else {
		w_byte(w, 0x80)
	}
	limits_payload := u64_enc_len(frame.limits.execution) + u64_enc_len(frame.limits.state)
	w_header(w, true, limits_payload)
	w_u64(w, frame.limits.execution)
	w_u64(w, frame.limits.state)
	w_u256(w, frame.value)
	w_rlp_bytes(w, frame.data)
}

@(private)
write_tx :: proc(out: []u8, tx: ^Frame_Tx, layout: ^Encode_Layout) -> Error {
	w := Writer{buf = out}
	w_byte(&w, FRAME_TX_TYPE)
	w_header(&w, true, layout.payload_len)
	w_u256(&w, tx.chain_id)
	w_byte(&w, 0xc0)
	w_u64(&w, tx.nonce)
	sender := tx.sender
	w_rlp_bytes(&w, sender[:])
	w_header(&w, true, layout.frames_payload_len)
	for i in 0 ..< len(tx.frames) {
		write_frame_full(&w, &tx.frames[i])
	}
	w_header(&w, true, layout.fees_payload_len)
	w_u256(&w, tx.max_fee)
	w_u256(&w, tx.max_priority_fee_per_gas)
	w_header(&w, true, layout.blobs_payload_len)
	for h in tx.blob_versioned_hashes {
		hash := h
		w_rlp_bytes(&w, hash[:])
	}
	if w.pos != layout.total {
		return .Invalid_Rlp
	}
	return .None
}

// encoded_len returns the exact raw transaction size including the type byte.
@(require_results)
encoded_len :: proc(tx: ^Frame_Tx) -> (int, Error) {
	layout, lerr := layout_tx(tx, false)
	if lerr != .None {
		return 0, lerr
	}
	return layout.total, .None
}

// encode_buf writes the raw transaction into dst without allocating and
// returns the written prefix. A short dst yields Buffer_Too_Small untouched.
@(require_results)
encode_buf :: proc(tx: ^Frame_Tx, dst: []u8) -> ([]u8, Error) {
	layout, lerr := layout_tx(tx, false)
	if lerr != .None {
		return nil, lerr
	}
	if len(dst) < layout.total {
		return nil, .Buffer_Too_Small
	}
	out := dst[:layout.total]
	if werr := write_tx(out, tx, &layout); werr != .None {
		return nil, werr
	}
	return out, .None
}

// encode returns an owned copy of the raw transaction bytes.
@(require_results)
encode :: proc(tx: ^Frame_Tx, allocator := context.allocator) -> ([]u8, Error) {
	layout, lerr := layout_tx(tx, false)
	if lerr != .None {
		return nil, lerr
	}
	out, oerr := make([]u8, layout.total, allocator)
	if oerr != nil {
		return nil, .Alloc_Failed
	}
	if werr := write_tx(out, tx, &layout); werr != .None {
		delete(out, allocator)
		return nil, werr
	}
	return out, .None
}

// Destroy releases the slices owned by a decoded Frame_Tx. Frame data is a
// borrowed view of the decoded input and is not freed.
destroy :: proc(tx: ^Frame_Tx, allocator := context.allocator) {
	if tx == nil {
		return
	}
	if len(tx.frames) > 0 {
		delete(tx.frames, allocator)
	}
	if len(tx.blob_versioned_hashes) > 0 {
		delete(tx.blob_versioned_hashes, allocator)
	}
	tx^ = {}
}
