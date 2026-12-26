// Low-level key derivation, public keys and address rendering.
package wallet

import "base:runtime"
import "core:crypto/ed25519"
import "core:mem"
import secp "onaz:crypto/secp256k1"
import bip32 "onaz:crypto/bip32"
import slip10 "onaz:crypto/slip10"
import types "onaz:chain/evm/types"
import solana "onaz:chain/solana/core"
import sui "onaz:chain/sui/core"

// derive_secret derives the 32-byte secret for (chain, index) from a
// BIP-39 seed slice (16..64 bytes). Paths:
//   Evm              m/44'/60'/0'/0/i
//   Solana           m/44'/501'/i'/0'
//   Sui              m/44'/784'/i'/0'/0'
//   Hedera_Ed25519   m/44'/3030'/0'/0'/i'
//   Hedera_Ecdsa     m/44'/60'/0'/0/i
// index must fit the non-hardened range (at most 0x7FFF_FFFF).
// Every intermediate secret is wiped; the caller owns and must wipe the
// returned secret with mem.zero_explicit.
@(require_results)
derive_secret :: proc(seed: []u8, chain: Chain, index: u32) -> (secret: [32]u8, err: Error) {
	if index > 0x7FFF_FFFF {
		return {}, .Invalid_Index
	}
	switch chain {
	case .Evm, .Hedera_Ecdsa:
		ctx, cerr := secp.context_create(false)
		if cerr != .None {
			return {}, .Crypto_Failed
		}
		defer secp.context_destroy(&ctx)
		key, kerr := bip32.evm_account_key(&ctx, seed, index)
		if kerr != .None {
			if kerr == .Crypto_Failed {
				return {}, .Crypto_Failed
			}
			return {}, .Derivation_Failed
		}
		return key, .None
	case .Solana:
		key, pub, serr := slip10.solana_account(seed, index)
		if serr != .None {
			mem.zero_explicit(&key, size_of(key))
			mem.zero_explicit(&pub, size_of(pub))
			if serr == .Crypto_Failed {
				return {}, .Crypto_Failed
			}
			return {}, .Derivation_Failed
		}
		mem.zero_explicit(&pub, size_of(pub))
		return key, .None
	case .Sui:
		key, pub, serr := slip10.sui_account(seed, index)
		if serr != .None {
			mem.zero_explicit(&key, size_of(key))
			mem.zero_explicit(&pub, size_of(pub))
			if serr == .Crypto_Failed {
				return {}, .Crypto_Failed
			}
			return {}, .Derivation_Failed
		}
		mem.zero_explicit(&pub, size_of(pub))
		return key, .None
	case .Hedera_Ed25519:
		master, merr := slip10.master_from_seed(seed)
		if merr != .None {
			if merr == .Crypto_Failed {
				return {}, .Crypto_Failed
			}
			return {}, .Derivation_Failed
		}
		current := master
		slip10.key_wipe(&master)
		steps := [5]u32{
			44 | slip10.HARDENED,
			3030 | slip10.HARDENED,
			0 | slip10.HARDENED,
			0 | slip10.HARDENED,
			index | slip10.HARDENED,
		}
		for step in steps {
			next, derr := slip10.derive_child(current, step)
			slip10.key_wipe(&current)
			if derr != .None {
				slip10.key_wipe(&next)
				if derr == .Crypto_Failed {
					return {}, .Crypto_Failed
				}
				return {}, .Derivation_Failed
			}
			current = next
		}
		out := current.secret
		slip10.key_wipe(&current)
		return out, .None
	}
	return {}, .Invalid_Chain
}

@(private, require_results)
public_key_of_secret :: proc(chain: Chain, secret: ^[32]u8) -> (pub: [33]u8, n: int, err: Error) {
	switch chain {
	case .Evm, .Hedera_Ecdsa:
		ctx, cerr := secp.context_create(false)
		if cerr != .None {
			return {}, 0, .Crypto_Failed
		}
		defer secp.context_destroy(&ctx)
		if !secp.secret_key_verify(&ctx, secret^) {
			return {}, 0, .Invalid_Secret
		}
		compressed, perr := secp.public_key_create_compressed(&ctx, secret^)
		if perr != .None {
			return {}, 0, .Invalid_Secret
		}
		copy(pub[:], compressed[:])
		return pub, size_of(compressed), .None
	case .Solana, .Sui, .Hedera_Ed25519:
		priv: ed25519.Private_Key
		defer ed25519.private_key_clear(&priv)
		if !ed25519.private_key_set_bytes(&priv, secret[:]) {
			return {}, 0, .Crypto_Failed
		}
		raw: [32]u8
		ed25519.private_key_public_bytes(&priv, raw[:])
		copy(pub[:], raw[:])
		return pub, size_of(raw), .None
	}
	return {}, 0, .Invalid_Chain
}

// public_key_of derives the compact public key bytes for a 32-byte secret:
// 33-byte compressed secp256k1 for Evm and Hedera_Ecdsa, raw 32-byte
// Ed25519 for Solana, Sui and Hedera_Ed25519. Returns the key in the first
// n bytes of pub. Secret copies are wiped before returning.
@(require_results)
public_key_of :: proc(chain: Chain, secret: [32]u8) -> (pub: [33]u8, n: int, err: Error) {
	key := secret
	defer mem.zero_explicit(&key, size_of(key))
	return public_key_of_secret(chain, &key)
}

@(private)
hex_lower_alloc :: proc(data: []u8, allocator: mem.Allocator) -> (string, Error) {
	digits := "0123456789abcdef"
	out, aerr := make([]u8, len(data) * 2, allocator)
	if aerr != nil {
		return "", .Out_Of_Memory
	}
	for b, i in data {
		out[2 * i] = digits[b >> 4]
		out[2 * i + 1] = digits[b & 0x0f]
	}
	return transmute(string)out, .None
}

@(private, require_results)
address_of_secret :: proc(chain: Chain, secret: ^[32]u8, allocator: mem.Allocator) -> (string, Error) {
	pub, n, err := public_key_of_secret(chain, secret)
	if err != .None {
		return "", err
	}
	return address_from_public(chain, pub[:n], allocator)
}

// address_of renders the native-format address of a 32-byte secret:
// EIP-55 hex (Evm), Base58 (Solana), 0x-hex (Sui) or raw public key
// lowercase hex (Hedera_Ed25519 64 chars, Hedera_Ecdsa 66 chars). The
// returned string is caller-owned.
@(require_results)
address_of :: proc(chain: Chain, secret: [32]u8, allocator := context.allocator) -> (string, Error) {
	key := secret
	defer mem.zero_explicit(&key, size_of(key))
	return address_of_secret(chain, &key, allocator)
}

// address_from_public_solana renders a Solana address.
@(private, require_results)
address_from_public_solana :: #force_inline proc(pub: []u8, allocator: runtime.Allocator) -> (string, Error) {
	if len(pub) != solana.PUBKEY_BYTES {
		return "", .Invalid_Public_Key
	}
	pk: solana.Pubkey
	copy(pk[:], pub)
	out := solana.pubkey_to_base58(pk, allocator)
	if len(out) == 0 {
		return "", .Out_Of_Memory
	}
	return out, .None
}

// address_from_public_hedera_ed25519 renders a Hedera Ed25519 address.
@(private, require_results)
address_from_public_hedera_ed25519 :: #force_inline proc(pub: []u8, allocator: runtime.Allocator) -> (string, Error) {
	if len(pub) != 32 {
		return "", .Invalid_Public_Key
	}
	return hex_lower_alloc(pub, allocator)
}

// address_from_public renders the native-format address from a public key.
// Accepted forms:
//   Evm              64-byte X||Y, 65-byte 0x04-prefixed or 33-byte compressed
//   Solana           32-byte Ed25519 public key
//   Sui              32-byte Ed25519 public key
//   Hedera_Ed25519   32-byte Ed25519 public key
//   Hedera_Ecdsa     33-byte compressed (or 64/65-byte uncompressed) point
// The returned string is caller-owned.
@(require_results)
address_from_public :: proc(chain: Chain, pub: []u8, allocator := context.allocator) -> (string, Error) {
	switch chain {
	case .Evm:
		addr: types.Address
		switch len(pub) {
		case 64:
			pub64: [64]u8
			copy(pub64[:], pub)
			addr = types.address_from_uncompressed_pubkey(pub64)
		case 65:
			pub65: [65]u8
			copy(pub65[:], pub)
			decoded, derr := types.address_from_pubkey65(pub65)
			if derr != .None {
				return "", .Invalid_Public_Key
			}
			addr = decoded
		case 33:
			ctx, cerr := secp.context_create(false)
			if cerr != .None {
				return "", .Crypto_Failed
			}
			defer secp.context_destroy(&ctx)
			uncompressed, uerr := secp.public_key_decompress(&ctx, pub)
			if uerr != .None {
				return "", .Invalid_Public_Key
			}
			pub64: [64]u8
			copy(pub64[:], uncompressed[1:])
			addr = types.address_from_uncompressed_pubkey(pub64)
		case:
			return "", .Invalid_Public_Key
		}
		out := types.address_to_checksum(addr, allocator)
		if len(out) == 0 {
			return "", .Out_Of_Memory
		}
		return out, .None
	case .Solana:
		return address_from_public_solana(pub, allocator)
	case .Sui:
		if len(pub) != 32 {
			return "", .Invalid_Public_Key
		}
		raw: [32]u8
		copy(raw[:], pub)
		addr := sui.address_from_pubkey(raw)
		out := sui.address_to_hex(addr, allocator)
		if len(out) == 0 {
			return "", .Out_Of_Memory
		}
		return out, .None
	case .Hedera_Ed25519:
		return address_from_public_hedera_ed25519(pub, allocator)
	case .Hedera_Ecdsa:
		compressed: [33]u8
		switch len(pub) {
		case 33:
			copy(compressed[:], pub)
		case 64:
			pub65: [65]u8
			pub65[0] = 0x04
			copy(pub65[1:], pub)
			ctx, cerr := secp.context_create(false)
			if cerr != .None {
				return "", .Crypto_Failed
			}
			defer secp.context_destroy(&ctx)
			comp, perr := secp.public_key_compress(&ctx, pub65[:])
			if perr != .None {
				return "", .Invalid_Public_Key
			}
			compressed = comp
		case 65:
			ctx, cerr := secp.context_create(false)
			if cerr != .None {
				return "", .Crypto_Failed
			}
			defer secp.context_destroy(&ctx)
			comp, perr := secp.public_key_compress(&ctx, pub)
			if perr != .None {
				return "", .Invalid_Public_Key
			}
			compressed = comp
		case:
			return "", .Invalid_Public_Key
		}
		return hex_lower_alloc(compressed[:], allocator)
	}
	return "", .Invalid_Chain
}
