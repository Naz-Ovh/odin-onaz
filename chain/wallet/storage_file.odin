#+build !freestanding
#+build !js
// Persistent wallet file I/O through crypto/vault's native file API.
// Excluded on js/wasm and freestanding targets, where core:os file I/O is
// unavailable; all in-memory wallet APIs remain available there.
package wallet

import "core:crypto"
import "core:crypto/sha2"
import "core:encoding/endian"
import vault "onaz:crypto/vault"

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
	if !fits_u32(u64(len(metadata))) {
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
