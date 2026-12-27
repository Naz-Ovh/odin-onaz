package main

import "core:net"
import "core:strings"

READ_BUFFER :: 128 * 1024

// Reader frames pipelined responses out of one fixed receive buffer.
Reader :: struct {
	sock:  net.TCP_Socket,
	buf:   []u8,
	start: int,
	end:   int,
}

Read_Status :: enum {
	Ok,
	Closed,
	Timeout,
	Bad_Frame,
}

// Response is one framed answer; its strings point into the reader's buffer.
Response :: struct {
	status_line:  string,
	headers:      string,
	body:         string,
	content_type: string,
	content_language: string,
	encoding:     string,
	checks:       bit_set[Check],
	vary_encoding: bool,
	vary_language: bool,
}

// parse_response frames the first response in data; used == 0 with .Ok means more bytes are needed.
parse_response :: proc(data: string, out: ^Response) -> (used: int, status: Read_Status) {
	out^ = {}
	rest := data
	length := -1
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
			if !strings.has_prefix(line, "HTTP/1.1 ") {
				return 0, .Bad_Frame
			}
			out.status_line = line
			first = false
			continue
		}
		if len(line) == 0 {
			break
		}
		colon := strings.index_byte(line, ':')
		if colon <= 0 || colon + 2 > len(line) || line[colon + 1] != ' ' {
			return 0, .Bad_Frame
		}
		value := line[colon + 2:]
		switch line[:colon] {
		case "Content-Length":
			if length >= 0 || len(value) == 0 || len(value) > 6 {
				return 0, .Bad_Frame
			}
			length = 0
			for i in 0 ..< len(value) {
				digit := int(value[i]) - '0'
				if digit < 0 || digit > 9 {
					return 0, .Bad_Frame
				}
				length = length * 10 + digit
			}
		case "Transfer-Encoding":
			return 0, .Bad_Frame
		case "Connection":
			if value == "close" {
				return 0, .Bad_Frame
			}
		case "Content-Type":
			out.content_type = value
		case "Content-Language":
			out.content_language = value
			if value == "pt-BR" {
				out.checks += {.Language}
			}
		case "Content-Encoding":
			out.encoding = value
			if value == "zstd" {
				out.checks += {.Zstd}
			}
		case "Vary":
			out.vary_encoding = strings.contains(value, "Accept-Encoding")
			out.vary_language = strings.contains(value, "Accept-Language")
		case "Access-Control-Allow-Origin":
			if value == "*" {
				out.checks += {.Cors}
			}
		case "X-Content-Type-Options":
			if value == "nosniff" {
				out.checks += {.Static}
			}
		case "X-Response-Time-Us":
			if len(value) > 0 && all_digits(value) {
				out.checks += {.Timing}
			}
		case "X-Frame-Options":
			if value == "SAMEORIGIN" {
				out.checks += {.Secure}
			}
		case "X-Cache":
			if value == "HIT" || value == "MISS" {
				out.checks += {.Cache}
			}
		}
	}
	head := len(data) - len(rest)
	if length < 0 || head + length > READ_BUFFER {
		return 0, .Bad_Frame
	}
	if len(rest) < length {
		return 0, .Ok
	}
	out.body = rest[:length]
	return head + length, .Ok
}

@(private)
all_digits :: proc(s: string) -> bool {
	for i in 0 ..< len(s) {
		if s[i] < '0' || s[i] > '9' {
			return false
		}
	}
	return true
}

// read_response blocks until one whole response is buffered; it stays valid until the next call.
read_response :: proc(r: ^Reader, out: ^Response) -> Read_Status {
	for {
		if r.end > r.start {
			used, status := parse_response(string(r.buf[r.start:r.end]), out)
			if status != .Ok {
				return status
			}
			if used > 0 {
				r.start += used
				return .Ok
			}
		}
		if r.start > 0 {
			copy(r.buf, r.buf[r.start:r.end])
			r.end -= r.start
			r.start = 0
		}
		if r.end == len(r.buf) {
			return .Bad_Frame
		}
		n, err := net.recv_tcp(r.sock, r.buf[r.end:])
		if err == .Timeout || err == .Would_Block {
			return .Timeout
		}
		if err != nil || n <= 0 {
			return .Closed
		}
		r.end += n
	}
}

// response_matches checks status, required headers and the exact body.
response_matches :: proc(res: ^Response, d: ^Case_Data, wire_body: string) -> bool {
	return res.status_line == "HTTP/1.1 200 OK" &&
		res.content_type == d.content_type &&
		res.checks == d.checks &&
		(.Zstd in d.checks ? res.vary_encoding : res.encoding == "") &&
		(.Language in d.checks ? res.vary_language && res.content_language == "pt-BR" : true) &&
		res.body == wire_body
}
