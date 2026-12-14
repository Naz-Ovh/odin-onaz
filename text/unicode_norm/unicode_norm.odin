// Pure-Odin Unicode normalisation (UAX #15): NFD, NFC, NFKD and NFKC over
// the generated Unicode 17.0 tables. High level one-call procs allocate the
// normalised string; low-level decompose_rune, combining_class, compose_pair
// and Normalizer let callers compose their own path without hidden work.
package unicode_norm

import "core:unicode/utf8"

// is_valid_utf8 reports whether s is valid UTF-8.
@(require_results)
is_valid_utf8 :: proc(s: string) -> bool {
	return utf8.valid_string(s)
}

// is_nfkd reports whether s is already NFKD-normalised using the Unicode
// quick-check properties plus canonical-ordering check. It never allocates,
// and returns immediately for ASCII input.
@(require_results)
is_nfkd :: proc(s: string) -> bool {
	rest := s
	last_ccc: u8 = 0
	for len(rest) > 0 {
		r, width := utf8.decode_rune_in_string(rest)
		if width <= 0 || (r == utf8.RUNE_ERROR && width == 1) {
			return false
		}
		rest = rest[width:]
		if r < 0x80 {
			last_ccc = 0
			continue
		}
		if quick_check_flags(r) & QC_NFKD_NO != 0 {
			return false
		}
		ccc := combining_class(r)
		if ccc != 0 {
			if last_ccc > ccc {
				return false
			}
			last_ccc = ccc
		} else {
			last_ccc = 0
		}
	}
	return true
}

// nfd returns the canonical decomposition of s (Unicode Normalization Form
// D). The result is allocated with allocator and released with
// delete(result, allocator). Invalid UTF-8 yields Invalid_UTF8.
@(require_results)
nfd :: proc(s: string, allocator := context.allocator) -> (string, Error) {
	return normalize_form(s, .NFD, allocator)
}

// nfc returns the canonical decomposition followed by canonical composition
// of s (Unicode Normalization Form C). The result is allocated with allocator.
@(require_results)
nfc :: proc(s: string, allocator := context.allocator) -> (string, Error) {
	return normalize_form(s, .NFC, allocator)
}

// nfkd returns the compatibility decomposition of s (Unicode Normalization
// Form KD). The result is allocated with allocator.
@(require_results)
nfkd :: proc(s: string, allocator := context.allocator) -> (string, Error) {
	return normalize_form(s, .NFKD, allocator)
}

// nfkc returns the compatibility decomposition followed by canonical
// composition of s (Unicode Normalization Form KC). The result is allocated
// with allocator.
@(require_results)
nfkc :: proc(s: string, allocator := context.allocator) -> (string, Error) {
	return normalize_form(s, .NFKC, allocator)
}
