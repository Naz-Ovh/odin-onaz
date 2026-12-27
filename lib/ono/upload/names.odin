package upload

import "base:runtime"
import "core:crypto"
import "core:os"
import "core:strings"

// plain_name_ok tells whether a name is one plain file name with no path part.
plain_name_ok :: proc(name: string) -> bool {
	if len(name) == 0 || len(name) > 255 {
		return false
	}
	last := name[len(name) - 1]
	if last == '.' || last == ' ' {
		return false
	}
	for i in 0 ..< len(name) {
		ch := name[i]
		if ch < 0x20 || ch == 0x7f || ch == '/' || ch == '\\' || ch == ':' {
			return false
		}
		if ch == '.' && i + 1 < len(name) && name[i + 1] == '.' {
			return false
		}
	}
	stem := name
	for i in 0 ..< len(name) {
		if name[i] == '.' {
			stem = name[:i]
			break
		}
	}
	if reserved_stem(stem) {
		return false
	}
	return true
}

// reserved_stem tells whether a name stem is a reserved Windows device name.
@(private)
reserved_stem :: proc(stem: string) -> bool {
	for reserved in ([5]string{"CON", "PRN", "AUX", "NUL", ""}) {
		if len(reserved) > 0 && eq_ci_ascii(stem, reserved) {
			return true
		}
	}
	if len(stem) == 4 {
		prefix := stem[:3]
		last := stem[3]
		numbered := eq_ci_ascii(prefix, "COM") || eq_ci_ascii(prefix, "LPT")
		return numbered && last >= '1' && last <= '9'
	}
	return false
}

// eq_ci_ascii compares two texts without case, ASCII letters only.
eq_ci_ascii :: proc(a, b: string) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		ca, cb := a[i], b[i]
		if ca >= 'A' && ca <= 'Z' {
			ca += 'a' - 'A'
		}
		if cb >= 'A' && cb <= 'Z' {
			cb += 'a' - 'A'
		}
		if ca != cb {
			return false
		}
	}
	return true
}

// type_entry_ok tells whether one types entry is a media type or a wildcard.
type_entry_ok :: proc(entry: string) -> bool {
	if len(entry) == 0 || len(entry) > 128 {
		return false
	}
	if entry == "*" {
		return true
	}
	stars := 0
	slash := -1
	for i in 0 ..< len(entry) {
		ch := entry[i]
		if ch == '*' {
			stars += 1
			if i != len(entry) - 1 {
				return false
			}
			continue
		}
		if ch == '/' {
			if slash >= 0 {
				return false
			}
			slash = i
			continue
		}
		if !(ch >= 'a' && ch <= 'z') && !(ch >= 'A' && ch <= 'Z') && !(ch >= '0' && ch <= '9') &&
		   ch != '-' && ch != '.' && ch != '_' && ch != '+' {
			return false
		}
	}
	if slash <= 0 {
		return false
	}
	if stars == 1 {
		return slash == len(entry) - 2 && entry[slash + 1] == '*'
	}
	return slash < len(entry) - 1
}

// prepare_types checks and copies the allowed content types in lower case.
prepare_types :: proc(types: []string, alloc: runtime.Allocator) -> ([]string, bool) {
	out, err := make([]string, len(types), alloc)
	if err != nil {
		return nil, false
	}
	for raw, i in types {
		entry := strings.trim_space(raw)
		if !type_entry_ok(entry) {
			for copied in out[:i] {
				delete(copied, alloc)
			}
			delete(out, alloc)
			return nil, false
		}
		buf, berr := make([]u8, len(entry), alloc)
		if berr != nil {
			for copied in out[:i] {
				delete(copied, alloc)
			}
			delete(out, alloc)
			return nil, false
		}
		for j in 0 ..< len(entry) {
			ch := entry[j]
			if ch >= 'A' && ch <= 'Z' {
				ch += 'a' - 'A'
			}
			buf[j] = ch
		}
		out[i] = string(buf)
	}
	return out, true
}

// type_allowed tells whether a part content type passes the route list.
type_allowed :: proc(types: []string, content_type: string) -> bool {
	for entry in types {
		if entry == "*" {
			return true
		}
		if len(entry) > 2 && entry[len(entry) - 2] == '/' && entry[len(entry) - 1] == '*' {
			prefix := entry[:len(entry) - 1]
			if len(content_type) >= len(prefix) && eq_ci_ascii(content_type[:len(prefix)], prefix) {
				return true
			}
			continue
		}
		if eq_ci_ascii(content_type, entry) {
			return true
		}
	}
	return len(types) == 0
}

// media_of strips parameters and outer blanks from a part content type.
media_of :: proc(value: string) -> string {
	end := len(value)
	for i in 0 ..< len(value) {
		if value[i] == ';' {
			end = i
			break
		}
	}
	out := value[:end]
	for len(out) > 0 && (out[0] == ' ' || out[0] == '\t') {
		out = out[1:]
	}
	for len(out) > 0 && (out[len(out) - 1] == ' ' || out[len(out) - 1] == '\t') {
		out = out[:len(out) - 1]
	}
	return out
}

// random_hex makes a name of 32 lower case hex digits from 128 random bits.
random_hex :: proc(alloc: runtime.Allocator) -> (string, bool) {
	raw: [16]u8
	crypto.rand_bytes(raw[:])
	out, err := make([]u8, 32, alloc)
	if err != nil {
		return "", false
	}
	digits := "0123456789abcdef"
	for i in 0 ..< 16 {
		out[i * 2] = digits[raw[i] >> 4]
		out[i * 2 + 1] = digits[raw[i] & 0x0f]
	}
	return string(out), true
}

// join_path joins a folder and one file name with a separator.
join_path :: proc(folder, name: string, alloc: runtime.Allocator) -> (string, bool) {
	sep := 1
	if len(folder) > 0 && folder[len(folder) - 1] == '/' {
		sep = 0
	}
	out, err := make([]u8, len(folder) + sep + len(name), alloc)
	if err != nil {
		return "", false
	}
	copy(out, transmute([]u8)folder)
	if sep == 1 {
		out[len(folder)] = '/'
	}
	copy(out[len(folder) + sep:], transmute([]u8)name)
	return string(out), true
}

// folder_check reports 0 for a directory, 1 when missing and 2 for a non-directory.
folder_check :: proc(folder: string, alloc: runtime.Allocator) -> int {
	info, serr := os.stat(folder, alloc)
	if serr != nil {
		return 1
	}
	is_dir := info.type == .Directory
	os.file_info_delete(info, alloc)
	return 0 if is_dir else 2
}

// delete_texts frees the given texts when they hold bytes.
delete_texts :: proc(alloc: runtime.Allocator, texts: ..string) {
	for text in texts {
		if len(text) > 0 {
			delete(text, alloc)
		}
	}
}

// clone_str copies a text with the given allocator.
clone_str :: proc(alloc: runtime.Allocator, s: string) -> (string, bool) {
	if len(s) == 0 {
		return "", true
	}
	out, err := strings.clone(s, alloc)
	if err != nil {
		return "", false
	}
	return out, true
}
