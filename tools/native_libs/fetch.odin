package main

import "base:runtime"
import "core:compress"
import "core:compress/deflate"
import "core:crypto/hash"
import "core:encoding/endian"
import "core:encoding/hex"
import "onaz:net/http"

// Both pinned .tar.gz downloads are under 2 MiB.
MAX_DOWNLOAD_BYTES :: 16 * 1024 * 1024

// Memory ceiling for one unpacked archive; the real size is read at runtime.
MAX_TAR_BYTES :: 256 * 1024 * 1024

Install_Error :: enum {
	None,
	Invalid_Gzip,
	Archive_Too_Large,
	Checksum_Mismatch,
	Unsafe_Entry,
	Unsupported_Entry,
	Empty_Archive,
}

// fetch_source downloads the pinned archive and installs it at pin.source_dir.
// TLS certificates are verified by the HTTP client's defaults.
@(require_results)
fetch_source :: proc(pin: Pin, allocator := context.allocator) -> Error {
	// no_decode: the gzip layer is unpacked here, under its own size bound.
	gz := http.get(pin.url, {max_body_bytes = MAX_DOWNLOAD_BYTES, no_decode = true}, allocator) or_return
	defer delete(gz, allocator)
	return install_archive(gz, pin.sha256, pin.source_dir, allocator)
}

// install_archive unpacks a .tar.gz in memory, verifies the tar's SHA-256 and
// only then writes it to dest.
@(require_results)
install_archive :: proc(gz: []u8, sha256: string, dest: string, allocator := context.allocator) -> Error {
	tar_size := unpacked_size(gz) or_return
	tar_bytes := make([dynamic]u8, 0, tar_size, allocator) or_return
	defer delete(tar_bytes)
	deflate.decompress_gzip(&tar_bytes, gz, options = compress.Options{max_output_size = tar_size}, allocator = allocator) or_return
	verify_sha256(tar_bytes[:], sha256, allocator) or_return
	return extract_tar(tar_bytes[:], dest, allocator)
}

// unpacked_size reads the uncompressed size that gzip stores in its last
// four bytes, so no size has to be pinned per version.
@(require_results)
unpacked_size :: proc(gz: []u8) -> (size: int, err: Error) {
	if len(gz) < 4 {
		return 0, Install_Error.Invalid_Gzip
	}
	stored, ok := endian.get_u32(gz[len(gz) - 4:], .Little)
	if !ok {
		return 0, Install_Error.Invalid_Gzip
	}
	if stored > MAX_TAR_BYTES {
		return 0, Install_Error.Archive_Too_Large
	}
	return int(stored), nil
}

@(require_results)
verify_sha256 :: proc(data: []u8, expected: string, allocator: runtime.Allocator) -> Error {
	digest: [32]u8
	actual := hex.encode(hash.hash_bytes_to_buffer(.SHA256, data, digest[:]), allocator) or_return
	defer delete(actual, allocator)
	if string(actual) != expected {
		return Install_Error.Checksum_Mismatch
	}
	return nil
}
