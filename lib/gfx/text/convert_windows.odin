#+build windows
// Pure UTF-8/UTF-16 conversion, DirectWrite script codes,
// and fixed-point rounding for the Windows backend. No COM
// calls happen here, so every proc is unit-testable without
// a DirectWrite factory (text_windows_test.odin).
package text

import "core:unicode/utf8"

// dw_utf16_put_rune appends r to out as one or two UTF-16
// units (surrogates above U+FFFF) and returns the new length.
// Invalid runes become U+FFFD.
dw_utf16_put_rune :: proc(out: []u16, n: int, r: rune) -> int {
	rr := r
	if rr < 0 || rr > 0x10ffff || (rr >= 0xd800 && rr <= 0xdfff) {
		rr = 0xfffd
	}
	if rr < 0x10000 {
		if n < len(out) {
			out[n] = u16(rr)
		}
		return n + 1
	}
	v := u32(rr) - 0x10000
	if n < len(out) {
		out[n] = u16(0xd800 + (v >> 10))
	}
	if n + 1 < len(out) {
		out[n + 1] = u16(0xdc00 + (v & 0x3ff))
	}
	return n + 2
}

// dw_utf8_to_utf16 converts s to UTF-16 with allocator.
// Invalid UTF-8 decodes as U+FFFD per byte. The result is
// exactly sized for the string (capacity len(s)).
@(private, require_results)
dw_utf8_to_utf16 :: proc(s: string, allocator := context.allocator) -> ([]u16, Error) {
	buf, merr := make([]u16, len(s), allocator)
	if merr != nil {
		return nil, merr
	}
	n := 0
	for pos := 0; pos < len(s); {
		r, size := utf8.decode_rune_in_string(s[pos:])
		if size <= 0 {
			size = 1
			r = 0xfffd
		}
		n = dw_utf16_put_rune(buf, n, r)
		pos += size
	}
	return buf[:n], nil
}

// dw_utf8_to_utf16_map converts like dw_utf8_to_utf16 and
// also returns byte_of_unit with len(units)+1 entries:
// byte_of_unit[u] is the byte offset of the rune owning
// UTF-16 unit u (both halves of a surrogate pair map to
// the rune start), and the last entry is len(s). Glyph
// cluster indexes from DirectWrite map through this table.
@(private, require_results)
dw_utf8_to_utf16_map :: proc(s: string, allocator := context.allocator) -> (units: []u16, byte_of_unit: []i32, err: Error) {
	units_buf, merr := make([]u16, len(s), allocator)
	if merr != nil {
		return nil, nil, merr
	}
	units = units_buf
	map_buf, map_err := make([]i32, len(s) + 1, allocator)
	if map_err != nil {
		delete(units_buf, allocator)
		return nil, nil, map_err
	}
	byte_of_unit = map_buf
	n := 0
	for pos := 0; pos < len(s); {
		r, size := utf8.decode_rune_in_string(s[pos:])
		if size <= 0 {
			size = 1
			r = 0xfffd
		}
		next := dw_utf16_put_rune(units_buf, n, r)
		for u := n; u < next && u < len(byte_of_unit); u += 1 {
			byte_of_unit[u] = i32(pos)
		}
		n = next
		pos += size
	}
	if n < len(byte_of_unit) {
		byte_of_unit[n] = i32(len(s))
	}
	return units_buf[:n], byte_of_unit[:n + 1], nil
}

// dw_utf8_to_utf16_map_into converts s into reused engine buffers.
@(private, require_results)
dw_utf8_to_utf16_map_into :: proc(units: ^[dynamic]u16, byte_of_unit: ^[dynamic]i32, s: string) -> Error {
	if merr := resize(units, len(s)); merr != nil {
		return merr
	}
	if merr := resize(byte_of_unit, len(s) + 1); merr != nil {
		return merr
	}
	ub := units^
	mb := byte_of_unit^
	n := 0
	for pos := 0; pos < len(s); {
		r, size := utf8.decode_rune_in_string(s[pos:])
		if size <= 0 {
			size = 1
			r = 0xfffd
		}
		next := dw_utf16_put_rune(ub[:], n, r)
		for u := n; u < next && u < len(mb); u += 1 {
			mb[u] = i32(pos)
		}
		n = next
		pos += size
	}
	if n < len(mb) {
		mb[n] = i32(len(s))
	}
	if merr := resize(units, n); merr != nil {
		return merr
	}
	if merr := resize(byte_of_unit, n + 1); merr != nil {
		return merr
	}
	return nil
}

// dw_utf16_to_utf8 converts UTF-16 units to a new UTF-8
// string with allocator. Lone surrogates become U+FFFD.
@(private, require_results)
dw_utf16_to_utf8 :: proc(units: []u16, allocator := context.allocator) -> (string, Error) {
	if len(units) == 0 {
		return "", nil
	}
	buf, merr := make([]u8, len(units) * 3, allocator)
	if merr != nil {
		return "", merr
	}
	n := 0
	i := 0
	for i < len(units) {
		r: rune
		u := units[i]
		i += 1
		switch {
		case u >= 0xd800 && u <= 0xdbff:
			if i < len(units) && units[i] >= 0xdc00 && units[i] <= 0xdfff {
				r = rune(0x10000 + ((u32(u) - 0xd800) << 10) + (u32(units[i]) - 0xdc00))
				i += 1
			} else {
				r = 0xfffd
			}
		case u >= 0xdc00 && u <= 0xdfff:
			r = 0xfffd
		case:
			r = rune(u)
		}
		eb, ew := utf8.encode_rune(r)
		copy(buf[n:], eb[:ew])
		n += ew
	}
	out, oerr := make([]u8, n, allocator)
	if oerr != nil {
		delete(buf, allocator)
		return "", oerr
	}
	copy(out, buf[:n])
	delete(buf, allocator)
	return string(out), nil
}

// dw_rune_to_utf16 writes r into out (must hold 2 units)
// and returns the unit count (1 or 2).
@(private)
dw_rune_to_utf16 :: proc(r: rune, out: []u16) -> int {
	return dw_utf16_put_rune(out, 0, r)
}

// dw_script_code maps a portable Text_Script to the
// zero-based DirectWrite script index used in
// DWRITE_SCRIPT_ANALYSIS.script. The order is the Unicode
// Scripts.txt property order (Unknown/Zzzz 0, Common/Zyyy 1,
// Inherited/Zinh 2, Arabic 3, Bengali 9, Latin 49, ...;
// later scripts such as Adlam are appended in that order).
// Unknown maps to Common so shaping guesses nothing.
@(private)
dw_script_code :: proc(s: Text_Script) -> u16 {
	switch s {
	case .Unknown:
		return 1
	case .Common:
		return 1
	case .Inherited:
		return 2
	case .Latin:
		return 49
	case .Arabic:
		return 3
	case .Hebrew:
		return 36
	case .Bengali:
		return 9
	case .Devanagari:
		return 24
	case .Cyrillic:
		return 22
	case .Greek:
		return 30
	case .Armenian:
		return 4
	case .Georgian:
		return 27
	case .Han:
		return 33
	case .Hiragana:
		return 37
	case .Katakana:
		return 44
	case .Hangul:
		return 34
	case .Thai:
		return 90
	case .Ethiopic:
		return 26
	case .Khmer:
		return 47
	case .Lao:
		return 48
	case .Myanmar:
		return 60
	case .Sinhala:
		return 78
	case .Malayalam:
		return 56
	case .Telugu:
		return 88
	case .Kannada:
		return 43
	case .Gujarati:
		return 31
	case .Gurmukhi:
		return 32
	case .Oriya:
		return 69
	case .Tamil:
		return 87
	case .Syriac:
		return 81
	case .Thaana:
		return 89
	case .Nko:
		return 62
	case .Adlam:
		return 126
	case .Mongolian:
		return 59
	case .Tibetan:
		return 91
	case .Cherokee:
		return 18
	}
	return 1
}

// dw_guess_rtl reports whether the first strong-directional
// rune in s is right-to-left (bidi classes R/AL). Used by
// the one-line path, which guesses segment properties the
// way the Linux HarfBuzz path does.
@(private)
dw_guess_rtl :: proc(s: string) -> bool {
	for pos := 0; pos < len(s); {
		r, size := utf8.decode_rune_in_string(s[pos:])
		if size <= 0 {
			break
		}
		#partial switch bidi_class(r) {
		case .L:
			return false
		case .R, .AL:
			return true
		case:
		}
		pos += size
	}
	return false
}

// dw_guess_script returns the first non-common script in
// s, or Unknown (which shapes as Common).
@(private)
dw_guess_script :: proc(s: string) -> Text_Script {
	for pos := 0; pos < len(s); {
		r, size := utf8.decode_rune_in_string(s[pos:])
		if size <= 0 {
			break
		}
		sc := script_of(r)
		if !is_common_script(sc) && sc != .Unknown {
			return sc
		}
		pos += size
	}
	return .Unknown
}

// dw_round_fixed converts a DIP float to 26.6-style fixed
// point (the Linux backend unit), rounding to nearest and
// clamping to a finite range; NaN becomes 0.
@(private)
dw_round_fixed :: proc(v: f32) -> i32 {
	if v != v {
		return 0
	}
	scaled := f64(v) * 64.0
	if scaled > 1.0e9 {
		scaled = 1.0e9
	}
	if scaled < -1.0e9 {
		scaled = -1.0e9
	}
	if scaled >= 0 {
		return i32(scaled + 0.5)
	}
	return -i32(-scaled + 0.5)
}

// dw_round_px converts a DIP float to whole pixels,
// rounding to nearest; NaN becomes 0.
@(private)
dw_round_px :: proc(v: f32) -> i32 {
	return (dw_round_fixed(v) + 32) >> 6
}
