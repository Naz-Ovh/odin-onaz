package main

import "core:strings"

// MAX_HEADERS is how many response headers one answer may carry here.
MAX_HEADERS :: 32

Parse_Status :: enum {
	Ok,
	Need_More,
	Bad_Frame,
}

Header_Pair :: struct {
	name:  string,
	value: string,
}

// Response is one framed answer; its strings point into the caller buffer.
Response :: struct {
	status:            int,
	content_length:    int,
	content_type:      string,
	headers:           [MAX_HEADERS]Header_Pair,
	header_count:      int,
	chunked:           bool,
	connection_close:  bool,
	body:              string,
}

// eq_fold_ascii reports whether two header names match without regard to case.
@(private)
eq_fold_ascii :: proc(a, b: string) -> bool {
	return strings.equal_fold(a, b)
}

// contains_fold_ascii reports whether needle occurs in text without regard to case.
@(private)
contains_fold_ascii :: proc(text, needle: string) -> bool {
	if len(needle) == 0 {
		return true
	}
	if len(needle) > len(text) {
		return false
	}
	for i in 0 ..= len(text) - len(needle) {
		if strings.equal_fold(text[i:i + len(needle)], needle) {
			return true
		}
	}
	return false
}

// trim_ows cuts spaces and tabs from both ends of s.
@(private)
trim_ows :: proc(s: string) -> string {
	start := 0
	end := len(s)
	for start < end && (s[start] == ' ' || s[start] == '\t') {
		start += 1
	}
	for end > start && (s[end - 1] == ' ' || s[end - 1] == '\t') {
		end -= 1
	}
	return s[start:end]
}

// parse_head parses a status line and headers; used == 0 with .Ok means more bytes are needed.
parse_head :: proc(data: string, out: ^Response) -> (used: int, status: Parse_Status) {
	out^ = {}
	out.content_length = -1
	rest := data
	first := true
	for {
		eol := strings.index_byte(rest, '\n')
		if eol < 0 {
			return 0, .Ok
		}
		if eol == 0 || rest[eol - 1] != '\r' {
			return 0, .Bad_Frame
		}
		line := rest[:eol - 1]
		rest = rest[eol + 1:]
		if first {
			space := strings.index_byte(line, ' ')
			if space < 0 || space + 4 > len(line) || !strings.has_prefix(line, "HTTP/") {
				return 0, .Bad_Frame
			}
			code_text := line[space + 1:space + 4]
			code := 0
			for i in 0 ..< len(code_text) {
				digit := int(code_text[i]) - '0'
				if digit < 0 || digit > 9 {
					return 0, .Bad_Frame
				}
				code = code * 10 + digit
			}
			out.status = code
			first = false
			continue
		}
		if len(line) == 0 {
			break
		}
		colon := strings.index_byte(line, ':')
		if colon <= 0 {
			return 0, .Bad_Frame
		}
		name := trim_ows(line[:colon])
		value := trim_ows(line[colon + 1:])
		if out.header_count >= MAX_HEADERS {
			return 0, .Bad_Frame
		}
		out.headers[out.header_count] = Header_Pair{name = name, value = value}
		out.header_count += 1
		if eq_fold_ascii(name, "Content-Length") {
			if len(value) == 0 || len(value) > 9 {
				return 0, .Bad_Frame
			}
			length := 0
			for i in 0 ..< len(value) {
				digit := int(value[i]) - '0'
				if digit < 0 || digit > 9 {
					return 0, .Bad_Frame
				}
				length = length * 10 + digit
			}
			if out.content_length >= 0 && out.content_length != length {
				return 0, .Bad_Frame
			}
			out.content_length = length
		} else if eq_fold_ascii(name, "Content-Type") {
			out.content_type = value
		} else if eq_fold_ascii(name, "Transfer-Encoding") {
			if contains_fold_ascii(value, "chunked") {
				out.chunked = true
			}
		} else if eq_fold_ascii(name, "Connection") {
			if eq_fold_ascii(value, "close") {
				out.connection_close = true
			}
		}
	}
	return len(data) - len(rest), .Ok
}

// parse_response frames one complete answer with a Content-Length body.
parse_response :: proc(data: string, out: ^Response) -> (used: int, status: Parse_Status) {
	head, head_status := parse_head(data, out)
	if head_status != .Ok || head == 0 {
		return 0, head_status
	}
	if out.chunked || out.connection_close || out.content_length < 0 {
		return 0, .Bad_Frame
	}
	if len(data) - head < out.content_length {
		return 0, .Ok
	}
	out.body = data[head:head + out.content_length]
	return head + out.content_length, .Ok
}

// parse_ws_frame frames one unmasked server WebSocket frame in data.
parse_ws_frame :: proc(data: []u8) -> (used: int, opcode: u8, payload: []u8, status: Parse_Status) {
	if len(data) < 2 {
		return 0, 0, nil, .Ok
	}
	opcode = data[0] & 0x0f
	if data[1] & 0x80 != 0 {
		return 0, 0, nil, .Bad_Frame
	}
	length := int(data[1] & 0x7f)
	header := 2
	if length == 126 {
		if len(data) < 4 {
			return 0, 0, nil, .Ok
		}
		length = int(data[2]) << 8 | int(data[3])
		header = 4
	} else if length == 127 {
		return 0, 0, nil, .Bad_Frame
	}
	if len(data) < header + length {
		return 0, 0, nil, .Ok
	}
	return header + length, opcode, data[header:header + length], .Ok
}

// build_ws_frame writes one masked client text frame into dst and returns its length.
build_ws_frame :: proc(dst: []u8, payload: []u8, mask: [4]u8) -> int {
	n := 0
	dst[n] = 0x81
	n += 1
	if len(payload) < 126 {
		dst[n] = 0x80 | u8(len(payload))
		n += 1
	} else {
		dst[n] = 0x80 | 126
		dst[n + 1] = u8(len(payload) >> 8)
		dst[n + 2] = u8(len(payload) & 0xff)
		n += 3
	}
	m := mask
	copy(dst[n:], m[:])
	n += 4
	for i in 0 ..< len(payload) {
		dst[n + i] = payload[i] ~ mask[i % 4]
	}
	return n + len(payload)
}

// header_value returns the first value of a response header, or "".
header_value :: proc(r: ^Response, name: string) -> string {
	for i in 0 ..< r.header_count {
		if eq_fold_ascii(r.headers[i].name, name) {
			return r.headers[i].value
		}
	}
	return ""
}
