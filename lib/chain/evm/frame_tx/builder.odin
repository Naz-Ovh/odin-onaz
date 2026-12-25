package evm_frame_tx

import "base:runtime"
import types "onaz:chain/evm/types"

// Builder for the common case: an ordinary account sends one or several
// calls with a secp256k1 signature. The result owns every frame data slice
// and blob hash slice; release it with builder_destroy.

// default_build_options fills the standard approval scope and gas defaults.
@(require_results)
default_build_options :: proc(
	chain_id: u64,
	nonce: u64,
	sender: types.Address,
	max_fee: types.U256,
	max_priority_fee_per_gas: types.U256,
) -> Build_Options {
	return Build_Options{
		chain_id = types.u256_from_u64(chain_id),
		nonce = nonce,
		sender = sender,
		max_fee = max_fee,
		max_priority_fee_per_gas = max_priority_fee_per_gas,
		approval_scope = Frame_Flags{.Approve_Payment, .Approve_Execution},
		proof_execution_gas = DEFAULT_PROOF_EXECUTION_GAS,
		verify_execution_gas = DEFAULT_VERIFY_EXECUTION_GAS,
		verify_state_gas = 0,
		expiry_execution_gas = DEFAULT_EXPIRY_EXECUTION_GAS,
	}
}

@(private, require_results)
clone_bytes_owned :: proc(src: []u8, allocator := context.allocator) -> ([]u8, Error) {
	if len(src) == 0 {
		return nil, .None
	}
	out, oerr := make([]u8, len(src), allocator)
	if oerr != nil {
		return nil, .Alloc_Failed
	}
	copy(out, src)
	return out, .None
}

@(private, require_results)
clone_frame_owned :: proc(src: ^Frame, allocator := context.allocator) -> (Frame, Error) {
	out := src^
	data, derr := clone_bytes_owned(src.data, allocator)
	if derr != .None {
		return {}, derr
	}
	out.data = data
	return out, .None
}

@(private, require_results)
expiry_data_new :: proc(timestamp: u64, allocator := context.allocator) -> ([]u8, Error) {
	out, oerr := make([]u8, EXPIRY_DATA_LENGTH, allocator)
	if oerr != nil {
		return nil, .Alloc_Failed
	}
	for i in 0 ..< 8 {
		out[i] = u8(timestamp >> uint((7 - i) * 8))
	}
	return out, .None
}

@(private, require_results)
builder_frame_count :: proc(options: ^Build_Options) -> (int, Error) {
	total := 1 + 1 + len(options.calls) // proof + verify + calls
	if _, has_expiry := options.expiry.?; has_expiry {
		total += 1
	}
	total += len(options.pre_verify_frames)
	total += len(options.post_frames)
	if total > MAX_FRAMES {
		return 0, .Too_Many_Frames
	}
	return total, .None
}

@(private, require_results)
fill_proof_frame :: proc(tx: ^Frame_Tx, options: ^Build_Options, allocator: runtime.Allocator) -> Error {
	key := claim_address_key(options.sender)
	msg: [SIG_HASH_LEN]u8
	data, derr := proof_data_reserve(key[:], msg[:], SECP256K1_PROOF_LEN, allocator)
	if derr != .None {
		return derr
	}
	tx.frames[0] = Frame{
		mode = .Proof,
		target = SECP256K1_VERIFIER,
		limits = Limits{execution = options.proof_execution_gas, state = 0},
		value = types.U256{},
		data = data,
	}
	return .None
}

@(private, require_results)
fill_optional_expiry :: proc(tx: ^Frame_Tx, options: ^Build_Options, index: ^int, allocator: runtime.Allocator) -> Error {
	timestamp, ok := options.expiry.?
	if !ok {
		return .None
	}
	data, derr := expiry_data_new(timestamp, allocator)
	if derr != .None {
		return derr
	}
	tx.frames[index^] = Frame{
		mode = .Verify,
		target = EXPIRY_VERIFIER,
		limits = Limits{execution = options.expiry_execution_gas, state = 0},
		value = types.U256{},
		data = data,
	}
	index^ += 1
	return .None
}

@(private, require_results)
fill_frame_list :: proc(tx: ^Frame_Tx, sources: []Frame, index: ^int, allocator: runtime.Allocator) -> Error {
	for i in 0 ..< len(sources) {
		frame, ferr := clone_frame_owned(&sources[i], allocator)
		if ferr != .None {
			return ferr
		}
		tx.frames[index^] = frame
		index^ += 1
	}
	return .None
}

@(private, require_results)
fill_verify_frame :: proc(tx: ^Frame_Tx, options: ^Build_Options, index: ^int) -> Error {
	tx.frames[index^] = Frame{
		mode = .Verify,
		flags = options.approval_scope,
		target = nil,
		limits = Limits{execution = options.verify_execution_gas, state = options.verify_state_gas},
		value = types.U256{},
	}
	index^ += 1
	return .None
}

@(private, require_results)
fill_call_frames :: proc(tx: ^Frame_Tx, options: ^Build_Options, index: ^int, allocator: runtime.Allocator) -> Error {
	last := len(options.calls) - 1
	for i in 0 ..< len(options.calls) {
		call := &options.calls[i]
		data, derr := clone_bytes_owned(call.data, allocator)
		if derr != .None {
			return derr
		}
		flags: Frame_Flags
		if options.atomic_batch && i < last {
			flags = Frame_Flags{.Atomic_Batch}
		}
		tx.frames[index^] = Frame{
			mode = .Sender,
			flags = flags,
			target = call.target,
			limits = Limits{execution = call.execution_gas, state = call.state_gas},
			value = call.value,
			data = data,
		}
		index^ += 1
	}
	return .None
}

// build_secp256k1 builds a transaction with a reserved secp256k1 proof frame,
// an optional expiry frame, optional pre-verify frames, the sender VERIFY
// frame, one SENDER frame per call, and optional post frames. Sign it after
// with sign_secp256k1, or read sig_hashes and fill the proof externally.
@(require_results)
build_secp256k1 :: proc(options: Build_Options, allocator := context.allocator) -> (Frame_Tx, Error) {
	tx: Frame_Tx
	if len(options.calls) == 0 {
		return tx, .No_Calls
	}
	opts := options
	count, cerr := builder_frame_count(&opts)
	if cerr != .None {
		return tx, cerr
	}
	frames, ferr := make([]Frame, count, allocator)
	if ferr != nil {
		return tx, .Alloc_Failed
	}
	tx.frames = frames
	tx.chain_id = options.chain_id
	tx.nonce = options.nonce
	tx.sender = options.sender
	tx.max_fee = options.max_fee
	tx.max_priority_fee_per_gas = options.max_priority_fee_per_gas
	if len(options.blob_versioned_hashes) > 0 {
		blobs, berr := make([]types.Hash, len(options.blob_versioned_hashes), allocator)
		if berr != nil {
			builder_destroy(&tx, allocator)
			return Frame_Tx{}, .Alloc_Failed
		}
		copy(blobs, options.blob_versioned_hashes)
		tx.blob_versioned_hashes = blobs
	}
	index := 0
	if err := fill_proof_frame(&tx, &opts, allocator); err != .None {
		builder_destroy(&tx, allocator)
		return Frame_Tx{}, err
	}
	index = 1
	if err := fill_optional_expiry(&tx, &opts, &index, allocator); err != .None {
		builder_destroy(&tx, allocator)
		return Frame_Tx{}, err
	}
	if err := fill_frame_list(&tx, options.pre_verify_frames, &index, allocator); err != .None {
		builder_destroy(&tx, allocator)
		return Frame_Tx{}, err
	}
	if err := fill_verify_frame(&tx, &opts, &index); err != .None {
		builder_destroy(&tx, allocator)
		return Frame_Tx{}, err
	}
	if err := fill_call_frames(&tx, &opts, &index, allocator); err != .None {
		builder_destroy(&tx, allocator)
		return Frame_Tx{}, err
	}
	if err := fill_frame_list(&tx, options.post_frames, &index, allocator); err != .None {
		builder_destroy(&tx, allocator)
		return Frame_Tx{}, err
	}
	if index != count {
		builder_destroy(&tx, allocator)
		return Frame_Tx{}, .Invalid_Item_Count
	}
	if verr := validate(&tx); verr != .None {
		builder_destroy(&tx, allocator)
		return Frame_Tx{}, verr
	}
	return tx, .None
}

// builder_destroy releases everything owned by a transaction returned from
// build_secp256k1: every frame data slice, frames, and blob hashes.
builder_destroy :: proc(tx: ^Frame_Tx, allocator := context.allocator) {
	if tx == nil {
		return
	}
	for i in 0 ..< len(tx.frames) {
		if len(tx.frames[i].data) > 0 {
			delete(tx.frames[i].data, allocator)
		}
	}
	if len(tx.frames) > 0 {
		delete(tx.frames, allocator)
	}
	if len(tx.blob_versioned_hashes) > 0 {
		delete(tx.blob_versioned_hashes, allocator)
	}
	tx^ = {}
}
