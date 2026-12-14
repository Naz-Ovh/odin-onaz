package jsonrpc

import "core:strconv"
import "core:strings"

// write_json_string writes s as a JSON string literal, escaping quotes,
// backslashes and control characters.
write_json_string :: proc(b: ^strings.Builder, s: string) {
	digits := "0123456789abcdef"
	strings.write_byte(b, '"')
	for i in 0 ..< len(s) {
		c := s[i]
		switch c {
		case '"':
			strings.write_string(b, "\\\"")
		case '\\':
			strings.write_string(b, "\\\\")
		case 0x08:
			strings.write_string(b, "\\b")
		case 0x0c:
			strings.write_string(b, "\\f")
		case '\n':
			strings.write_string(b, "\\n")
		case '\r':
			strings.write_string(b, "\\r")
		case '\t':
			strings.write_string(b, "\\t")
		case:
			if c < 0x20 {
				strings.write_string(b, "\\u00")
				strings.write_byte(b, digits[c >> 4])
				strings.write_byte(b, digits[c & 0x0f])
			} else {
				strings.write_byte(b, c)
			}
		}
	}
	strings.write_byte(b, '"')
}

@(private)
last_non_ws_byte :: proc(b: ^strings.Builder) -> u8 {
	buf := b.buf[:]
	for i := len(buf) - 1; i >= 0; i -= 1 {
		c := buf[i]
		if c != ' ' && c != '\t' && c != '\n' && c != '\r' {
			return c
		}
	}
	return 0
}

// write_param_sep places a comma before a value when it is not the first
// element of the enclosing JSON array or object.
write_param_sep :: proc(b: ^strings.Builder) {
	last := last_non_ws_byte(b)
	if last != 0 && last != '[' && last != '{' && last != ':' && last != ',' {
		strings.write_byte(b, ',')
	}
}

write_object_key :: proc(b: ^strings.Builder, key: string) {
	write_param_sep(b)
	write_json_string(b, key)
	strings.write_byte(b, ':')
}

// request_begin starts one JSON-RPC 2.0 request object. It writes a
// separating comma first when the builder already ends with a completed
// request (batch use). Use request_end after the params.
request_begin :: proc(b: ^strings.Builder, id: u64, method: string) {
	if len(b.buf) > 0 {
		last := last_non_ws_byte(b)
		if last == '}' || last == ']' {
			strings.write_byte(b, ',')
		}
	}
	strings.write_string(b, "{")
	write_object_key(b, "jsonrpc")
	write_json_string(b, "2.0")
	write_object_key(b, "id")
	buf: [24]u8
	id_str, _ := strconv.write_uint(buf[:], id, 10)
	strings.write_string(b, id_str)
	write_object_key(b, "method")
	write_json_string(b, method)
	write_object_key(b, "params")
	strings.write_byte(b, '[')
}

// request_end closes the params array and request object opened by
// request_begin.
request_end :: proc(b: ^strings.Builder) {
	strings.write_string(b, "]}")
}

// batch_begin opens a JSON-RPC batch request array.
batch_begin :: proc(b: ^strings.Builder) {
	strings.write_byte(b, '[')
}

// batch_end closes the JSON-RPC batch request array.
batch_end :: proc(b: ^strings.Builder) {
	strings.write_byte(b, ']')
}

// param_raw appends raw JSON text as the next param or object value.
param_raw :: proc(b: ^strings.Builder, raw_json: string) {
	write_param_sep(b)
	strings.write_string(b, raw_json)
}

param_null :: proc(b: ^strings.Builder) {
	write_param_sep(b)
	strings.write_string(b, "null")
}

param_bool :: proc(b: ^strings.Builder, v: bool) {
	write_param_sep(b)
	if v {
		strings.write_string(b, "true")
	} else {
		strings.write_string(b, "false")
	}
}

param_string :: proc(b: ^strings.Builder, s: string) {
	write_param_sep(b)
	write_json_string(b, s)
}

// param_int appends a signed decimal JSON integer.
param_int :: proc(b: ^strings.Builder, value: i64) {
	write_param_sep(b)
	buf: [24]u8
	s, _ := strconv.write_int(buf[:], value, 10)
	strings.write_string(b, s)
}

// param_uint appends an unsigned decimal JSON integer.
param_uint :: proc(b: ^strings.Builder, value: u64) {
	write_param_sep(b)
	buf: [24]u8
	s, _ := strconv.write_uint(buf[:], value, 10)
	strings.write_string(b, s)
}

// param_array_begin opens an array as the next value.
param_array_begin :: proc(b: ^strings.Builder) {
	write_param_sep(b)
	strings.write_byte(b, '[')
}

// param_array_end closes the current array.
param_array_end :: proc(b: ^strings.Builder) {
	strings.write_byte(b, ']')
}

// param_object_begin opens an object as the next value.
param_object_begin :: proc(b: ^strings.Builder) {
	write_param_sep(b)
	strings.write_byte(b, '{')
}

// param_object_end closes the current object.
param_object_end :: proc(b: ^strings.Builder) {
	strings.write_byte(b, '}')
}
