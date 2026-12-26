package jsonrpc

import "base:intrinsics"
import "core:simd"

// Json_Escape_Style selects how bytes below 0x20 are escaped.
Json_Escape_Style :: enum u8 {
	Short_Controls,
	Unicode_Controls,
}

@(private)
JSON_STRING_HEX_DIGITS :: "0123456789abcdef"

// json_copy_run copies n bytes with overlapping fixed-width loads/stores for
// short runs, avoiding a runtime memcpy call on the name-escaping hot path.
@(private)
json_copy_run :: #force_inline proc(dst: [^]u8, src: [^]u8, n: int) {
	// #no_bounds_check proof: every load/store below stays within [0,n) for
	// src and dst, and the >=32 fallback bounds itself through mem_copy.
	if n <= 0 {
		return
	}
	db := uintptr(dst)
	sb := uintptr(src)
	if n < 32 {
		if n >= 16 {
			a0 := intrinsics.unaligned_load((^u64)(sb))
			a1 := intrinsics.unaligned_load((^u64)(sb + 8))
			b0 := intrinsics.unaligned_load((^u64)(sb + uintptr(n - 16)))
			b1 := intrinsics.unaligned_load((^u64)(sb + uintptr(n - 8)))
			intrinsics.unaligned_store((^u64)(db), a0)
			intrinsics.unaligned_store((^u64)(db + 8), a1)
			intrinsics.unaligned_store((^u64)(db + uintptr(n - 16)), b0)
			intrinsics.unaligned_store((^u64)(db + uintptr(n - 8)), b1)
			return
		}
		if n >= 8 {
			a := intrinsics.unaligned_load((^u64)(sb))
			b := intrinsics.unaligned_load((^u64)(sb + uintptr(n - 8)))
			intrinsics.unaligned_store((^u64)(db), a)
			intrinsics.unaligned_store((^u64)(db + uintptr(n - 8)), b)
			return
		}
		if n >= 4 {
			a := intrinsics.unaligned_load((^u32)(sb))
			b := intrinsics.unaligned_load((^u32)(sb + uintptr(n - 4)))
			intrinsics.unaligned_store((^u32)(db), a)
			intrinsics.unaligned_store((^u32)(db + uintptr(n - 4)), b)
			return
		}
		if n >= 2 {
			a := intrinsics.unaligned_load((^u16)(sb))
			b := intrinsics.unaligned_load((^u16)(sb + uintptr(n - 2)))
			intrinsics.unaligned_store((^u16)(db), a)
			intrinsics.unaligned_store((^u16)(db + uintptr(n - 2)), b)
			return
		}
		dst[0] = src[0]
		return
	}
	intrinsics.mem_copy(dst, src, n)
}

@(private, require_results)
json_escape16_mask :: #force_inline proc "contextless" (v: simd.u8x16) -> simd.u8x16 {
	V :: simd.u8x16
	return simd.lanes_lt(v, V(0x20)) | simd.lanes_eq(v, V('"')) | simd.lanes_eq(v, V('\\'))
}

@(private, require_results)
json_escape32_mask :: #force_inline proc "contextless" (v: simd.u8x32) -> simd.u8x32 {
	V :: simd.u8x32
	return simd.lanes_lt(v, V(0x20)) | simd.lanes_eq(v, V('"')) | simd.lanes_eq(v, V('\\'))
}

when simd.HAS_HARDWARE_SIMD {
	// json_chunk8_plain checks an 8..15 byte remainder as the union of its
	// first and last 8 bytes.
	@(private, require_results)
	json_chunk8_plain :: #force_inline proc(sp: [^]u8, at: int, n: int) -> bool {
		// #no_bounds_check proof: callers pass at+8 <= n and n-at <= 15, so
		// both 8-byte loads stay inside sp[at:n].
		base := uintptr(sp)
		a := intrinsics.unaligned_load((^u64)(base + uintptr(at)))
		b := intrinsics.unaligned_load((^u64)(base + uintptr(n - 8)))
		pair := [2]u64{a, b}
		v := transmute(simd.u8x16)pair
		return transmute(u16)intrinsics.simd_extract_msbs(json_escape16_mask(v)) == 0
	}
}

@(private, require_results)
json_escape_byte_len :: #force_inline proc(c: u8, unicode_controls: bool) -> int {
	if c == '"' || c == '\\' {
		return 2
	}
	if c < 0x20 {
		if !unicode_controls {
			switch c {
			case 0x08, 0x09, 0x0a, 0x0c, 0x0d:
				return 2
			}
		}
		return 6
	}
	return 1
}

@(private)
json_put_escape :: #force_inline proc(dst: [^]u8, pos: int, c: u8, unicode_controls: bool) -> int {
	// #no_bounds_check proof: callers check need <= cap-pos before calling;
	// every write below stays in dst[pos:pos+need].
	switch c {
	case '"':
		dst[pos] = '\\'
		dst[pos + 1] = '"'
		return pos + 2
	case '\\':
		dst[pos] = '\\'
		dst[pos + 1] = '\\'
		return pos + 2
	case:
		if c < 0x20 {
			if !unicode_controls {
				switch c {
				case 0x08:
					dst[pos] = '\\'
					dst[pos + 1] = 'b'
					return pos + 2
				case 0x09:
					dst[pos] = '\\'
					dst[pos + 1] = 't'
					return pos + 2
				case 0x0a:
					dst[pos] = '\\'
					dst[pos + 1] = 'n'
					return pos + 2
				case 0x0c:
					dst[pos] = '\\'
					dst[pos + 1] = 'f'
					return pos + 2
				case 0x0d:
					dst[pos] = '\\'
					dst[pos + 1] = 'r'
					return pos + 2
				}
			}
			digits := JSON_STRING_HEX_DIGITS
			dst[pos] = '\\'
			dst[pos + 1] = 'u'
			dst[pos + 2] = '0'
			dst[pos + 3] = '0'
			dst[pos + 4] = digits[c >> 4]
			dst[pos + 5] = digits[c & 0x0f]
			return pos + 6
		}
		dst[pos] = c
		return pos + 1
	}
}

// json_string_escaped_len returns the escaped JSON string body length
// without surrounding quotes, or false when it exceeds max(int).
json_string_escaped_len :: proc(
	s: string,
	style := Json_Escape_Style.Short_Controls,
) -> (int, bool) {
	unicode_controls := style == .Unicode_Controls
	sp := raw_data(transmute([]u8)s)
	n := len(s)
	limit := max(int)
	total := 0
	i := 0
	when simd.HAS_HARDWARE_SIMD {
		if n >= 32 {
			base32 := uintptr(sp)
			for i + 32 <= n {
				v := intrinsics.unaligned_load((^simd.u8x32)(base32 + uintptr(i)))
				bits := transmute(u32)intrinsics.simd_extract_msbs(json_escape32_mask(v))
				if bits == 0 {
					if 32 > limit - total { return 0, false }
					total += 32
					i += 32
					continue
				}
				idx := int(intrinsics.count_trailing_zeros(bits))
				if idx > limit - total { return 0, false }
				total += idx
				add := json_escape_byte_len(sp[i + idx], unicode_controls)
				if add > limit - total { return 0, false }
				total += add
				i += idx + 1
			}
		}
		if i + 16 <= n {
			base16 := uintptr(sp)
			for i + 16 <= n {
				v := intrinsics.unaligned_load((^simd.u8x16)(base16 + uintptr(i)))
				bits := transmute(u16)intrinsics.simd_extract_msbs(json_escape16_mask(v))
				if bits == 0 {
					if 16 > limit - total { return 0, false }
					total += 16
					i += 16
					continue
				}
				idx := int(intrinsics.count_trailing_zeros(bits))
				if idx > limit - total { return 0, false }
				total += idx
				add := json_escape_byte_len(sp[i + idx], unicode_controls)
				if add > limit - total { return 0, false }
				total += add
				i += idx + 1
			}
		}
	}
	when simd.HAS_HARDWARE_SIMD {
		if n - i >= 8 && json_chunk8_plain(sp, i, n) {
			run := n - i
			if run > limit - total { return 0, false }
			total += run
			i = n
		}
	}
	for i < n {
		c := sp[i]
		add := 1
		if c < 0x20 || c == '"' || c == '\\' {
			add = json_escape_byte_len(c, unicode_controls)
		}
		if add > limit - total { return 0, false }
		total += add
		i += 1
	}
	return total, true
}

@(private, require_results)
json_string_escape_tail :: proc(
	dst: [^]u8,
	cap: int,
	pos: int,
	sp: [^]u8,
	n: int,
	i: int,
	unicode_controls: bool,
) -> (int, bool) {
	// #no_bounds_check proof: every run/escape is compared with cap-p before
	// writing, so p stays <= cap and indexed writes stay inside dst[:cap].
	p := pos
	at := i
	for at < n {
		when simd.HAS_HARDWARE_SIMD {
			if n - at >= 8 && json_chunk8_plain(sp, at, n) {
				run := n - at
				if run > cap - p {
					take := cap - p
					if take > 0 { json_copy_run(&dst[p], &sp[at], take) }
					return p + take, false
				}
				json_copy_run(&dst[p], &sp[at], run)
				return p + run, true
			}
		}
		start_i := at
		for at < n {
			c := sp[at]
			if c < 0x20 || c == '"' || c == '\\' { break }
			at += 1
		}
		run := at - start_i
		if run > 0 {
			if run > cap - p {
				take := cap - p
				if take > 0 { json_copy_run(&dst[p], &sp[start_i], take) }
				return p + take, false
			}
			json_copy_run(&dst[p], &sp[start_i], run)
			p += run
		}
		if at >= n { break }
		c := sp[at]
		need := json_escape_byte_len(c, unicode_controls)
		if need > cap - p { return p, false }
		p = json_put_escape(dst, p, c, unicode_controls)
		at += 1
	}
	return p, true
}

@(private, require_results)
json_string_escape_into :: proc(
	dst: [^]u8,
	cap: int,
	start: int,
	s: string,
	unicode_controls: bool,
) -> (int, bool) {
	// #no_bounds_check proof: start is checked against cap, SIMD/copy steps
	// test cap-pos before each store, and escape writes check need <= cap-pos.
	pos := start
	if cap < 0 || pos < 0 || pos > cap { return pos, false }
	sp := raw_data(transmute([]u8)s)
	n := len(s)
	i := 0
	when simd.HAS_HARDWARE_SIMD {
		if n >= 32 {
			base32 := uintptr(sp)
			for i + 32 <= n {
				v := intrinsics.unaligned_load((^simd.u8x32)(base32 + uintptr(i)))
				bits := transmute(u32)intrinsics.simd_extract_msbs(json_escape32_mask(v))
				if bits == 0 {
					if 32 > cap - pos {
						take := cap - pos
						if take > 0 { json_copy_run(&dst[pos], &sp[i], take) }
						return pos + take, false
					}
					intrinsics.unaligned_store((^simd.u8x32)(&dst[pos]), v)
					pos += 32
					i += 32
					continue
				}
				idx := int(intrinsics.count_trailing_zeros(bits))
				if idx > 0 {
					if idx > cap - pos {
						take := cap - pos
						if take > 0 { json_copy_run(&dst[pos], &sp[i], take) }
						return pos + take, false
					}
					json_copy_run(&dst[pos], &sp[i], idx)
					pos += idx
				}
				c := sp[i + idx]
				need := json_escape_byte_len(c, unicode_controls)
				if need > cap - pos { return pos, false }
				pos = json_put_escape(dst, pos, c, unicode_controls)
				i += idx + 1
			}
		}
		if i + 16 <= n {
			base16 := uintptr(sp)
			for i + 16 <= n {
				v := intrinsics.unaligned_load((^simd.u8x16)(base16 + uintptr(i)))
				bits := transmute(u16)intrinsics.simd_extract_msbs(json_escape16_mask(v))
				if bits == 0 {
					if 16 > cap - pos {
						take := cap - pos
						if take > 0 { json_copy_run(&dst[pos], &sp[i], take) }
						return pos + take, false
					}
					intrinsics.unaligned_store((^simd.u8x16)(&dst[pos]), v)
					pos += 16
					i += 16
					continue
				}
				idx := int(intrinsics.count_trailing_zeros(bits))
				if idx > 0 {
					if idx > cap - pos {
						take := cap - pos
						if take > 0 { json_copy_run(&dst[pos], &sp[i], take) }
						return pos + take, false
					}
					json_copy_run(&dst[pos], &sp[i], idx)
					pos += idx
				}
				c := sp[i + idx]
				need := json_escape_byte_len(c, unicode_controls)
				if need > cap - pos { return pos, false }
				pos = json_put_escape(dst, pos, c, unicode_controls)
				i += idx + 1
			}
		}
	}
	return json_string_escape_tail(dst, cap, pos, sp, n, i, unicode_controls)
}

// json_string_escape writes s escaped as a JSON string body without quotes
// into dst, returning bytes written and false when dst is too small.
json_string_escape :: proc(
	dst: []u8,
	s: string,
	style := Json_Escape_Style.Short_Controls,
) -> (int, bool) {
	return json_string_escape_into(raw_data(dst), len(dst), 0, s, style == .Unicode_Controls)
}
