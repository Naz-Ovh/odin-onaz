package jsonrpc

import "base:intrinsics"
import "core:strings"

@(private)
json_copy_string :: #force_inline proc(dst: [^]u8, pos: int, s: string) -> int {
	n := len(s)
	if n > 0 {
		// #no_bounds_check proof: callers ensure pos+len(s) <= capacity.
		intrinsics.mem_copy(&dst[pos], raw_data(transmute([]u8)s), n)
	}
	return pos + n
}

@(private)
u64_decimal_digits :: #force_inline proc(v: u64) -> int {
	n := 1
	x := v
	for x >= 10 {
		x /= 10
		n += 1
	}
	return n
}

@(private)
write_u64_decimal_into :: #force_inline proc(dst: [^]u8, pos: int, v: u64, width: int) -> int {
	// #no_bounds_check proof: callers reserve width digits at pos.
	if v == 0 {
		dst[pos] = '0'
		return pos + 1
	}
	i := pos + width
	x := v
	for x > 0 {
		i -= 1
		dst[i] = u8(x % 10) + '0'
		x /= 10
	}
	return pos + width
}

@(private)
last_byte_non_ws :: #force_inline proc(data: [^]u8, pos: int) -> u8 {
	// #no_bounds_check proof: callers pass pos <= backing capacity.
	for i := pos - 1; i >= 0; i -= 1 {
		c := data[i]
		if c != ' ' && c != '\t' && c != '\n' && c != '\r' {
			return c
		}
	}
	return 0
}

// write_json_string writes s as a JSON string literal, escaping quotes,
// backslashes and control characters.
write_json_string :: proc(b: ^strings.Builder, s: string) {
	w: Request_Writer
	request_writer_init(&w, b)
	if !request_writer_write_quoted_string(&w, s) {
		return
	}
	request_writer_flush(&w)
}

// write_param_sep places a comma before a value when it is not the first
// element of the enclosing JSON array or object.
write_param_sep :: proc(b: ^strings.Builder) {
	w: Request_Writer
	request_writer_init(&w, b)
	_ = request_writer_param_sep(&w)
	request_writer_flush(&w)
}

write_object_key :: proc(b: ^strings.Builder, key: string) {
	w: Request_Writer
	request_writer_init(&w, b)
	if !request_writer_param_sep(&w) || !request_writer_write_quoted_string(&w, key) ||
		!request_writer_write_byte(&w, ':') {
		return
	}
	request_writer_flush(&w)
}

// request_begin starts one JSON-RPC 2.0 request object. It writes a
// separating comma first when the builder already ends with a completed
// request (batch use). Use request_end after the params.
request_begin :: proc(b: ^strings.Builder, id: u64, method: string) {
	if len(b.buf) == 0 && cap(b.buf) == 0 {
		strings.builder_grow(b, REQUEST_BEGIN_INITIAL_CAPACITY)
	}
	w: Request_Writer
	request_writer_init(&w, b)
	if len(b.buf) > 0 {
		last := last_byte_non_ws(w.data, w.pos)
		if last == '}' || last == ']' {
			if !request_writer_write_byte(&w, ',') {
				return
			}
		}
	}
	digits := u64_decimal_digits(id)
	head := len(`{"jsonrpc":"2.0","id":`) + digits + len(`,"method":`)
	tail := len(`"","params":[`)
	if len(method) > max(int) - head - tail || !request_writer_ensure(&w, head + len(method) + tail) {
		return
	}
	// #no_bounds_check proof: ensure reserved the head (prefix, digits, suffix),
	// so every indexed byte lies inside the Builder allocation.
	pos := json_copy_string(w.data, w.pos, `{"jsonrpc":"2.0","id":`)
	pos = write_u64_decimal_into(w.data, pos, id, digits)
	w.pos = json_copy_string(w.data, pos, `,"method":`)
	if !request_writer_write_quoted_string(&w, method) ||
		!request_writer_write_string(&w, `,"params":[`) {
		return
	}
	request_writer_flush(&w)
}

// request_end closes the params array and request object opened by
// request_begin.
request_end :: proc(b: ^strings.Builder) {
	w: Request_Writer
	request_writer_init(&w, b)
	if !request_writer_write_string(&w, "]}") {
		return
	}
	request_writer_flush(&w)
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
	w: Request_Writer
	request_writer_init(&w, b)
	if !request_writer_param_sep(&w) || !request_writer_write_string(&w, raw_json) {
		return
	}
	request_writer_flush(&w)
}

param_null :: proc(b: ^strings.Builder) {
	w: Request_Writer
	request_writer_init(&w, b)
	if !request_writer_param_sep(&w) || !request_writer_write_string(&w, "null") {
		return
	}
	request_writer_flush(&w)
}

param_bool :: proc(b: ^strings.Builder, v: bool) {
	w: Request_Writer
	request_writer_init(&w, b)
	if !request_writer_param_sep(&w) {
		return
	}
	text := "true" if v else "false"
	if !request_writer_write_string(&w, text) {
		return
	}
	request_writer_flush(&w)
}

param_string :: proc(b: ^strings.Builder, s: string) {
	w: Request_Writer
	request_writer_init(&w, b)
	if !request_writer_param_sep(&w) || !request_writer_write_quoted_string(&w, s) {
		return
	}
	request_writer_flush(&w)
}

// param_int appends a signed decimal JSON integer.
param_int :: proc(b: ^strings.Builder, value: i64) {
	w: Request_Writer
	request_writer_init(&w, b)
	if !request_writer_param_sep(&w) {
		return
	}
	u := u64(value)
	neg := value < 0
	if neg {
		u = u64(-(value + 1)) + 1
	}
	digits := u64_decimal_digits(u)
	width := digits + 1 if neg else digits
	if !request_writer_ensure(&w, width) {
		return
	}
	// #no_bounds_check proof: ensure reserved width bytes at pos.
	pos := w.pos
	if neg {
		w.data[pos] = '-'
		pos += 1
	}
	w.pos = write_u64_decimal_into(w.data, pos, u, digits)
	request_writer_flush(&w)
}

// param_uint appends an unsigned decimal JSON integer.
param_uint :: proc(b: ^strings.Builder, value: u64) {
	w: Request_Writer
	request_writer_init(&w, b)
	if !request_writer_param_sep(&w) {
		return
	}
	digits := u64_decimal_digits(value)
	if !request_writer_ensure(&w, digits) {
		return
	}
	// #no_bounds_check proof: ensure reserved digits bytes at pos.
	w.pos = write_u64_decimal_into(w.data, w.pos, value, digits)
	request_writer_flush(&w)
}

// param_array_begin opens an array as the next value.
param_array_begin :: proc(b: ^strings.Builder) {
	w: Request_Writer
	request_writer_init(&w, b)
	if !request_writer_param_sep(&w) || !request_writer_write_byte(&w, '[') {
		return
	}
	request_writer_flush(&w)
}

// param_array_end closes the current array.
param_array_end :: proc(b: ^strings.Builder) {
	strings.write_byte(b, ']')
}

// param_object_begin opens an object as the next value.
param_object_begin :: proc(b: ^strings.Builder) {
	w: Request_Writer
	request_writer_init(&w, b)
	if !request_writer_param_sep(&w) || !request_writer_write_byte(&w, '{') {
		return
	}
	request_writer_flush(&w)
}

// param_object_end closes the current object.
param_object_end :: proc(b: ^strings.Builder) {
	strings.write_byte(b, '}')
}
