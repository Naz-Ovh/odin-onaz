package http

import "core:mem"
import "base:runtime"
import "core:strings"
import "onaz:net/http/parse"

MAX_HEAD_BYTES :: parse.MAX_HEAD_BYTES
MAX_HEADERS :: parse.MAX_HEADERS

@(private)
head_string :: #force_inline proc "contextless" (bytes: []byte) -> string {
	// Views into the response's owned block; transmute is the zero-copy
	// slice-to-string view.
	return transmute(string)bytes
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
	return parse.parse_content_length(headers)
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

@(private)
copy_into_block :: proc(block: []byte, offset: ^int, text: string) -> string {
	n := len(text)
	if n == 0 {
		return ""
	}
	dst := block[offset^:offset^ + n]
	copy(dst, transmute([]byte)text)
	offset^ += n
	return head_string(dst)
}

@(private)
build_response :: proc(line: parse.Response_Line, parsed: []Header, count: int, allocator: runtime.Allocator) -> (resp: Response, err: Error) {
	headers := parsed[:count]
	declared, length_ok := parse.parse_content_length(headers)
	if !length_ok {
		return {}, Http_Error.Bad_Content_Length
	}
	var_content_range: Maybe(Content_Range)
	if value, has := parse.header_get(headers, "Content-Range"); has {
		parsed_range, range_ok := parse_content_range_value(value)
		if !range_ok {
			return {}, Http_Error.Bad_Content_Range
		}
		var_content_range = parsed_range
	}
	connection_close := headers_have_token(headers, "Connection", "close")
	connection_keepalive := headers_have_token(headers, "Connection", "keep-alive")
	keep_alive := !connection_close && (line.minor_version != 0 || connection_keepalive)
	resp.status = line.status
	resp.content_length = declared
	resp.chunked = headers_have_token(headers, "Transfer-Encoding", "chunked")
	resp.keep_alive = keep_alive
	resp.content_range = var_content_range
	resp.content_encoding = content_encoding_of(headers)
	if count == 0 && len(line.reason) == 0 {
		return resp, nil
	}
	total := len(line.reason)
	for i in 0 ..< count {
		total += len(headers[i].name) + len(headers[i].value)
	}
	header_bytes := count * size_of(Header)
	block, aerr := mem.alloc_bytes(header_bytes + total, align_of(Header), allocator)
	if aerr != nil {
		return {}, aerr
	}
	resp.owned_storage = block
	// block is aligned to align_of(Header) and holds at least header_bytes;
	// the header array lives at the start and strings in the tail.
	header_ptr := cast([^]Header)raw_data(block)
	out_headers := header_ptr[:count]
	offset := header_bytes
	resp.reason = copy_into_block(block, &offset, line.reason)
	for i in 0 ..< count {
		name := copy_into_block(block, &offset, headers[i].name)
		value := copy_into_block(block, &offset, headers[i].value)
		out_headers[i] = Header{name = name, value = value}
	}
	resp.headers = out_headers
	return resp, nil
}

@(private)
map_parse_error :: proc(line: parse.Response_Line, status: parse.Status) -> Error {
	switch status {
	case .Complete:
		return nil
	case .Incomplete:
		return Http_Error.Unexpected_Eof
	case .Invalid:
		if line.status == 0 {
			return Http_Error.Bad_Status_Line
		}
		return Http_Error.Bad_Header
	case .Too_Many_Headers:
		return Http_Error.Too_Many_Headers
	case .Too_Large:
		return Http_Error.Head_Too_Large
	}
	return Http_Error.Bad_Header
}

@(private)
read_head_into_buffer :: proc(conn: ^Conn, last_len: ^int) -> Error {
	// Fill the connection's own receive buffer; returns nil when bytes are
	// available, Closed/Unexpected_Eof on eof and any transport error.
	if conn.rpos < conn.rend {
		return nil
	}
	conn.rpos = 0
	conn.rend = 0
	n, eof, rerr := recv_into(conn, conn.rbuf[:])
	if rerr != nil {
		return rerr
	}
	if eof {
		return Http_Error.Closed
	}
	conn.rend = n
	last_len^ = 0
	return nil
}

@(private)
grow_head_buffer :: proc(conn: ^Conn, scratch: ^[dynamic]byte, use_scratch: ^bool) -> Error {
	if !use_scratch^ {
		raw := conn.rbuf[conn.rpos:conn.rend]
		if len(raw) < len(conn.rbuf) {
			if conn.rpos > 0 {
				copy(conn.rbuf[:len(raw)], conn.rbuf[conn.rpos:conn.rend])
				conn.rpos = 0
				conn.rend = len(raw)
			}
			n, eof, rerr := recv_into(conn, conn.rbuf[conn.rend:])
			if rerr != nil {
				return rerr
			}
			if eof {
				return Http_Error.Unexpected_Eof
			}
			conn.rend += n
			return nil
		}
		use_scratch^ = true
		clear(scratch)
		if aerr := append_scratch(scratch, raw); aerr != nil {
			return aerr
		}
		conn.rpos = 0
		conn.rend = 0
	}
	old_len := len(scratch^)
	want := min(len(conn.rbuf), MAX_HEAD_BYTES - old_len)
	if want <= 0 {
		return Http_Error.Head_Too_Large
	}
	if rerr := resize(scratch, old_len + want); rerr != nil {
		return rerr
	}
	n, eof, rerr := recv_into(conn, scratch^[old_len:old_len + want])
	if rerr != nil {
		_ = resize(scratch, old_len)
		return rerr
	}
	if eof {
		return Http_Error.Unexpected_Eof
	}
	if terr := resize(scratch, old_len + n); terr != nil {
		return terr
	}
	return nil
}

@(private)
append_scratch :: proc(scratch: ^[dynamic]byte, data: []byte) -> runtime.Allocator_Error {
	old := len(scratch^)
	if rerr := resize(scratch, old + len(data)); rerr != nil {
		return rerr
	}
	copy(scratch^[old:], data)
	return nil
}

@(private)
flush_scratch_leftover :: proc(conn: ^Conn, scratch: []byte, consumed: int) -> bool {
	left := scratch[consumed:]
	if len(left) > len(conn.rbuf) {
		return false
	}
	if len(left) > 0 {
		copy(conn.rbuf[:len(left)], left)
	}
	conn.rpos = 0
	conn.rend = len(left)
	return true
}

read_head_once :: proc(conn: ^Conn, allocator: runtime.Allocator) -> (resp: Response, err: Error) {
	parsed_headers: [MAX_HEADERS]Header
	line: parse.Response_Line
	last_len := 0
	scratch: [dynamic]byte
	defer runtime.delete(scratch)
	use_scratch := false
	for {
		if !use_scratch && conn.rpos >= conn.rend {
			if rerr := read_head_into_buffer(conn, &last_len); rerr != nil {
				return {}, rerr
			}
		}
		raw: []byte
		if use_scratch {
			raw = scratch[:]
		} else {
			raw = conn.rbuf[conn.rpos:conn.rend]
		}
		consumed, st := parse.parse_response(raw, &line, parsed_headers[:], last_len, MAX_HEAD_BYTES)
		if st == .Complete {
			if use_scratch {
				if !flush_scratch_leftover(conn, scratch[:], consumed) {
					return {}, Http_Error.Head_Too_Large
				}
			} else {
				conn.rpos += consumed
			}
			return build_response(line, parsed_headers[:], line.header_count, allocator)
		}
		if st != .Incomplete {
			return {}, map_parse_error(line, st)
		}
		last_len = len(raw)
		if len(raw) >= MAX_HEAD_BYTES {
			return {}, Http_Error.Head_Too_Large
		}
		if !use_scratch && len(raw) == 0 {
			return {}, Http_Error.Closed
		}
		if gerr := grow_head_buffer(conn, &scratch, &use_scratch); gerr != nil {
			return {}, gerr
		}
	}
}

// read_head parses one response head (skipping 1xx interims except 101)
// and sets up body framing from the request method given to send. The
// Response owns one storage block allocated with allocator; free it with
// free_response.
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
