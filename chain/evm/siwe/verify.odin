package siwe

import "core:crypto"
import "core:mem"
import "core:time"
import eip712 "onaz:chain/evm/eip712"
import signer "onaz:chain/evm/signer"
import types "onaz:chain/evm/types"
import secp "onaz:crypto/secp256k1"

// signing_hash returns the EIP-191 personal_sign hash of an EIP-4361
// message text. Zero allocation.
@(require_results)
signing_hash :: proc(msg_text: string) -> types.Hash {
	return eip712.personal_sign_hash(transmute([]u8)msg_text)
}

// recover_address recovers the EOA address that produced signature over
// msg_text using EIP-191 personal_sign recovery. Contract wallets are
// verified separately through verify_eip1271 / verify_with_client.
@(require_results)
recover_address :: proc(msg_text: string, signature: types.Signature) -> (types.Address, Error) {
	if !types.signature_is_valid(signature) {
		return {}, .Invalid_Signature
	}
	ctx, cerr := secp.context_create()
	if cerr != .None {
		return {}, .Crypto_Error
	}
	defer secp.context_destroy(&ctx)
	rs := secp.Recoverable_Signature{
		r             = types.u256_to_be_bytes(signature.r),
		s             = types.u256_to_be_bytes(signature.s),
		recovery_id   = signature.y_parity,
	}
	xy, rerr := secp.recover_xy(&ctx, signing_hash(msg_text), rs)
	if rerr != .None {
		return {}, .Invalid_Signature
	}
	pub64: [64]u8
	copy(pub64[:], xy[:])
	return types.address_from_uncompressed_pubkey(pub64), .None
}

// verify_claims checks the relying-party option bindings and the
// EIP-4361 time window of a parsed message against now. It is shared by
// verify and verify_with_client so both enforce the same checks in the
// same order before touching a signature.
@(private, require_results)
verify_claims :: proc(msg: Message, now: time.Time, opts: Verify_Options) -> Error {
	if len(opts.domain) > 0 && opts.domain != msg.domain {
		return .Domain_Mismatch
	}
	if len(opts.nonce) > 0 && opts.nonce != msg.nonce {
		return .Nonce_Mismatch
	}
	if len(opts.scheme) > 0 {
		got := ""
		if v, ok := msg.scheme.?; ok {
			got = v
		}
		if got != opts.scheme {
			return .Scheme_Mismatch
		}
	}
	if cid, has := opts.chain_id.?; has && cid != msg.chain_id {
		return .Chain_Id_Mismatch
	}
	if addr, has := opts.address.?; has && addr != msg.address {
		return .Address_Mismatch
	}
	now_unix := time.time_to_unix(now)
	if exp, has := msg.expiration_time.?; has {
		exp_unix, _ := parse_date_time(exp)
		if now_unix >= exp_unix {
			return .Expired
		}
	}
	if nb, has := msg.not_before.?; has {
		nb_unix, _ := parse_date_time(nb)
		if now_unix < nb_unix {
			return .Not_Yet_Valid
		}
	}
	return .None
}

// verify parses msg_text strictly, checks the expected domain/nonce/
// scheme/chain/address options, enforces the expiration-time and
// not-before window against now, and verifies the EIP-191 signature by
// secp256k1 recovery against the message address. It is the EOA-only
// path; use verify_with_client for contract wallets (EIP-1271).
// EIP-4361 messages are verified as the exact bytes supplied.
@(require_results)
verify :: proc(
	msg_text: string,
	signature: types.Signature,
	now: time.Time,
	opts: Verify_Options,
	allocator := context.allocator,
) -> Error {
	msg, perr := parse(msg_text, allocator)
	if perr != .None {
		return perr
	}
	defer message_destroy(&msg, allocator)
	if err := verify_claims(msg, now, opts); err != .None {
		return err
	}
	recovered, rerr := recover_address(msg_text, signature)
	if rerr != .None {
		return rerr
	}
	if recovered != msg.address {
		return .Signature_Mismatch
	}
	return .None
}

// sign formats msg and signs it through chain/evm/signer using the
// EIP-191 personal_sign hash.
@(require_results)
sign :: proc(s: ^signer.Signer, msg: Message, allocator := context.allocator) -> (types.Signature, Error) {
	text, ferr := format(msg, allocator)
	if ferr != .None {
		return {}, ferr
	}
	defer if len(text) > 0 {
		delete(text, allocator)
	}
	sig, serr := signer.signer_sign_message(s, transmute([]u8)text)
	if serr != .None {
		return {}, .Signer_Error
	}
	return sig, .None
}

// generate_nonce returns a fresh 32-character lowercase hexadecimal
// nonce (16 random bytes), satisfying EIP-4361's >= 8 alphanumeric
// nonce requirement. The returned string is owned by the caller.
@(require_results)
generate_nonce :: proc(allocator := context.allocator) -> (string, Error) {
	if !crypto.HAS_RAND_BYTES {
		return "", .Random_Failed
	}
	raw: [16]u8
	defer mem.zero_explicit(&raw, size_of(raw))
	hex_buf: [32]u8
	defer mem.zero_explicit(&hex_buf, size_of(hex_buf))
	crypto.rand_bytes(raw[:])
	_, herr := types.hex_encode_buf(raw[:], hex_buf[:])
	if herr != .None {
		return "", .Random_Failed
	}
	return clone_string(string(hex_buf[:]), allocator)
}
