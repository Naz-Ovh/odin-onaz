// Solana Ed25519 keypairs: construction, signing and wiping.
//
// A Keypair stores the 32-byte Ed25519 seed and the derived 32-byte public
// key. Construction accepts a raw seed, a SLIP-0010 Solana account, a BIP-39
// mnemonic, the 64-byte CLI id.json byte layout (seed || pubkey) and its JSON
// array form. Every secret copy made by this package is wiped explicitly.
package solana_core

import "core:crypto/ed25519"
import "core:mem"
import bip39 "onaz:crypto/bip39"
import slip10 "onaz:crypto/slip10"

// Keypair is a Solana Ed25519 key pair. The zero value is not a usable key;
// destroy constructed values with keypair_destroy when done.
Keypair :: struct {
	secret: [32]u8,
	pubkey: Pubkey,
}

@(private, require_results)
map_slip10_error :: proc(err: slip10.Error) -> Error {
	#partial switch err {
	case .None:
		return .None
	case .Invalid_Seed_Length:
		return .Invalid_Seed_Length
	case .Invalid_Index:
		return .Invalid_Account
	case:
		return .Derivation_Failed
	}
}

@(private, require_results)
keypair_from_seed_array :: proc(seed: [32]u8) -> (Keypair, Error) {
	local := seed
	defer mem.zero_explicit(&local, size_of(local))
	priv: ed25519.Private_Key
	defer ed25519.private_key_clear(&priv)
	if !ed25519.private_key_set_bytes(&priv, local[:]) {
		return {}, .Crypto_Failed
	}
	pub_raw: [32]u8
	ed25519.private_key_public_bytes(&priv, pub_raw[:])
	out := Keypair{}
	out.secret = local
	out.pubkey = Pubkey(pub_raw)
	return out, .None
}

@(private, require_results)
keypair_from_seed_slice :: proc(seed: []u8) -> (Keypair, Error) {
	if len(seed) != 32 {
		return {}, .Invalid_Seed_Length
	}
	raw: [32]u8
	copy(raw[:], seed)
	defer mem.zero_explicit(&raw, size_of(raw))
	return keypair_from_seed_array(raw)
}

// keypair_from_seed constructs a keypair from a 32-byte Ed25519 seed. Both a
// [32]u8 and a []u8 of length 32 are accepted. The caller still owns the input
// seed and should wipe it.
@(require_results)
keypair_from_seed :: proc{keypair_from_seed_array, keypair_from_seed_slice}

// keypair_from_slip10 derives the keypair at m/44'/501'/account'/0' from a
// BIP-39 seed slice (16..64 bytes), matching slip10.solana_account.
@(require_results)
keypair_from_slip10 :: proc(seed: []u8, account: u32 = 0) -> (Keypair, Error) {
	secret, pub, err := slip10.solana_account(seed, account)
	defer mem.zero_explicit(&secret, size_of(secret))
	if err != .None {
		return {}, map_slip10_error(err)
	}
	out := Keypair{}
	out.secret = secret
	out.pubkey = Pubkey(pub)
	return out, .None
}

// keypair_from_solana_account is the descriptive alias of keypair_from_slip10.
@(require_results)
keypair_from_solana_account :: proc(seed: []u8, account: u32 = 0) -> (Keypair, Error) {
	return keypair_from_slip10(seed, account)
}

// keypair_from_mnemonic validates the BIP-39 mnemonic, derives its seed with
// the optional passphrase, then derives account at m/44'/501'/account'/0'.
// The seed is wiped on every exit path.
@(require_results)
keypair_from_mnemonic :: proc(
	mnemonic, passphrase: string,
	account: u32 = 0,
) -> (Keypair, Error) {
	seed, err := bip39.to_seed(mnemonic, passphrase)
	defer mem.zero_explicit(&seed, size_of(seed))
	if err != .None {
		return {}, .Mnemonic_Failed
	}
	return keypair_from_slip10(seed[:], account)
}

// keypair_from_bytes constructs a keypair from the 64-byte Solana CLI layout:
// secret seed (32 bytes) followed by the matching public key (32 bytes).
// A mismatched public key is rejected with .Invalid_Keypair.
@(require_results)
keypair_from_bytes :: proc(bytes: []u8) -> (Keypair, Error) {
	if len(bytes) != 64 {
		return {}, .Invalid_Length
	}
	seed: [32]u8
	copy(seed[:], bytes[:32])
	defer mem.zero_explicit(&seed, size_of(seed))
	kp, err := keypair_from_seed_array(seed)
	if err != .None {
		return {}, err
	}
	pub_bytes := ([PUBKEY_BYTES]u8)(kp.pubkey)
	for i in 0 ..< PUBKEY_BYTES {
		if pub_bytes[i] != bytes[32 + i] {
			keypair_destroy(&kp)
			return {}, .Invalid_Keypair
		}
	}
	return kp, .None
}

// keypair_to_bytes serializes a keypair into the 64-byte CLI layout
// (secret || public). The returned array contains secret material; the caller
// must wipe it with mem.zero_explicit.
keypair_to_bytes :: proc(kp: ^Keypair) -> [64]u8 {
	out: [64]u8
	if kp == nil {
		return out
	}
	pub_bytes := ([PUBKEY_BYTES]u8)(kp.pubkey)
	copy(out[:32], kp.secret[:])
	copy(out[32:], pub_bytes[:])
	return out
}

@(private)
json_skip_ws :: proc(json: string, pos: ^int) {
	for pos^ < len(json) {
		switch json[pos^] {
		case ' ', '\t', '\n', '\r':
			pos^ += 1
		case:
			return
		}
	}
}

@(private, require_results)
json_parse_u8 :: proc(json: string, pos: ^int) -> (value: u8, ok: bool) {
	if pos^ >= len(json) || json[pos^] < '0' || json[pos^] > '9' {
		return 0, false
	}
	start := pos^
	acc := 0
	digits := 0
	for pos^ < len(json) && json[pos^] >= '0' && json[pos^] <= '9' {
		if digits >= 3 {
			return 0, false
		}
		acc = acc * 10 + int(json[pos^] - '0')
		digits += 1
		pos^ += 1
	}
	if digits > 1 && json[start] == '0' {
		return 0, false
	}
	if acc > 255 {
		return 0, false
	}
	return u8(acc), true
}

// keypair_from_cli_json parses the 64-byte Solana CLI id.json integer array
// (for example "[12,34,...]") and validates the public key suffix.
@(require_results)
keypair_from_cli_json :: proc(json: string) -> (Keypair, Error) {
	raw: [64]u8
	defer mem.zero_explicit(&raw, size_of(raw))
	pos := 0
	json_skip_ws(json, &pos)
	if pos >= len(json) || json[pos] != '[' {
		return {}, .Invalid_Json
	}
	pos += 1
	count := 0
	for {
		json_skip_ws(json, &pos)
		if pos >= len(json) {
			return {}, .Invalid_Json
		}
		if json[pos] == ']' {
			pos += 1
			break
		}
		value, ok := json_parse_u8(json, &pos)
		if !ok || count >= len(raw) {
			return {}, .Invalid_Json
		}
		raw[count] = value
		count += 1
		json_skip_ws(json, &pos)
		if pos >= len(json) {
			return {}, .Invalid_Json
		}
		if json[pos] == ',' {
			pos += 1
			json_skip_ws(json, &pos)
			if pos >= len(json) || json[pos] == ']' {
				return {}, .Invalid_Json
			}
			continue
		}
		if json[pos] == ']' {
			pos += 1
			break
		}
		return {}, .Invalid_Json
	}
	json_skip_ws(json, &pos)
	if pos != len(json) {
		return {}, .Invalid_Json
	}
	if count != 64 {
		return {}, .Invalid_Length
	}
	return keypair_from_bytes(raw[:])
}

// keypair_from_json is the short alias of keypair_from_cli_json.
@(require_results)
keypair_from_json :: proc(json: string) -> (Keypair, Error) {
	return keypair_from_cli_json(json)
}

// keypair_public returns the public key of kp. Accepts a value or a pointer.
@(require_results)
keypair_public_value :: proc(kp: Keypair) -> Pubkey {
	local := kp
	defer mem.zero_explicit(&local, size_of(local))
	return local.pubkey
}

@(private = "package", require_results)
keypair_public_ptr :: proc(kp: ^Keypair) -> Pubkey {
	if kp == nil {
		return {}
	}
	return kp.pubkey
}

@(require_results)
keypair_public :: proc{keypair_public_value, keypair_public_ptr}

// keypair_destroy wipes a keypair in place. Safe on nil.
keypair_destroy :: proc(kp: ^Keypair) {
	if kp == nil {
		return
	}
	mem.zero_explicit(kp, size_of(kp^))
}

@(private = "package", require_results)
sign_message_ptr :: proc(kp: ^Keypair, msg: []u8) -> (Signature, Error) {
	if kp == nil {
		return {}, .Invalid_Keypair
	}
	seed := kp.secret
	defer mem.zero_explicit(&seed, size_of(seed))
	priv: ed25519.Private_Key
	defer ed25519.private_key_clear(&priv)
	if !ed25519.private_key_set_bytes(&priv, seed[:]) {
		return {}, .Crypto_Failed
	}
	raw: [SIGNATURE_BYTES]u8
	ed25519.sign(&priv, msg, raw[:])
	return Signature(raw), .None
}

@(private, require_results)
sign_message_value :: proc(kp: Keypair, msg: []u8) -> (Signature, Error) {
	local := kp
	defer mem.zero_explicit(&local, size_of(local))
	return sign_message_ptr(&local, msg)
}

// sign_message signs msg with the keypair's Ed25519 key (raw signing, no
// domain prefix). Accepts a Keypair value or pointer. The value form wipes its
// own local copy of the secret before returning.
@(require_results)
sign_message :: proc{sign_message_value, sign_message_ptr}

// signature_verify verifies a raw Ed25519 signature over msg.
@(require_results)
signature_verify :: proc(pubkey: Pubkey, msg: []u8, sig: Signature) -> bool {
	pub_raw := ([PUBKEY_BYTES]u8)(pubkey)
	pk: ed25519.Public_Key
	defer ed25519.public_key_clear(&pk)
	if !ed25519.public_key_set_bytes(&pk, pub_raw[:]) {
		return false
	}
	sig_raw := ([SIGNATURE_BYTES]u8)(sig)
	return ed25519.verify(&pk, msg, sig_raw[:])
}
