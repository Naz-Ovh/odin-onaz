package signer

import "core:mem"
import types "onaz:chain/evm/types"
import tx "onaz:chain/evm/tx"
import eip712 "onaz:chain/evm/eip712"
import secp "onaz:crypto/secp256k1"
import bip39 "onaz:crypto/bip39"
import bip32 "onaz:crypto/bip32"
import vault "onaz:crypto/vault"

Error :: enum {
	None,
	Invalid_Secret,
	Invalid_Hex,
	Crypto_Failed,
	Mnemonic_Failed,
	Derivation_Failed,
	Keystore_Failed,
	Transaction_Failed,
	Typed_Data_Failed,
	Chain_Id_Mismatch,
	Missing_Callback,
	Invalid_Signature,
	Secp_Unsupported_Platform,
	Secp_Context_Create_Failed,
	Secp_Context_Invalid,
	Secp_Random_Failed,
	Secp_Invalid_Secret_Key,
	Secp_Invalid_Public_Key,
	Secp_Invalid_Tweak,
	Secp_Invalid_Signature,
	Secp_High_S,
	Secp_Invalid_Recovery_Id,
	Secp_Sign_Failed,
	Secp_Recover_Failed,
	Secp_Ecdh_Failed,
	Bip39_Invalid_Word_Count,
	Bip39_Invalid_Entropy_Length,
	Bip39_Unknown_Word,
	Bip39_Invalid_Checksum,
	Bip39_Random_Failed,
	Bip39_Out_Of_Memory,
	Bip39_Invalid_UTF8,
	Bip39_Invalid_Whitespace,
	Bip39_Invalid_Index,
	Bip39_Input_Too_Long,
	Bip32_Invalid_Seed_Length,
	Bip32_Invalid_Key,
	Bip32_Invalid_Path,
	Bip32_Hardened_From_Public,
	Bip32_Depth_Overflow,
	Bip32_Invalid_Serialization,
	Bip32_Invalid_Checksum,
	Bip32_Buffer_Too_Small,
	Bip32_Crypto_Failed,
	Vault_Invalid_Json,
	Vault_Unsupported_Kdf,
	Vault_Unsupported_Cipher,
	Vault_Invalid_Params,
	Vault_Invalid_Mac,
	Vault_Invalid_Format,
	Vault_Unsupported_Version,
	Vault_Io_Error,
	Vault_Random_Failed,
	Vault_Out_Of_Memory,
	Tx_Unsupported_Tx_Type,
	Tx_Invalid_Rlp,
	Tx_Trailing_Bytes,
	Tx_Invalid_Address,
	Tx_Invalid_Signature,
	Tx_High_S,
	Tx_Invalid_V,
	Tx_Invalid_Chain_Id,
	Tx_Invalid_Auth_List,
	Tx_Empty_To_Disallowed,
	Tx_Sign_Failed,
	Tx_Recover_Failed,
	Tx_Alloc_Failed,
	Eip712_Unknown_Type,
	Eip712_Invalid_Type,
	Eip712_Type_Mismatch,
	Eip712_Missing_Field,
	Eip712_Out_Of_Range,
	Eip712_Invalid_Hex,
	Eip712_Invalid_Decimal,
	Eip712_Invalid_Json,
	Eip712_Cyclic_Type,
	Eip712_Max_Depth_Exceeded,
	Eip712_Alloc_Failed,
	Tx_Buffer_Too_Small,
}

Local_Signer :: struct {
	ctx: secp.Context,
	secret: secp.Secret_Key,
	address: types.Address,
	chain_id: Maybe(u64),
}
Hd_Signer :: struct {
	seed: bip39.Seed,
	path_base: [4]u32,
	index: u32,
	local: Local_Signer,
}
External_Signer :: struct {
	user: rawptr,
	address: types.Address,
	sign_hash: proc(user: rawptr, hash: types.Hash) -> (types.Signature, Error),
	sign_tx: proc(user: rawptr, transaction: tx.Tx, allocator: mem.Allocator) -> (types.Signature, Error),
	sign_typed_data: proc(user: rawptr, typed: ^eip712.Typed_Data, allocator: mem.Allocator) -> (types.Signature, Error),
}
Signer :: union {Local_Signer, Hd_Signer, External_Signer}

// sign_digest_recoverable signs an already-hashed payload with Ethereum parity.
@(require_results)
sign_digest_recoverable :: proc(ctx: ^secp.Context, secret: secp.Secret_Key, hash: types.Hash) -> (types.Signature, Error) {
	key := secret
	defer mem.zero_explicit(&key, size_of(key))
	rs, err := secp.sign_recoverable(ctx, hash, key)
	if err != .None { return {}, map_secp_error(err) }
	if rs.recovery_id > 1 { return {}, .Invalid_Signature }
	sig := types.Signature{r = types.u256_from_be_bytes(rs.r), s = types.u256_from_be_bytes(rs.s), y_parity = rs.recovery_id}
	sig, _ = types.signature_normalize_low_s(sig)
	return sig, .None
}

@(require_results)
address_from_secret :: proc(ctx: ^secp.Context, secret: secp.Secret_Key) -> (types.Address, Error) {
	key := secret
	defer mem.zero_explicit(&key, size_of(key))
	pub, err := secp.public_key_create_xy(ctx, key)
	if err != .None {
		return {}, map_secp_error(err)
	}
	return types.address_from_uncompressed_pubkey(pub), .None
}

// from_secret creates an owned context; destroy the result exactly once.
@(require_results)
from_secret :: proc(secret: [32]u8) -> (Local_Signer, Error) {
	key := secret
	defer mem.zero_explicit(&key, size_of(key))
	ctx, err := secp.context_create()
	if err != .None {
		return {}, map_secp_error(err)
	}
	addr, aerr := address_from_secret(&ctx, key)
	if aerr != .None {
		secp.context_destroy(&ctx)
		return {}, aerr
	}
	return Local_Signer{ctx = ctx, secret = key, address = addr}, .None
}

@(require_results)
from_hex :: proc(hex: string) -> (Local_Signer, Error) {
	s := hex
	if len(s) >= 2 && s[:2] == "0x" {
		s = s[2:]
	}
	if len(s) != 64 {
		return {}, .Invalid_Hex
	}
	key: [32]u8
	defer mem.zero_explicit(&key, size_of(key))
	for i in 0 ..< 64 {
		c := s[i]
		v: u8
		switch {
		case c >= '0' && c <= '9': v = c - '0'
		case c >= 'a' && c <= 'f': v = c - 'a' + 10
		case c >= 'A' && c <= 'F': v = c - 'A' + 10
		case: return {}, .Invalid_Hex
		}
		key[i / 2] |= v << 4 if i % 2 == 0 else v
	}
	return from_secret(key)
}

@(require_results)
from_keystore :: proc(json, password: string, allocator := context.allocator) -> (Local_Signer, Error) {
	key, err := vault.keystore_decrypt(json, password, allocator)
	defer mem.zero_explicit(&key, size_of(key))
	if err != .None {
		return {}, map_vault_error(err)
	}
	return from_secret(key)
}

@(require_results)
random :: proc() -> (Local_Signer, Error) {
	ctx, err := secp.context_create()
	if err != .None {
		return {}, map_secp_error(err)
	}
	defer secp.context_destroy(&ctx)
	key, kerr := secp.secret_key_generate(&ctx)
	defer mem.zero_explicit(&key, size_of(key))
	if kerr != .None {
		return {}, map_secp_error(kerr)
	}
	return from_secret(key)
}

@(require_results)
hd_account :: proc(s: ^Hd_Signer, index: u32) -> (Local_Signer, Error) {
	if s == nil || index >= bip32.HARDENED {
		return {}, .Derivation_Failed
	}
	ctx, err := secp.context_create()
	if err != .None {
		return {}, map_secp_error(err)
	}
	defer secp.context_destroy(&ctx)
	current, derr := bip32.master_from_seed(&ctx, s.seed[:])
	if derr != .None { return {}, map_bip32_error(derr) }
	defer bip32.key_wipe(&current)
	steps := [5]u32{s.path_base[0], s.path_base[1], s.path_base[2], s.path_base[3], index}
	for step in steps {
		next, next_err := bip32.derive_child(&ctx, current, step)
		bip32.key_wipe(&current)
		if next_err != .None { return {}, map_bip32_error(next_err) }
		current = next
		bip32.key_wipe(&next)
	}
	key := bip32.secret_of(current)
	defer mem.zero_explicit(&key, size_of(key))
	return from_secret(key)
}

@(require_results)
from_mnemonic :: proc(phrase, passphrase: string, index: u32 = 0) -> (Hd_Signer, Error) {
	seed, err := bip39.to_seed(phrase, passphrase)
	defer mem.zero_explicit(&seed, size_of(seed))
	if err != .None {
		return {}, map_bip39_error(err)
	}
	hd := Hd_Signer{seed = seed, path_base = {44 | bip32.HARDENED, 60 | bip32.HARDENED, bip32.HARDENED, 0}, index = index}
	defer mem.zero_explicit(&hd, size_of(hd))
	local, lerr := hd_account(&hd, index)
	if lerr != .None {
		mem.zero_explicit(&hd.seed, size_of(hd.seed))
		return {}, lerr
	}
	hd.local = local
	mem.zero_explicit(&local, size_of(local))
	return hd, .None
}

local_destroy :: proc(s: ^Local_Signer) {
	if s == nil { return }
	secp.context_destroy(&s.ctx)
	mem.zero_explicit(s, size_of(s^))
}

signer_destroy :: proc(s: ^Signer) {
	if s == nil { return }
	switch &v in s^ {
	case Local_Signer: local_destroy(&v)
	case Hd_Signer:
		local_destroy(&v.local)
		mem.zero_explicit(&v.seed, size_of(v.seed))
	case External_Signer:
	}
	mem.zero_explicit(s, size_of(s^))
}

signer_address :: proc(s: ^Signer) -> types.Address {
	if s == nil { return {} }
	switch &v in s^ {
	case Local_Signer: return v.address
	case Hd_Signer: return v.local.address
	case External_Signer: return v.address
	}
	return {}
}

@(require_results)
local_sign_hash :: proc(s: ^Local_Signer, hash: types.Hash) -> (types.Signature, Error) {
	if s == nil { return {}, .Crypto_Failed }
	return sign_digest_recoverable(&s.ctx, s.secret, hash)
}

// hd_sign_hash signs with the currently selected derived account.
@(require_results)
hd_sign_hash :: proc(s: ^Hd_Signer, hash: types.Hash) -> (types.Signature, Error) {
	if s == nil { return {}, .Crypto_Failed }
	return local_sign_hash(&s.local, hash)
}

// external_sign_hash calls the external digest callback.
@(require_results)
external_sign_hash :: proc(s: ^External_Signer, hash: types.Hash) -> (types.Signature, Error) {
	if s == nil || s.sign_hash == nil { return {}, .Missing_Callback }
	return s.sign_hash(s.user, hash)
}

@(require_results)
signer_sign_hash :: proc(s: ^Signer, hash: types.Hash) -> (types.Signature, Error) {
	if s == nil { return {}, .Crypto_Failed }
	switch &v in s^ {
	case Local_Signer: return local_sign_hash(&v, hash)
	case Hd_Signer: return hd_sign_hash(&v, hash)
	case External_Signer: return external_sign_hash(&v, hash)
	}
	return {}, .Crypto_Failed
}

@(require_results)
signer_sign_message :: proc(s: ^Signer, msg: []u8) -> (types.Signature, Error) {
	return signer_sign_hash(s, eip712.personal_sign_hash(msg))
}

@(require_results)
signer_sign_typed_data :: proc(s: ^Signer, typed: ^eip712.Typed_Data, allocator := context.allocator) -> (types.Signature, Error) {
	if s == nil || typed == nil { return {}, .Typed_Data_Failed }
	if v, ok := s^.(External_Signer); ok && v.sign_typed_data != nil {
		return v.sign_typed_data(v.user, typed, allocator)
	}
	hash, err := eip712.typed_data_signing_hash(typed^, allocator)
	if err != .None { return {}, map_eip712_error(err) }
	return signer_sign_hash(s, hash)
}

@(require_results)
signer_sign_authorization :: proc(s: ^Signer, auth: tx.Authorization, allocator := context.allocator) -> (tx.Signed_Authorization, Error) {
	hash, err := tx.authorization_signing_hash(auth, allocator)
	if err != .None { return {}, map_tx_error(err) }
	sig, serr := signer_sign_hash(s, hash)
	if serr != .None { return {}, serr }
	return {auth = auth, signature = sig}, .None
}

// signer_sign_tx returns a signed envelope borrowing the transaction's slices.
@(require_results)
signer_sign_tx :: proc(s: ^Signer, transaction: tx.Tx, allocator := context.allocator) -> (tx.Signed_Tx, Error) {
	if s == nil { return {}, .Crypto_Failed }
	t := transaction
	chain: Maybe(u64)
	switch &v in s^ {
	case Local_Signer: chain = v.chain_id
	case Hd_Signer: chain = v.local.chain_id
	case External_Signer:
	}
	if id, ok := chain.?; ok {
		switch &v in t {
		case tx.Legacy_Tx:
			if existing, present := v.chain_id.?; present && existing != id { return {}, .Chain_Id_Mismatch }
			v.chain_id = id
		case tx.Eip2930_Tx:
			if v.chain_id != id { return {}, .Chain_Id_Mismatch }
		case tx.Eip1559_Tx:
			if v.chain_id != id { return {}, .Chain_Id_Mismatch }
		case tx.Eip7702_Tx:
			if v.chain_id != id { return {}, .Chain_Id_Mismatch }
		}
	}
	hash, err := tx.tx_signing_hash(t, allocator)
	if err != .None { return {}, map_tx_error(err) }
	sig: types.Signature
	serr: Error
	if v, ok := s^.(External_Signer); ok && v.sign_tx != nil {
		sig, serr = v.sign_tx(v.user, t, allocator)
	} else {
		sig, serr = signer_sign_hash(s, hash)
	}
	if serr != .None { return {}, serr }
	if !types.signature_is_valid(sig) || !types.signature_is_low_s(sig) { return {}, .Invalid_Signature }
	return {tx = t, signature = sig}, .None
}
