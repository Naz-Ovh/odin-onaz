package http

import "base:runtime"
import "core:strings"

MAX_HEAD_BYTES :: 256 * 1024
MAX_HEADERS :: 128

read_raw_head :: proc(conn: ^Conn, raw: ^[dynamic]byte, allocator: runtime.Allocator) -> Error {
	line_len := 0
	prev: byte = 0
	started := false
	for {
		b, eof, err := read_byte(conn)
		if err != nil {
			return err
		}
		if eof {
			if len(raw^) == 0 {
				return Http_Error.Closed
			}
			return Http_Error.Unexpected_Eof
		}
		append(raw, b)
		if len(raw^) > MAX_HEAD_BYTES {
			return Http_Error.Head_Too_Large
		}
		if b == '\n' {
			empty_line := line_len == 0 || (line_len == 1 && prev == '\r')
			if empty_line {
				if !started {
					clear(&raw^)
					line_len = 0
					prev = 0
					continue
				}
				return nil
			}
			started = true
			line_len = 0
			prev = 0
			continue
		}
		line_len += 1
		prev = b
	}
}

next_line :: proc(raw: []byte, pos: ^int) -> (line: string, has: bool) {
	if pos^ >= len(raw) {
		return "", false
	}
	start := pos^
	rel := strings.index_byte(string(raw[start:]), '\n')
	line_end := len(raw)
	if rel >= 0 {
		line_end = start + rel
		pos^ = line_end + 1
	} else {
		pos^ = len(raw)
	}
	line_bytes := raw[start:line_end]
	if len(line_bytes) > 0 && line_bytes[len(line_bytes) - 1] == '\r' {
		line_bytes = line_bytes[:len(line_bytes) - 1]
	}
	return string(line_bytes), true
}

skip_ows_at :: proc "contextless" (s: string, i: int) -> int {
	j := i
	for j < len(s) && (s[j] == ' ' || s[j] == '\t') {
		j += 1
	}
	return j
}

parse_status_line :: proc(line: string) -> (status: u16, reason: string, http10: bool, ok: bool) {
	i := skip_ows_at(line, 0)
	j := i
	for j < len(line) && line[j] != ' ' && line[j] != '\t' {
		j += 1
	}
	version := line[i:j]
	if !has_prefix_ignore_case(version, "HTTP/") {
		return 0, "", false, false
	}
	http10 = eq_ignore_case(version, "HTTP/1.0")
	i = skip_ows_at(line, j)
	code_start := i
	for i < len(line) && line[i] >= '0' && line[i] <= '9' {
		i += 1
	}
	code, code_ok := parse_u64_decimal(line[code_start:i])
	if !code_ok || code < 100 || code > 999 {
		return 0, "", false, false
	}
	status = u16(code)
	reason_start := skip_ows_at(line, i)
	reason = trim_ows(line[reason_start:])
	return status, reason, http10, true
}

destroy_dynamic_headers :: proc(headers: [dynamic]Header, allocator: runtime.Allocator) {
	for header in headers {
		if len(header.name) > 0 {
			delete(header.name, allocator)
		}
		if len(header.value) > 0 {
			delete(header.value, allocator)
		}
	}
	delete(headers)
}

parse_header_lines :: proc(raw: []byte, pos: ^int, allocator: runtime.Allocator) -> (headers: [dynamic]Header, err: Error) {
	headers = make([dynamic]Header, 0, allocator)
	defer if err != nil {
		destroy_dynamic_headers(headers, allocator)
	}
	count := 0
	for {
		line, has := next_line(raw, pos)
		if !has || len(line) == 0 {
			break
		}
		if line[0] == ' ' || line[0] == '\t' {
			count += 1
			if count > MAX_HEADERS {
				err = Http_Error.Too_Many_Headers
				return headers, err
			}
			if len(headers) == 0 {
				err = Http_Error.Bad_Header
				return headers, err
			}
			idx := len(headers) - 1
			merged, merr := strings.concatenate([]string{headers[idx].value, " ", trim_ows(line)}, allocator)
			if merr != nil {
				err = merr
				return headers, err
			}
			if len(headers[idx].value) > 0 {
				delete(headers[idx].value, allocator)
			}
			headers[idx].value = merged
			continue
		}
		count += 1
		if count > MAX_HEADERS {
			err = Http_Error.Too_Many_Headers
			return headers, err
		}
		colon := strings.index_byte(line, ':')
		if colon < 0 {
			err = Http_Error.Bad_Header
			return headers, err
		}
		name := trim_ows(line[:colon])
		value := trim_ows(line[colon + 1:])
		candidate := Header{name = name, value = value}
		if len(name) == 0 || !header_field_valid(candidate) {
			err = Http_Error.Bad_Header
			return headers, err
		}
		name_clone, nerr := strings.clone(name, allocator)
		if nerr != nil {
			err = nerr
			return headers, err
		}
		value_clone, verr := strings.clone(value, allocator)
		if verr != nil {
			if len(name_clone) > 0 {
				delete(name_clone, allocator)
			}
			err = verr
			return headers, err
		}
		append(&headers, Header{name = name_clone, value = value_clone})
	}
	return headers, nil
}

value_has_token :: proc "contextless" (value, token: string) -> bool {
	start := 0
	for start <= len(value) {
		rel := strings.index_byte(value[start:], ',')
		seg_end := len(value)
		if rel >= 0 {
			seg_end = start + rel
		}
		segment := trim_ows(value[start:seg_end])
		if semi := strings.index_byte(segment, ';'); semi >= 0 {
			segment = trim_ows(segment[:semi])
		}
		if eq_ignore_case(segment, token) {
			return true
		}
		if rel < 0 {
			break
		}
		start = seg_end + 1
	}
	return false
}

// content_encoding_of folds every Content-Encoding header into the
// single encoding this package can decode. Stacked or unknown tokens
// are Unsupported, never silently half-decoded.
content_encoding_of :: proc(headers: []Header) -> Content_Encoding {
	result := Content_Encoding.Identity
	for header in headers {
		if !eq_ignore_case(header.name, "Content-Encoding") {
			continue
		}
		value := header.value
		start := 0
		for start <= len(value) {
			rel := strings.index_byte(value[start:], ',')
			seg_end := len(value)
			if rel >= 0 {
				seg_end = start + rel
			}
			segment := trim_ows(value[start:seg_end])
			if semi := strings.index_byte(segment, ';'); semi >= 0 {
				segment = trim_ows(segment[:semi])
			}
			if len(segment) > 0 && !eq_ignore_case(segment, "identity") {
				kind: Content_Encoding
				switch {
				case eq_ignore_case(segment, "gzip") || eq_ignore_case(segment, "x-gzip"):
					kind = .Gzip
				case eq_ignore_case(segment, "deflate"):
					kind = .Deflate
				case:
					return .Unsupported
				}
				if result != .Identity && result != kind {
					return .Unsupported
				}
				result = kind
			}
			if rel < 0 {
				break
			}
			start = seg_end + 1
		}
	}
	return result
}

headers_have_token :: proc(headers: []Header, name, token: string) -> bool {
	for header in headers {
		if eq_ignore_case(header.name, name) && value_has_token(header.value, token) {
			return true
		}
	}
	return false
}

derive_content_length :: proc(headers: []Header) -> (length: Maybe(u64), ok: bool) {
	for header in headers {
		if !eq_ignore_case(header.name, "Content-Length") {
			continue
		}
		value, parsed := parse_u64_decimal(trim_ows(header.value))
		if !parsed {
			return nil, false
		}
		if existing, has := length.(u64); has && existing != value {
			return nil, false
		}
		length = value
	}
	return length, true
}

parse_content_range_value :: proc(value: string) -> (range: Content_Range, ok: bool) {
	rest := trim_ows(value)
	if has_prefix_ignore_case(rest, "bytes") {
		rest = rest[5:]
		for len(rest) > 0 && (rest[0] == ' ' || rest[0] == '\t' || rest[0] == '=') {
			rest = rest[1:]
		}
	} else if len(rest) == 0 || !(rest[0] == '*' || (rest[0] >= '0' && rest[0] <= '9')) {
		return {}, false
	}
	slash := strings.index_byte(rest, '/')
	if slash < 0 || strings.index_byte(rest[slash + 1:], '/') >= 0 {
		return {}, false
	}
	span := trim_ows(rest[:slash])
	total_str := trim_ows(rest[slash + 1:])
	if span == "*" {
		range.start = nil
		range.end = nil
	} else {
		dash := strings.index_byte(span, '-')
		if dash < 0 || strings.index_byte(span[dash + 1:], '-') >= 0 {
			return {}, false
		}
		start, start_ok := parse_u64_decimal(trim_ows(span[:dash]))
		end, end_ok := parse_u64_decimal(trim_ows(span[dash + 1:]))
		if !start_ok || !end_ok || start > end {
			return {}, false
		}
		range.start = start
		range.end = end
	}
	if total_str != "*" {
		total, total_ok := parse_u64_decimal(total_str)
		if !total_ok {
			return {}, false
		}
		if end, has_end := range.end.(u64); has_end {
			if end == max(u64) || total <= end {
				return {}, false
			}
		}
		range.total = total
	}
	return range, true
}

set_framing :: proc(conn: ^Conn, resp: Response) {
	conn.chunk_left = 0
	conn.chunk_state = .Size
	conn.remaining = 0
	if conn.last_method == .HEAD || resp.status == 204 || resp.status == 304 || resp.status == 101 {
		conn.framing = .Length
		conn.remaining = 0
		conn.body_done = true
	} else if resp.chunked {
		conn.framing = .Chunked
		conn.body_done = false
	} else if content_length, has_length := resp.content_length.(u64); has_length {
		conn.framing = .Length
		conn.remaining = content_length
		conn.body_done = content_length == 0
	} else {
		conn.framing = .Until_Close
		conn.body_done = false
	}
	conn.reusable = resp.keep_alive && conn.framing != .Until_Close
	conn.decode_done = false
	if conn.want_decode && !conn.body_done {
		conn.decode_kind = content_encoding_of(resp.headers)
	} else {
		conn.decode_kind = .Identity
	}
}

read_head_once :: proc(conn: ^Conn, allocator: runtime.Allocator) -> (resp: Response, err: Error) {
	raw := make([dynamic]byte, 0, allocator)
	defer delete(raw)
	raw_err := read_raw_head(conn, &raw, allocator)
	if raw_err != nil {
		return {}, raw_err
	}
	pos := 0
	status_line, has_line := next_line(raw[:], &pos)
	if !has_line {
		return {}, Http_Error.Unexpected_Eof
	}
	status, reason, http10, status_ok := parse_status_line(status_line)
	if !status_ok {
		return {}, Http_Error.Bad_Status_Line
	}
	headers, herr := parse_header_lines(raw[:], &pos, allocator)
	if herr != nil {
		return {}, herr
	}
	declared, length_ok := derive_content_length(headers[:])
	if !length_ok {
		destroy_dynamic_headers(headers, allocator)
		return {}, Http_Error.Bad_Content_Length
	}
	chunked := headers_have_token(headers[:], "Transfer-Encoding", "chunked")
	connection_close := headers_have_token(headers[:], "Connection", "close")
	connection_keepalive := headers_have_token(headers[:], "Connection", "keep-alive")
	keep_alive := !connection_close && (!http10 || connection_keepalive)
	content_range: Maybe(Content_Range)
	for header in headers {
		if eq_ignore_case(header.name, "Content-Range") {
			parsed_range, range_ok := parse_content_range_value(header.value)
			if !range_ok {
				destroy_dynamic_headers(headers, allocator)
				return {}, Http_Error.Bad_Content_Range
			}
			content_range = parsed_range
			break
		}
	}
	reason_clone, rerr := strings.clone(reason, allocator)
	if rerr != nil {
		destroy_dynamic_headers(headers, allocator)
		return {}, rerr
	}
	resp.status = status
	resp.reason = reason_clone
	resp.headers = headers[:len(headers)]
	resp.content_length = declared
	resp.chunked = chunked
	resp.keep_alive = keep_alive
	resp.content_range = content_range
	resp.content_encoding = content_encoding_of(headers[:])
	return resp, nil
}

// read_head parses one response head (skipping 1xx interims except 101)
// and sets up body framing from the request method given to send. The
// Response is allocated with allocator; free it with free_response.
@(require_results)
read_head :: proc(conn: ^Conn, allocator := context.allocator) -> (resp: Response, err: Error) {
	if conn == nil || !conn.open || conn.broken {
		return {}, Http_Error.Closed
	}
	if !conn.body_done {
		conn.reusable = false
		return {}, Http_Error.Bad_State
	}
	for {
		current, cerr := read_head_once(conn, allocator)
		if cerr != nil {
			conn.reusable = false
			conn.broken = true
			return {}, cerr
		}
		if current.status >= 100 && current.status < 200 && current.status != 101 {
			free_response(current, allocator)
			continue
		}
		set_framing(conn, current)
		return current, nil
	}
}
