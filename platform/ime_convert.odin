package platform

import "core:unicode/utf16"
import "core:unicode/utf8"

// Portable pure helpers for the Windows IMM32 IME path and the
// CF_UNICODETEXT clipboard: composition planning, UTF-16
// cursor mapping, and CRLF<->LF conversion at the clipboard
// boundary. No OS types and no build tag, so the logic is
// unit-tested headlessly on every OS (ime_convert_test.odin)
// and ime_windows.odin stays a thin IMM32 translation layer.
// Windows clipboard text is CRLF (and a terminating NUL);
// contract text is LF. Inbound converts CRLF and lone CR to LF,
// outbound converts LF to CRLF (existing CRLF is not doubled).

IME_TEXT_CAP_WIN :: 1024

// ime_rune_len is utf8_rune_len (convert_windows.odin) kept
// local so this file builds on every OS without the
// Windows-only helpers.
@(private, require_results)
ime_rune_len :: proc "contextless" (r: rune) -> int {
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

// Ime_Plan is what one WM_IME_COMPOSITION / ENDCOMPOSITION
// step should deliver, mirroring the Linux ordering in
// ime_linux.odin (ime_apply_done): clear the old preedit
// before a commit or final clear, commit finished text, then
// show the new preedit.
Ime_Plan :: struct {
	clear_preedit: bool,
	has_commit:    bool,
	has_preedit:   bool,
}

// ime_plan_for decides the event order for one composition
// update from the previous applied-preedit state. A commit
// always clears the old preedit first (the IME sends
// GCS_RESULTSTR with the composition still showing, then
// WM_IME_ENDCOMPOSITION). A bare preedit update replaces
// directly with no clear in between, matching Linux.
// end_composition=true is the final step: no new preedit.
@(private, require_results)
ime_plan_for :: proc "contextless" (had_preedit, has_commit, has_new_preedit, end_composition: bool) -> Ime_Plan {
	plan: Ime_Plan
	plan.has_commit = has_commit
	plan.has_preedit = has_new_preedit && !end_composition
	if had_preedit && (has_commit || end_composition || !plan.has_preedit) {
		plan.clear_preedit = true
	}
	return plan
}

// composition_cursor_byte_offsets maps a UTF-16 unit cursor
// (GCS_CURSORPOS: a code-unit index into the composition
// string) to UTF-8 byte offsets cursor_begin/cursor_end in
// the contract preedit text: begin is the byte offset of the
// unit cursor, end is the byte offset just past the unit
// under the caret (the contract allows begin == end for a
// caret; one unit here matches the Linux cb/ce convention
// where the selection spans the caret character, and keeps
// the end offset a valid rune boundary). A unit cursor past
// the end clamps to the text end; a cursor on a trail
// surrogate backs up to its lead. Empty text yields -1/-1
// only when the caller has no preedit (the clear event); this
// proc always returns a valid in-text position.
@(private, require_results)
composition_cursor_byte_offsets :: proc "contextless" (src: []u16, unit_cursor: int) -> (i32, i32) {
	cur := unit_cursor
	if cur < 0 {
		cur = 0
	}
	if cur > len(src) {
		cur = len(src)
	}
	if cur > 0 && cur < len(src) && src[cur] >= 0xDC00 && src[cur] <= 0xDFFF {
		cur -= 1
	}
	begin := 0
	i := 0
	for i < cur {
		u := src[i]
		if u >= 0xD800 && u <= 0xDBFF && i + 1 < len(src) && src[i + 1] >= 0xDC00 && src[i + 1] <= 0xDFFF {
			begin += 4
			i += 2
		} else if u >= 0xD800 && u <= 0xDFFF {
			begin += 3
			i += 1
		} else {
			begin += ime_rune_len(rune(u))
			i += 1
		}
	}
	end := begin
	if i < len(src) {
		u := src[i]
		if u >= 0xD800 && u <= 0xDBFF && i + 1 < len(src) && src[i + 1] >= 0xDC00 && src[i + 1] <= 0xDFFF {
			end = begin + 4
		} else if u >= 0xD800 && u <= 0xDFFF {
			end = begin + 3
		} else {
			end = begin + ime_rune_len(rune(u))
		}
	}
	return i32(begin), i32(end)
}

// clipboard_utf16_to_utf8 decodes CF_UNICODETEXT (UTF-16,
// NUL-terminated by count) into dst as contract UTF-8:
// CRLF and lone CR both become LF. Stops before a rune that
// does not fit whole. Unpaired surrogates become U+FFFD.
// Returns bytes written.
@(private, require_results)
clipboard_utf16_to_utf8 :: proc "contextless" (dst: []byte, src: []u16) -> int {
	written := 0
	i := 0
	for i < len(src) {
		unit := src[i]
		// CRLF pair collapses to one LF.
		if unit == 0x0D && i + 1 < len(src) && src[i + 1] == 0x0A {
			if written + 1 > len(dst) {
				break
			}
			dst[written] = 0x0A
			written += 1
			i += 2
			continue
		}
		r: rune = 0xFFFD
		if unit >= 0xD800 && unit <= 0xDBFF && i + 1 < len(src) && src[i + 1] >= 0xDC00 && src[i + 1] <= 0xDFFF {
			r = utf16.decode_surrogate_pair(rune(unit), rune(src[i + 1]))
			i += 2
		} else {
			if unit < 0xD800 || unit > 0xDFFF {
				r = rune(unit)
			}
			i += 1
		}
		// Lone CR becomes LF.
		if r == 0x0D {
			r = 0x0A
		}
		need := ime_rune_len(r)
		if written + need > len(dst) {
			break
		}
		tmp, n := utf8.encode_rune(r)
		copy(dst[written:], tmp[:n])
		written += n
	}
	return written
}

// utf8_clipboard_utf16_len counts the UTF-16 units for src
// (contract UTF-8, LF) as CF_UNICODETEXT with LF expanded to
// CRLF and an existing CRLF kept single. The terminating NUL
// is not counted.
@(private, require_results)
utf8_clipboard_utf16_len :: proc "contextless" (src: string) -> int {
	total := 0
	i := 0
	for i < len(src) {
		r, size := utf8.decode_rune_in_string(src[i:])
		if size <= 0 {
			break
		}
		i += size
		if r == 0x0D {
			if i < len(src) && src[i] == 0x0A {
				total += 2
				i += 1
			} else {
				total += 2
			}
			continue
		}
		if r == 0x0A {
			total += 2
			continue
		}
		if r >= 0x10000 {
			total += 2
		} else {
			total += 1
		}
	}
	return total
}

// utf8_to_utf16_crlf encodes src into dst as CF_UNICODETEXT
// units: LF expands to CRLF, an existing CRLF stays CRLF,
// a lone CR becomes CRLF. Stops before a rune that does not
// fit whole. Returns units written (no terminator written;
// len(src) + len(src)/2 + 1 units always suffice).
@(private, require_results)
utf8_to_utf16_crlf :: proc "contextless" (dst: []u16, src: string) -> int {
	written := 0
	i := 0
	for i < len(src) {
		r, size := utf8.decode_rune_in_string(src[i:])
		if size <= 0 {
			break
		}
		i += size
		if r == 0x0D || r == 0x0A {
			if r == 0x0D && i < len(src) && src[i] == 0x0A {
				i += 1
			}
			if written + 2 > len(dst) {
				break
			}
			dst[written] = 0x0D
			dst[written + 1] = 0x0A
			written += 2
			continue
		}
		if r >= 0x10000 {
			if written + 2 > len(dst) {
				break
			}
			r1, r2 := utf16.encode_surrogate_pair(r)
			dst[written] = u16(r1)
			dst[written + 1] = u16(r2)
			written += 2
			continue
		}
		if written + 1 > len(dst) {
			break
		}
		dst[written] = u16(r)
		written += 1
	}
	return written
}
