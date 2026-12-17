package server

import "onaz:net/http/parse"

@(private)
trim_ows :: proc "contextless" (s: string) -> string {
	a, b := 0, len(s)
	for a < b && (s[a] == ' ' || s[a] == '\t') {
		a += 1
	}
	for b > a && (s[b - 1] == ' ' || s[b - 1] == '\t') {
		b -= 1
	}
	return s[a:b]
}

@(private)
etag_equal_weak :: proc "contextless" (a, b: string) -> bool {
	aa := a
	if len(aa) >= 2 && aa[0] == 'W' && aa[1] == '/' {
		aa = aa[2:]
	}
	bb := b
	if len(bb) >= 2 && bb[0] == 'W' && bb[1] == '/' {
		bb = bb[2:]
	}
	return len(aa) > 0 && aa == bb
}

@(private)
etag_list_match :: proc "contextless" (value, etag: string) -> bool {
	start := 0
	for i := 0; i <= len(value); i += 1 {
		if i != len(value) && value[i] != ',' {
			continue
		}
		item := trim_ows(value[start:i])
		start = i + 1
		if item == "*" || etag_equal_weak(item, etag) {
			return true
		}
	}
	return false
}

@(private)
if_range_allows :: proc "contextless" (headers: []parse.Header, etag: string) -> bool {
	value, has := parse.header_get(headers, "If-Range")
	if !has {
		return true
	}
	if len(etag) == 0 {
		return false
	}
	return etag_equal_weak(trim_ows(value), etag)
}

@(private)
format_etag :: proc (buf: []u8, size, mtime_ns: i64) -> (string, bool) {
	if size < 0 {
		return "", false
	}
	pos := 0
	ok := put_bytes(buf, &pos, `W/"`) &&
		put_uint(buf, &pos, u64(size), 0) &&
		put_bytes(buf, &pos, "-")
	if !ok {
		return "", false
	}
	if mtime_ns < 0 {
		if !put_bytes(buf, &pos, "-") {
			return "", false
		}
		if !put_uint(buf, &pos, u64(~mtime_ns) + 1, 0) {
			return "", false
		}
	} else if !put_uint(buf, &pos, u64(mtime_ns), 0) {
		return "", false
	}
	if !put_bytes(buf, &pos, `"`) {
		return "", false
	}
	return string(buf[:pos]), true
}

@(private)
format_content_range :: proc (buf: []u8, start, end, total: i64, unsatisfied: bool) -> (string, bool) {
	if total < 0 || (!unsatisfied && (start < 0 || end < start)) {
		return "", false
	}
	pos := 0
	ok := put_bytes(buf, &pos, "bytes ")
	if unsatisfied {
		ok = ok && put_bytes(buf, &pos, "*/") && put_uint(buf, &pos, u64(total), 0)
	} else {
		ok = ok && put_uint(buf, &pos, u64(start), 0) &&
			put_bytes(buf, &pos, "-") &&
			put_uint(buf, &pos, u64(end), 0) &&
			put_bytes(buf, &pos, "/") &&
			put_uint(buf, &pos, u64(total), 0)
	}
	if !ok {
		return "", false
	}
	return string(buf[:pos]), true
}

@(private)
Byte_Range_Result :: enum {
	None,
	Partial,
	Unsatisfiable,
}

@(private)
parse_byte_range :: proc (value: string, total: i64, start, end: ^i64) -> Byte_Range_Result {
	v := trim_ows(value)
	if len(v) < 6 || !eq_ci(v[:6], "bytes=") {
		return .None
	}
	spec := trim_ows(v[6:])
	for i in 0 ..< len(spec) {
		if spec[i] == ',' {
			return .None
		}
	}
	dash := -1
	for i in 0 ..< len(spec) {
		if spec[i] == '-' {
			if dash >= 0 {
				return .Unsatisfiable
			}
			dash = i
		}
	}
	if dash < 0 || total <= 0 {
		return .Unsatisfiable
	}
	lhs := trim_ows(spec[:dash])
	rhs := trim_ows(spec[dash + 1:])
	if len(lhs) == 0 {
		suffix, ok := parse.parse_u64_decimal(rhs)
		if !ok || suffix == 0 {
			return .Unsatisfiable
		}
		if suffix >= u64(total) {
			start^, end^ = 0, total - 1
		} else {
			start^ = total - i64(suffix)
			end^ = total - 1
		}
		return .Partial
	}
	first, ok := parse.parse_u64_decimal(lhs)
	if !ok || first >= u64(total) {
		return .Unsatisfiable
	}
	start^ = i64(first)
	if len(rhs) == 0 {
		end^ = total - 1
		return .Partial
	}
	last, lok := parse.parse_u64_decimal(rhs)
	if !lok || last < first {
		return .Unsatisfiable
	}
	if last >= u64(total) {
		end^ = total - 1
	} else {
		end^ = i64(last)
	}
	return .Partial
}

mime_type_for_path :: proc (path: string) -> string {
	base := 0
	for i := len(path) - 1; i >= 0; i -= 1 {
		if path[i] == '/' || path[i] == '\\' {
			base = i + 1
			break
		}
	}
	dot := -1
	for i := base; i < len(path); i += 1 {
		if path[i] == '.' {
			dot = i
		}
	}
	if dot < 0 {
		return "application/octet-stream"
	}
	ext := path[dot:]
	switch {
	case eq_ci(ext, ".html"): return "text/html; charset=utf-8"
	case eq_ci(ext, ".css"):  return "text/css; charset=utf-8"
	case eq_ci(ext, ".js"):   return "text/javascript; charset=utf-8"
	case eq_ci(ext, ".json"): return "application/json"
	case eq_ci(ext, ".png"):  return "image/png"
	case eq_ci(ext, ".jpg"), eq_ci(ext, ".jpeg"): return "image/jpeg"
	case eq_ci(ext, ".webp"): return "image/webp"
	case eq_ci(ext, ".ico"):  return "image/x-icon"
	case eq_ci(ext, ".svg"):  return "image/svg+xml"
	case eq_ci(ext, ".mp4"):  return "video/mp4"
	case eq_ci(ext, ".webm"): return "video/webm"
	case eq_ci(ext, ".pdf"):  return "application/pdf"
	case eq_ci(ext, ".wasm"): return "application/wasm"
	case eq_ci(ext, ".txt"):  return "text/plain; charset=utf-8"
	case eq_ci(ext, ".gz"):   return "application/gzip"
	case eq_ci(ext, ".zst"):  return "application/zstd"
	case: return "application/octet-stream"
	}
}

@(private)
hex_digit :: proc "contextless" (c: u8) -> (u8, bool) {
	switch {
	case c >= '0' && c <= '9': return c - '0', true
	case c >= 'a' && c <= 'f': return c - 'a' + 10, true
	case c >= 'A' && c <= 'F': return c - 'A' + 10, true
	}
	return 0, false
}

// resolve_safe_path maps an URL path under root_dir and rejects traversal,
// NUL bytes, backslashes and invalid percent escapes. The returned path is
// allocated with allocator; delete it with that allocator.
resolve_safe_path :: proc (root_dir, url_path: string, allocator := context.allocator) -> (abs_path: string, ok: bool) {
	if len(root_dir) == 0 || len(url_path) == 0 {
		return "", false
	}
	for i in 0 ..< len(root_dir) {
		if root_dir[i] == 0 {
			return "", false
		}
	}
	decoded: [dynamic]u8
	out: [dynamic]u8
	defer if !ok {
		if decoded != nil {
			delete(decoded)
		}
		if out != nil {
			delete(out)
		}
	}
	for i := 0; i < len(url_path); i += 1 {
		c := url_path[i]
		if c == 0 || c == '\\' {
			return "", false
		}
		if c == '%' {
			if i + 2 >= len(url_path) {
				return "", false
			}
			hi, hok := hex_digit(url_path[i + 1])
			lo, lok := hex_digit(url_path[i + 2])
			if !hok || !lok {
				return "", false
			}
			val := hi << 4 | lo
			if val == 0 || val == '\\' {
				return "", false
			}
			one := [1]u8{val}
			if !dyn_append_bytes(&decoded, one[:], allocator) {
				return "", false
			}
			i += 2
			continue
		}
		one := [1]u8{c}
		if !dyn_append_bytes(&decoded, one[:], allocator) {
			return "", false
		}
	}
	root_len := len(root_dir)
	for root_len > 1 && root_dir[root_len - 1] == '/' {
		root_len -= 1
	}
	if !dyn_append_str(&out, root_dir[:root_len], allocator) {
		return "", false
	}
	start := 0
	segments := 0
	for i := 0; i <= len(decoded); i += 1 {
		if i != len(decoded) && decoded[i] != '/' {
			continue
		}
		seg := decoded[start:i]
		start = i + 1
		if len(seg) == 0 || (len(seg) == 1 && seg[0] == '.') {
			continue
		}
		if len(seg) == 2 && seg[0] == '.' && seg[1] == '.' {
			return "", false
		}
		if segments == 0 {
			if root_dir[root_len - 1] != '/' {
				sep := [1]u8{'/'}
				if !dyn_append_bytes(&out, sep[:], allocator) {
					return "", false
				}
			}
		} else {
			sep := [1]u8{'/'}
			if !dyn_append_bytes(&out, sep[:], allocator) {
				return "", false
			}
		}
		if !dyn_append_bytes(&out, seg, allocator) {
			return "", false
		}
		segments += 1
	}
	if segments == 0 {
		return "", false
	}
	if decoded != nil {
		delete(decoded)
		decoded = nil
	}
	abs_path = string(out[:])
	ok = true
	return
}
