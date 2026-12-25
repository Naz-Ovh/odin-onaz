package tx

import types "onaz:chain/evm/types"
import secp256k1 "onaz:crypto/secp256k1"

// Local secp256k1 signing, sender/authority recovery, and EIP-7702
// authorization signing. ctx is borrowed and must outlive the call.

@(private, require_results)
sig_from_recoverable :: proc(rs: secp256k1.Recoverable_Signature) -> (types.Signature, Error) {
	if rs.recovery_id > 1 {
		return {}, .Sign_Failed
	}
	sig := types.Signature{r = types.u256_from_be_bytes(rs.r), s = types.u256_from_be_bytes(rs.s), y_parity = rs.recovery_id}
	normalized, _ := types.signature_normalize_low_s(sig)
	if !types.signature_is_valid(normalized) {
		return {}, .Sign_Failed
	}
	return normalized, .None
}

@(private, require_results)
recoverable_from_sig :: proc(sig: types.Signature) -> secp256k1.Recoverable_Signature {
	return secp256k1.Recoverable_Signature{r = types.u256_to_be_bytes(sig.r), s = types.u256_to_be_bytes(sig.s), recovery_id = sig.y_parity}
}

@(private, require_results)
sign_hash :: proc(ctx: ^secp256k1.Context, hash: types.Hash, seckey: secp256k1.Secret_Key) -> (types.Signature, Error) {
	rs, err := secp256k1.sign_recoverable(ctx, hash, seckey)
	if err != .None {
		return {}, .Sign_Failed
	}
	return sig_from_recoverable(rs)
}

@(private, require_results)
recover_address_from_hash :: proc(ctx: ^secp256k1.Context, hash: types.Hash, sig: types.Signature, allow_high_s := false) -> (types.Address, Error) {
	rs := recoverable_from_sig(sig)
	xy, err := (secp256k1.recover_xy_allow_high_s if allow_high_s else secp256k1.recover_xy)(ctx, hash, rs)
	if err != .None {
		return {}, .Recover_Failed
	}
	pub64: [64]u8
	copy(pub64[:], xy[:])
	return types.address_from_uncompressed_pubkey(pub64), .None
}

// tx_sign computes tx_signing_hash(t) and signs it with seckey,
// normalizing to low-S (recovery_id must be <= 1).
//
// Ownership: the returned Signed_Tx.tx borrows the caller\'s slices
// (input, access_list, authorization_list) — it does not clone them.
// The caller must keep t alive and must not call signed_tx_destroy on
// the result unless t was first cloned into allocator-owned slices
// (see signed_tx_decode output, which does own its slices).
@(require_results)
tx_sign :: proc(ctx: ^secp256k1.Context, t: Tx, seckey: secp256k1.Secret_Key, allocator := context.allocator) -> (Signed_Tx, Error) {
	hash, herr := tx_signing_hash(t, allocator)
	if herr != .None {
		return {}, herr
	}
	sig, serr := sign_hash(ctx, hash, seckey)
	if serr != .None {
		return {}, serr
	}
	return Signed_Tx{tx = t, signature = sig}, .None
}

// signed_tx_recover_sender validates the signature (range checks, and
// EIP-2 low-S when enforce_low_s is true, the default), recomputes the
// signing hash, and recovers the sender address.
@(require_results)
signed_tx_recover_sender :: proc(ctx: ^secp256k1.Context, stx: Signed_Tx, allocator := context.allocator, enforce_low_s := true) -> (types.Address, Error) {
	if !types.signature_is_valid(stx.signature) {
		return {}, .Invalid_Signature
	}
	if enforce_low_s && !types.signature_is_low_s(stx.signature) {
		return {}, .High_S
	}
	hash, herr := tx_signing_hash(stx.tx, allocator)
	if herr != .None {
		return {}, herr
	}
	return recover_address_from_hash(ctx, hash, stx.signature, !enforce_low_s)
}

// authorization_signing_hash is keccak256(0x05 || rlp([chain_id,
// address, nonce])) per the EIP-7702 MAGIC byte 0x05.
@(require_results)
authorization_signing_hash :: proc(auth: Authorization, allocator := context.allocator) -> (types.Hash, Error) {
	_ = allocator
	a := auth.address
	payload := u256_enc_len(auth.chain_id) + 21 + u64_enc_len(auth.nonce)
	total := 1 + header_byte_len(payload) + payload
	buf: [80]u8 = ---
	out := buf[:total]
	w := Tx_Writer{buf = out}
	w_byte(&w, 0x05)
	w_header(&w, true, payload)
	w_u256(&w, auth.chain_id)
	w_rlp_bytes(&w, a[:])
	w_u64(&w, auth.nonce)
	return types.keccak256(out), .None
}

// authorization_sign signs an EIP-7702 authorization with seckey
// (low-S normalized, recovery_id <= 1).
@(require_results)
authorization_sign :: proc(ctx: ^secp256k1.Context, auth: Authorization, seckey: secp256k1.Secret_Key, allocator := context.allocator) -> (Signed_Authorization, Error) {
	hash, herr := authorization_signing_hash(auth, allocator)
	if herr != .None {
		return {}, herr
	}
	sig, serr := sign_hash(ctx, hash, seckey)
	if serr != .None {
		return {}, serr
	}
	return Signed_Authorization{auth = auth, signature = sig}, .None
}

// authorization_recover_authority recovers the EIP-7702 authority
// (signer) address, enforcing EIP-2 low-S.
@(require_results)
authorization_recover_authority :: proc(ctx: ^secp256k1.Context, sa: Signed_Authorization, allocator := context.allocator) -> (types.Address, Error) {
	if !types.signature_is_valid(sa.signature) {
		return {}, .Invalid_Signature
	}
	if !types.signature_is_low_s(sa.signature) {
		return {}, .High_S
	}
	hash, herr := authorization_signing_hash(sa.auth, allocator)
	if herr != .None {
		return {}, herr
	}
	return recover_address_from_hash(ctx, hash, sa.signature)
}