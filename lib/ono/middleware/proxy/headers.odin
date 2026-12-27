package proxy

import "core:mem"
import "onaz:net/http/parse"

// Build_Error tells why the outgoing request or response headers were refused.
Build_Error :: enum u8 {
	None,
	Bad_Request, // A path, method or Host that the client may not send.
	Bad_Gateway, // A bad header or shape from the target or a callback.
	Memory,
}

// Header_Class says what one header name means for proxying in either direction.
Header_Class :: enum u8 {
	Keep,
	Drop, // Hop-by-hop: never copied.
	Length, // Content-Length: the framing is decided by the proxy, not copied as-is.
	Host,
	Connection, // Never copied, and it names more headers to drop.
	Expect, // Copied unless it only asks for 100-continue.
	Forwarded, // X-Forwarded-For, -Proto and -Host: a client's own ones are never copied as they are.
}

// classify_header sorts a header name by its length first, then by its text.
classify_header :: #force_inline proc(name: string) -> Header_Class {
	switch len(name) {
	case 2:
		if eq_ci_ascii(name, "te") {
			return .Drop
		}
	case 4:
		if eq_ci_ascii(name, "host") {
			return .Host
		}
	case 6:
		if eq_ci_ascii(name, "expect") {
			return .Expect
		}
	case 7:
		if eq_ci_ascii(name, "trailer") || eq_ci_ascii(name, "upgrade") {
			return .Drop
		}
	case 10:
		if eq_ci_ascii(name, "connection") {
			return .Connection
		}
		if eq_ci_ascii(name, "keep-alive") {
			return .Drop
		}
	case 14:
		if eq_ci_ascii(name, "content-length") {
			return .Length
		}
	case 15:
		if eq_ci_ascii(name, "x-forwarded-for") {
			return .Forwarded
		}
	case 16:
		if eq_ci_ascii(name, "x-forwarded-host") {
			return .Forwarded
		}
	case 17:
		if eq_ci_ascii(name, "transfer-encoding") {
			return .Drop
		}
		if eq_ci_ascii(name, "x-forwarded-proto") {
			return .Forwarded
		}
	}
	if len(name) >= 6 && eq_ci_ascii(name[:6], "proxy-") {
		return .Drop
	}
	return .Keep
}

// name_hop tells whether a header is hop-by-hop in either direction.
name_hop :: proc(name: string) -> bool {
	cls := classify_header(name)
	return cls == .Drop || cls == .Connection
}

// value_has_token tells whether a comma list contains token, ignoring case and blanks.
value_has_token :: proc(list, token: string) -> bool {
	value := list
	for len(value) > 0 {
		cut := len(value)
		for i in 0 ..< len(value) {
			if value[i] == ',' {
				cut = i
				break
			}
		}
		part := trim_ows(value[:cut])
		if len(part) > 0 && eq_ci_ascii(part, token) {
			return true
		}
		if cut >= len(value) {
			break
		}
		value = value[cut + 1:]
	}
	return false
}

// CONN_MAX is the most names one Connection header list may hold.
CONN_MAX :: 32

// Conn_Names holds the header names that a Connection header lists.
Conn_Names :: struct {
	names: [CONN_MAX]string,
	count: int,
}

// conn_add adds one non-standard Connection token, or false when the limit is passed.
conn_add :: proc(out: ^Conn_Names, token: string) -> bool {
	if len(token) == 0 || eq_ci_ascii(token, "keep-alive") || eq_ci_ascii(token, "close") {
		return true
	}
	if out.count >= CONN_MAX {
		return false
	}
	out.names[out.count] = token
	out.count += 1
	return true
}

// conn_collect_value collects the comma-separated tokens of one Connection value.
conn_collect_value :: proc(out: ^Conn_Names, value: string) -> bool {
	rest := value
	for len(rest) > 0 {
		cut := len(rest)
		for i in 0 ..< len(rest) {
			if rest[i] == ',' {
				cut = i
				break
			}
		}
		if !conn_add(out, trim_ows(rest[:cut])) {
			return false
		}
		if cut >= len(rest) {
			break
		}
		rest = rest[cut + 1:]
	}
	return true
}

// conn_collect_parse collects names from a Connection header in parsed headers.
conn_collect_parse :: proc(headers: []parse.Header, out: ^Conn_Names) -> bool {
	out^ = {}
	for h in headers {
		if classify_header(h.name) == .Connection && !conn_collect_value(out, h.value) {
			return false
		}
	}
	return true
}

// conn_collect_pair collects names from a Connection header in Header_Pair headers.
conn_collect_pair :: proc(headers: []Header_Pair, out: ^Conn_Names) -> bool {
	out^ = {}
	for h in headers {
		if classify_header(h.name) == .Connection && !conn_collect_value(out, h.value) {
			return false
		}
	}
	return true
}

// conn_has tells whether a collected Connection list names this header.
conn_has :: #force_inline proc(out: ^Conn_Names, name: string) -> bool {
	if out == nil || out.count == 0 {
		return false
	}
	for i in 0 ..< out.count {
		if eq_ci_ascii(out.names[i], name) {
			return true
		}
	}
	return false
}

// expect_skip tells whether an Expect header only asks for 100-continue.
expect_skip :: proc(name, value: string) -> bool {
	return eq_ci_ascii(name, "expect") && value_has_token(value, "100-continue")
}

// name_works tells if a header name is a valid token.
name_works :: proc(name: string) -> bool {
	if len(name) == 0 {
		return false
	}
	for ch in transmute([]u8)name {
		if !header_token_char(ch) {
			return false
		}
	}
	return true
}

// value_works tells if a header value has no control bytes except tab.
value_works :: proc(value: string) -> bool {
	for ch in transmute([]u8)value {
		if ch == 9 || (ch >= 32 && ch <= 126) || ch >= 128 {
			continue
		}
		return false
	}
	return true
}

// is_websocket tells if the client asked to upgrade to WebSocket.
is_websocket :: proc(r: ^Request) -> bool {
	for h in r.req_headers {
		if eq_ci_ascii(h.name, "Upgrade") && value_has_token(h.value, "websocket") {
			return true
		}
	}
	return false
}

// prefix_valid checks a strip or add prefix that is put in front of a path.
prefix_valid :: proc(prefix: string) -> bool {
	if len(prefix) == 0 {
		return true
	}
	if prefix[0] != '/' {
		return false
	}
	for ch in transmute([]u8)prefix {
		if ch < 0x21 || ch == 0x7f || ch == '?' || ch == '#' {
			return false
		}
	}
	it := raw_segments(prefix)
	for seg in segments_next(&it) {
		if seg == "." || seg == ".." {
			return false
		}
	}
	return true
}

// raw_segments walks slash-separated segments of a text without allocating.
raw_segments :: proc(text: string) -> (it: Segments) {
	it.text = text
	return
}

// Segments walks the segments of a path.
Segments :: struct {
	text: string,
	pos:  int,
}

// segments_next returns the next segment, or false at the end.
segments_next :: proc(it: ^Segments) -> (string, bool) {
	if it.pos >= len(it.text) {
		return "", false
	}
	start := it.pos
	for it.pos < len(it.text) && it.text[it.pos] != '/' {
		it.pos += 1
	}
	seg := it.text[start:it.pos]
	if it.pos < len(it.text) {
		it.pos += 1
	}
	return seg, true
}

// prefix_depth counts the segments in an add prefix.
prefix_depth :: proc(prefix: string) -> int {
	depth := 0
	it := raw_segments(prefix)
	for seg in segments_next(&it) {
		if len(seg) > 0 {
			depth += 1
		}
	}
	return depth
}

// prefix_matches tells if path has prefix at a segment boundary.
prefix_matches :: proc(d: ^Data, path: string) -> bool {
	prefix := d.strip_prefix
	plen := d.strip_len
	if plen == 0 {
		return true
	}
	if len(path) < plen || path[:plen] != prefix {
		return false
	}
	if len(path) == plen || d.strip_ends_slash {
		return true
	}
	return path[plen] == '/'
}

// depth_segment applies one decoded segment to a path depth, refusing to leave base.
depth_segment :: proc(depth, seg_len, dots: int, non_dot: bool, base: int) -> (int, bool) {
	if seg_len == 0 {
		return depth, true
	}
	if !non_dot && dots == 1 {
		return depth, true
	}
	if !non_dot && dots == 2 {
		if depth <= base {
			return depth, false
		}
		return depth - 1, true
	}
	return depth + 1, true
}

// path_depth_ok checks the decoded path segments stay within the add prefix root.
path_depth_ok :: proc(path_part: string, base: int) -> bool {
	if path_part == "*" {
		return true
	}
	if len(path_part) == 0 || path_part[0] != '/' {
		return false
	}
	// Plain paths need no decoding and hold no dot segment: the depth only grows.
	plain := true
	for i in 0 ..< len(path_part) {
		ch := path_part[i]
		if ch < 0x21 || ch == 0x7f || ch == '%' || ch == '\\' || ch == '.' {
			plain = false
			break
		}
	}
	if plain {
		return true
	}
	depth, seg_len, dots := 0, 0, 0
	non_dot := false
	i := 0
	for i < len(path_part) {
		ch := path_part[i]
		if ch < 0x21 || ch == 0x7f {
			return false
		}
		decoded := ch
		if ch == '%' && i + 2 < len(path_part) {
			hi, ok_hi := hex_nibble(path_part[i + 1])
			lo, ok_lo := hex_nibble(path_part[i + 2])
			if ok_hi && ok_lo {
				decoded = u8(hi) << 4 | lo
				i += 3
			} else {
				i += 1
			}
		} else {
			i += 1
		}
		if decoded == '/' || decoded == '\\' {
			ok: bool
			depth, ok = depth_segment(depth, seg_len, dots, non_dot, base)
			if !ok {
				return false
			}
			seg_len, dots, non_dot = 0, 0, false
			continue
		}
		if decoded == 0 || decoded < 0x20 || decoded == 0x7f {
			return false
		}
		if decoded == '.' && dots == seg_len {
			dots += 1
		} else {
			non_dot = true
		}
		seg_len += 1
	}
	_, ok := depth_segment(depth, seg_len, dots, non_dot, base)
	return ok
}

// target_path_ok checks a full target path (with optional query) from the client or callback.
target_path_ok :: proc(full: string, base: int) -> bool {
	if len(full) == 0 {
		return false
	}
	path_part := full
	for i in 0 ..< len(full) {
		if full[i] == '?' {
			path_part = full[:i]
			break
		}
	}
	return path_depth_ok(path_part, base)
}

// map_target maps the path and appends the query in one allocation when needed.
map_target :: proc(
	d: ^Data,
	raw: string,
	query: string,
	arena: mem.Allocator,
) -> (mapped: string, err: Build_Error) {
	if raw == "*" {
		return "*", .None
	}
	path := raw
	if d.strip_len > 0 && prefix_matches(d, path) {
		path = path[d.strip_len:]
	}
	rest := path
	if len(rest) == 0 {
		rest = "/"
	}
	if d.add_ends_slash && rest[0] == '/' {
		rest = rest[1:]
	}
	leading := d.add_len == 0 && rest[0] != '/'
	path_len := d.add_len + len(rest)
	if leading {
		path_len += 1
	}
	has_query := len(query) > 0
	if d.add_len == 0 && !leading && !has_query && rest == path {
		if !target_path_ok(path, d.add_depth) {
			return "", .Bad_Request
		}
		return path, .None
	}
	total := path_len
	if has_query {
		total += 1 + len(query)
	}
	out, aerr := make([]u8, total, arena)
	if aerr != nil {
		return "", .Memory
	}
	off := 0
	if d.add_len > 0 {
		off += copy(out[off:], d.add_prefix)
	} else if leading {
		out[off] = '/'
		off += 1
	}
	off += copy(out[off:], rest)
	if !target_path_ok(string(out[:off]), d.add_depth) {
		return "", .Bad_Request
	}
	if has_query {
		out[off] = '?'
		off += 1
		off += copy(out[off:], query)
	}
	return string(out[:off]), .None
}
