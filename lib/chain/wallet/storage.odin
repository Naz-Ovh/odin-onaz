// Persistent wallet file format.
//
// The file is a single, versioned container written crash-safely through
// crypto/vault.save_file:
//
//   offset  size  field
//   0       4     magic "OWAL"
//   4       1     version (1)
//   5       1     flags (must be 0)
//   6       4     metadata_len (little-endian u32)
//   10      n     metadata (accounts and Hedera account-id mappings)
//   10+n    32    metadata MAC = HMAC-SHA256(secret_bytes, prefix||metadata||blob)
//   42+n    m     secrets blob: crypto/vault binary blob (sealed with password)
//   end-32  32    SHA-256 checksum of every preceding byte
//
// The secrets (mnemonic seed or imported key) exist in plaintext only
// inside the vault blob's authenticated ciphertext. The metadata is in the
// header so account_list works without the password; its integrity is
// protected twice: the trailing SHA-256 catches accidental/byte-flip
// corruption at load time without the password, and the secret-keyed MAC
// is verified on unlock (and every change), so a malicious rewrite that
// also fixes the checksum is still rejected with .Corrupt.
package wallet

import "core:crypto"
import "core:crypto/hmac"
import "core:encoding/endian"
import "core:slice"
import "core:strings"
import bip39 "onaz:crypto/bip39"
import vault "onaz:crypto/vault"

MAGIC :: "OWAL"
VERSION :: u8(1)
FILE_PREFIX_SIZE :: 10
METADATA_MAC_SIZE :: 32
FILE_CHECKSUM_SIZE :: 32
METADATA_MIN_SIZE :: 8 // account count u32 + Hedera id count u32
MIN_BLOB_SIZE :: vault.BLOB_HEADER_SIZE + vault.BLOB_TAG_SIZE

Secret_Kind :: enum u8 {
	Seed         = 1,
	Imported_Key = 2,
}

// parse_secret_payload decodes the vault plaintext into a seed or imported
// key. Output parameters are only written on success. Any malformed or
// unknown payload returns .Corrupt.
@(private = "package", require_results)
parse_secret_payload :: proc(
	data: []u8,
	kind: ^Secret_Kind,
	seed: ^bip39.Seed,
	imported_chain: ^Chain,
	imported_key: ^[32]u8,
) -> Error {
	if len(data) == 0 {
		return .Corrupt
	}
	switch data[0] {
	case 1:
		if len(data) != 1 + 64 {
			return .Corrupt
		}
		kind^ = .Seed
		copy(seed[:], data[1:])
		return .None
	case 2:
		if len(data) != 1 + 1 + 32 {
			return .Corrupt
		}
		chain, cerr := chain_from_byte(data[1])
		if cerr != .None {
			return .Corrupt
		}
		kind^ = .Imported_Key
		imported_chain^ = chain
		copy(imported_key[:], data[2:])
		return .None
	case:
		return .Corrupt
	}
}

@(private, require_results)
checked_add :: proc(a, b: int) -> (int, bool) {
	if b < 0 || a > max(int) - b {
		return 0, false
	}
	return a + b, true
}

// fits_u32 reports whether a count or byte length fits an encoded u32 field.
// Taking u64 keeps the bound identical on 32- and 64-bit int targets instead
// of casting max(u32) to int (which is -1 on 32-bit).
@(private, require_results)
fits_u32 :: proc(n: u64) -> bool {
	return n <= u64(max(u32))
}

@(private)
put_u32 :: proc(dst: []u8, offset: int, value: u32) {
	endian.unchecked_put_u32le(dst[offset:offset + 4], value)
}

// metadata_size computes the canonical encoded metadata byte length.
@(private, require_results)
metadata_size :: proc(w: ^Wallet) -> (int, Error) {
	if w == nil {
		return 0, .Invalid_Account
	}
	if !fits_u32(u64(len(w.accounts))) || !fits_u32(u64(len(w.hedera_ids))) {
		return 0, .Invalid_Payload
	}
	size := 4
	for acc in w.accounts {
		n, ok := checked_add(size, 1 + 4 + 4)
		if !ok {
			return 0, .Invalid_Payload
		}
		size = n
		n, ok = checked_add(size, len(acc.label))
		if !ok || !fits_u32(u64(len(acc.label))) {
			return 0, .Invalid_Payload
		}
		size = n
		n, ok = checked_add(size, 4)
		if !ok {
			return 0, .Invalid_Payload
		}
		size = n
		n, ok = checked_add(size, len(acc.address_string))
		if !ok || !fits_u32(u64(len(acc.address_string))) {
			return 0, .Invalid_Payload
		}
		size = n
	}
	n, ok := checked_add(size, 4)
	if !ok {
		return 0, .Invalid_Payload
	}
	size = n
	for entry in w.hedera_ids {
		n, ok = checked_add(size, 1 + 4 + 4)
		if !ok {
			return 0, .Invalid_Payload
		}
		size = n
		n, ok = checked_add(size, len(entry.account_id))
		if !ok || !fits_u32(u64(len(entry.account_id))) {
			return 0, .Invalid_Payload
		}
		size = n
	}
	if !fits_u32(u64(size)) {
		return 0, .Invalid_Payload
	}
	return size, .None
}

// metadata_write_exact writes size bytes of canonical metadata, where size is
// the validated metadata_size(w). dst must be disjoint from wallet-owned bytes
// and at least size long; only the required prefix is touched.
@(private, require_results)
metadata_write_exact :: proc(w: ^Wallet, dst: []u8, size: int) -> (int, Error) {
	if w == nil {
		return 0, .Invalid_Account
	}
	if size < 0 || len(dst) < size {
		return 0, .Invalid_Payload
	}
	pos := 0
	put_u32(dst, pos, u32(len(w.accounts)))
	pos += 4
	for acc in w.accounts {
		dst[pos] = u8(acc.chain)
		pos += 1
		put_u32(dst, pos, acc.index)
		pos += 4
		put_u32(dst, pos, u32(len(acc.label)))
		pos += 4
		copy(dst[pos:], acc.label)
		pos += len(acc.label)
		put_u32(dst, pos, u32(len(acc.address_string)))
		pos += 4
		copy(dst[pos:], acc.address_string)
		pos += len(acc.address_string)
	}
	put_u32(dst, pos, u32(len(w.hedera_ids)))
	pos += 4
	for entry in w.hedera_ids {
		dst[pos] = u8(entry.chain)
		pos += 1
		put_u32(dst, pos, entry.index)
		pos += 4
		put_u32(dst, pos, u32(len(entry.account_id)))
		pos += 4
		copy(dst[pos:], entry.account_id)
		pos += len(entry.account_id)
	}
	if pos != size {
		return 0, .Invalid_Payload
	}
	return size, .None
}

// metadata_serialize encodes the account list and Hedera mappings in the
// canonical little-endian layout described in the README.
@(require_results)
metadata_serialize :: proc(w: ^Wallet, allocator := context.allocator) -> ([]u8, Error) {
	size, serr := metadata_size(w)
	if serr != .None {
		return nil, serr
	}
	out, aerr := make([]u8, size, allocator)
	if aerr != nil {
		return nil, .Out_Of_Memory
	}
	_, werr := metadata_write_exact(w, out, size)
	if werr != .None {
		delete(out, allocator)
		return nil, werr
	}
	return out, .None
}

@(private, require_results)
read_u32 :: proc(data: []u8, pos: ^int) -> (u32, bool) {
	if pos^ < 0 || pos^ > len(data) - 4 {
		return 0, false
	}
	value := endian.unchecked_get_u32le(data[pos^:pos^ + 4])
	pos^ += 4
	return value, true
}

@(private, require_results)
read_bytes :: proc(data: []u8, pos: ^int, length: u32) -> ([]u8, bool) {
	if pos^ < 0 || pos^ > len(data) {
		return nil, false
	}
	// Check the u32 length in u64 before narrowing so the int cast cannot
	// truncate on 32-bit targets.
	if u64(length) > u64(len(data) - pos^) {
		return nil, false
	}
	n := int(length)
	out := data[pos^:pos^ + n]
	pos^ += n
	return out, true
}

@(private, require_results)
metadata_keys_duplicate :: proc(keys: []u64) -> bool {
	slice.sort(keys)
	for i in 1 ..< len(keys) {
		if keys[i] == keys[i - 1] {
			return true
		}
	}
	return false
}

@(private, require_results)
metadata_key_of :: proc(chain: Chain, index: u32) -> u64 {
	return (u64(chain) << 32) | u64(index)
}

// metadata_parse decodes header metadata strictly into w.accounts and
// w.hedera_ids. Any malformed, truncated, overflowing, duplicate or
// trailing data returns .Corrupt. The caller owns w's allocator and
// destroys partial values on error.
@(private, require_results)
parse_metadata :: proc(w: ^Wallet, data: []u8) -> Error {
	pos := 0
	count, ok := read_u32(data, &pos)
	if !ok {
		return .Corrupt
	}
	if u64(count) > u64(len(data) - pos) / 13 {
		return .Corrupt
	}
	if err := metadata_parse_accounts(w, data, &pos, int(count)); err != .None {
		return err
	}
	hcount, hok := read_u32(data, &pos)
	if !hok {
		return .Corrupt
	}
	if u64(hcount) > u64(len(data) - pos) / 9 {
		return .Corrupt
	}
	if err := metadata_parse_hedera_ids(w, data, &pos, int(hcount)); err != .None {
		return err
	}
	if pos != len(data) {
		return .Corrupt
	}
	return .None
}

@(private, require_results)
metadata_parse_accounts :: proc(w: ^Wallet, data: []u8, pos: ^int, count: int) -> Error {
	keys_stack: [64]u64
	keys: []u64
	keys_owned := false
	defer if keys_owned {
		delete(keys, w.allocator)
	}
	if count <= len(keys_stack) {
		keys = keys_stack[:count]
	} else {
		allocated, kerr := make([]u64, count, w.allocator)
		if kerr != nil {
			return .Out_Of_Memory
		}
		keys = allocated
		keys_owned = true
	}
	for i in 0 ..< count {
		if pos^ >= len(data) {
			return .Corrupt
		}
		chain, cerr := chain_from_byte(data[pos^])
		pos^ += 1
		if cerr != .None {
			return .Corrupt
		}
		index, iok := read_u32(data, pos)
		if !iok {
			return .Corrupt
		}
		keys[i] = metadata_key_of(chain, index)
		label_len, lok := read_u32(data, pos)
		if !lok {
			return .Corrupt
		}
		label_bytes, lblok := read_bytes(data, pos, label_len)
		if !lblok {
			return .Corrupt
		}
		addr_len, aok := read_u32(data, pos)
		if !aok {
			return .Corrupt
		}
		addr_bytes, adok := read_bytes(data, pos, addr_len)
		if !adok {
			return .Corrupt
		}
		label, lerr := strings.clone(string(label_bytes), w.allocator)
		if lerr != nil {
			return .Out_Of_Memory
		}
		address, aerr := strings.clone(string(addr_bytes), w.allocator)
		if aerr != nil {
			delete(label, w.allocator)
			return .Out_Of_Memory
		}
		_, append_err := append(&w.accounts, Account{
			chain = chain,
			index = index,
			label = label,
			address_string = address,
		})
		if append_err != nil {
			delete(label, w.allocator)
			delete(address, w.allocator)
			return .Out_Of_Memory
		}
	}
	if metadata_keys_duplicate(keys) {
		return .Corrupt
	}
	return .None
}

@(private, require_results)
metadata_parse_hedera_ids :: proc(w: ^Wallet, data: []u8, pos: ^int, count: int) -> Error {
	keys_stack: [64]u64
	keys: []u64
	keys_owned := false
	defer if keys_owned {
		delete(keys, w.allocator)
	}
	if count <= len(keys_stack) {
		keys = keys_stack[:count]
	} else {
		allocated, kerr := make([]u64, count, w.allocator)
		if kerr != nil {
			return .Out_Of_Memory
		}
		keys = allocated
		keys_owned = true
	}
	for i in 0 ..< count {
		if pos^ >= len(data) {
			return .Corrupt
		}
		chain, cerr := chain_from_byte(data[pos^])
		pos^ += 1
		if cerr != .None {
			return .Corrupt
		}
		if chain != .Hedera_Ed25519 && chain != .Hedera_Ecdsa {
			return .Corrupt
		}
		index, iok := read_u32(data, pos)
		if !iok {
			return .Corrupt
		}
		keys[i] = metadata_key_of(chain, index)
		id_len, lok := read_u32(data, pos)
		if !lok {
			return .Corrupt
		}
		if id_len == 0 || id_len > 128 {
			return .Corrupt
		}
		id_bytes, idok := read_bytes(data, pos, id_len)
		if !idok {
			return .Corrupt
		}
		id_str, serr := strings.clone(string(id_bytes), w.allocator)
		if serr != nil {
			return .Out_Of_Memory
		}
		_, append_err := append(&w.hedera_ids, Hedera_Account_Id{
			chain = chain,
			index = index,
			account_id = id_str,
		})
		if append_err != nil {
			delete(id_str, w.allocator)
			return .Out_Of_Memory
		}
	}
	if metadata_keys_duplicate(keys) {
		return .Corrupt
	}
	return .None
}

@(private, require_results)
metadata_mac_compute :: proc(secret_bytes: []u8, metadata: []u8, blob: []u8) -> ([32]u8, Error) {
	if !fits_u32(u64(len(metadata))) {
		return {}, .Invalid_Payload
	}
	prefix: [FILE_PREFIX_SIZE]u8
	copy(prefix[:4], MAGIC)
	prefix[4] = VERSION
	prefix[5] = 0
	put_u32(prefix[:], 6, u32(len(metadata)))
	tag: [METADATA_MAC_SIZE]u8
	ctx: hmac.Context
	hmac.init(&ctx, .SHA256, secret_bytes)
	hmac.update(&ctx, prefix[:])
	hmac.update(&ctx, metadata)
	hmac.update(&ctx, blob)
	hmac.final(&ctx, tag[:])
	return tag, .None
}

@(private, require_results)
metadata_mac_expected :: proc(w: ^Wallet, secret_bytes: []u8) -> ([32]u8, Error) {
	metadata, serr := metadata_serialize(w, w.allocator)
	if serr != .None {
		return {}, serr
	}
	defer delete(metadata, w.allocator)
	return metadata_mac_compute(secret_bytes, metadata, w.secret_blob)
}

// refresh_metadata_mac recomputes w.metadata_mac after a metadata change
// (or initial construction) using the unlocked secret.
@(private, require_results)
refresh_metadata_mac :: proc(w: ^Wallet) -> Error {
	if w == nil {
		return .Invalid_Account
	}
	if !w.unlocked {
		return .Locked
	}
	if w.has_seed {
		return refresh_metadata_mac_with(w, w.seed[:])
	}
	if w.has_imported {
		return refresh_metadata_mac_with(w, w.imported_key[:])
	}
	return .No_Seed
}

@(private, require_results)
refresh_metadata_mac_with :: proc(w: ^Wallet, secret_bytes: []u8) -> Error {
	tag, err := metadata_mac_expected(w, secret_bytes)
	if err != .None {
		return err
	}
	w.metadata_mac = tag
	return .None
}

@(private, require_results)
verify_metadata_mac :: proc(w: ^Wallet, secret_bytes: []u8) -> Error {
	tag, err := metadata_mac_expected(w, secret_bytes)
	if err != .None {
		return err
	}
	if crypto.compare_constant_time(tag[:], w.metadata_mac[:]) != 1 {
		return .Corrupt
	}
	return .None
}
