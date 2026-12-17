// Digest helpers (SHA-256, SHA-1, MD5) and deterministic 9-hex-char
// build_id computation backed by Odin's core:crypto packages.
package pack_core

import "core:crypto/hash"
import "core:crypto/legacy/md5"
import "core:crypto/legacy/sha1"
import "core:encoding/endian"
import "core:sort"
import "core:strings"

@(private = "file")
HEX_DIGITS := [16]u8{'0', '1', '2', '3', '4', '5', '6', '7', '8', '9', 'a', 'b', 'c', 'd', 'e', 'f'}

// sha256_bytes computes the raw 32-byte SHA-256 digest of data.
@(require_results)
sha256_bytes :: proc(data: []u8) -> [32]u8 {
	out: [32]u8
	_ = hash.hash_bytes_to_buffer(.SHA256, data, out[:])
	return out
}

// sha1_bytes computes the raw 20-byte SHA-1 digest of data.
@(require_results)
sha1_bytes :: proc(data: []u8) -> [20]u8 {
	out: [20]u8
	ctx: sha1.Context
	sha1.init(&ctx)
	sha1.update(&ctx, data)
	sha1.final(&ctx, out[:])
	return out
}

// md5_bytes computes the raw 16-byte MD5 digest of data.
@(require_results)
md5_bytes :: proc(data: []u8) -> [16]u8 {
	out: [16]u8
	ctx: md5.Context
	md5.init(&ctx)
	md5.update(&ctx, data)
	md5.final(&ctx, out[:])
	return out
}

// encode_hex converts digest bytes to lowercase ASCII hex.
@(require_results)
encode_hex :: proc(digest: []u8, allocator := context.allocator) -> (string, Error) {
	buf, aerr := make([]u8, len(digest) * 2, allocator)
	if aerr != nil || buf == nil {
		return "", .Alloc_Failed
	}
	for b, i in digest {
		buf[i * 2] = HEX_DIGITS[b >> 4]
		buf[i * 2 + 1] = HEX_DIGITS[b & 0x0f]
	}
	return string(buf), .None
}

// sha256_hex returns the 64-char lowercase hex SHA-256 of data.
@(require_results)
sha256_hex :: proc(data: []u8, allocator := context.allocator) -> (string, Error) {
	d := sha256_bytes(data)
	return encode_hex(d[:], allocator)
}

// sha1_hex returns the 40-char lowercase hex SHA-1 of data.
@(require_results)
sha1_hex :: proc(data: []u8, allocator := context.allocator) -> (string, Error) {
	d := sha1_bytes(data)
	return encode_hex(d[:], allocator)
}

// md5_hex returns the 32-char lowercase hex MD5 of data.
@(require_results)
md5_hex :: proc(data: []u8, allocator := context.allocator) -> (string, Error) {
	d := md5_bytes(data)
	return encode_hex(d[:], allocator)
}

// compute_build_id returns the first 9 lowercase hex characters of a
// deterministic SHA-1 over version, sorted files (path + length + bytes
// + executable bit), and optional extra blobs (icons, setup binary).
@(require_results)
compute_build_id :: proc(version: string, files: []File_Entry, extra_blobs: [][]u8 = nil, allocator := context.allocator) -> (string, Error) {
	idxs, aerr := make([]int, len(files), context.temp_allocator)
	if aerr != nil {
		return "", .Alloc_Failed
	}
	for i in 0 ..< len(files) {
		idxs[i] = i
	}
	// Sort indices by rel_path cleanly via temp scratch view.
	Path_Ref :: struct {
		idx:  int,
		path: string,
	}
	refs, rerr := make([]Path_Ref, len(files), context.temp_allocator)
	if rerr != nil {
		return "", .Alloc_Failed
	}
	for i in 0 ..< len(files) {
		refs[i] = Path_Ref{idx = idxs[i], path = files[i].rel_path}
	}
	sort.quick_sort_proc(refs, proc(a, b: Path_Ref) -> int {
		return strings.compare(a.path, b.path)
	})

	ctx: sha1.Context
	sha1.init(&ctx)
	sha1.update(&ctx, transmute([]u8)version)
	zero := [1]u8{0}
	sha1.update(&ctx, zero[:])

	len_buf: [8]u8
	for ref in refs {
		f := files[ref.idx]
		sha1.update(&ctx, transmute([]u8)f.rel_path)
		sha1.update(&ctx, zero[:])
		exec_b := [1]u8{1 if f.executable else 0}
		sha1.update(&ctx, exec_b[:])
		_ = endian.put_u64(len_buf[:], .Little, u64(len(f.data)))
		sha1.update(&ctx, len_buf[:])
		sha1.update(&ctx, f.data)
		if len(f.symlink_target) > 0 {
			sha1.update(&ctx, zero[:])
			sha1.update(&ctx, transmute([]u8)f.symlink_target)
		}
	}
	for blob in extra_blobs {
		sha1.update(&ctx, zero[:])
		_ = endian.put_u64(len_buf[:], .Little, u64(len(blob)))
		sha1.update(&ctx, len_buf[:])
		sha1.update(&ctx, blob)
	}
	digest: [20]u8
	sha1.final(&ctx, digest[:])
	full, herr := encode_hex(digest[:], context.temp_allocator)
	if herr != .None {
		return "", herr
	}
	cloned, cerr := strings.clone(full[:9], allocator)
	if cerr != nil {
		return "", .Alloc_Failed
	}
	return cloned, .None
}
