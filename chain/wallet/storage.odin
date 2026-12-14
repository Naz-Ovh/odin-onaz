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
import "core:crypto/sha2"
import "core:encoding/endian"
import "core:strings"
import bip39 "onaz:crypto/bip39"
import vault "onaz:crypto/vault"

MAGIC :: "OWAL"
VERSION :: u8(1)
FILE_PREFIX_SIZE :: 10
METADATA_MAC_SIZE :: 32
FILE_CHECKSUM_SIZE :: 32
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

@(private)
put_u32 :: proc(dst: []u8, offset: int, value: u32) {
	endian.unchecked_put_u32le(dst[offset:offset + 4], value)
}

// metadata_serialize encodes the account list and Hedera mappings in the
// canonical little-endian layout described in the README.
@(require_results)
metadata_serialize :: proc(w: ^Wallet, allocator := context.allocator) -> ([]u8, Error) {
	if w == nil {
		return nil, .Invalid_Account
	}
	if len(w.accounts) > int(max(u32)) || len(w.hedera_ids) > int(max(u32)) {
		return nil, .Invalid_Payload
	}
	size := 4
	for acc in w.accounts {
		n, ok := checked_add(size, 1 + 4 + 4)
		if !ok {
			return nil, .Invalid_Payload
		}
		size = n
		n, ok = checked_add(size, len(acc.label))
		if !ok || len(acc.label) > int(max(u32)) {
			return nil, .Invalid_Payload
		}
		size = n
		n, ok = checked_add(size, 4)
		if !ok {
			return nil, .Invalid_Payload
		}
		size = n
		n, ok = checked_add(size, len(acc.address_string))
		if !ok || len(acc.address_string) > int(max(u32)) {
			return nil, .Invalid_Payload
		}
		size = n
	}
	n, ok := checked_add(size, 4)
	if !ok {
		return nil, .Invalid_Payload
	}
	size = n
	for entry in w.hedera_ids {
		n, ok = checked_add(size, 1 + 4 + 4)
		if !ok {
			return nil, .Invalid_Payload
		}
		size = n
		n, ok = checked_add(size, len(entry.account_id))
		if !ok || len(entry.account_id) > int(max(u32)) {
			return nil, .Invalid_Payload
		}
		size = n
	}
	out, aerr := make([]u8, size, allocator)
	if aerr != nil {
		return nil, .Out_Of_Memory
	}
	pos := 0
	put_u32(out, pos, u32(len(w.accounts)))
	pos += 4
	for acc in w.accounts {
		out[pos] = u8(acc.chain)
		pos += 1
		put_u32(out, pos, acc.index)
		pos += 4
		put_u32(out, pos, u32(len(acc.label)))
		pos += 4
		copy(out[pos:], acc.label)
		pos += len(acc.label)
		put_u32(out, pos, u32(len(acc.address_string)))
		pos += 4
		copy(out[pos:], acc.address_string)
		pos += len(acc.address_string)
	}
	put_u32(out, pos, u32(len(w.hedera_ids)))
	pos += 4
	for entry in w.hedera_ids {
		out[pos] = u8(entry.chain)
		pos += 1
		put_u32(out, pos, entry.index)
		pos += 4
		put_u32(out, pos, u32(len(entry.account_id)))
		pos += 4
		copy(out[pos:], entry.account_id)
		pos += len(entry.account_id)
	}
	if pos != size {
		delete(out, allocator)
		return nil, .Invalid_Payload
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
	n := int(length)
	if n < 0 || pos^ < 0 || pos^ > len(data) || n > len(data) - pos^ {
		return nil, false
	}
	out := data[pos^:pos^ + n]
	pos^ += n
	return out, true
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
	if int(count) > (len(data) - pos) / 13 {
		return .Corrupt
	}
	for _ in 0 ..< int(count) {
		if pos >= len(data) {
			return .Corrupt
		}
		chain, cerr := chain_from_byte(data[pos])
		pos += 1
		if cerr != .None {
			return .Corrupt
		}
		index, iok := read_u32(data, &pos)
		if !iok {
			return .Corrupt
		}
		for existing in w.accounts {
			if existing.chain == chain && existing.index == index {
				return .Corrupt
			}
		}
		label_len, lok := read_u32(data, &pos)
		if !lok {
			return .Corrupt
		}
		label_bytes, lblok := read_bytes(data, &pos, label_len)
		if !lblok {
			return .Corrupt
		}
		addr_len, aok := read_u32(data, &pos)
		if !aok {
			return .Corrupt
		}
		addr_bytes, adok := read_bytes(data, &pos, addr_len)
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
	hcount, hok := read_u32(data, &pos)
	if !hok {
		return .Corrupt
	}
	if int(hcount) > (len(data) - pos) / 9 {
		return .Corrupt
	}
	for _ in 0 ..< int(hcount) {
		if pos >= len(data) {
			return .Corrupt
		}
		chain, cerr := chain_from_byte(data[pos])
		pos += 1
		if cerr != .None {
			return .Corrupt
		}
		if chain != .Hedera_Ed25519 && chain != .Hedera_Ecdsa {
			return .Corrupt
		}
		index, iok := read_u32(data, &pos)
		if !iok {
			return .Corrupt
		}
		for existing in w.hedera_ids {
			if existing.chain == chain && existing.index == index {
				return .Corrupt
			}
		}
		id_len, lok := read_u32(data, &pos)
		if !lok {
			return .Corrupt
		}
		if id_len == 0 || id_len > 128 {
			return .Corrupt
		}
		id_bytes, idok := read_bytes(data, &pos, id_len)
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
	if pos != len(data) {
		return .Corrupt
	}
	return .None
}

@(private, require_results)
metadata_mac_compute :: proc(secret_bytes: []u8, metadata: []u8, blob: []u8) -> ([32]u8, Error) {
	if len(metadata) > int(max(u32)) {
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

@(private, require_results)
file_checksum :: proc(data: []u8) -> [FILE_CHECKSUM_SIZE]u8 {
	ctx: sha2.Context_256
	sha2.init_256(&ctx)
	sha2.update(&ctx, data)
	out: [FILE_CHECKSUM_SIZE]u8
	sha2.final(&ctx, out[:])
	return out
}

// wallet_save serializes the wallet to a versioned OWAL file and writes it
// crash-safely through crypto/vault.save_file. Works locked and unlocked
// because metadata and secret_blob are kept current in memory.
@(require_results)
wallet_save :: proc(w: ^Wallet, path: string) -> Error {
	if w == nil {
		return .Invalid_Account
	}
	if len(w.secret_blob) < MIN_BLOB_SIZE {
		return .Corrupt
	}
	metadata, merr := metadata_serialize(w, w.allocator)
	if merr != .None {
		return merr
	}
	defer delete(metadata, w.allocator)
	if len(metadata) > int(max(u32)) {
		return .Invalid_Payload
	}
	total := FILE_PREFIX_SIZE
	var_ok: bool
	total, var_ok = checked_add(total, len(metadata))
	if !var_ok {
		return .Invalid_Payload
	}
	total, var_ok = checked_add(total, METADATA_MAC_SIZE)
	if !var_ok {
		return .Invalid_Payload
	}
	total, var_ok = checked_add(total, len(w.secret_blob))
	if !var_ok {
		return .Invalid_Payload
	}
	total, var_ok = checked_add(total, FILE_CHECKSUM_SIZE)
	if !var_ok {
		return .Invalid_Payload
	}
	out, aerr := make([]u8, total, w.allocator)
	if aerr != nil {
		return .Out_Of_Memory
	}
	defer delete(out, w.allocator)
	copy(out[:4], MAGIC)
	out[4] = VERSION
	out[5] = 0
	put_u32(out, 6, u32(len(metadata)))
	pos := FILE_PREFIX_SIZE
	copy(out[pos:], metadata)
	pos += len(metadata)
	copy(out[pos:], w.metadata_mac[:])
	pos += METADATA_MAC_SIZE
	copy(out[pos:], w.secret_blob)
	pos += len(w.secret_blob)
	body := out[:pos]
	sum := file_checksum(body)
	copy(out[pos:], sum[:])
	if ferr := vault.save_file(path, out); ferr != .None {
		return map_vault_file_error(ferr)
	}
	return .None
}

// wallet_load reads and strictly parses an OWAL file, verifies its SHA-256
// checksum and vault header, and returns a locked wallet with its metadata
// populated. Unlock with wallet_unlock to recover the seed/key and verify
// the secret-keyed metadata MAC. A missing file is .Io_Error; a malformed,
// truncated or tampered file is .Corrupt.
@(require_results)
wallet_load :: proc(path: string, allocator := context.allocator) -> (Wallet, Error) {
	data, lerr := vault.load_file(path, allocator)
	if lerr != .None {
		return {}, .Io_Error
	}
	defer delete(data, allocator)
	if len(data) < FILE_PREFIX_SIZE + METADATA_MAC_SIZE + MIN_BLOB_SIZE + FILE_CHECKSUM_SIZE {
		return {}, .Corrupt
	}
	body_end := len(data) - FILE_CHECKSUM_SIZE
	sum := file_checksum(data[:body_end])
	if crypto.compare_constant_time(sum[:], data[body_end:]) != 1 {
		return {}, .Corrupt
	}
	if string(data[:4]) != MAGIC || data[4] != VERSION || data[5] != 0 {
		return {}, .Corrupt
	}
	metadata_len := endian.unchecked_get_u32le(data[6:10])
	pos := FILE_PREFIX_SIZE
	if u64(metadata_len) > u64(body_end - pos) {
		return {}, .Corrupt
	}
	metadata_end := pos + int(metadata_len)
	if metadata_end + METADATA_MAC_SIZE + MIN_BLOB_SIZE > body_end {
		return {}, .Corrupt
	}
	metadata := data[pos:metadata_end]
	pos = metadata_end
	mac_start := pos
	pos += METADATA_MAC_SIZE
	mac := data[mac_start:pos]
	blob := data[pos:body_end]
	header, herr := vault.header_parse(blob)
	if herr != .None {
		return {}, .Corrupt
	}
	w, ierr := wallet_init(allocator, header.params)
	if ierr != .None {
		return {}, ierr
	}
	if perr := parse_metadata(&w, metadata); perr != .None {
		wallet_destroy(&w)
		if perr == .Out_Of_Memory {
			return {}, .Out_Of_Memory
		}
		return {}, .Corrupt
	}
	blob_copy, berr := make([]u8, len(blob), allocator)
	if berr != nil {
		wallet_destroy(&w)
		return {}, .Out_Of_Memory
	}
	copy(blob_copy, blob)
	w.secret_blob = blob_copy
	copy(w.metadata_mac[:], mac)
	w.kdf = header.params
	w.unlocked = false
	return w, .None
}
