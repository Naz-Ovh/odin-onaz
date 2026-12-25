package evm_frame_tx

import secp256k1 "onaz:crypto/secp256k1"
import types "onaz:chain/evm/types"

// Built-in secp256k1 protocol verifier support. The proof frame carries
// k=32, m=32, the signer address left-padded to 32 bytes, a 32-byte message
// (zero means the canonical signature hash), and a 65-byte proof
// v || r || s with v in {0, 1} and low-s.

@(private, require_results)
map_secp_error :: proc(err: secp256k1.Error) -> Error {
	#partial switch err {
	case .None:
		return .None
	case .Context_Invalid:
		return .Secp_Context_Invalid
	case .Invalid_Secret_Key:
		return .Secp_Invalid_Secret_Key
	case .Invalid_Signature, .High_S:
		return .Secp_Invalid_Signature
	case .Recover_Failed:
		return .Secp_Recover_Failed
	case:
		return .Secp_Sign_Failed
	}
}

@(private, require_results)
secp_address_of :: proc(ctx: ^secp256k1.Context, secret: secp256k1.Secret_Key) -> (types.Address, Error) {
	pub, err := secp256k1.public_key_create_xy(ctx, secret)
	if err != .None {
		return {}, map_secp_error(err)
	}
	return types.address_from_uncompressed_pubkey(pub), .None
}

@(private, require_results)
all_zero_bytes :: proc(data: []u8) -> bool {
	for b in data {
		if b != 0 {
			return false
		}
	}
	return true
}

// sign_secp256k1 signs the claim of proof frame frame_index and writes the
// 65-byte proof into its reserved place. The claim must be k=32, m=32 with
// the signer's left-padded address as key, and the frame must reserve
// exactly 65 proof bytes. A zero message signs the canonical signature hash.
@(require_results)
sign_secp256k1 :: proc(ctx: ^secp256k1.Context, tx: ^Frame_Tx, frame_index: int, secret: secp256k1.Secret_Key) -> Error {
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
	if frame.data[0] != CLAIM_KEY_MIN {
		return .Claim_Key_Length
	}
	if frame.data[1] != SIG_HASH_LEN {
		return .Claim_Msg_Length
	}
	addr, aerr := secp_address_of(ctx, secret)
	if aerr != .None {
		return aerr
	}
	expected_key := claim_address_key(addr)
	key_view := frame.data[CLAIM_LENGTH_BYTES:CLAIM_LENGTH_BYTES + SIG_HASH_LEN]
	for i in 0 ..< len(key_view) {
		if key_view[i] != expected_key[i] {
			return .Secp_Key_Mismatch
		}
	}
	digest: [32]u8
	msg_start := CLAIM_LENGTH_BYTES + CLAIM_KEY_MIN
	msg_view := frame.data[msg_start:claim_len]
	if all_zero_bytes(msg_view) {
		hashes, herr := sig_hashes(tx)
		if herr != .None {
			return herr
		}
		digest = hashes.sig_hash
	} else {
		copy(digest[:], msg_view)
	}
	rs, serr := secp256k1.sign_recoverable(ctx, digest, secret)
	if serr != .None {
		return map_secp_error(serr)
	}
	if rs.recovery_id > 1 {
		return .Secp_Sign_Failed
	}
	sig := types.Signature{
		r = types.u256_from_be_bytes(rs.r),
		s = types.u256_from_be_bytes(rs.s),
		y_parity = rs.recovery_id,
	}
	norm, _ := types.signature_normalize_low_s(sig)
	if !types.signature_is_valid(norm) || !types.signature_is_low_s(norm) {
		return .Secp_Sign_Failed
	}
	proof: [SECP256K1_PROOF_LEN]u8
	proof[0] = norm.y_parity
	rb := types.u256_to_be_bytes(norm.r)
	sb := types.u256_to_be_bytes(norm.s)
	copy(proof[1:33], rb[:])
	copy(proof[33:65], sb[:])
	return set_proof(tx, frame_index, proof[:])
}

// verify_secp256k1 checks a resolved verifier input (claim || proof). It
// enforces length 131, k=m=32, 0 < r < N, 0 < s <= N/2, v in {0, 1}, and
// compares the recovered signer's left-padded address with the claim key.
verify_secp256k1 :: proc(ctx: ^secp256k1.Context, input: []u8) -> bool {
	if ctx == nil {
		return false
	}
	if len(input) != 131 || input[0] != 32 || input[1] != 32 {
		return false
	}
	v := input[66]
	if v > 1 {
		return false
	}
	rbuf: [32]u8
	sbuf: [32]u8
	copy(rbuf[:], input[67:99])
	copy(sbuf[:], input[99:131])
	sig := types.Signature{
		r = types.u256_from_be_bytes(rbuf),
		s = types.u256_from_be_bytes(sbuf),
		y_parity = v,
	}
	if !types.signature_is_valid(sig) || !types.signature_is_low_s(sig) {
		return false
	}
	msg: [32]u8
	copy(msg[:], input[34:66])
	rs := secp256k1.Recoverable_Signature{
		r = types.u256_to_be_bytes(sig.r),
		s = types.u256_to_be_bytes(sig.s),
		recovery_id = v,
	}
	xy, err := secp256k1.recover_xy(ctx, msg, rs)
	if err != .None {
		return false
	}
	addr := types.address_from_uncompressed_pubkey(xy)
	expected := claim_address_key(addr)
	for i in 0 ..< 32 {
		if input[2 + i] != expected[i] {
			return false
		}
	}
	return true
}

// verify_secp256k1_frame resolves a proof frame's claim (replacing a zero
// 32-byte message with wide_sig_hash) and verifies claim || proof.
@(require_results)
verify_secp256k1_frame :: proc(ctx: ^secp256k1.Context, frame_data: []u8, wide_sig_hash: [WIDE_SIG_HASH_LEN]u8) -> (bool, Error) {
	claim_len, cerr := claim_length(frame_data)
	if cerr != .None {
		return false, cerr
	}
	total := len(frame_data)
	if total != 131 {
		return false, .None
	}
	input: [131]u8
	resolved_len, rerr := claim_resolve_buf(frame_data, wide_sig_hash, input[:claim_len])
	if rerr != .None {
		return false, rerr
	}
	if resolved_len != claim_len {
		return false, .None
	}
	copy(input[claim_len:], frame_data[claim_len:])
	return verify_secp256k1(ctx, input[:]), .None
}
