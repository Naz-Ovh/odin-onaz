package jsonrpc

import "base:intrinsics"
import "core:simd"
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

@(private, require_results)
json_escape16_mask :: #force_inline proc "contextless" (v: simd.u8x16) -> simd.u8x16 {
	V :: simd.u8x16
	return simd.lanes_lt(v, V(0x20)) | simd.lanes_eq(v, V('"')) | simd.lanes_eq(v, V('\\'))
}

@(private, require_results)
json_escape32_mask :: #force_inline proc "contextless" (v: simd.u8x32) -> simd.u8x32 {
	V :: simd.u8x32
	return simd.lanes_lt(v, V(0x20)) | simd.lanes_eq(v, V('"')) | simd.lanes_eq(v, V('\\'))
}

@(private)
JSON_HEX_DIGITS :: "0123456789abcdef"

// json_put_escape writes one escaped byte into data[pos] where at least six
// bytes are available and returns the next position.
@(private)
json_put_escape :: proc(data: [^]u8, pos: int, c: u8) -> int {
	switch c {
	case '"':
		data[pos] = '\\'
		data[pos + 1] = '"'
		return pos + 2
	case '\\':
		data[pos] = '\\'
		data[pos + 1] = '\\'
		return pos + 2
	case 0x08:
		data[pos] = '\\'
		data[pos + 1] = 'b'
		return pos + 2
	case 0x0c:
		data[pos] = '\\'
		data[pos + 1] = 'f'
		return pos + 2
	case '\n':
		data[pos] = '\\'
		data[pos + 1] = 'n'
		return pos + 2
	case '\r':
		data[pos] = '\\'
		data[pos + 1] = 'r'
		return pos + 2
	case '\t':
		data[pos] = '\\'
		data[pos + 1] = 't'
		return pos + 2
	case:
		if c < 0x20 {
			digits := JSON_HEX_DIGITS
			data[pos] = '\\'
			data[pos + 1] = 'u'
			data[pos + 2] = '0'
			data[pos + 3] = '0'
			data[pos + 4] = digits[c >> 4]
			data[pos + 5] = digits[c & 0x0f]
			return pos + 6
		}
		data[pos] = c
		return pos + 1
	}
}

// write_json_string writes s as a JSON string literal, escaping quotes,
// backslashes and control characters. The chunked SIMD path copies clean
// 16/32-byte runs directly into the builder buffer.
write_json_string :: proc(b: ^strings.Builder, s: string) {
	w: Json_Buf
	json_buf_init(&w, b)
	n := len(s)
	if !json_buf_ensure(&w, n + 2) {
		return
	}
	w.data[w.pos] = '"'
	w.pos += 1
	sp := raw_data(transmute([]u8)s)
	i := 0
	when simd.HAS_HARDWARE_SIMD {
		if n >= 32 {
			base32 := uintptr(sp)
			for i + 32 <= n {
				v := intrinsics.unaligned_load((^simd.u8x32)(base32 + uintptr(i)))
				bits := transmute(u32)intrinsics.simd_extract_msbs(json_escape32_mask(v))
				if bits == 0 {
					if !json_buf_ensure(&w, 32) {
						return
					}
					intrinsics.unaligned_store((^simd.u8x32)(&w.data[w.pos]), v)
					w.pos += 32
					i += 32
					continue
				}
				idx := int(intrinsics.count_trailing_zeros(bits))
				if idx > 0 {
					if !json_buf_ensure(&w, idx + 6) {
						return
					}
					intrinsics.mem_copy(&w.data[w.pos], &sp[i], idx)
					w.pos += idx
				}
				if !json_buf_ensure(&w, 6) {
					return
				}
				w.pos = json_put_escape(w.data, w.pos, sp[i + idx])
				i += idx + 1
			}
		}
		if i + 16 <= n {
			base16 := uintptr(sp)
			for i + 16 <= n {
				v := intrinsics.unaligned_load((^simd.u8x16)(base16 + uintptr(i)))
				bits := transmute(u16)intrinsics.simd_extract_msbs(json_escape16_mask(v))
				if bits == 0 {
					if !json_buf_ensure(&w, 16) {
						return
					}
					intrinsics.unaligned_store((^simd.u8x16)(&w.data[w.pos]), v)
					w.pos += 16
					i += 16
					continue
				}
				idx := int(intrinsics.count_trailing_zeros(bits))
				if idx > 0 {
					if !json_buf_ensure(&w, idx + 6) {
						return
					}
					intrinsics.mem_copy(&w.data[w.pos], &sp[i], idx)
					w.pos += idx
				}
				if !json_buf_ensure(&w, 6) {
					return
				}
				w.pos = json_put_escape(w.data, w.pos, sp[i + idx])
				i += idx + 1
			}
		}
	}
	for i < n {
		c := sp[i]
		if c < 0x20 || c == '"' || c == '\\' {
			if !json_buf_ensure(&w, 6) {
				return
			}
			w.pos = json_put_escape(w.data, w.pos, c)
		} else {
			if !json_buf_ensure(&w, 1) {
				return
			}
			w.data[w.pos] = c
			w.pos += 1
		}
		i += 1
	}
	if !json_buf_ensure(&w, 1) {
		return
	}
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
