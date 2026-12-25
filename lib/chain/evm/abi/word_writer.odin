package abi

import "base:intrinsics"
import math_bits "core:math/bits"
import types "onaz:chain/evm/types"

// Borrowed word-level ABI writer used by direct typed encoders. The caller
// computes the exact total with checked word_add_len/word_padded_len/
// word_bytes_span calls and word_writer_init checks it once against dst. Puts
// return nothing and rely on normal slice bounds checks to panic on a wrong
// total; word_writer_done verifies that the declared total was filled exactly.

Word_Writer :: struct {
	dst: []u8,
	pos: int,
}

// word_add_len returns a+b, rejecting negative values or int overflow.
@(require_results)
word_add_len :: #force_inline proc(a, b: int) -> (int, Error) {
	if a < 0 || b < 0 || a > max(int) - b {
		return 0, .Out_Of_Range
	}
	return a + b, .None
}

// word_padded_len rounds n up to a 32-byte multiple.
@(require_results)
word_padded_len :: #force_inline proc(n: int) -> (int, Error) {
	if n < 0 {
		return 0, .Out_Of_Range
	}
	rem := n % WORD_BYTES
	if rem == 0 {
		return n, .None
	}
	pad := WORD_BYTES - rem
	if n > max(int) - pad {
		return 0, .Out_Of_Range
	}
	return n + pad, .None
}

// word_bytes_span returns the encoded size of a bytes/string value: its
// length word plus the zero-padded payload.
@(require_results)
word_bytes_span :: #force_inline proc(n: int) -> (out: int, err: Error) {
	padded := word_padded_len(n) or_return
	return word_add_len(WORD_BYTES, padded)
}

// word_writer_init checks total once and returns a writer over dst[:total].
@(require_results)
word_writer_init :: #force_inline proc(dst: []u8, total: int) -> (Word_Writer, Error) {
	if total < 0 {
		return {}, .Out_Of_Range
	}
	if len(dst) < total {
		return {}, .Buffer_Too_Small
	}
	return Word_Writer{dst = dst[:total]}, .None
}

// word_writer_done returns the written prefix; every byte of total must have
// been written.
@(require_results)
word_writer_done :: #force_inline proc(w: ^Word_Writer) -> ([]u8, Error) {
	if w.pos != len(w.dst) {
		return nil, .Out_Of_Range
	}
	return w.dst[:w.pos], .None
}

// word_put_selector writes the 4-byte selector at the current position.
word_put_selector :: #force_inline proc(w: ^Word_Writer, sel: [4]u8) {
	pos := w.pos
	window := w.dst[pos:][:4]
	window[0] = sel[0]
	window[1] = sel[1]
	window[2] = sel[2]
	window[3] = sel[3]
	w.pos = pos + 4
}

// word_put_u64 writes v as a zero-padded 32-byte big-endian word.
word_put_u64 :: #force_inline proc(w: ^Word_Writer, v: u64) {
	pos := w.pos
	window := w.dst[pos:][:WORD_BYTES]
	// window bounds-checked to exactly 32 bytes; zero stores cover 0..23 and
	// the last store covers 24..31; unaligned_store accepts any alignment and
	// every write stays inside window; v is a scalar local.
	p := uintptr(raw_data(window))
	intrinsics.unaligned_store((^u64)(p), 0)
	intrinsics.unaligned_store((^u64)(p + 8), 0)
	intrinsics.unaligned_store((^u64)(p + 16), 0)
	intrinsics.unaligned_store((^u64)(p + 24), math_bits.to_be_u64(v))
	w.pos = pos + WORD_BYTES
}

// word_put_u256 writes v as one 32-byte big-endian word.
word_put_u256 :: #force_inline proc(w: ^Word_Writer, v: types.U256) {
	pos := w.pos
	window := w.dst[pos:][:WORD_BYTES]
	// window bounds-checked to exactly 32 bytes; limb 3 is the most
	// significant and lands at bytes 0..7, limb 0 at 24..31; all four stores
	// are inside window; v is a value copy; unaligned_store accepts any align.
	p := uintptr(raw_data(window))
	intrinsics.unaligned_store((^u64)(p), math_bits.to_be_u64(v.limbs[3]))
	intrinsics.unaligned_store((^u64)(p + 8), math_bits.to_be_u64(v.limbs[2]))
	intrinsics.unaligned_store((^u64)(p + 16), math_bits.to_be_u64(v.limbs[1]))
	intrinsics.unaligned_store((^u64)(p + 24), math_bits.to_be_u64(v.limbs[0]))
	w.pos = pos + WORD_BYTES
}

// word_put_address writes a left-padded 32-byte address word.
word_put_address :: #force_inline proc(w: ^Word_Writer, v: types.Address) {
	pos := w.pos
	window := w.dst[pos:][:WORD_BYTES]
	// window bounds-checked to exactly 32 bytes. addr is a 20-byte value local
	// whose loads stay at 0..19. Stores zero 0..11 and copy the 20 address
	// bytes to 12..31; all writes stay inside window, any alignment is valid.
	a := v
	p := uintptr(raw_data(window))
	s := uintptr(raw_data(a[:]))
	intrinsics.unaligned_store((^u64)(p), 0)
	intrinsics.unaligned_store((^u32)(p + 8), 0)
	intrinsics.unaligned_store((^u64)(p + 12), intrinsics.unaligned_load((^u64)(s)))
	intrinsics.unaligned_store((^u64)(p + 20), intrinsics.unaligned_load((^u64)(s + 8)))
	intrinsics.unaligned_store((^u32)(p + 28), intrinsics.unaligned_load((^u32)(s + 16)))
	w.pos = pos + WORD_BYTES
}

// word_put_bytes writes a length word, the payload and zero right-padding.
// data must not overlap the destination: the last word is zeroed before the copy.
word_put_bytes :: proc(w: ^Word_Writer, data: []u8) {
	n := len(data)
	word_put_u64(w, u64(n))
	pos := w.pos
	rem := n % WORD_BYTES
	padded := n
	if rem != 0 {
		padded = n + (WORD_BYTES - rem)
		// Zero the whole final 32-byte word first; the payload copy below
		// overwrites its first rem bytes, leaving zero right-padding. The
		// final word starts at pos+n-rem and ends at pos+padded, proven inside
		// the total checked by word_writer_init. window is exactly 32 bytes;
		// the four zero stores cover it and unaligned_store allows any align.
		last := w.dst[pos + n - rem:][:WORD_BYTES]
		lp := uintptr(raw_data(last))
		intrinsics.unaligned_store((^u64)(lp), 0)
		intrinsics.unaligned_store((^u64)(lp + 8), 0)
		intrinsics.unaligned_store((^u64)(lp + 16), 0)
		intrinsics.unaligned_store((^u64)(lp + 24), 0)
	}
	if n > 0 {
		copy(w.dst[pos:pos + n], data)
	}
	w.pos = pos + padded
}

// word_put_string writes a string as bytes without UTF-8 validation.
word_put_string :: proc(w: ^Word_Writer, s: string) {
	word_put_bytes(w, transmute([]u8)s)
}

// word_put_bool writes a canonical bool word (zero except the last byte 0/1).
word_put_bool :: #force_inline proc(w: ^Word_Writer, v: bool) {
	word_put_u64(w, 1 if v else 0)
}

// word_put_int writes a signed 256-bit two's-complement word.
word_put_int :: #force_inline proc(w: ^Word_Writer, v: types.I256) {
	word_put_u256(w, types.U256{limbs = v.limbs})
}

// word_put_fixed_bytes writes a left-aligned bytesN value zero-padded to one word.
word_put_fixed_bytes :: #force_inline proc(w: ^Word_Writer, data: []u8) {
	pos := w.pos
	window := w.dst[pos:][:WORD_BYTES]
	n := len(data)
	if n == WORD_BYTES {
		copy(window, data)
	} else {
		// window is 32 bytes; n <= 31; unaligned stores and copy stay in window.
		p := uintptr(raw_data(window))
		intrinsics.unaligned_store((^u64)(p), 0)
		intrinsics.unaligned_store((^u64)(p + 8), 0)
		intrinsics.unaligned_store((^u64)(p + 16), 0)
		intrinsics.unaligned_store((^u64)(p + 24), 0)
		if n > 0 {
			copy(window[:n], data)
		}
	}
	w.pos = pos + WORD_BYTES
}
