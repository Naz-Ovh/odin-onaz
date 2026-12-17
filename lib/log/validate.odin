package applog

// Name validation for install_with_options: the log file name,
// process label and env-var name rules (see README.md).

import "core:unicode/utf8"

// valid_file_name reports whether name is one safe filename
// component on every OS: not empty, not "." or "..", at most
// FILE_NAME_MAX bytes, valid UTF-8, and no NUL/control runes
// (U+0000..U+001F and U+007F..U+009F), separators ('/', '\\', ':'),
// Windows-reserved characters, Windows device names (see
// is_windows_device_name), or a trailing '.' or space (which
// Windows would strip, aliasing another file).
valid_file_name :: proc(name: string) -> bool {
	if len(name) == 0 || len(name) > FILE_NAME_MAX {
		return false
	}
	if name == "." || name == ".." {
		return false
	}
	if name[len(name) - 1] == '.' || name[len(name) - 1] == ' ' {
		return false
	}
	if !utf8.valid_string(name) {
		return false
	}
	at := 0
	for at < len(name) {
		r, size := utf8.decode_rune_in_string(name[at:])
		if size <= 0 {
			return false
		}
		if r < 0x20 || (r >= 0x7f && r <= 0x9f) {
			return false
		}
		switch r {
		case '/', '\\', ':', '*', '?', '"', '<', '>', '|':
			return false
		}
		at += size
	}
	if is_windows_device_name(name) {
		return false
	}
	return true
}

ascii_lower :: proc(c: byte) -> byte {
	if c >= 'A' && c <= 'Z' {
		return c + 32
	}
	return c
}

// is_windows_device_name reports whether the stem of name (the
// part before the first '.', with trailing spaces stripped, as
// Win32 does) is a reserved device name, case-insensitively:
// CON, PRN, AUX, NUL, COM0..COM9, LPT0..LPT9. A COM/LPT digit may
// also be a Win32 superscript digit (U+00B9..U+00B3, i.e. 1, 2, 3);
// "com10", "console" and "com\u2074" are not device names.
is_windows_device_name :: proc(name: string) -> bool {
	stem_end := len(name)
	for i in 0 ..< len(name) {
		if name[i] == '.' {
			stem_end = i
			break
		}
	}
	stem := name[:stem_end]
	for len(stem) > 0 && stem[len(stem) - 1] == ' ' {
		stem = stem[:len(stem) - 1]
	}
	if len(stem) == 3 {
		a := ascii_lower(stem[0])
		b := ascii_lower(stem[1])
		c := ascii_lower(stem[2])
		return (a == 'c' && b == 'o' && c == 'n') || (a == 'p' && b == 'r' && c == 'n') || (a == 'a' && b == 'u' && c == 'x') || (a == 'n' && b == 'u' && c == 'l')
	}
	if len(stem) < 4 {
		return false
	}
	a := ascii_lower(stem[0])
	b := ascii_lower(stem[1])
	c := ascii_lower(stem[2])
	is_com := a == 'c' && b == 'o' && c == 'm'
	is_lpt := a == 'l' && b == 'p' && c == 't'
	if !is_com && !is_lpt {
		return false
	}
	rest := stem[3:]
	if len(rest) == 1 {
		digit := rest[0]
		return digit >= '0' && digit <= '9'
	}
	r, size := utf8.decode_rune_in_string(rest)
	if size != len(rest) {
		return false
	}
	return r == 0x00b9 || r == 0x00b2 || r == 0x00b3
}

// valid_process_label reports whether label may appear verbatim
// in "<label>[pid]": 1..LABEL_MAX bytes, no NUL/control bytes
// (the < 0x20 check includes NUL and newlines, keeping one log
// call on one physical line) and no '[', ']' or separators.
// An empty Options.process_label means "use DEFAULT_LABEL";
// it is not a valid explicit label.
valid_process_label :: proc(label: string) -> bool {
	if len(label) == 0 || len(label) > LABEL_MAX {
		return false
	}
	for i in 0 ..< len(label) {
		c := label[i]
		if c < 0x20 || c == 0x7f || c == '[' || c == ']' || c == '/' || c == '\\' {
			return false
		}
	}
	return true
}

// valid_env_var_name reports whether name (when non-empty) may be
// looked up as the caller's debug-switch variable: printable
// ASCII (0x21..0x7e) with no '=', whitespace, NUL or
// control byte (an empty name is not passed here; install treats
// "" as "no environment read").
valid_env_var_name :: proc(name: string) -> bool {
	if len(name) == 0 {
		return false
	}
	for i in 0 ..< len(name) {
		c := name[i]
		if c < 0x21 || c > 0x7e || c == '=' {
			return false
		}
	}
	return true
}

