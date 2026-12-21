// Portable OWAL wallet byte codec. Produces and parses the exact native file
// format without OS file I/O, so js/wasm hosts can hand bytes to storage.
package wallet

import "core:crypto"
import "core:crypto/sha2"
import "core:encoding/endian"
import vault "onaz:crypto/vault"

// WALLET_BYTES_MAX is the 1 MiB OWAL byte cap, matching native load_file.
WALLET_BYTES_MAX :: 1 << 20

// WALLET_BYTES_MIN is the smallest valid OWAL container (metadata floor 8).
WALLET_BYTES_MIN :: FILE_PREFIX_SIZE + METADATA_MIN_SIZE + METADATA_MAC_SIZE + MIN_BLOB_SIZE + FILE_CHECKSUM_SIZE

@(private, require_results)
file_checksum :: proc(data: []u8) -> [FILE_CHECKSUM_SIZE]u8 {
	ctx: sha2.Context_256
	sha2.init_256(&ctx)
	sha2.update(&ctx, data)
	out: [FILE_CHECKSUM_SIZE]u8
	sha2.final(&ctx, out[:])
	return out
}

// No core:mem overlap predicate exists (only copy_non_overlapping); compare
// live-pointer starts by subtraction so pointer+length cannot overflow uintptr.
// Bounds/alias proof: both lengths are positive and starts come from live
// slices/structs; smaller-start subtraction is nonnegative and overlap holds
// iff that distance is below the first range's length.
@(private, require_results)
wallet_bytes_ranges_overlap :: proc(a: rawptr, a_len: int, b_ptr: uintptr, b_len: int) -> bool {
	if a == nil || a_len <= 0 || b_len <= 0 {
		return false
	}
	a_start := uintptr(a)
	if a_start <= b_ptr {
		return b_ptr - a_start < uintptr(a_len)
	}
	return a_start - b_ptr < uintptr(b_len)
}

@(private, require_results)
wallet_bytes_string_overlaps :: proc(s: string, b_ptr: uintptr, b_len: int) -> bool {
	if len(s) == 0 {
		return false
	}
	return wallet_bytes_ranges_overlap(rawptr(raw_data(s)), len(s), b_ptr, b_len)
}

// wallet_bytes_output_overlaps reports whether caller-supplied dst aliases
// wallet-owned bytes or the Wallet value itself; owned fresh buffers skip this.
@(private, require_results)
wallet_bytes_output_overlaps :: proc(w: ^Wallet, dst: []u8) -> bool {
	if len(dst) == 0 {
		return false
	}
	b_ptr := uintptr(raw_data(dst))
	b_len := len(dst)
	if wallet_bytes_ranges_overlap(rawptr(w), size_of(Wallet), b_ptr, b_len) {
		return true
	}
	if wallet_bytes_ranges_overlap(
		rawptr(raw_data(w.secret_blob)), len(w.secret_blob), b_ptr, b_len,
	) {
		return true
	}
	if wallet_bytes_ranges_overlap(
		rawptr(raw_data(w.accounts)), len(w.accounts) * size_of(Account), b_ptr, b_len,
	) {
		return true
	}
	if wallet_bytes_ranges_overlap(
		rawptr(raw_data(w.hedera_ids)),
		len(w.hedera_ids) * size_of(Hedera_Account_Id),
		b_ptr,
		b_len,
	) {
		return true
	}
	for acc in w.accounts {
		if wallet_bytes_string_overlaps(acc.label, b_ptr, b_len) ||
		   wallet_bytes_string_overlaps(acc.address_string, b_ptr, b_len) {
			return true
		}
	}
	for entry in w.hedera_ids {
		if wallet_bytes_string_overlaps(entry.account_id, b_ptr, b_len) {
			return true
		}
	}
	return false
}

// wallet_bytes_preflight validates shape once and returns exact metadata and
// total lengths. It performs the single metadata size traversal for callers.
@(private, require_results)
wallet_bytes_preflight :: proc(w: ^Wallet) -> (metadata_len, total: int, err: Error) {
	if w == nil {
		return 0, 0, .Invalid_Account
	}
	if len(w.secret_blob) < MIN_BLOB_SIZE {
		return 0, 0, .Corrupt
	}
	meta_len, merr := metadata_size(w)
	if merr != .None {
		return 0, 0, merr
	}
	sum := FILE_PREFIX_SIZE
	var_ok: bool
	sum, var_ok = checked_add(sum, meta_len)
	if !var_ok {
		return 0, 0, .Invalid_Payload
	}
	sum, var_ok = checked_add(sum, METADATA_MAC_SIZE)
	if !var_ok {
		return 0, 0, .Invalid_Payload
	}
	sum, var_ok = checked_add(sum, len(w.secret_blob))
	if !var_ok {
		return 0, 0, .Invalid_Payload
	}
	sum, var_ok = checked_add(sum, FILE_CHECKSUM_SIZE)
	if !var_ok {
		return 0, 0, .Invalid_Payload
	}
	if sum > WALLET_BYTES_MAX {
		return 0, 0, .Invalid_Payload
	}
	return meta_len, sum, .None
}

// wallet_bytes_encode_exact writes preflight-validated lengths without sizing
// again. Caller guarantees dst is at least total bytes and disjoint when
// caller-supplied; fresh owned output from wallet_to_bytes is disjoint.
@(private, require_results)
wallet_bytes_encode_exact :: proc(
	w: ^Wallet,
	dst: []u8,
	metadata_len: int,
	total: int,
) -> (int, Error) {
	if w == nil {
		return 0, .Invalid_Account
	}
	if metadata_len < 0 || total < 0 || len(dst) < total {
		return 0, .Invalid_Payload
	}
	written, merr := metadata_write_exact(w, dst[FILE_PREFIX_SIZE:], metadata_len)
	if merr != .None {
		return 0, merr
	}
	if written != metadata_len {
		return 0, .Invalid_Payload
	}
	copy(dst[:4], MAGIC)
	dst[4] = VERSION
	dst[5] = 0
	put_u32(dst, 6, u32(metadata_len))
	pos := FILE_PREFIX_SIZE + metadata_len
	copy(dst[pos:pos + METADATA_MAC_SIZE], w.metadata_mac[:])
	pos += METADATA_MAC_SIZE
	copy(dst[pos:pos + len(w.secret_blob)], w.secret_blob)
	pos += len(w.secret_blob)
	sum := file_checksum(dst[:pos])
	copy(dst[pos:pos + FILE_CHECKSUM_SIZE], sum[:])
	pos += FILE_CHECKSUM_SIZE
	if pos != total {
		return 0, .Invalid_Payload
	}
	return total, .None
}

// wallet_bytes_size returns the exact OWAL byte length wallet_bytes_encode
// writes. It validates wallet shape and the 1 MiB cap without allocating.
@(require_results)
wallet_bytes_size :: proc(w: ^Wallet) -> (int, Error) {
	_, total, err := wallet_bytes_preflight(w)
	return total, err
}

// wallet_bytes_encode writes the exact OWAL prefix into caller-owned dst
// without allocating. Larger dst tails are untouched; dst must be disjoint
// from wallet-owned storage and short dst rejects before any write.
@(require_results)
wallet_bytes_encode :: proc(w: ^Wallet, dst: []u8) -> (int, Error) {
	if w == nil {
		return 0, .Invalid_Account
	}
	metadata_len, total, perr := wallet_bytes_preflight(w)
	if perr != .None {
		return 0, perr
	}
	if len(dst) < total {
		return 0, .Invalid_Payload
	}
	if wallet_bytes_output_overlaps(w, dst[:total]) {
		return 0, .Invalid_Payload
	}
	return wallet_bytes_encode_exact(w, dst, metadata_len, total)
}

// wallet_to_bytes returns owned OWAL bytes with a single output allocation.
// Fresh allocator output is disjoint by construction, so no alias scan runs.
@(require_results)
wallet_to_bytes :: proc(w: ^Wallet, allocator := context.allocator) -> ([]u8, Error) {
	metadata_len, total, perr := wallet_bytes_preflight(w)
	if perr != .None {
		return nil, perr
	}
	out, aerr := make([]u8, total, allocator)
	if aerr != nil {
		return nil, .Out_Of_Memory
	}
	_, werr := wallet_bytes_encode_exact(w, out, metadata_len, total)
	if werr != .None {
		delete(out, allocator)
		return nil, werr
	}
	return out, .None
}

// wallet_from_bytes validates OWAL bytes and returns a locked wallet with
// metadata populated; wallet_unlock verifies the metadata MAC before use.
// Input is borrowed and never retained; a valid output owns all its copies.
@(require_results)
wallet_from_bytes :: proc(data: []u8, allocator := context.allocator) -> (Wallet, Error) {
	if len(data) < WALLET_BYTES_MIN || len(data) > WALLET_BYTES_MAX {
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
