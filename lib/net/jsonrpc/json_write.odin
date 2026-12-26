package jsonrpc

import "core:strconv"
import "core:strings"

@(private)
Json_Buf :: struct {
	dst:  ^[dynamic]u8,
	data: [^]u8,
	pos:  int,
	cap:  int,
}

@(private)
json_buf_init :: proc(w: ^Json_Buf, b: ^strings.Builder) {
	w.dst = &b.buf
	w.pos = len(b.buf)
	w.data = raw_data(b.buf)
	w.cap = cap(b.buf)
}

@(private, require_results)
json_buf_ensure :: proc(w: ^Json_Buf, need: int) -> bool {
	if need <= w.cap - w.pos {
		return true
	}
	if need < 0 || w.pos < 0 || w.cap < 0 || need > max(int) - w.pos {
		return false
	}
	new_cap := max(int)
	if w.cap <= max(int) / 2 {
		new_cap = w.cap * 2
	}
	if new_cap < w.pos + need {
		new_cap = w.pos + need
	}
	if new_cap < 64 {
		new_cap = 64
	}
	if err := non_zero_reserve(w.dst, new_cap); err != .None {
		return false
	}
	w.data = raw_data(w.dst^)
	w.cap = cap(w.dst^)
	return true
}

@(private, require_results)
json_buf_flush :: proc(w: ^Json_Buf) -> bool {
	if err := non_zero_resize(w.dst, w.pos); err != .None {
		return false
	}
	return true
}

// write_json_string writes s as a JSON string literal, escaping quotes,
// backslashes and control characters.
write_json_string :: proc(b: ^strings.Builder, s: string) {
	w: Json_Buf
	json_buf_init(&w, b)
	start := w.pos
	n := len(s)
	if n > max(int) - 2 || !json_buf_ensure(&w, n + 2) {
		return
	}
	w.data[w.pos] = '"'
	w.pos += 1
	end, ok := json_string_escape_into(w.data, w.cap - 1, w.pos, s, false)
	if !ok {
		escaped_len, len_ok := json_string_escaped_len(s)
		if !len_ok || escaped_len > max(int) - 2 {
			return
		}
		w.pos = start
		if !json_buf_ensure(&w, escaped_len + 2) {
			return
		}
		w.data[w.pos] = '"'
		w.pos += 1
		end, ok = json_string_escape_into(w.data, w.cap - 1, w.pos, s, false)
		if !ok {
			return
		}
	}
	w.pos = end
	w.data[w.pos] = '"'
	w.pos += 1
	_ = json_buf_flush(&w)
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
	strings.write_string(b, `{"jsonrpc":"2.0","id":`)
	buf: [24]u8
	id_str, _ := strconv.write_uint(buf[:], id, 10)
	strings.write_string(b, id_str)
	strings.write_string(b, `,"method":`)
	write_json_string(b, method)
	strings.write_string(b, `,"params":[`)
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
