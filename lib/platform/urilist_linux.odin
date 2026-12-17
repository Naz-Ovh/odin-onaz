package platform

// Pure text helpers for the clipboard backend (A3):
// preferred-mime selection for data offers and
// text/uri-list parsing with percent-decoding. No OS
// calls; everything here is headless-tested in
// clipboard_linux_test.odin.

@(private, require_results)
hex_digit_value :: proc(c: u8) -> (u8, bool) {
	switch {
	case c >= '0' && c <= '9':
		return c - '0', true
	case c >= 'a' && c <= 'f':
		return c - 'a' + 10, true
	case c >= 'A' && c <= 'F':
		return c - 'A' + 10, true
	case:
		return 0, false
	}
}

// decode_one_file_uri decodes one file:// URI line into
// dst and returns the byte count. Accepted forms are
// file:///path and file://localhost/path; any other scheme
// or host, a malformed percent escape, or a decoded NUL
// fails. '+' is a literal plus in a file URI, never a space.
@(private, require_results)
decode_one_file_uri :: proc(line: string, dst: []u8) -> (int, bool) {
	if len(line) < 7 || line[:7] != "file://" {
		return 0, false
	}
	rest := line[7:]
	if len(rest) > 0 && rest[0] != '/' {
		// Named host: only localhost is a local path.
		slash := -1
		for i in 0 ..< len(rest) {
			if rest[i] == '/' {
				slash = i
				break
			}
		}
		if slash < 0 || rest[:slash] != "localhost" {
			return 0, false
		}
		rest = rest[slash:]
	}
	n := 0
	i := 0
	for i < len(rest) {
		c := rest[i]
		if c == '%' {
			if i + 2 >= len(rest) {
				return 0, false
			}
			hi, ok1 := hex_digit_value(rest[i + 1])
			lo, ok2 := hex_digit_value(rest[i + 2])
			if !ok1 || !ok2 {
				return 0, false
			}
			c = hi << 4 | lo
			i += 3
			if c == 0 {
				return 0, false
			}
		} else {
			i += 1
		}
		if n >= len(dst) {
			return 0, false
		}
		dst[n] = c
		n += 1
	}
	return n, n > 0
}

// parse_uri_list decodes a text/uri-list payload into
// dst_paths (string views into dst_bytes). Lines split on
// LF (a trailing CR is stripped); empty lines and #-comment
// lines are skipped. Any non-file URI, malformed escape, or
// capacity overflow fails the whole list (ok=false), so a
// drop never yields a truncated path set.
@(private, require_results)
parse_uri_list :: proc(data: []u8, dst_bytes: []u8, dst_paths: []string) -> (count: int, used: int, ok: bool) {
	start := 0
	for start <= len(data) {
		end := start
		for end < len(data) && data[end] != '\n' {
			end += 1
		}
		line_end := end
		if line_end > start && data[line_end - 1] == '\r' {
			line_end -= 1
		}
		line := string(data[start:line_end])
		start = end + 1
		if len(line) == 0 || line[0] == '#' {
			if end >= len(data) {
				break
			}
			continue
		}
		if count >= len(dst_paths) {
			return 0, 0, false
		}
		n, dok := decode_one_file_uri(line, dst_bytes[used:])
		if !dok {
			return 0, 0, false
		}
		dst_paths[count] = string(dst_bytes[used:][:n])
		used += n
		count += 1
		if end >= len(data) {
			break
		}
	}
	return count, used, count > 0
}

// pick_text_mime returns the index of the most preferred
// text mime in mimes: text/plain;charset=utf-8 first, then
// UTF8_STRING, then text/plain. No match means the offer
// carries no text this backend will read.
@(private, require_results)
pick_text_mime :: proc(mimes: []string) -> (int, bool) {
	preferred := [3]string{CLIPBOARD_MIME_UTF8, CLIPBOARD_MIME_UTF8_STRING, CLIPBOARD_MIME_PLAIN}
	for want in preferred {
		for m, i in mimes {
			if m == want {
				return i, true
			}
		}
	}
	return -1, false
}

