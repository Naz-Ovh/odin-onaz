package parse

import "base:intrinsics"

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
		j := scan_newline_stop(buf, i)
		if j >= n {
			return .Incomplete
		}
		if j > i {
			found = 0
		}
		i = j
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
		} else {
			i += 1
			found += 1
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
VERSION_MAGIC :: u64('H') | (u64('T') << 8) | (u64('T') << 16) | (u64('P') << 24) | (u64('/') << 32) | (u64('1') << 40) | (u64('.') << 48)
@(private)
VERSION_MASK :: u64(0x00FF_FFFF_FFFF_FFFF)

@(private)
GET_SPACE :: u32('G') | (u32('E') << 8) | (u32('T') << 16) | (u32(' ') << 24)
@(private)
PUT_SPACE :: u32('P') | (u32('U') << 8) | (u32('T') << 16) | (u32(' ') << 24)
@(private)
MASK5 :: u64(0x00_0000_00FF_FFFF_FFFF)
@(private)
MASK6 :: u64(0x00_0000_FFFF_FFFF_FFFF)
@(private)
MASK7 :: u64(0x00_00FF_FFFF_FFFF_FFFF)
@(private)
POST_SPACE :: u64('P') | (u64('O') << 8) | (u64('S') << 16) | (u64('T') << 24) | (u64(' ') << 32)
@(private)
HEAD_SPACE :: u64('H') | (u64('E') << 8) | (u64('A') << 16) | (u64('D') << 24) | (u64(' ') << 32)
@(private)
PATCH_SPACE :: u64('P') | (u64('A') << 8) | (u64('T') << 16) | (u64('C') << 24) | (u64('H') << 32) | (u64(' ') << 40)
@(private)
DELETE_SPACE :: u64('D') | (u64('E') << 8) | (u64('L') << 16) | (u64('E') << 24) | (u64('T') << 32) | (u64('E') << 40) | (u64(' ') << 48)
@(private)
OPTIONS_SPACE :: u64('O') | (u64('P') << 8) | (u64('T') << 16) | (u64('I') << 24) | (u64('O') << 32) | (u64('N') << 40) | (u64('S') << 48) | (u64(' ') << 56)

@(private)
// Bounds: len(work)-pos >= 9 is checked before the 8-byte unaligned load
// and the direct byte reads; pos is non-negative from the caller.
parse_version :: #force_inline proc "contextless" (work: []byte, pos: int) -> (minor: int, next: int, status: Status) #no_bounds_check {
	if len(work) - pos < 9 {
		return -1, pos, .Incomplete
	}
	when ODIN_ENDIAN == .Little {
		// len(work) - pos >= 9 proves the 8-byte unaligned load is in bounds.
		word := intrinsics.unaligned_load((^u64)(uintptr(raw_data(work)) + uintptr(pos)))
		if word & VERSION_MASK != VERSION_MAGIC {
			return -1, pos, .Invalid
		}
		d := byte(word >> 56)
		if d < '0' || d > '9' {
			return -1, pos, .Invalid
		}
		return int(d - '0'), pos + 8, .Complete
	} else {
		if work[pos] != 'H' || work[pos + 1] != 'T' || work[pos + 2] != 'T' || work[pos + 3] != 'P' || work[pos + 4] != '/' || work[pos + 5] != '1' || work[pos + 6] != '.' {
			return -1, pos, .Invalid
		}
		d := work[pos + 7]
		if d < '0' || d > '9' {
			return -1, pos, .Invalid
		}
		return int(d - '0'), pos + 8, .Complete
	}
}

@(private)
// Bounds: next is checked against len(work) before indexing work[next].
skip_spaces :: #force_inline proc "contextless" (work: []byte, pos: int) -> (next: int, status: Status) #no_bounds_check {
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
// Bounds: every work[...] read is guarded by pos/n checks and every
// headers[count] store by count < len(headers). Returned slices lie in work.
parse_headers_at :: #force_inline proc "contextless" (work: []byte, start: int, headers: []Header) -> (end: int, count: int, status: Status) #no_bounds_check {
	pos := start
	n := len(work)
	for {
		if pos >= n {
			return pos, count, .Incomplete
		}
		c := work[pos]
		if c <= 0x20 {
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
		} else if stop == '\n' {
			line_end += 1
		} else {
			return value_end, count, .Invalid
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
// Bounds: the loop tests i < len(buf) before each token_table lookup.
scan_method :: #force_inline proc "contextless" (buf: []byte, start: int) -> int #no_bounds_check {
	i := start
	for i < len(buf) {
		if token_table[buf[i]] == 0 {
			return i
		}
		i += 1
	}
	return i
}

@(private)
// Bounds: the 8-byte load runs only when len(work)-start >= 8; fallback
// scan_method performs its own bounds check.
scan_method_fast :: #force_inline proc "contextless" (work: []byte, start: int) -> int #no_bounds_check {
	when ODIN_ENDIAN == .Little {
		if len(work) - start >= 8 {
			w := intrinsics.unaligned_load((^u64)(uintptr(raw_data(work)) + uintptr(start)))
			if u32(w) == GET_SPACE {
				return start + 3
			}
			if u32(w) == PUT_SPACE {
				return start + 3
			}
			if w & MASK5 == POST_SPACE || w & MASK5 == HEAD_SPACE {
				return start + 4
			}
			if w & MASK6 == PATCH_SPACE {
				return start + 5
			}
			if w & MASK7 == DELETE_SPACE {
				return start + 6
			}
			if w == OPTIONS_SPACE {
				return start + 7
			}
		}
	}
	return scan_method(work, start)
}

// parse_request parses one request head. headers is caller storage: its
// length is the maximum header count, the leading entries are filled and
// the first unused entry is zeroed when room remains. Slices into buf.
// consumed is the head length (request line + headers + blank line).
// Bounds: out is nil-checked, work is capped to its length, and every
// work[pos] access below is preceded by a pos >= n check.
parse_request :: proc "contextless" (buf: []byte, out: ^Request_Line, headers: []Header, last_len := 0, max_head := MAX_HEAD_BYTES) -> (consumed: int, status: Status) #no_bounds_check {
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
	method_end := scan_method_fast(work, pos)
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
// Bounds: every work[...] read is preceded by a pos/n check; reason slices
// into work between rstart and rend with rstart <= rend <= n.
parse_response_status_line :: #force_inline proc "contextless" (work: []byte, out: ^Response_Line) -> (pos: int, status: Status) #no_bounds_check {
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
	w := intrinsics.unaligned_load((^u32)(uintptr(raw_data(work)) + uintptr(pos)))
	d0 := byte(w)
	d1 := byte(w >> 8)
	d2 := byte(w >> 16)
	if d0 < '1' || d0 > '5' || d1 < '0' || d1 > '9' || d2 < '0' || d2 > '9' {
		return 0, .Invalid
	}
	out.status = u16(d0 - '0') * 100 + u16(d1 - '0') * 10 + u16(d2 - '0')
	pos += 3
	n := len(work)
	if pos >= n {
		return 0, .Incomplete
	}
	rstart := pos
	stop: byte
	if work[pos] == '\r' || work[pos] == '\n' {
		stop = work[pos]
	} else {
		if work[pos] != ' ' {
			return 0, .Invalid
		}
		rstart = pos + 1
		for rstart < n && (work[rstart] == ' ' || work[rstart] == '\t') {
			rstart += 1
		}
		if rstart >= n {
			return 0, .Incomplete
		}
		msg_end := rstart
		limit := rstart + 8
		if limit > n {
			limit = n
		}
		for msg_end < limit {
			c := work[msg_end]
			if u32(c) - 0x20 < 0x5F {
				msg_end += 1
				continue
			}
			if c == 0x09 || c >= 0x80 {
				msg_end += 1
				continue
			}
			break
		}
		if msg_end == limit && msg_end < n {
			msg_end = scan_value_stop(work, msg_end)
		}
		if msg_end >= n {
			return 0, .Incomplete
		}
		stop = work[msg_end]
		if stop != '\r' && stop != '\n' {
			return 0, .Invalid
		}
		rend := msg_end
		for rend > rstart && (work[rend - 1] == ' ' || work[rend - 1] == '\t') {
			rend -= 1
		}
		if stop == '\r' {
			if msg_end + 1 >= n {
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
	pos = rstart
	if stop == '\r' {
		if pos + 1 >= n {
			return 0, .Incomplete
		}
		if work[pos + 1] != '\n' {
			return 0, .Invalid
		}
		out.reason = as_string(work[rstart:rstart])
		return pos + 2, .Complete
	}
	out.reason = as_string(work[rstart:rstart])
	return pos + 1, .Complete
}

// parse_response parses one response head. headers is caller storage as
// in parse_request. Slices into buf; consumed includes the blank line.
// Bounds: out is nil-checked, work is capped to its length, and the status
// line/header parsers guard every access; returned strings slice work.
parse_response :: proc "contextless" (buf: []byte, out: ^Response_Line, headers: []Header, last_len := 0, max_head := MAX_HEAD_BYTES) -> (consumed: int, status: Status) #no_bounds_check {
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
// Bounds: limit_head caps work to len(buf); headers[0] and headers[hcount]
// are only written when len(headers) > 0 and hcount < len(headers).
parse_headers :: proc "contextless" (buf: []byte, headers: []Header, last_len := 0, max_head := MAX_HEAD_BYTES) -> (consumed: int, status: Status) #no_bounds_check {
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
