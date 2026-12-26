// JSON escape parsing and escaped-string decoding.
package njson

import "base:intrinsics"
import "core:simd"
@(private, require_results)
// Bounds: callers prove pos>=0 and pos+4<=len(src); hex_table index is u8.
hex4_at :: proc "contextless" (src: []u8, pos: int) -> (val: u32, bad: int, ok: bool) #no_bounds_check {
	v: u32
	for k in 0 ..< 4 {
		idx := pos + k
		h := hex_table[src[idx]]
		if h == 0 {
			return 0, idx, false
		}
		v = (v << 4) | u32(h - 1)
	}
	return v, pos, true
}

// parse_escape validates one JSON escape starting at src[p] == '\\' and
// returns the decoded code point plus the position after the escape. Surrogate
// pairs are combined; lone high/low surrogates and invalid escapes fail with
// .Escape, while truncated input fails with .Eof.
@(private, require_results)
// Bounds: every read checks p<p+1<p+6<=len(src); hex4_at validates its own 4 bytes.
parse_escape :: proc "contextless" (src: []u8, p: int, out_cp: ^u32) -> (next_pos: int, err_code: Error_Code, err_pos: int) #no_bounds_check {
	n := len(src)
	if p < 0 || p >= n || src[p] != '\\' { return p, .Syntax, p }
	if p + 1 >= n { return n, .Eof, n }
	esc := src[p + 1]
	if esc != 'u' {
		simple := SIMPLE_ESCAPE[esc]
		if simple == 0 { return p + 1, .Escape, p + 1 }
		out_cp^ = u32(simple)
		return p + 2, .None, 0
	}
	hpos := p + 2
	if hpos + 4 > n { return n, .Eof, n }
	cp, bad, ok := hex4_at(src, hpos)
	if !ok { return bad, .Escape, bad }
	if cp >= 0xD800 && cp <= 0xDBFF {
		p2 := p + 6
		if p2 >= n { return n, .Eof, n }
		if src[p2] != '\\' { return p, .Escape, p }
		if p2 + 1 >= n { return n, .Eof, n }
		if src[p2 + 1] != 'u' { return p2, .Escape, p2 }
		if p2 + 6 > n { return n, .Eof, n }
		lo, bad2, ok2 := hex4_at(src, p2 + 2)
		if !ok2 { return bad2, .Escape, bad2 }
		if lo < 0xDC00 || lo > 0xDFFF { return p2, .Escape, p2 }
		out_cp^ = 0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00)
		return p2 + 6, .None, 0
	}
	if cp >= 0xDC00 && cp <= 0xDFFF { return p, .Escape, p }
	out_cp^ = cp
	return p + 6, .None, 0
}
@(private)
append_utf8 :: #force_inline proc (dst: ^[dynamic]u8, cp: u32) -> bool {
	if cp <= 0x7F {
		_, err := append(dst, u8(cp))
		return err == nil
	} else if cp <= 0x7FF {
		_, err := append(dst, u8(0xC0 | (cp >> 6)), u8(0x80 | (cp & 0x3F)))
		return err == nil
	} else if cp <= 0xFFFF {
		_, err := append(dst, u8(0xE0 | (cp >> 12)), u8(0x80 | ((cp >> 6) & 0x3F)), u8(0x80 | (cp & 0x3F)))
		return err == nil
	}
	_, err := append(dst, u8(0xF0 | (cp >> 18)), u8(0x80 | ((cp >> 12) & 0x3F)), u8(0x80 | ((cp >> 6) & 0x3F)), u8(0x80 | (cp & 0x3F)))
	return err == nil
}
// unesc_ensure grows dst with non-zero reserve so decoding never zeroes or
// wastes capacity; need is the required total byte length.
@(private, require_results)
unesc_ensure :: #force_inline proc (dst: ^[dynamic]u8, need: int) -> (buf: [^]u8, cap_cur: int, ok: bool) {
	cap_cur = cap(dst^)
	if need <= cap_cur { return raw_data(dst^), cap_cur, true }
	new_cap := max(need, 64)
	if cap_cur <= max(int) / 2 {
		doubled := cap_cur * 2
		if doubled > new_cap { new_cap = doubled }
	}
	if err := non_zero_reserve(dst, new_cap); err != nil { return nil, cap_cur, false }
	return raw_data(dst^), cap(dst^), true
}
// decode_escaped_from decodes an escaped string (first_end >= 0 is a known backslash).
// Bounds: reads are guarded by scan/parse_escape; buf writes are capacity-checked by unesc_ensure.
@(private, require_results)
decode_escaped_from :: proc(
	src: []u8,
	quote_pos: int,
	first_end: int,
	dst: ^[dynamic]u8,
) -> (out_start: int, out_end: int, next_pos: int, err_code: Error_Code, err_pos: int) #no_bounds_check {
	out_start = len(dst^)
	pos := quote_pos + 1
	w := out_start
	buf := raw_data(dst^)
	cap_cur := cap(dst^)
	n := len(src)
	known := first_end
	for {
		end, term := known, u8('\\')
		if end < 0 {
			scan_pos := pos
			when simd.HAS_HARDWARE_SIMD {
				base := uintptr(raw_data(src))
				for scan_pos + 32 <= n {
					v := intrinsics.unaligned_load((^simd.u8x32)(base + uintptr(scan_pos)))
					bits := transmute(u32)intrinsics.simd_extract_msbs(string_stop32_mask(v))
					if bits != 0 {
						idx := scan_pos + int(intrinsics.count_trailing_zeros(bits))
						c := src[idx]
						if c == '"' || c == '\\' {
							end = idx
							term = c
						}
						break
					}
					scan_pos += 32
				}
			}
			if end < 0 {
				e2, t2, ec, ep := scan_string_segment(src, scan_pos)
				if ec != .None { return out_start, out_start, ep, ec, ep }
				end, term = e2, t2
			}
		}
		known = -1
		if end > pos {
			chunk := end - pos
			if w + chunk > cap_cur {
				nb, ncap, ok := unesc_ensure(dst, w + chunk)
				if !ok { return out_start, out_start, end, .No_Mem, end }
				buf = nb
				cap_cur = ncap
			}
			intrinsics.mem_copy(&buf[w], &src[pos], chunk)
			w += chunk
		}
		if term == '"' {
			if serr := non_zero_resize(dst, w); serr != nil { return out_start, out_start, end + 1, .No_Mem, end + 1 }
			return out_start, w, end + 1, .None, 0
		}
		if end + 1 < n {
			simple := SIMPLE_ESCAPE[src[end + 1]]
			if simple != 0 {
				if w >= cap_cur {
					nb, ncap, ok := unesc_ensure(dst, w + 1)
					if !ok { return out_start, out_start, end + 2, .No_Mem, end + 2 }
					buf = nb
					cap_cur = ncap
				}
				buf[w] = simple
				w += 1
				pos = end + 2
				continue
			}
		}
		cp: u32
		next, ec2, ep2 := parse_escape(src, end, &cp)
		if ec2 != .None { return out_start, out_start, next, ec2, ep2 }
		b0, b1, b2, b3: u8
		seq_len := 1
		if cp <= 0x7F {
			b0 = u8(cp)
		} else if cp <= 0x7FF {
			seq_len, b0, b1 = 2, u8(0xC0 | (cp >> 6)), u8(0x80 | (cp & 0x3F))
		} else if cp <= 0xFFFF {
			seq_len, b0, b1, b2 = 3, u8(0xE0 | (cp >> 12)), u8(0x80 | ((cp >> 6) & 0x3F)), u8(0x80 | (cp & 0x3F))
		} else {
			seq_len, b0, b1, b2, b3 = 4, u8(0xF0 | (cp >> 18)), u8(0x80 | ((cp >> 12) & 0x3F)), u8(0x80 | ((cp >> 6) & 0x3F)), u8(0x80 | (cp & 0x3F))
		}
		if w + seq_len > cap_cur {
			nb, ncap, ok := unesc_ensure(dst, w + seq_len)
			if !ok { return out_start, out_start, next, .No_Mem, next }
			buf = nb
			cap_cur = ncap
		}
		buf[w] = b0
		if seq_len > 1 { buf[w + 1] = b1 }
		if seq_len > 2 { buf[w + 2] = b2 }
		if seq_len > 3 { buf[w + 3] = b3 }
		w += seq_len
		pos = next
	}
}
// decode_escaped_string decodes src[quote_pos] into dst, committing dst.len only on success.
@(private, require_results)
decode_escaped_string :: proc(
	src: []u8,
	quote_pos: int,
	dst: ^[dynamic]u8,
) -> (out_start: int, out_end: int, next_pos: int, err_code: Error_Code, err_pos: int) {
	return decode_escaped_from(src, quote_pos, -1, dst)
}

// validate_escaped_string validates an escaped JSON string without allocating.
@(private, require_results)
validate_escaped_string :: proc "contextless" (src: []u8, quote_pos: int) -> (next_pos: int, err_code: Error_Code, err_pos: int) {
	pos := quote_pos + 1
	for {
		end, term, ec, ep := scan_string_segment(src, pos)
		if ec != .None {
			return ep, ec, ep
		}
		if term == '"' {
			return end + 1, .None, 0
		}
		cp: u32
		next, ec2, ep2 := parse_escape(src, end, &cp)
		if ec2 != .None {
			return next, ec2, ep2
		}
		pos = next
	}
}
