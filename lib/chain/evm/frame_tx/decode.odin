package evm_frame_tx

import rlp "onaz:encoding/rlp"
import types "onaz:chain/evm/types"

// Strict decoding of raw EIP-8141 transactions. Canonical RLP and exact item
// counts are enforced. Frame data is a borrowed view of raw; frames and
// blob_versioned_hashes are owned and released with destroy.

@(private, require_results)
map_rlp_error :: proc(e: rlp.Error) -> Error {
	if e == .None {
		return .None
	}
	if e == .Int_Overflow {
		return .Integer_Overflow
	}
	return .Invalid_Rlp
}

@(private, require_results)
decode_list_field :: proc(d: ^rlp.Decoder) -> (rlp.Decoder, Error) {
	child, err := rlp.decode_list(d)
	if err != .None {
		return {}, map_rlp_error(err)
	}
	return child, .None
}

@(private, require_results)
decode_u64_field :: proc(d: ^rlp.Decoder) -> (u64, Error) {
	v, err := rlp.decode_u64(d)
	if err != .None {
		return 0, map_rlp_error(err)
	}
	return v, .None
}

@(private, require_results)
decode_u8_field :: proc(d: ^rlp.Decoder) -> (u8, Error) {
	v, err := rlp.decode_u8(d)
	if err != .None {
		return 0, map_rlp_error(err)
	}
	return v, .None
}

@(private, require_results)
decode_u256_field :: proc(d: ^rlp.Decoder) -> (types.U256, Error) {
	limbs, err := rlp.decode_u256_limbs(d)
	if err != .None {
		return {}, map_rlp_error(err)
	}
	return types.U256{limbs = limbs}, .None
}

@(private, require_results)
decode_bytes_field :: proc(d: ^rlp.Decoder) -> ([]u8, Error) {
	b, err := rlp.decode_bytes(d)
	if err != .None {
		return nil, map_rlp_error(err)
	}
	return b, .None
}

@(private, require_results)
decode_address_field :: proc(d: ^rlp.Decoder) -> (types.Address, Error) {
	b, berr := decode_bytes_field(d)
	if berr != .None {
		return {}, berr
	}
	if len(b) != 20 {
		return {}, .Invalid_Address
	}
	addr: types.Address
	copy(addr[:], b)
	return addr, .None
}

@(private, require_results)
decode_target_field :: proc(d: ^rlp.Decoder) -> (Maybe(types.Address), Error) {
	b, berr := decode_bytes_field(d)
	if berr != .None {
		return nil, berr
	}
	if len(b) == 0 {
		return nil, .None
	}
	if len(b) != 20 {
		return nil, .Invalid_Address
	}
	addr: types.Address
	copy(addr[:], b)
	return addr, .None
}

@(private, require_results)
decode_limits_field :: proc(d: ^rlp.Decoder) -> (Limits, Error) {
	child, lerr := decode_list_field(d)
	if lerr != .None {
		return {}, lerr
	}
	execution, eerr := decode_u64_field(&child)
	if eerr != .None {
		return {}, eerr
	}
	state, serr := decode_u64_field(&child)
	if serr != .None {
		return {}, serr
	}
	if !rlp.decoder_is_empty(&child) {
		return {}, .Invalid_Item_Count
	}
	return Limits{execution = execution, state = state}, .None
}

@(private, require_results)
decode_frame :: proc(d: ^rlp.Decoder) -> (Frame, Error) {
	child, lerr := decode_list_field(d)
	if lerr != .None {
		return {}, lerr
	}
	mode_raw, merr := decode_u8_field(&child)
	if merr != .None {
		return {}, merr
	}
	flags_raw, ferr := decode_u8_field(&child)
	if ferr != .None {
		return {}, ferr
	}
	target, terr := decode_target_field(&child)
	if terr != .None {
		return {}, terr
	}
	limits, limerr := decode_limits_field(&child)
	if limerr != .None {
		return {}, limerr
	}
	value, verr := decode_u256_field(&child)
	if verr != .None {
		return {}, verr
	}
	data, derr := decode_bytes_field(&child)
	if derr != .None {
		return {}, derr
	}
	if !rlp.decoder_is_empty(&child) {
		return {}, .Invalid_Item_Count
	}
	return Frame{
		mode = Frame_Mode(mode_raw),
		flags = flags_from_raw(flags_raw),
		target = target,
		limits = limits,
		value = value,
		data = data,
	}, .None
}

@(private, require_results)
decode_fees :: proc(d: ^rlp.Decoder) -> (max_fee: types.U256, priority_fee: types.U256, err: Error) {
	child, lerr := decode_list_field(d)
	if lerr != .None {
		err = lerr
		return
	}
	max_fee, err = decode_u256_field(&child)
	if err != .None {
		return
	}
	priority_fee, err = decode_u256_field(&child)
	if err != .None {
		return
	}
	if !rlp.decoder_is_empty(&child) {
		err = .Invalid_Item_Count
		return
	}
	return
}

@(private, require_results)
count_blob_hashes :: proc(src: rlp.Decoder) -> (int, Error) {
	c := src
	count := 0
	for !rlp.decoder_is_empty(&c) {
		b, err := decode_bytes_field(&c)
		if err != .None {
			return 0, err
		}
		if len(b) != 32 {
			return 0, .Invalid_Rlp
		}
		count += 1
	}
	return count, .None
}

@(private, require_results)
fill_blob_hashes :: proc(dst: []types.Hash, src: rlp.Decoder) -> Error {
	c := src
	i := 0
	for !rlp.decoder_is_empty(&c) {
		if i >= len(dst) {
			return .Invalid_Rlp
		}
		b, err := decode_bytes_field(&c)
		if err != .None {
			return err
		}
		if len(b) != 32 {
			return .Invalid_Rlp
		}
		copy(dst[i][:], b)
		i += 1
	}
	if i != len(dst) {
		return .Invalid_Rlp
	}
	return .None
}

@(private, require_results)
finish_decode :: proc(out: ^Frame_Tx, staged: []Frame, blobs_child: rlp.Decoder, blob_count: int, allocator := context.allocator) -> Error {
	blobs: []types.Hash
	if blob_count > 0 {
		b, berr := make([]types.Hash, blob_count, allocator)
		if berr != nil {
			return .Alloc_Failed
		}
		blobs = b
		if ferr := fill_blob_hashes(blobs, blobs_child); ferr != .None {
			delete(blobs, allocator)
			return ferr
		}
	}
	frames: []Frame
	if len(staged) > 0 {
		f, ferr := make([]Frame, len(staged), allocator)
		if ferr != nil {
			if len(blobs) > 0 {
				delete(blobs, allocator)
			}
			return .Alloc_Failed
		}
		frames = f
		copy(frames, staged)
	}
	out.frames = frames
	out.blob_versioned_hashes = blobs
	return .None
}

// decode parses a raw typed frame transaction (type byte 0x06 first).
// Frame data slices borrow raw and must not outlive it; destroy releases the
// owned frames and blob hashes. decode checks the encoding only: call validate
// before trusting a transaction from someone else.
@(require_results)
decode :: proc(raw: []u8, allocator := context.allocator) -> (Frame_Tx, Error) {
	out: Frame_Tx
	if len(raw) == 0 {
		return out, .Invalid_Rlp
	}
	if raw[0] != FRAME_TX_TYPE {
		return out, .Invalid_Tx_Type
	}
	root := rlp.decoder_init(raw[1:])
	outer, oerr := decode_list_field(&root)
	if oerr != .None {
		return out, oerr
	}
	if !rlp.decoder_is_empty(&root) {
		return out, .Trailing_Bytes
	}
	chain_id, cierr := decode_u256_field(&outer)
	if cierr != .None {
		return out, cierr
	}
	nonce_keys, nkerr := decode_list_field(&outer)
	if nkerr != .None {
		return out, nkerr
	}
	if !rlp.decoder_is_empty(&nonce_keys) {
		return out, .Non_Empty_Nonce_Keys
	}
	nonce, nerr := decode_u64_field(&outer)
	if nerr != .None {
		return out, nerr
	}
	sender, serr := decode_address_field(&outer)
	if serr != .None {
		return out, serr
	}
	frames_child, fcerr := decode_list_field(&outer)
	if fcerr != .None {
		return out, fcerr
	}
	staged: [MAX_FRAMES]Frame
	frame_count := 0
	for !rlp.decoder_is_empty(&frames_child) {
		if frame_count >= MAX_FRAMES {
			return out, .Too_Many_Frames
		}
		frame, ferr := decode_frame(&frames_child)
		if ferr != .None {
			return out, ferr
		}
		staged[frame_count] = frame
		frame_count += 1
	}
	max_fee, priority_fee, feerr := decode_fees(&outer)
	if feerr != .None {
		return out, feerr
	}
	blobs_child, bcerr := decode_list_field(&outer)
	if bcerr != .None {
		return out, bcerr
	}
	blob_count, bcnt := count_blob_hashes(blobs_child)
	if bcnt != .None {
		return out, bcnt
	}
	if !rlp.decoder_is_empty(&outer) {
		return out, .Invalid_Item_Count
	}
	out.chain_id = chain_id
	out.nonce = nonce
	out.sender = sender
	out.max_fee = max_fee
	out.max_priority_fee_per_gas = priority_fee
	if ferr := finish_decode(&out, staged[:frame_count], blobs_child, blob_count, allocator); ferr != .None {
		return out, ferr
	}
	return out, .None
}
