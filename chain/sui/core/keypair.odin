package sui_core

import "core:crypto/ed25519"
import "core:mem"
import bip39 "onaz:crypto/bip39"
import slip10 "onaz:crypto/slip10"

// Keypair is an Ed25519 Sui account keypair. `secret` is the 32-byte Ed25519
// seed (the same value Sui encodes in `suiprivkey1...`), `public_key` is the
// 32-byte raw Ed25519 public key, and `address` is BLAKE2b-256(0x00 || pk).
// Treat it as secret material: wipe it with keypair_wipe on every exit path.
Keypair :: struct {
	secret:     [32]u8,
	public_key: [32]u8,
	address:    Address,
}

SUI_PRIVKEY_PREFIX :: "suiprivkey"

// keypair_wipe zeroes all bytes of kp in place.
keypair_wipe :: proc(kp: ^Keypair) {
	if kp == nil {
		return
	}
	mem.zero_explicit(kp, size_of(kp^))
}

// keypair_address returns the Sui address derived from kp's public key.
keypair_address :: proc(kp: Keypair) -> Address {
	return kp.address
}

// keypair_from_seed builds an Ed25519 keypair from a 32-byte seed, derives
// its public key through core:crypto/ed25519, and derives its Sui address.
@(require_results)
keypair_from_seed :: proc(seed: [32]u8) -> (Keypair, Error) {
	seed_copy := seed
	defer mem.zero_explicit(&seed_copy, size_of(seed_copy))
	priv: ed25519.Private_Key
	defer ed25519.private_key_clear(&priv)
	if !ed25519.private_key_set_bytes(&priv, seed_copy[:]) {
		return {}, .Crypto_Failed
	}
	pub: [32]u8
	ed25519.private_key_public_bytes(&priv, pub[:])
	out := Keypair{
		secret     = seed_copy,
		public_key = pub,
		address    = address_from_pubkey(pub),
	}
	return out, .None
}

// keypair_from_mnemonic derives the Sui Ed25519 keypair for
// m/44'/784'/account'/0'/0' from a BIP-39 English mnemonic and passphrase,
// using crypto/bip39 and crypto/slip10. The seed and derived secret are
// wiped on every exit path. All BIP-39 and SLIP-0010 errors are mapped to
// their prefixed Error names.
@(require_results)
keypair_from_mnemonic :: proc(
	mnemonic, passphrase: string,
	account: u32 = 0,
) -> (Keypair, Error) {
	seed, serr := bip39.to_seed(mnemonic, passphrase)
	defer mem.zero_explicit(&seed, size_of(seed))
	if serr != .None {
		return {}, map_bip39_error(serr)
	}
	secret, pub, derr := slip10.sui_account(seed[:], account)
	defer mem.zero_explicit(&secret, size_of(secret))
	if derr != .None {
		return {}, map_slip10_error(derr)
	}
	out := Keypair{
		secret     = secret,
		public_key = pub,
		address    = address_from_pubkey(pub),
	}
	return out, .None
}

// keypair_from_suiprivkey decodes a Bech32 `suiprivkey1...` string, whose
// 33-byte payload is 0x00 (Ed25519 flag) || 32-byte seed, and builds the
// keypair. Wrong HRP, length, flag, charset, or checksum return a
// descriptive error; the decoded payload buffer is wiped on every path.
@(require_results)
keypair_from_suiprivkey :: proc(s: string, allocator := context.allocator) -> (Keypair, Error) {
	decoded, derr := bech32_decode(s, allocator)
	if derr != .None {
		return {}, derr
	}
	defer {
		if len(decoded.data) > 0 {
			mem.zero_explicit(raw_data(decoded.data), len(decoded.data))
		}
		bech32_decoded_destroy(&decoded, allocator)
	}
	if decoded.hrp != SUI_PRIVKEY_PREFIX {
		return {}, .Invalid_Privkey_Prefix
	}
	if len(decoded.data) != 1 + ED25519_PUBLIC_KEY_SIZE {
		return {}, .Invalid_Privkey_Length
	}
	if decoded.data[0] != ED25519_FLAG {
		return {}, .Invalid_Privkey_Flag
	}
	seed: [32]u8
	defer mem.zero_explicit(&seed, size_of(seed))
	copy(seed[:], decoded.data[1:33])
	return keypair_from_seed(seed)
}

// keypair_to_suiprivkey returns the Bech32 `suiprivkey1...` encoding of
// kp.secret (flag 0x00 || seed). The returned string is secret material:
// wipe it with mem.zero_explicit before deleting it with allocator.
@(require_results)
keypair_to_suiprivkey :: proc(kp: Keypair, allocator := context.allocator) -> (string, Error) {
	secret := kp.secret
	defer mem.zero_explicit(&secret, size_of(secret))
	payload: [1 + 32]u8
	defer mem.zero_explicit(&payload, size_of(payload))
	payload[0] = ED25519_FLAG
	copy(payload[1:], secret[:])
	return bech32_encode(SUI_PRIVKEY_PREFIX, payload[:], allocator)
}
