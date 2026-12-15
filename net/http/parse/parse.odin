package parse

// Pure, zero-allocation HTTP/1.x head parser (RFC 9112 rules).
// Every returned string slices into the input buffer and is valid only
// while that buffer lives. No I/O, no allocator, no globals mutated.

MAX_HEAD_BYTES :: 256 * 1024
MAX_HEADERS :: 128

Status :: enum {
	Complete,
	Incomplete,
	Invalid,
	Too_Many_Headers,
	Too_Large,
}

Header :: struct {
	name:  string,
	value: string,
}

Request_Line :: struct {
	method:        string,
	target:        string,
	minor_version: int,
	header_count:  int,
}

Response_Line :: struct {
	status:        u16,
	reason:        string,
	minor_version: int,
	header_count:  int,
}

@(private)
as_string :: #force_inline proc "contextless" (bytes: []byte) -> string {
	// The parser only creates string views into the caller's immutable
	// input buffer; transmute is the zero-copy slice-to-string view.
	return transmute(string)bytes
}

@(private)
is_complete :: #force_inline proc "contextless" (buf: []byte, start: int) -> Status {
	i := start
	n := len(buf)
	found := 0
	for i < n {
		c := buf[i]
		if c == '\r' {
			i += 1
			if i >= n {
				return .Incomplete
			}
			if buf[i] != '\n' {
				return .Invalid
			}
			i += 1
			found += 1
		} else if c == '\n' {
			i += 1
			found += 1
		} else {
			i += 1
			found = 0
			continue
		}
		if found == 2 {
			return .Complete
		}
	}
	return .Incomplete
}

@(private)
quick_check :: #force_inline proc "contextless" (work: []byte, full_len, max_head, last_len: int) -> (ok: bool, status: Status) {
	if last_len <= 0 {
		return true, .Complete
	}
	start := last_len - 3
	if start < 0 {
		start = 0
	}
	if start > len(work) {
		start = len(work)
	}
	q := is_complete(work, start)
	if q == .Complete {
		return true, .Complete
	}
	if q == .Invalid {
		return false, .Invalid
	}
	if full_len >= max_head {
		return false, .Too_Large
	}
	return false, .Incomplete
}

@(private)
limit_head :: #force_inline proc "contextless" (buf: []byte, max_head: int) -> (work: []byte, cap: int) {
	cap = max_head
	if cap <= 0 {
		cap = MAX_HEAD_BYTES
	}
	work = buf
	if len(work) > cap {
		work = work[:cap]
	}
	return work, cap
}

@(private)
finish_status :: #force_inline proc "contextless" (status: Status, full_len, max_head: int) -> Status {
	if status == .Incomplete && full_len >= max_head {
		return .Too_Large
	}
	return status
}

// headers_count returns the number of filled entries in headers (parse_headers
// zeroes the first unused entry when room remains; parse_request and
// parse_response report the count in out.header_count instead).
headers_count :: proc "contextless" (headers: []Header) -> int {
	for header, i in headers {
		if len(header.name) == 0 {
			return i
		}
	}
	return len(headers)
}

@(private)
parse_version :: #force_inline proc "contextless" (work: []byte, pos: int) -> (minor: int, next: int, status: Status) {
	if len(work) - pos < 9 {
		return -1, pos, .Incomplete
	}
	if work[pos] != 'H' || work[pos + 1] != 'T' || work[pos + 2] != 'T' || work[pos + 3] != 'P' || work[pos + 4] != '/' || work[pos + 5] != '1' || work[pos + 6] != '.' {
		return -1, pos, .Invalid
	}
	d := work[pos + 7]
	if d < '0' || d > '9' {
		return -1, pos, .Invalid
	}
	return int(d - '0'), pos + 8, .Complete
}

@(private)
skip_spaces :: #force_inline proc "contextless" (work: []byte, pos: int) -> (next: int, status: Status) {
	next = pos
	for {
		next += 1
		if next >= len(work) {
			return next, .Incomplete
		}
		if work[next] != ' ' {
			return next, .Complete
		}
	}
}

@(private)
parse_headers_at :: proc "contextless" (work: []byte, start: int, headers: []Header) -> (end: int, count: int, status: Status) {
	pos := start
	n := len(work)
	for {
		if pos >= n {
			return pos, count, .Incomplete
		}
		c := work[pos]
		if c == '\r' {
			if pos + 1 >= n {
				return pos, count, .Incomplete
			}
			if work[pos + 1] != '\n' {
				return pos, count, .Invalid
			}
			return pos + 2, count, .Complete
		}
		if c == '\n' {
			return pos + 1, count, .Complete
		}
		if c == ' ' || c == '\t' {
			return pos, count, .Invalid
		}
		if count >= len(headers) {
			return pos, count, .Too_Many_Headers
		}
		name_start := pos
		name_end := scan_token(work, pos)
		if name_end >= n {
			return pos, count, .Incomplete
		}
		if name_end == name_start || work[name_end] != ':' {
			return pos, count, .Invalid
		}
		pos = name_end + 1
		for pos < n && (work[pos] == ' ' || work[pos] == '\t') {
			pos += 1
		}
		if pos >= n {
			return pos, count, .Incomplete
		}
		value_start := pos
		value_end := scan_value_stop(work, pos)
		if value_end >= n {
			return value_end, count, .Incomplete
		}
		stop := work[value_end]
		if stop != '\r' && stop != '\n' {
			return value_end, count, .Invalid
		}
		trimmed_end := value_end
		for trimmed_end > value_start && (work[trimmed_end - 1] == ' ' || work[trimmed_end - 1] == '\t') {
			trimmed_end -= 1
		}
		line_end := value_end
		if stop == '\r' {
			if line_end + 1 >= n {
				return line_end, count, .Incomplete
			}
			if work[line_end + 1] != '\n' {
				return line_end, count, .Invalid
			}
			line_end += 2
		} else {
			line_end += 1
		}
		headers[count] = Header{
			name  = as_string(work[name_start:name_end]),
			value = as_string(work[value_start:trimmed_end]),
		}
		count += 1
		pos = line_end
	}
}

@(private)
scan_method :: #force_inline proc "contextless" (buf: []byte, start: int) -> int {
	i := start
	for i < len(buf) {
		if token_table[buf[i]] == 0 {
			return i
		}
		i += 1
	}
	return i
}

// parse_request parses one request head. headers is caller storage: its
// length is the maximum header count, the leading entries are filled and
// the first unused entry is zeroed when room remains. Slices into buf.
// consumed is the head length (request line + headers + blank line).
parse_request :: proc "contextless" (buf: []byte, out: ^Request_Line, headers: []Header, last_len := 0, max_head := MAX_HEAD_BYTES) -> (consumed: int, status: Status) {
	if out == nil {
		return 0, .Invalid
	}
	out^ = Request_Line{minor_version = -1}
	work, cap := limit_head(buf, max_head)
	if ok, qs := quick_check(work, len(buf), cap, last_len); !ok {
		return 0, qs
	}
	pos := 0
	n := len(work)
	if pos >= n {
		return 0, .Incomplete
	}
	if work[pos] == '\r' {
		if pos + 1 >= n {
			return 0, .Incomplete
		}
		if work[pos + 1] != '\n' {
			return 0, .Invalid
		}
		pos += 2
	} else if work[pos] == '\n' {
		pos += 1
	}
	if pos >= n {
		return 0, .Incomplete
	}
	method_start := pos
	method_end := scan_method(work, pos)
	if method_end >= n {
		return 0, .Incomplete
	}
	if method_end == method_start || work[method_end] != ' ' {
		return 0, .Invalid
	}
	out.method = as_string(work[method_start:method_end])
	pos, status = skip_spaces(work, method_end)
	if status != .Complete {
		return 0, finish_status(status, len(buf), cap)
	}
	target_start := pos
	target_end := scan_target_stop(work, pos)
	if target_end >= n {
		return 0, .Incomplete
	}
	if target_end == target_start || work[target_end] != ' ' {
		return 0, .Invalid
	}
	out.target = as_string(work[target_start:target_end])
	pos, status = skip_spaces(work, target_end)
	if status != .Complete {
		return 0, finish_status(status, len(buf), cap)
	}
	minor, next, vstatus := parse_version(work, pos)
	if vstatus != .Complete {
		return 0, finish_status(vstatus, len(buf), cap)
	}
	out.minor_version = minor
	pos = next
	if pos >= n {
		return 0, .Incomplete
	}
	if work[pos] == '\r' {
		pos += 1
		if pos >= n {
			return 0, .Incomplete
		}
		if work[pos] != '\n' {
			return 0, .Invalid
		}
		pos += 1
	} else if work[pos] == '\n' {
		pos += 1
	} else {
		return 0, .Invalid
	}
	end, hcount, hstatus := parse_headers_at(work, pos, headers)
	out.header_count = hcount
	return end, finish_status(hstatus, len(buf), cap)
}

@(private)
parse_response_status_line :: #force_inline proc "contextless" (work: []byte, out: ^Response_Line) -> (pos: int, status: Status) {
	minor, next, vstatus := parse_version(work, 0)
	if vstatus != .Complete {
		return 0, vstatus
	}
	out.minor_version = minor
	pos = next
	if pos >= len(work) || work[pos] != ' ' {
		return 0, .Invalid
	}
	for {
		pos += 1
		if pos >= len(work) {
			return 0, .Incomplete
		}
		if work[pos] != ' ' {
			break
		}
	}
	if len(work) - pos < 4 {
		return 0, .Incomplete
	}
	d0 := work[pos]
	if d0 < '1' || d0 > '5' {
		return 0, .Invalid
	}
	d1 := work[pos + 1]
	if d1 < '0' || d1 > '9' {
		return 0, .Invalid
	}
	d2 := work[pos + 2]
	if d2 < '0' || d2 > '9' {
		return 0, .Invalid
	}
	out.status = u16(d0 - '0') * 100 + u16(d1 - '0') * 10 + u16(d2 - '0')
	pos += 3
	msg_start := pos
	msg_end := scan_value_stop(work, msg_start)
	if msg_end >= len(work) {
		return 0, .Incomplete
	}
	stop := work[msg_end]
	if stop != '\r' && stop != '\n' {
		return 0, .Invalid
	}
	if msg_end > msg_start && work[msg_start] != ' ' {
		return 0, .Invalid
	}
	rstart := msg_start
	for rstart < msg_end && (work[rstart] == ' ' || work[rstart] == '\t') {
		rstart += 1
	}
	rend := msg_end
	for rend > rstart && (work[rend - 1] == ' ' || work[rend - 1] == '\t') {
		rend -= 1
	}
	if stop == '\r' {
		if msg_end + 1 >= len(work) {
			return 0, .Incomplete
		}
		if work[msg_end + 1] != '\n' {
			return 0, .Invalid
		}
		out.reason = as_string(work[rstart:rend])
		return msg_end + 2, .Complete
	}
	out.reason = as_string(work[rstart:rend])
	return msg_end + 1, .Complete
}

// parse_response parses one response head. headers is caller storage as
// in parse_request. Slices into buf; consumed includes the blank line.
parse_response :: proc "contextless" (buf: []byte, out: ^Response_Line, headers: []Header, last_len := 0, max_head := MAX_HEAD_BYTES) -> (consumed: int, status: Status) {
	if out == nil {
		return 0, .Invalid
	}
	out^ = Response_Line{minor_version = -1}
	work, cap := limit_head(buf, max_head)
	if ok, qs := quick_check(work, len(buf), cap, last_len); !ok {
		return 0, qs
	}
	pos, linestatus := parse_response_status_line(work, out)
	if linestatus != .Complete {
		if linestatus == .Invalid {
			out.status = 0
		}
		return 0, finish_status(linestatus, len(buf), cap)
	}
	end, hcount, hstatus := parse_headers_at(work, pos, headers)
	out.header_count = hcount
	return end, finish_status(hstatus, len(buf), cap)
}

// parse_headers parses a block of header lines (starting at the first
// header name) ending with a blank line. headers is caller storage as in
// parse_request.
parse_headers :: proc "contextless" (buf: []byte, headers: []Header, last_len := 0, max_head := MAX_HEAD_BYTES) -> (consumed: int, status: Status) {
	work, cap := limit_head(buf, max_head)
	if ok, qs := quick_check(work, len(buf), cap, last_len); !ok {
		if len(headers) > 0 {
			headers[0] = {}
		}
		return 0, qs
	}
	end, hcount, hstatus := parse_headers_at(work, 0, headers)
	if len(headers) > 0 && hcount < len(headers) {
		headers[hcount] = {}
	}
	return end, finish_status(hstatus, len(buf), cap)
}

// header_get returns the first header value matching name
// case-insensitively.
header_get :: proc "contextless" (headers: []Header, name: string) -> (value: string, ok: bool) {
	for header in headers {
		if len(header.name) != len(name) {
			continue
		}
		match := true
		for i in 0 ..< len(name) {
			a := header.name[i]
			b := name[i]
			if a >= 'A' && a <= 'Z' {
				a += 'a' - 'A'
			}
			if b >= 'A' && b <= 'Z' {
				b += 'a' - 'A'
			}
			if a != b {
				match = false
				break
			}
		}
		if match {
			return header.value, true
		}
	}
	return "", false
}

// parse_u64_decimal parses a strict unsigned decimal: digits only, no
// sign, no whitespace, overflow-checked.
parse_u64_decimal :: proc "contextless" (s: string) -> (value: u64, ok: bool) {
	if len(s) == 0 {
		return 0, false
	}
	for i in 0 ..< len(s) {
		c := s[i]
		if c < '0' || c > '9' {
			return 0, false
		}
		digit := u64(c - '0')
		if value > (max(u64) - digit) / 10 {
			return 0, false
		}
		value = value * 10 + digit
	}
	return value, true
}

// parse_content_length folds every Content-Length header into one
// length. Conflicting duplicates, empty values and overflow are invalid.
parse_content_length :: proc "contextless" (headers: []Header) -> (length: Maybe(u64), ok: bool) {
	for header in headers {
		if len(header.name) != 14 {
			continue
		}
		name_match := true
		target := "Content-Length"
		for i in 0 ..< 14 {
			a := header.name[i]
			b := target[i]
			if a >= 'A' && a <= 'Z' {
				a += 'a' - 'A'
			}
			if b >= 'A' && b <= 'Z' {
				b += 'a' - 'A'
			}
			if a != b {
				name_match = false
				break
			}
		}
		if !name_match {
			continue
		}
		value, parsed := parse_u64_decimal(header.value)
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
