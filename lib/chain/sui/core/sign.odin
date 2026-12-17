package sui_core

import "core:crypto/blake2b"
import "core:crypto/ed25519"
import "core:encoding/base64"
import "core:mem"
import bcs "onaz:encoding/bcs"

// IntentScope values from MystenLabs/sui crates/shared-crypto/src/intent.rs
// (and @mysten/sui IntentScope). TransactionData = 0, PersonalMessage = 3.
Intent_Scope :: enum u8 {
	Transaction_Data          = 0,
	Transaction_Effects       = 1,
	Checkpoint_Summary        = 2,
	Personal_Message          = 3,
	Sender_Signed_Transaction = 4,
	Proof_Of_Possession       = 5,
	Header_Digest             = 6,
	Bridge_Event_Unused       = 7,
	Consensus_Block           = 8,
	Discovery_Peers           = 9,
	Block_Merkle_Root         = 10,
}

// Serialized_Signature is the decoded form of Sui's 97-byte Ed25519
// serialized signature: flag 0x00 || signature(64) || public_key(32).
Serialized_Signature :: struct {
	signature:  [64]u8,
	public_key: [32]u8,
}

@(private = "package", require_results)
intent_prefix :: proc "contextless" (scope: Intent_Scope) -> [3]u8 {
	// Intent { scope, version: V0 = 0, app_id: Sui = 0 }.
	return {u8(scope), 0, 0}
}

// intent_digest returns BLAKE2b-256(intent[3] || payload), the digest signed
// by Sui user signatures. The intent is [scope, 0, 0] (version V0, app Sui).
intent_digest :: proc(scope: Intent_Scope, payload: []u8) -> [32]u8 {
	prefix := intent_prefix(scope)
	return blake2b_256_two(prefix[:], payload)
}

// transaction_message_digest returns the digest of BCS TransactionData bytes
// with IntentScope::TransactionData (scope 0).
transaction_message_digest :: proc(tx_bytes: []u8) -> [32]u8 {
	return intent_digest(.Transaction_Data, tx_bytes)
}

// personal_message_digest returns the digest for a personal message with
// IntentScope::PersonalMessage (scope 3). The message is wrapped as BCS
// `vector<u8>` (ULEB128 length prefix plus bytes) before the intent prefix,
// matching @mysten/sui signPersonalMessage's
// `bcs.byteVector().serialize(bytes)`.
@(require_results)
personal_message_digest :: proc(msg: []u8) -> ([32]u8, Error) {
	if u64(len(msg)) > u64(bcs.MAX_SEQUENCE_LENGTH) {
		return {}, .Bcs_Sequence_Too_Long
	}
	prefix := intent_prefix(.Personal_Message)
	len_buf: [5]u8
	v := u32(len(msg))
	n := 0
	for {
		b := u8(v & 0x7f)
		v >>= 7
		if v != 0 {
			b |= 0x80
		}
		len_buf[n] = b
		n += 1
		if v == 0 {
			break
		}
	}
	ctx: blake2b.Context
	blake2b.init(&ctx, 32)
	blake2b.update(&ctx, prefix[:])
	blake2b.update(&ctx, len_buf[:n])
	if len(msg) > 0 {
		blake2b.update(&ctx, msg)
	}
	digest: [32]u8
	blake2b.final(&ctx, digest[:])
	return digest, .None
}

// sign_digest signs a 32-byte Sui intent digest directly with Ed25519. The
// digest is fed to Ed25519 as the message (Ed25519 applies its own SHA-512).
@(require_results)
sign_digest :: proc(kp: Keypair, digest: [32]u8) -> ([64]u8, Error) {
	secret := kp.secret
	defer mem.zero_explicit(&secret, size_of(secret))
	digest_copy := digest
	priv: ed25519.Private_Key
	defer ed25519.private_key_clear(&priv)
	if !ed25519.private_key_set_bytes(&priv, secret[:]) {
		return {}, .Crypto_Failed
	}
	sig: [64]u8
	ed25519.sign(&priv, digest_copy[:], sig[:])
	return sig, .None
}

// serialized_signature_bytes assembles flag 0x00 || sig(64) || pubkey(32).
serialized_signature_bytes :: proc(kp: Keypair, signature: [64]u8) -> [SERIALIZED_SIGNATURE_SIZE]u8 {
	sig := signature
	pub := kp.public_key
	out: [SERIALIZED_SIGNATURE_SIZE]u8
	out[0] = ED25519_FLAG
	copy(out[1:1 + ED25519_SIGNATURE_SIZE], sig[:])
	copy(out[1 + ED25519_SIGNATURE_SIZE:], pub[:])
	return out
}

// serialized_signature_encode returns the base64 serialized signature for
// an already-produced Ed25519 signature. Caller frees the string.
@(require_results)
serialized_signature_encode :: proc(
	kp: Keypair,
	signature: [64]u8,
	allocator := context.allocator,
) -> (string, Error) {
	serialized := serialized_signature_bytes(kp, signature)
	out, err := base64.encode(serialized[:], base64.ENC_TABLE, allocator)
	if err != nil {
		return "", .Alloc_Failed
	}
	return out, .None
}

// serialized_signature_decode strictly decodes a base64 Sui serialized
// signature. A non-Ed25519 flag yields .Signature_Bad_Flag; a decoded length
// other than 97 yields .Signature_Bad_Length; malformed base64 yields
// .Invalid_Base64.
@(require_results)
serialized_signature_decode :: proc(s: string) -> (Serialized_Signature, Error) {
	buf: [SERIALIZED_SIGNATURE_SIZE]u8
	decoded, derr := base64.decode_into_buf(buf[:], s, base64.DEC_TABLE, {.Strict})
	if derr != nil {
		return {}, .Invalid_Base64
	}
	if len(decoded) != SERIALIZED_SIGNATURE_SIZE {
		return {}, .Signature_Bad_Length
	}
	if decoded[0] != ED25519_FLAG {
		return {}, .Signature_Bad_Flag
	}
	out: Serialized_Signature
	copy(out.signature[:], decoded[1:1 + ED25519_SIGNATURE_SIZE])
	copy(out.public_key[:], decoded[1 + ED25519_SIGNATURE_SIZE:])
	return out, .None
}

// verify_digest_signature verifies a decoded serialized signature against
// public_key and a 32-byte digest. It returns false if the embedded public
// key does not match public_key or the Ed25519 signature is invalid.
@(require_results)
verify_digest_signature :: proc(
	public_key: [32]u8,
	digest: [32]u8,
	signature: Serialized_Signature,
) -> bool {
	pk_bytes := public_key
	digest_copy := digest
	parsed := signature
	if pk_bytes != parsed.public_key {
		return false
	}
	pub: ed25519.Public_Key
	defer ed25519.public_key_clear(&pub)
	if !ed25519.public_key_set_bytes(&pub, pk_bytes[:]) {
		return false
	}
	return ed25519.verify(&pub, digest_copy[:], parsed.signature[:])
}

// verify_digest verifies a base64 serialized signature over a 32-byte digest.
@(require_results)
verify_digest :: proc(
	public_key: [32]u8,
	digest: [32]u8,
	signature: string,
) -> (bool, Error) {
	parsed, perr := serialized_signature_decode(signature)
	if perr != .None {
		return false, perr
	}
	return verify_digest_signature(public_key, digest, parsed), .None
}

// sign_transaction signs BCS TransactionData bytes with scope 0 and returns
// the base64 serialized signature. Caller frees the string.
@(require_results)
sign_transaction :: proc(
	kp: Keypair,
	tx_bytes: []u8,
	allocator := context.allocator,
) -> (string, Error) {
	digest := transaction_message_digest(tx_bytes)
	sig, serr := sign_digest(kp, digest)
	if serr != .None {
		return "", serr
	}
	return serialized_signature_encode(kp, sig, allocator)
}

// sign_personal_message signs a personal message with scope 3, wrapping the
// message as BCS `vector<u8>`, and returns the base64 serialized signature.
// Caller frees the string.
@(require_results)
sign_personal_message :: proc(
	kp: Keypair,
	msg: []u8,
	allocator := context.allocator,
) -> (string, Error) {
	digest, derr := personal_message_digest(msg)
	if derr != .None {
		return "", derr
	}
	sig, serr := sign_digest(kp, digest)
	if serr != .None {
		return "", serr
	}
	return serialized_signature_encode(kp, sig, allocator)
}

// verify_transaction_signature verifies a base64 serialized signature over
// transaction bytes using scope 0.
@(require_results)
verify_transaction_signature :: proc(
	public_key: [32]u8,
	tx_bytes: []u8,
	signature: string,
) -> (bool, Error) {
	return verify_digest(public_key, transaction_message_digest(tx_bytes), signature)
}

// verify_personal_message_signature verifies a base64 serialized signature
// over a personal message (BCS vector<u8> under scope 3).
@(require_results)
verify_personal_message_signature :: proc(
	public_key: [32]u8,
	msg: []u8,
	signature: string,
) -> (bool, Error) {
	digest, derr := personal_message_digest(msg)
	if derr != .None {
		return false, derr
	}
	return verify_digest(public_key, digest, signature)
}
