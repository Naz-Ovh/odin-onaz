package zstd

import "base:intrinsics"

// Forward_Bits reads power-of-two bit fields from a byte slice, LSB first.
Forward_Bits :: struct {
	data:    []u8,
	bit_pos: int,
	err:     bool,
}

@(require_results)
fbits_init :: proc(data: []u8) -> Forward_Bits {
	return Forward_Bits{data = data}
}

// fbits_read returns n bits, or 0 and sets err when the input ends early.
@(require_results)
fbits_read :: proc(f: ^Forward_Bits, n: int) -> u32 {
	if n <= 0 {
		return 0
	}
	if n > 32 || f.err || f.bit_pos < 0 || f.bit_pos + n > len(f.data) * 8 {
		f.err = true
		return 0
	}

	res: u32
	shift := 0
	pos := f.bit_pos
	left := n
	for left > 0 {
		byte_idx := pos >> 3
		bit_in_byte := pos & 7
		take := min(left, 8 - bit_in_byte)
		mask := (u32(1) << uint(take)) - 1
		chunk := (u32(f.data[byte_idx]) >> uint(bit_in_byte)) & mask
		res |= chunk << uint(shift)
		shift += take
		left -= take
		pos += take
	}
	f.bit_pos += n
	return res
}

// fbits_rewind returns n previously read bits to the stream.
fbits_rewind :: proc(f: ^Forward_Bits, n: int) {
	if n < 0 || n > f.bit_pos {
		f.err = true
		return
	}
	f.bit_pos -= n
}

// fbits_align drops the remaining bits of the current byte.
fbits_align :: proc(f: ^Forward_Bits) {
	aligned := (f.bit_pos + 7) & ~int(7)
	if aligned > len(f.data) * 8 {
		f.err = true
		return
	}
	f.bit_pos = aligned
}

// fbits_bytes returns the number of whole bytes touched by the reader.
@(require_results)
fbits_bytes :: proc(f: ^Forward_Bits) -> int {
	if f.bit_pos < 0 {
		return 0
	}
	return (f.bit_pos + 7) >> 3
}

// Backward_Bits reads zstd bitstreams from the end toward the beginning.
// Positions below zero read as zero bits, matching the padding rule.
Backward_Bits :: struct {
	data:    []u8,
	bit_pos: int,
}

// bbr_init finds the sentinel bit in the highest byte of a non-empty stream.
@(require_results)
bbr_init :: proc(data: []u8) -> (b: Backward_Bits, ok: bool) {
	if len(data) == 0 {
		return b, false
	}
	last := data[len(data) - 1]
	if last == 0 {
		return b, false
	}
	leading := int(intrinsics.count_leading_zeros(u8(last)))
	high_bit := 7 - leading
	padding := 8 - high_bit
	b.data = data
	b.bit_pos = len(data) * 8 - padding
	return b, true
}

// bbr_read_bits consumes n bits from the end of the stream.
@(require_results)
bbr_read_bits :: #force_inline proc(b: ^Backward_Bits, n: int) -> u64 {
	if n <= 0 {
		return 0
	}
	bits := n
	if bits >= 64 {
		bits = 63
	}
	old_pos := b.bit_pos
	b.bit_pos = old_pos - bits
	start := b.bit_pos
	if start >= 0 {
		return read_le_bits_at(b.data, start, bits)
	}
	if old_pos <= 0 {
		return 0
	}
	avail := old_pos
	val := read_le_bits_at(b.data, 0, avail)
	return val << uint(-start)
}

// bbr_read_fast consumes n (1..32) bits from a backward stream positioned at
// bit_pos^. The #no_bounds_check fast path needs start >= 0 and
// byte_idx + 8 <= len(data), so the unaligned u64 load reads only in-bounds
// bytes; all other cases use the checked read_le_bits_at helper.
@(require_results)
bbr_read_fast :: #force_inline proc(data: []u8, bit_pos: ^int, n: int) -> u64 #no_bounds_check {
	if n <= 0 {
		return 0
	}
	old := bit_pos^
	start := old - n
	bit_pos^ = start
	if start >= 0 {
		byte_idx := start >> 3
		if byte_idx + 8 <= len(data) {
			val := intrinsics.unaligned_load((^u64)(raw_data(data[byte_idx:])))
			mask := (u64(1) << uint(n)) - 1
			return (val >> uint(start & 7)) & mask
		}
		return read_le_bits_at(data, start, n)
	}
	if old <= 0 {
		return 0
	}
	val := read_le_bits_at(data, 0, old)
	return val << uint(-start)
}

// read_le_bits_at extracts n bits at bit offset start, little-endian.
@(require_results)
read_le_bits_at :: #force_inline proc(data: []u8, start, n: int) -> u64 {
	if n <= 0 {
		return 0
	}
	if start < 0 || start + n > len(data) * 8 {
		return 0
	}
	byte_idx := start >> 3
	bit_off := uint(start & 7)
	need := (int(bit_off) + n + 7) >> 3
	mask := (u64(1) << uint(n)) - 1
	when ODIN_ENDIAN == .Little {
		// Hot path: byte_idx + need <= len(data), so the unaligned load stays in bounds.
		if need <= 8 && byte_idx + 8 <= len(data) {
			val := intrinsics.unaligned_load((^u64)(raw_data(data[byte_idx:])))
			return (val >> bit_off) & mask
		}
	}

	val: u64
	for i in 0..<need {
		val |= u64(data[byte_idx + i]) << uint(i * 8)
	}
	return (val >> bit_off) & mask
}
