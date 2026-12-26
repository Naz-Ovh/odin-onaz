// Low-level copy, escape, and growth helpers for the compact DOM writer.
package njson

import "base:intrinsics"
import "core:simd"

Compact_Cold :: struct { data: [^]u8, pos, cap: int, ok: bool }

@(private)
// Bounds: callers prove avail >= n and dst has max(n,32) writable bytes at doff;
// long copies stay inside n bytes; Alignment: unaligned; Lifetime: live, non-overlapping.
copy_wide :: #force_inline proc "contextless" (dst: [^]u8, doff: int, src: [^]u8, soff: int, n, avail: int) #no_bounds_check {
	when simd.HAS_HARDWARE_SIMD {
		if n <= 32 {
			if avail >= 32 {
				intrinsics.unaligned_store((^simd.u8x32)(&dst[doff]), intrinsics.unaligned_load((^simd.u8x32)(&src[soff])))
				return
			}
			copy_small(dst, doff, src, soff, n)
			return
		}
		i := 0
		for i + 32 <= n {
			intrinsics.unaligned_store((^simd.u8x32)(&dst[doff + i]), intrinsics.unaligned_load((^simd.u8x32)(&src[soff + i])))
			i += 32
		}
		intrinsics.unaligned_store((^simd.u8x32)(&dst[doff + n - 32]), intrinsics.unaligned_load((^simd.u8x32)(&src[soff + n - 32])))
		return
	} else {
		if n <= 8 && avail >= 8 {
			intrinsics.unaligned_store((^u64le)(&dst[doff]), intrinsics.unaligned_load((^u64le)(&src[soff])))
			return
		}
	}
	if n <= 32 {
		copy_small(dst, doff, src, soff, n)
		return
	}
	copy_exact_bytes(dst, doff, src, soff, n)
}

@(private, require_results)
// Bounds: 6 free bytes per store, escape_table[c] exists for c<0x20, '"' and '\\'; Alignment: unaligned; Lifetime: data live, table rodata.
escape_store :: #force_inline proc "contextless" (data: [^]u8, pos: int, c: u8) -> int #no_bounds_check {
	entry := escape_table[c]
	intrinsics.unaligned_store((^u32le)(&data[pos]), intrinsics.unaligned_load((^u32le)(&entry.seq[0])))
	intrinsics.unaligned_store((^u16le)(&data[pos + 4]), intrinsics.unaligned_load((^u16le)(&entry.seq[4])))
	return pos + int(entry.len)
}

@(private)
// Bounds: dst[doff..doff+n) and src[soff..soff+n) with 0<=n<=31, branches touch exactly n; Alignment: unaligned; Lifetime: non-overlapping.
copy_small :: #force_inline proc "contextless" (dst: [^]u8, doff: int, src: [^]u8, soff: int, n: int) #no_bounds_check {
	if n >= 16 {
		a := intrinsics.unaligned_load((^u128)(&src[soff]))
		b := intrinsics.unaligned_load((^u128)(&src[soff + n - 16]))
		intrinsics.unaligned_store((^u128)(&dst[doff]), a)
		intrinsics.unaligned_store((^u128)(&dst[doff + n - 16]), b)
	} else if n >= 8 {
		a := intrinsics.unaligned_load((^u64le)(&src[soff]))
		b := intrinsics.unaligned_load((^u64le)(&src[soff + n - 8]))
		intrinsics.unaligned_store((^u64le)(&dst[doff]), a)
		intrinsics.unaligned_store((^u64le)(&dst[doff + n - 8]), b)
	} else if n >= 4 {
		a := intrinsics.unaligned_load((^u32le)(&src[soff]))
		b := intrinsics.unaligned_load((^u32le)(&src[soff + n - 4]))
		intrinsics.unaligned_store((^u32le)(&dst[doff]), a)
		intrinsics.unaligned_store((^u32le)(&dst[doff + n - 4]), b)
	} else if n >= 2 {
		a := intrinsics.unaligned_load((^u16le)(&src[soff]))
		b := intrinsics.unaligned_load((^u16le)(&src[soff + n - 2]))
		intrinsics.unaligned_store((^u16le)(&dst[doff]), a)
		intrinsics.unaligned_store((^u16le)(&dst[doff + n - 2]), b)
	} else if n == 1 {
		dst[doff] = src[soff]
	}
}
@(private, require_results)
// Bounds: every store checks cap-pos, SIMD loads guard i+32<=n, grow returns fresh data/cap; Alignment: unaligned; Lifetime: s immutable, dst owns data.
cold_compact_escape :: #force_no_inline proc(dst: ^[dynamic]u8, in_data: [^]u8, in_pos, in_cap: int, s: []u8, extra: int) -> Compact_Cold #no_bounds_check {
	data := in_data
	pos := in_pos
	cap_n := in_cap
	n := len(s)
	sp := raw_data(s)
	i := 0
	if cap_n - pos < 1 {
		c := cold_compact_grow(dst, pos, cap_n, 64)
		if !c.ok { return {} }
		data = c.data
		cap_n = c.cap
	}
	data[pos] = '"'
	pos += 1
	when simd.HAS_HARDWARE_SIMD {
		for i + 32 <= n {
			v := intrinsics.unaligned_load((^simd.u8x32)(&sp[i]))
			bits := transmute(u32)intrinsics.simd_extract_msbs(json_escape32_mask(v, false))
			if bits == 0 {
				if cap_n - pos < 32 {
					c := cold_compact_grow(dst, pos, cap_n, 64)
					if !c.ok { return {} }
					data = c.data
					cap_n = c.cap
				}
				intrinsics.unaligned_store((^simd.u8x32)(&data[pos]), v)
				pos += 32
				i += 32
				continue
			}
			idx := int(intrinsics.count_trailing_zeros(bits))
			if idx > 0 {
				if cap_n - pos < idx + 6 {
					c := cold_compact_grow(dst, pos, cap_n, idx + 6)
					if !c.ok { return {} }
					data = c.data
					cap_n = c.cap
				}
				copy_small(data, pos, sp, i, idx)
				pos += idx
			}
			if cap_n - pos < 6 {
				c := cold_compact_grow(dst, pos, cap_n, 64)
				if !c.ok { return {} }
				data = c.data
				cap_n = c.cap
			}
			pos = escape_store(data, pos, sp[i + idx])
			i += idx + 1
		}
	}
	return cold_compact_escape_tail(dst, data, pos, cap_n, sp, i, n, extra)
}

@(private, require_results)
// Bounds: every store checks cap-pos, SIMD loads guard i+16<=n, scalar i<n, grow validates; Alignment: unaligned; Lifetime: sp owns n bytes.
cold_compact_escape_tail :: #force_no_inline proc(dst: ^[dynamic]u8, in_data: [^]u8, in_pos, in_cap: int, sp: [^]u8, i_in, n: int, extra: int) -> Compact_Cold #no_bounds_check {
	data := in_data
	pos := in_pos
	cap_n := in_cap
	i := i_in
	for i + 16 <= n {
		v := intrinsics.unaligned_load((^simd.u8x16)(&sp[i]))
		bits := transmute(u16)intrinsics.simd_extract_msbs(json_escape16_mask(v, false))
		if bits == 0 {
			if cap_n - pos < 16 {
				c := cold_compact_grow(dst, pos, cap_n, 64)
				if !c.ok { return {} }
				data = c.data
				cap_n = c.cap
			}
			intrinsics.unaligned_store((^simd.u8x16)(&data[pos]), v)
			pos += 16
			i += 16
			continue
		}
		idx := int(intrinsics.count_trailing_zeros(bits))
		if idx > 0 {
			if cap_n - pos < idx + 6 {
				c := cold_compact_grow(dst, pos, cap_n, idx + 6)
				if !c.ok { return {} }
				data = c.data
				cap_n = c.cap
			}
			copy_small(data, pos, sp, i, idx)
			pos += idx
		}
		if cap_n - pos < 6 {
			c := cold_compact_grow(dst, pos, cap_n, 64)
			if !c.ok { return {} }
			data = c.data
			cap_n = c.cap
		}
		pos = escape_store(data, pos, sp[i + idx])
		i += idx + 1
	}
	for i < n {
		ch := sp[i]
		if ch < 0x20 || ch == '"' || ch == '\\' {
			if cap_n - pos < 6 {
				c := cold_compact_grow(dst, pos, cap_n, 64)
				if !c.ok { return {} }
				data = c.data
				cap_n = c.cap
			}
			pos = escape_store(data, pos, ch)
		} else {
			if cap_n - pos < 1 {
				c := cold_compact_grow(dst, pos, cap_n, 64)
				if !c.ok { return {} }
				data = c.data
				cap_n = c.cap
			}
			data[pos] = ch
			pos += 1
		}
		i += 1
	}
	if cap_n - pos < 1 {
		c := cold_compact_grow(dst, pos, cap_n, 64)
		if !c.ok { return {} }
		data = c.data
		cap_n = c.cap
	}
	data[pos] = '"'
	pos += 1
	if extra > 0 && cap_n - pos < extra {
		c := cold_compact_grow(dst, pos, cap_n, extra)
		if !c.ok { return {} }
		data = c.data
		cap_n = c.cap
	}
	return {data, pos, cap_n, true}
}

@(private, require_results)
// Bounds: compact_grow checks pos/cap/need overflow; Alignment: byte; Lifetime: dst owns block until growth.
cold_compact_grow :: #force_no_inline proc(dst: ^[dynamic]u8, pos, cap_n, need: int) -> Compact_Cold {
	nd, nc, ok := compact_grow(dst, pos, cap_n, need)
	return {nd, pos, nc, ok}
}

@(private, require_results)
// Bounds: pos/cap/need>=0 and need<=max(int)-pos; reserves max(64, pos+need, cap*2); Alignment: byte; Lifetime: dst keeps block.
compact_grow :: #force_no_inline proc(dst: ^[dynamic]u8, pos, cur_cap, need: int) -> ([^]u8, int, bool) {
	if pos < 0 || cur_cap < 0 || need < 0 || need > max(int) - pos { return nil, cur_cap, false }
	target := pos + need
	new_cap := max(int)
	if cur_cap <= max(int) / 2 { new_cap = cur_cap * 2 }
	if new_cap < target { new_cap = target }
	if new_cap < 64 { new_cap = 64 }
	if err := non_zero_reserve(dst, new_cap); err != .None { return nil, cur_cap, false }
	return raw_data(dst^), cap(dst^), true
}

@(private, require_results)
// Bounds: copies depth<=16 initialized local slots on first spill, heap sized >=2*depth; Alignment: u64; Lifetime: returned heap raw_data.
compact_spill_frames :: proc(local: ^[16]u64, heap: ^[dynamic]u64, depth: int) -> ([^]u64, bool) {
	was_empty := len(heap^) == 0
	new_cap := len(heap^) * 2
	if new_cap < depth * 2 { new_cap = depth * 2 }
	if err := non_zero_resize(heap, new_cap); err != .None { return nil, false }
	if was_empty {
		for k in 0 ..< depth { heap[k] = local[k] }
	}
	return raw_data(heap^), true
}

@(private, require_results)
// Bounds: caller checked off/n<=src_len; grows to pos+n+3 or copies exact n, leaving quote+comma; Alignment: unaligned; Lifetime: dst/output live.
cold_plain_string :: #force_no_inline proc(dst: ^[dynamic]u8, in_data: [^]u8, in_pos, in_cap: int, src: [^]u8, off, n: u64) -> Compact_Cold #no_bounds_check {
	data := in_data
	pos := in_pos
	cap_n := in_cap
	need := int(n) + 3
	if cap_n - pos < need {
		c := cold_compact_grow(dst, pos, cap_n, need)
		if !c.ok { return {} }
		data = c.data
		cap_n = c.cap
	}
	data[pos] = '"'
	copy_exact_bytes(data, pos + 1, src, int(off), int(n))
	return {data, pos + int(n) + 1, cap_n, true}
}
