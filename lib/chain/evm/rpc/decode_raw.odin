package evm_rpc

import "base:intrinsics"
import "core:strings"
import njson "onaz:encoding/njson"
import types "onaz:chain/evm/types"


@(private, rodata)
DECODE_HEX_LUT := [256]u8{
	0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,
	0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,
	0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,
	0x00,0x01,0x02,0x03,0x04,0x05,0x06,0x07,0x08,0x09,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,
	0xFF,0x0A,0x0B,0x0C,0x0D,0x0E,0x0F,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,
	0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,
	0xFF,0x0A,0x0B,0x0C,0x0D,0x0E,0x0F,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,
	0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,
	0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,
	0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,
	0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,
	0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,
	0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,
	0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,
	0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,
	0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,
}

// decode_raw_find_quote returns the index of the next `"` at or after pos, or -1.
// #no_bounds_check proof: the word loop requires i+8 <= n, and tail guards i < n.
@(private, require_results)
decode_raw_find_quote :: #force_inline proc(src: []u8, pos: int) -> int #no_bounds_check {
	n := len(src)
	pat :: u64(0x2222_2222_2222_2222)
	i := pos
	base := uintptr(raw_data(src))
	for i + 16 <= n {
		v0 := transmute(u64)intrinsics.unaligned_load((^u64le)(base + uintptr(i)))
		x0 := v0 ~ pat
		m0 := (x0 - u64(0x0101_0101_0101_0101)) & (~x0) & u64(0x8080_8080_8080_8080)
		if m0 != 0 {
			return i + int(intrinsics.count_trailing_zeros(m0) >> 3)
		}
		v1 := transmute(u64)intrinsics.unaligned_load((^u64le)(base + uintptr(i + 8)))
		x1 := v1 ~ pat
		m1 := (x1 - u64(0x0101_0101_0101_0101)) & (~x1) & u64(0x8080_8080_8080_8080)
		if m1 != 0 {
			return i + 8 + int(intrinsics.count_trailing_zeros(m1) >> 3)
		}
		i += 16
	}
	if i + 8 <= n {
		v := transmute(u64)intrinsics.unaligned_load((^u64le)(base + uintptr(i)))
		x := v ~ pat
		mask := (x - u64(0x0101_0101_0101_0101)) & (~x) & u64(0x8080_8080_8080_8080)
		if mask != 0 {
			return i + int(intrinsics.count_trailing_zeros(mask) >> 3)
		}
		i += 8
	}
	for i < n && src[i] != '"' {
		i += 1
	}
	return i if i < n else -1
}

// decode_raw_hash reads a plain `"0x<64 hex>"` token directly into out.
// Anything unusual returns false so the general reader preserves escapes/errors.
@(private, require_results)
decode_raw_hash :: #force_inline proc(p: ^Decode_Parser, out: ^types.Hash) -> bool #no_bounds_check {
	c := &p.cursor
	src := c.src
	pos := c.pos
	if pos + 68 > len(src) ||
		src[pos] != '"' || src[pos + 1] != '0' ||
		(src[pos + 2] != 'x' && src[pos + 2] != 'X') ||
		src[pos + 67] != '"' {
		return false
	}
	if _, herr := types.hex_decode_buf(string(src[pos + 3:pos + 67]), out[:]); herr != .None {
		return false
	}
	c.pos = pos + 68
	return true
}

// decode_raw_address reads a plain `"0x<40 hex>"` token directly into out.
@(private, require_results)
decode_raw_address :: #force_inline proc(p: ^Decode_Parser, out: ^types.Address) -> bool #no_bounds_check {
	c := &p.cursor
	src := c.src
	pos := c.pos
	if pos + 44 > len(src) ||
		src[pos] != '"' || src[pos + 1] != '0' ||
		(src[pos + 2] != 'x' && src[pos + 2] != 'X') ||
		src[pos + 43] != '"' {
		return false
	}
	if _, herr := types.hex_decode_buf(string(src[pos + 3:pos + 43]), out[:]); herr != .None {
		return false
	}
	c.pos = pos + 44
	return true
}

// decode_raw_u64 reads a plain canonical `"0x<1..16 hex>"` quantity directly.
@(private, require_results)
decode_raw_u64 :: #force_inline proc(p: ^Decode_Parser, out: ^u64) -> bool #no_bounds_check {
	c := &p.cursor
	src := c.src
	pos := c.pos
	n := len(src)
	if pos + 4 > n || src[pos] != '"' || src[pos + 1] != '0' ||
		(src[pos + 2] != 'x' && src[pos + 2] != 'X') {
		return false
	}
	i := pos + 3
	first := src[i]
	if first == '0' && pos + 4 < n && src[pos + 4] == '"' {
		out^ = 0
		c.pos = pos + 5
		return true
	}
	q := decode_raw_find_quote(src, i)
	if q < 0 {
		return false
	}
	count := q - i
	if count < 1 || count > 16 || (first == '0' && count > 1) {
		return false
	}
	value: u64
	for k in i ..< q {
		d := DECODE_HEX_LUT[src[k]]
		if d & 0x80 != 0 {
			return false
		}
		value = (value << 4) | u64(d)
	}
	out^ = value
	c.pos = q + 1
	return true
}

// decode_raw_u256 reads a plain quoted quantity string without a string scan.
@(private, require_results)
decode_raw_u256 :: #force_inline proc(p: ^Decode_Parser, out: ^types.U256) -> bool {
	c := &p.cursor
	src := c.src
	pos := c.pos
	n := len(src)
	if pos + 4 > n || src[pos] != '"' || src[pos + 1] != '0' ||
		(src[pos + 2] != 'x' && src[pos + 2] != 'X') {
		return false
	}
	rel := strings.index_byte(string(src[pos + 3:]), '"')
	if rel < 0 {
		return false
	}
	q := pos + 3 + rel
	raw := src[pos + 1:q]
	if strings.index_byte(string(raw), '\\') >= 0 {
		return false
	}
	v, herr := types.u256_from_quantity_hex(string(raw))
	if herr != .None {
		return false
	}
	out^ = v
	c.pos = q + 1
	return true
}

// decode_raw_bytes reads a plain `"0x<even hex>"` token directly. handled=false
// means the caller must use the general reader (escapes, odd length or error).
@(private, require_results)
decode_raw_bytes :: proc(p: ^Decode_Parser) -> (out: []u8, handled: bool, err: Decode_Error) #no_bounds_check {
	c := &p.cursor
	src := c.src
	pos := c.pos
	n := len(src)
	if pos + 3 > n || src[pos] != '"' || src[pos + 1] != '0' ||
		(src[pos + 2] != 'x' && src[pos + 2] != 'X') {
		return nil, false, nil
	}
	start := pos + 3
	q := decode_raw_find_quote(src, start)
	if q < 0 {
		return nil, false, nil
	}
	hex_len := q - start
	if hex_len % 2 != 0 {
		return nil, false, nil
	}
	if hex_len == 0 {
		c.pos = q + 1
		return nil, true, nil
	}
	buf, aerr := non_zero_make([]u8, hex_len / 2, p.allocator)
	if aerr != nil {
		return nil, true, Decode_Error.Allocation_Failed
	}
	if _, herr := types.hex_decode_buf(string(src[start:q]), buf); herr != .None {
		delete(buf, p.allocator)
		return nil, false, nil
	}
	c.pos = q + 1
	return buf, true, nil
}


// decode_raw_key_eq compares key bytes at src[at] against a plain key string.
// Caller guarantees at+len(key) <= len(src).
@(private, require_results)
decode_raw_key_eq :: #force_inline proc(src: []u8, at: int, key: string) -> bool #no_bounds_check {
	klen := len(key)
	sbase := uintptr(raw_data(src)) + uintptr(at)
	kbase := uintptr(raw_data(transmute([]u8)key))
	if klen >= 8 {
		i := 0
		for ; i + 8 <= klen; i += 8 {
			if intrinsics.unaligned_load((^u64)(sbase + uintptr(i))) !=
				intrinsics.unaligned_load((^u64)(kbase + uintptr(i))) {
				return false
			}
		}
		if i < klen {
			off := uintptr(klen - 8)
			if intrinsics.unaligned_load((^u64)(sbase + off)) !=
				intrinsics.unaligned_load((^u64)(kbase + off)) {
				return false
			}
		}
		return true
	}
	if klen >= 4 {
		if intrinsics.unaligned_load((^u32)(sbase)) !=
			intrinsics.unaligned_load((^u32)(kbase)) {
			return false
		}
		off := uintptr(klen - 4)
		return intrinsics.unaligned_load((^u32)(sbase + off)) ==
			intrinsics.unaligned_load((^u32)(kbase + off))
	}
	for i in 0 ..< klen {
		if src[at + i] != key[i] {
			return false
		}
	}
	return true
}

// decode_raw_scan_key_quote returns the closing quote of a plain ASCII key,
// or -1 when an escape, control, non-ASCII or missing quote needs the general reader.
@(private, require_results)
decode_raw_scan_key_quote :: #force_inline proc(src: []u8, start: int) -> int #no_bounds_check {
	n := len(src)
	i := start
	base := uintptr(raw_data(src))
	pat_quote :: u64(0x2222_2222_2222_2222)
	pat_esc :: u64(0x5C5C_5C5C_5C5C_5C5C)
	bias :: u64(0x0101_0101_0101_0101)
	high :: u64(0x8080_8080_8080_8080)
	for i + 8 <= n {
		v := transmute(u64)intrinsics.unaligned_load((^u64le)(base + uintptr(i)))
		xq := v ~ pat_quote
		qmask := (xq - bias) & (~xq) & high
		ctrl := (v - (bias * 0x20)) & (~v) & high
		ve := v ~ pat_esc
		esc := (ve - bias) & (~ve) & high
		if (v & high) != 0 || ctrl != 0 || esc != 0 {
			return -1
		}
		if qmask != 0 {
			return i + int(intrinsics.count_trailing_zeros(qmask) >> 3)
		}
		i += 8
	}
	for i < n {
		ch := src[i]
		if ch == '"' {
			return i
		}
		if ch == '\\' || ch < 0x20 || ch >= 0x80 {
			return -1
		}
		i += 1
	}
	return -1
}

// decode_raw_key_step consumes the next compact object key without the
// general JSON string reader when no whitespace or escapes are present. It
// tries specs[hint] first, then matches any spec, and leaves the cursor
// untouched when returning ok=false so the caller can use cursor_next_field.
@(private, require_results)
decode_raw_key_step :: #force_inline proc(
	p: ^Decode_Parser,
	specs: []Decode_Field,
	first: bool,
	hint: int,
) -> (index: int, has_more: bool, ok: bool) {
	c := &p.cursor
	src := c.src
	pos := c.pos
	n := len(src)
	if pos >= n {
		return -1, false, false
	}
	if src[pos] == '}' {
		c.pos = pos + 1
		if c.depth > 0 { c.depth -= 1 }
		return -1, false, true
	}
	if !first {
		if src[pos] != ',' {
			return -1, false, false
		}
		pos += 1
		if pos >= n || src[pos] != '"' {
			return -1, false, false
		}
	} else if src[pos] != '"' {
		return -1, false, false
	}
	if hint >= 0 && hint < len(specs) {
		key := specs[hint].key
		klen := len(key)
		q := pos + 1 + klen
		if q + 2 < n && src[q] == '"' && src[q + 1] == ':' &&
			src[q + 2] > ' ' && decode_raw_key_eq(src, pos + 1, key) {
			c.pos = q + 2
			return hint, true, true
		}
	}
	close := decode_raw_scan_key_quote(src, pos + 1)
	if close < 0 || close + 2 >= n || src[close + 1] != ':' || src[close + 2] <= ' ' {
		return -1, false, false
	}
	key_view := string(src[pos + 1:close])
	index = -1
	if len(key_view) > 0 {
		firstc := key_view[0]
		for spec, idx in specs {
			if len(spec.key) != len(key_view) || spec.key[0] != firstc {
				continue
			}
			if decode_raw_key_eq(transmute([]u8)key_view, 0, spec.key) {
				index = idx
				break
			}
		}
	}
	c.pos = close + 2
	return index, true, true
}

// decode_read_bool reads one JSON boolean with a compact literal fast path.
// #no_bounds_check proof: pos+4/pos+5 <= n guard every literal byte read;
// later reads go through njson cursor helpers.
@(private, require_results)
decode_read_bool :: proc(p: ^Decode_Parser) -> (bool, Decode_Error) #no_bounds_check {
	c := &p.cursor
	src := c.src
	pos := c.pos
	n := len(src)
	if pos < n {
		if ch := src[pos]; ch == 't' && pos + 4 <= n && src[pos + 1] == 'r' &&
			src[pos + 2] == 'u' && src[pos + 3] == 'e' &&
			(pos + 4 == n || src[pos + 4] == ' ' || src[pos + 4] == '\t' ||
				src[pos + 4] == '\n' || src[pos + 4] == '\r' || src[pos + 4] == ',' ||
				src[pos + 4] == ']' || src[pos + 4] == '}') {
			c.pos = pos + 4
			return true, nil
		} else if ch == 'f' && pos + 5 <= n && src[pos + 1] == 'a' &&
			src[pos + 2] == 'l' && src[pos + 3] == 's' && src[pos + 4] == 'e' &&
			(pos + 5 == n || src[pos + 5] == ' ' || src[pos + 5] == '\t' ||
				src[pos + 5] == '\n' || src[pos + 5] == '\r' || src[pos + 5] == ',' ||
				src[pos + 5] == ']' || src[pos + 5] == '}') {
			c.pos = pos + 5
			return false, nil
		}
	}
	kind, kerr := decode_peek(p)
	if kerr != .None {
		return false, kerr
	}
	if kind != .Bool {
		return false, Decode_Error.Wrong_Type
	}
	v, err := njson.cursor_read_bool(&p.cursor)
	if err.code != .None {
		return false, decode_syntax_error(err)
	}
	return v, nil
}
