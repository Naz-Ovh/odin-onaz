package blake3

// CPU feature selection uses core:sys/info at run time and compile-time
// simd.HAS_HARDWARE_SIMD on WASM. No procedure-pointer table is used.

import "core:simd"
import "core:sys/info"

// cpu_features returns the host feature set (compiled on every target).
@(private, require_results)
get_cpu_features :: proc "contextless" () -> info.CPU_Features {
	return info.cpu_features()
}

// Cached host capability flags, resolved once before main.
@(private)
cpu_avx2: bool
@(private)
cpu_sse41: bool
@(private)
cpu_128_simd: bool
@(private)
cpu_128_block: bool

@(init)
init_cpu_flags :: proc "contextless" () {
	f := get_cpu_features()
	hw_simd := simd.HAS_HARDWARE_SIMD
	when ODIN_ARCH == .amd64 || ODIN_ARCH == .i386 {
		cpu_avx2 = .avx2 in f
		cpu_sse41 = .sse2 in f && .ssse3 in f && .sse41 in f
		cpu_128_simd = hw_simd && ODIN_ENDIAN == .Little && .sse2 in f
		cpu_128_block = hw_simd && ODIN_ENDIAN == .Little && .sse2 in f && .ssse3 in f
	} else when ODIN_ARCH == .arm64 || ODIN_ARCH == .arm32 {
		cpu_avx2 = false
		cpu_sse41 = false
		cpu_128_simd = ODIN_ENDIAN == .Little && hw_simd && .asimd in f
		cpu_128_block = cpu_128_simd
	} else when ODIN_ARCH == .wasm32 || ODIN_ARCH == .wasm64p32 {
		cpu_avx2 = false
		cpu_sse41 = false
		cpu_128_simd = ODIN_ENDIAN == .Little && hw_simd
		cpu_128_block = cpu_128_simd
		_ = f
	} else {
		cpu_avx2 = false
		cpu_sse41 = false
		cpu_128_simd = false
		cpu_128_block = false
		_ = f
		_ = hw_simd
	}
}

// has_128_simd reports whether the 4-lane 128-bit path is safe to run.
@(private, require_results)
has_128_simd :: proc "contextless" () -> bool {
	return cpu_128_simd
}

// has_sse41_x86 reports whether the x86 SSE4.1 single-block path is safe.
@(private, require_results)
has_sse41_x86 :: proc "contextless" () -> bool {
	return cpu_sse41
}

// has_128_block reports whether the row-wise single-block path is safe:
// SSSE3 (pshufb) or NEON or WASM simd128.
@(private, require_results)
has_128_block :: proc "contextless" () -> bool {
	return cpu_128_block
}

// has_avx2 reports whether AVX2 is available on this CPU and OS.
@(private, require_results)
has_avx2 :: proc "contextless" () -> bool {
	return cpu_avx2
}

// simd_degree returns the active lane count: 8 for AVX2, 4 for 128-bit
// SIMD, or 1 for the scalar fallback.
@(private, require_results)
simd_degree :: proc "contextless" () -> int {
	if has_avx2() {
		return 8
	}
	if has_128_simd() {
		return 4
	}
	return 1
}

// hash_many_fallback uses the 128-bit path when available, else scalar.
@(private)
hash_many_fallback :: #force_no_inline proc "contextless" (inputs: [][^]u8, blocks: int, key: [8]u32, counter: u64, increment_counter: bool, flags, flags_start, flags_end: u8, out: []u8) {
	if has_128_simd() {
		hash_many_simd128(inputs, blocks, key, counter, increment_counter, flags, flags_start, flags_end, out)
	} else {
		hash_many_scalar(inputs, blocks, key, counter, increment_counter, flags, flags_start, flags_end, out)
	}
}

// hash_many hashes independent streams in parallel with the best backend.
@(private)
hash_many :: #force_inline proc "contextless" (inputs: [][^]u8, blocks: int, key: [8]u32, counter: u64, increment_counter: bool, flags, flags_start, flags_end: u8, out: []u8) {
	when ODIN_ARCH == .amd64 {
		if has_avx2() {
			hash_many_avx2(inputs, blocks, key, counter, increment_counter, flags, flags_start, flags_end, out)
			return
		}
	}
	hash_many_fallback(inputs, blocks, key, counter, increment_counter, flags, flags_start, flags_end, out)
}

// compress_in_place compresses one block into cv (single-block entry).
@(private)
compress_in_place :: proc "contextless" (cv: ^[8]u32, block: [^]u8, block_len: u32, counter: u64, flags: u8) {
	when ODIN_ARCH == .amd64 || ODIN_ARCH == .i386 {
		if has_sse41_x86() {
			compress_in_place_x86(cv, block, block_len, counter, flags)
			return
		}
	}
	if has_128_block() {
		compress_in_place_128(cv, block, block_len, counter, flags)
	} else {
		compress_in_place_scalar_bytes(cv, block, block_len, counter, flags)
	}
}

// compress_xof writes the 64-byte root output block (single-block entry).
@(private)
compress_xof :: proc "contextless" (cv: [8]u32, block: [^]u8, block_len: u32, counter: u64, flags: u8, out: ^[64]u8) {
	when ODIN_ARCH == .amd64 || ODIN_ARCH == .i386 {
		if has_sse41_x86() {
			compress_xof_x86(cv, block, block_len, counter, flags, out)
			return
		}
	}
	if has_128_block() {
		compress_xof_128(cv, block, block_len, counter, flags, out)
	} else {
		compress_xof_scalar_bytes(cv, block, block_len, counter, flags, out)
	}
}

// hash_one_row hashes one remaining stream with the best single-block path.
@(private)
hash_one_row :: proc "contextless" (input: [^]u8, blocks: int, key: [8]u32, counter: u64, flags, flags_start, flags_end: u8, out: []u8) #no_bounds_check {
	// Bounds: input has blocks*64 bytes; out has 32 bytes for store_cv.
	cv := key
	block_flags := flags | flags_start
	for b in 0 ..< blocks {
		if b + 1 == blocks {
			block_flags |= flags_end
		}
		compress_in_place(&cv, ([^]u8)(uintptr(input) + uintptr(b * 64)), 64, counter, block_flags)
		block_flags = flags
	}
	store_cv(out, cv)
}
