package evm_frame_tx

import types "onaz:chain/evm/types"

// Data builders for default-code account operations. WARNING: these build
// privileged frames for the experimental default code. Set-delegate and
// set-key turn the ECDSA key off and can lock an account for good; a vouch
// can authorize signatures for the rest of the transaction. Build such
// frames only in flows you control, show the full data to the user, and
// consider ATOMIC_BATCH_FLAG when a following setup call must succeed.

// set_delegate_data builds SET_DELEGATE_SELECTOR || delegate for a SENDER
// frame whose target is the sender. WARNING: delegation can lock an account
// for good if the delegate cannot act or the account cannot move back.
@(require_results)
set_delegate_data :: proc(delegate: types.Address, allocator := context.allocator) -> ([]u8, Error) {
	if types.address_is_zero(delegate) || delegate == DEFAULT_ACCOUNT {
		return nil, .Invalid_Delegate
	}
	out, oerr := make([]u8, SET_DELEGATE_DATA_LENGTH, allocator)
	if oerr != nil {
		return nil, .Alloc_Failed
	}
	out[0] = SET_DELEGATE_SELECTOR
	addr := delegate
	copy(out[1:], addr[:])
	return out, .None
}

// set_key_data builds SET_KEY_SELECTOR || verifier || key for a SENDER frame
// whose target is the sender. WARNING: the first set-key operation turns the
// ECDSA key off for good and can lock the account for good if the new key is
// lost or its verifier is unsound.
@(require_results)
set_key_data :: proc(verifier: types.Address, key: []u8, allocator := context.allocator) -> ([]u8, Error) {
	if len(key) < CLAIM_KEY_MIN || len(key) > CLAIM_KEY_MAX {
		return nil, .Invalid_Key
	}
	if all_zero_bytes(key) {
		return nil, .Invalid_Key
	}
	out, oerr := make([]u8, 1 + 20 + len(key), allocator)
	if oerr != nil {
		return nil, .Alloc_Failed
	}
	out[0] = SET_KEY_SELECTOR
	v := verifier
	copy(out[1:21], v[:])
	copy(out[21:], key)
	return out, .None
}

// vouch_data builds VOUCH_SELECTOR || key || value for a SENDER frame whose
// target is the sender. WARNING: a non-zero vouch can authorize an ecRecover
// signature for later frames; a zero value clears it without refund.
@(require_results)
vouch_data :: proc(key: [32]u8, value: [32]u8, allocator := context.allocator) -> ([]u8, Error) {
	out, oerr := make([]u8, VOUCH_DATA_LENGTH, allocator)
	if oerr != nil {
		return nil, .Alloc_Failed
	}
	out[0] = VOUCH_SELECTOR
	k := key
	v := value
	copy(out[1:33], k[:])
	copy(out[33:65], v[:])
	return out, .None
}
