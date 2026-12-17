package text

import "core:unicode/utf16"
import "core:unicode/utf8"

// Pure macOS text conversions: 26.6 fixed-point rounding,
// UTF-8 <-> UTF-16 byte maps for CTLine string indexes,
// and weight/italic scoring for font selection. No OS
// types and no build tag, so the logic is unit-tested
// headlessly on every OS (darwin_convert_test.odin), like
// convert_windows.odin.

// round_fixed_26_6 converts a CG float (points) to the
// 26.6 fixed-point unit the Shaped_Glyph advances use
// (same convention as DirectWrite shaping).
@(private, require_results)
round_fixed_26_6 :: proc "contextless" (v: f64) -> i32 {
	if v >= 0 {
		return i32(v*64.0 + 0.5)
	}
	return -i32((-v)*64.0 + 0.5)
}

// float_of_fixed_26_6 is the inverse for CTFontDrawGlyphs
// positions (points).
@(private, require_results)
float_of_fixed_26_6 :: proc "contextless" (v: i32) -> f64 {
	return f64(v) / 64.0
}

// utf8_rune_len_darwin is the encoded byte length of a rune.
@(private, require_results)
utf8_rune_len_darwin :: proc "contextless" (r: rune) -> int {
	switch {
	case r < 0x80:
		return 1
	case r < 0x800:
		return 2
	case r < 0x10000:
		return 3
	case:
		return 4
	}
}

// utf16_units_for_text counts the UTF-16 code units of s
// (invalid sequences count as U+FFFD, one unit).
@(private, require_results)
utf16_units_for_text :: proc "contextless" (s: string) -> int {
	n := 0
	for i := 0; i < len(s); {
		r, size := utf8.decode_rune_in_string(s[i:])
		if size <= 0 {
			size = 1
			r = 0xFFFD
		}
		if r >= 0x10000 {
			n += 2
		} else {
			n += 1
		}
		i += size
	}
	return n
}

// utf8_to_utf16_map_darwin encodes s as UTF-16 into dst
// (no terminator) and fills byte_of_unit with the UTF-8
// byte offset of each unit (len dst entries; a trail
// surrogate shares its lead's offset). Invalid bytes
// become U+FFFD. Returns units written. Callers size dst
// with utf16_units_for_text + slack.
@(private, require_results)
utf8_to_utf16_map :: proc "contextless" (dst: []u16, byte_of_unit: []i32, s: string) -> int {
	written := 0
	for i := 0; i < len(s); {
		r, size := utf8.decode_rune_in_string(s[i:])
		if size <= 0 {
			size = 1
			r = 0xFFFD
		}
		if r >= 0x10000 {
			if written+2 > len(dst) {
				break
			}
			r1, r2 := utf16.encode_surrogate_pair(r)
			dst[written] = u16(r1)
			if written < len(byte_of_unit) {
				byte_of_unit[written] = i32(i)
			}
			dst[written+1] = u16(r2)
			if written+1 < len(byte_of_unit) {
				byte_of_unit[written+1] = i32(i)
			}
			written += 2
		} else {
			if written+1 > len(dst) {
				break
			}
			dst[written] = u16(r)
			if written < len(byte_of_unit) {
				byte_of_unit[written] = i32(i)
			}
			written += 1
		}
		i += size
	}
	return written
}

// byte_offset_for_unit maps a UTF-16 unit index (a CTLine
// string index) through byte_of_unit, clamping to the
// text length. unit == units_written maps to len(s).
@(private, require_results)
byte_offset_for_unit :: proc "contextless" (byte_of_unit: []i32, unit: int, text_len: int) -> int {
	if unit <= 0 {
		return 0
	}
	if unit >= len(byte_of_unit) {
		return text_len
	}
	off := int(byte_of_unit[unit])
	if off < 0 {
		return 0
	}
	if off > text_len {
		return text_len
	}
	return off
}

// utf16_to_utf8_darwin decodes UTF-16 into dst, stopping
// before a rune that does not fit whole. Unpaired
// surrogates become U+FFFD. Returns bytes written.
@(private, require_results)
utf16_to_utf8_darwin :: proc "contextless" (dst: []byte, src: []u16) -> int {
	written := 0
	i := 0
	for i < len(src) {
		unit := src[i]
		r: rune = 0xFFFD
		if unit >= 0xD800 && unit <= 0xDBFF && i+1 < len(src) && src[i+1] >= 0xDC00 && src[i+1] <= 0xDFFF {
			r = utf16.decode_surrogate_pair(rune(unit), rune(src[i+1]))
			i += 2
		} else {
			if unit < 0xD800 || unit > 0xDFFF {
				r = rune(unit)
			}
			i += 1
		}
		need := utf8_rune_len_darwin(r)
		if written+need > len(dst) {
			break
		}
		tmp, n := utf8.encode_rune(r)
		copy(dst[written:], tmp[:n])
		written += n
	}
	return written
}

// style_score_darwin scores a face against a wanted
// (weight, italic): distance in weight plus a large italic
// mismatch penalty (lower is better; mirrors the Windows
// choose_font_styled scoring).
@(private, require_results)
style_score_darwin :: proc "contextless" (want_weight: i16, want_italic: bool, face_weight: i16, face_italic: bool) -> int {
	w := want_weight
	if w <= 0 {
		w = 400
	}
	fw := face_weight
	if fw <= 0 {
		fw = 400
	}
	score := abs(int(w) - int(fw))
	if want_italic != face_italic {
		score += 1000
	}
	return score
}

// advance_sum rounds a 26.6 advance sum to device pixels
// (nearest), matching measure/draw on both other backends.
@(private, require_results)
advance_sum :: proc "contextless" (pen: i32) -> i32 {
	return (pen + 32) >> 6
}
