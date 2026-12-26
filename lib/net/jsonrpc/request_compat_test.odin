// Byte compatibility checks for request writers against the legacy writers.
package jsonrpc

import "core:strconv"
import "core:strings"
import "core:testing"

@(private)
compat_last_non_ws :: proc(b: ^strings.Builder) -> u8 {
	buf := b.buf[:]
	for i := len(buf) - 1; i >= 0; i -= 1 {
		c := buf[i]
		if c != ' ' && c != '\t' && c != '\n' && c != '\r' {
			return c
		}
	}
	return 0
}

@(private)
compat_sep :: proc(b: ^strings.Builder) {
	last := compat_last_non_ws(b)
	if last != 0 && last != '[' && last != '{' && last != ':' && last != ',' {
		strings.write_byte(b, ',')
	}
}

@(private)
compat_json_string :: proc(b: ^strings.Builder, s: string) {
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
		case 0x09:
			strings.write_string(b, "\\t")
		case 0x0a:
			strings.write_string(b, "\\n")
		case 0x0c:
			strings.write_string(b, "\\f")
		case 0x0d:
			strings.write_string(b, "\\r")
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
legacy_request_begin :: proc(b: ^strings.Builder, id: u64, method: string) {
	if len(b.buf) > 0 {
		last := compat_last_non_ws(b)
		if last == '}' || last == ']' {
			strings.write_byte(b, ',')
		}
	}
	strings.write_string(b, `{"jsonrpc":"2.0","id":`)
	buf: [24]u8
	id_str, _ := strconv.write_uint(buf[:], id, 10)
	strings.write_string(b, id_str)
	strings.write_string(b, `,"method":`)
	compat_json_string(b, method)
	strings.write_string(b, `,"params":[`)
}

@(private)
legacy_request_end :: proc(b: ^strings.Builder) {
	strings.write_string(b, "]}")
}

@(private)
legacy_batch_begin :: proc(b: ^strings.Builder) {
	strings.write_byte(b, '[')
}

@(private)
legacy_batch_end :: proc(b: ^strings.Builder) {
	strings.write_byte(b, ']')
}

@(private)
legacy_object_key :: proc(b: ^strings.Builder, key: string) {
	compat_sep(b)
	compat_json_string(b, key)
	strings.write_byte(b, ':')
}

@(private)
legacy_param_raw :: proc(b: ^strings.Builder, raw_json: string) {
	compat_sep(b)
	strings.write_string(b, raw_json)
}

@(private)
legacy_param_null :: proc(b: ^strings.Builder) {
	compat_sep(b)
	strings.write_string(b, "null")
}

@(private)
legacy_param_bool :: proc(b: ^strings.Builder, v: bool) {
	compat_sep(b)
	if v {
		strings.write_string(b, "true")
	} else {
		strings.write_string(b, "false")
	}
}

@(private)
legacy_param_string :: proc(b: ^strings.Builder, s: string) {
	compat_sep(b)
	compat_json_string(b, s)
}

@(private)
legacy_param_int :: proc(b: ^strings.Builder, value: i64) {
	compat_sep(b)
	buf: [24]u8
	s, _ := strconv.write_int(buf[:], value, 10)
	strings.write_string(b, s)
}

@(private)
legacy_param_uint :: proc(b: ^strings.Builder, value: u64) {
	compat_sep(b)
	buf: [24]u8
	s, _ := strconv.write_uint(buf[:], value, 10)
	strings.write_string(b, s)
}

@(private)
legacy_param_array_begin :: proc(b: ^strings.Builder) {
	compat_sep(b)
	strings.write_byte(b, '[')
}

@(private)
legacy_param_array_end :: proc(b: ^strings.Builder) {
	strings.write_byte(b, ']')
}

@(private)
legacy_param_object_begin :: proc(b: ^strings.Builder) {
	compat_sep(b)
	strings.write_byte(b, '{')
}

@(private)
legacy_param_object_end :: proc(b: ^strings.Builder) {
	strings.write_byte(b, '}')
}

@(private)
compat_equal :: proc(t: ^testing.T, old, new: ^strings.Builder) {
	testing.expect_value(t, strings.to_string(new^), strings.to_string(old^))
}

@(private)
compat_long_string :: proc(buf: ^[220]u8) -> string {
	for i in 0 ..< len(buf) {
		buf[i] = u8('a' + (i % 26))
	}
	buf[17] = '"'
	buf[31] = '\\'
	buf[63] = '\n'
	buf[127] = 0x01
	return string(buf[:])
}

@(test)
test_request_writers_int_uint_match_legacy :: proc(t: ^testing.T) {
	ob := strings.builder_make()
	nb := strings.builder_make()
	defer strings.builder_destroy(&ob)
	defer strings.builder_destroy(&nb)
	ints := []i64{0, 1, -1, 7, -7, 9, 10, -10, 1234567890123, -1234567890123, min(i64), max(i64)}
	for v in ints {
		strings.builder_reset(&ob)
		strings.builder_reset(&nb)
		legacy_request_begin(&ob, u64(v & 0xff), "m")
		request_begin(&nb, u64(v & 0xff), "m")
		legacy_param_int(&ob, v)
		param_int(&nb, v)
		legacy_param_int(&ob, v)
		param_int(&nb, v)
		legacy_request_end(&ob)
		request_end(&nb)
		compat_equal(t, &ob, &nb)
	}
	uints := []u64{0, 1, 9, 10, 99, 100, 255, 256, 12345678901234567890, max(u64)}
	for v in uints {
		strings.builder_reset(&ob)
		strings.builder_reset(&nb)
		legacy_request_begin(&ob, v, "eth_chainId")
		request_begin(&nb, v, "eth_chainId")
		legacy_param_uint(&ob, v)
		param_uint(&nb, v)
		legacy_param_uint(&ob, v)
		param_uint(&nb, v)
		legacy_request_end(&ob)
		request_end(&nb)
		compat_equal(t, &ob, &nb)
	}
}

@(test)
test_request_writers_string_raw_bool_match_legacy :: proc(t: ^testing.T) {
	ob := strings.builder_make()
	nb := strings.builder_make()
	defer strings.builder_destroy(&ob)
	defer strings.builder_destroy(&nb)
	long: [220]u8
	big_string := compat_long_string(&long)
	escaped_method := "m\"\\\n\t\x01end"
	legacy_request_begin(&ob, 7, escaped_method)
	request_begin(&nb, 7, escaped_method)
	legacy_param_string(&ob, big_string)
	param_string(&nb, big_string)
	legacy_param_string(&ob, "small")
	param_string(&nb, "small")
	legacy_object_key(&ob, big_string)
	write_object_key(&nb, big_string)
	legacy_param_string(&ob, "value\"\\\n")
	param_string(&nb, "value\"\\\n")
	legacy_object_key(&ob, "empty")
	write_object_key(&nb, "empty")
	legacy_request_end(&ob)
	request_end(&nb)
	compat_equal(t, &ob, &nb)

	raws := []string{`null`, `{"a":1}`, big_string}
	for s in raws {
		strings.builder_reset(&ob)
		strings.builder_reset(&nb)
		legacy_request_begin(&ob, 1, "q")
		request_begin(&nb, 1, "q")
		legacy_param_raw(&ob, s)
		param_raw(&nb, s)
		legacy_request_end(&ob)
		request_end(&nb)
		compat_equal(t, &ob, &nb)
	}
	bools := [2]bool{true, false}
	for b in bools {
		strings.builder_reset(&ob)
		strings.builder_reset(&nb)
		legacy_request_begin(&ob, 1, "q")
		request_begin(&nb, 1, "q")
		legacy_param_bool(&ob, b)
		param_bool(&nb, b)
		legacy_param_null(&ob)
		param_null(&nb)
		legacy_param_bool(&ob, !b)
		param_bool(&nb, !b)
		legacy_request_end(&ob)
		request_end(&nb)
		compat_equal(t, &ob, &nb)
	}
}

@(test)
test_request_writers_nested_and_batch_match_legacy :: proc(t: ^testing.T) {
	ob := strings.builder_make()
	nb := strings.builder_make()
	defer strings.builder_destroy(&ob)
	defer strings.builder_destroy(&nb)
	legacy_request_begin(&ob, 3, "nested")
	request_begin(&nb, 3, "nested")
	legacy_param_object_begin(&ob)
	param_object_begin(&nb)
	legacy_object_key(&ob, "a")
	write_object_key(&nb, "a")
	legacy_param_array_begin(&ob)
	param_array_begin(&nb)
	legacy_param_string(&ob, "x")
	param_string(&nb, "x")
	legacy_param_array_end(&ob)
	param_array_end(&nb)
	legacy_param_array_begin(&ob)
	param_array_begin(&nb)
	legacy_param_raw(&ob, "1")
	param_raw(&nb, "1")
	legacy_param_array_end(&ob)
	param_array_end(&nb)
	legacy_param_object_end(&ob)
	param_object_end(&nb)
	legacy_request_end(&ob)
	request_end(&nb)
	compat_equal(t, &ob, &nb)

	strings.builder_reset(&ob)
	strings.builder_reset(&nb)
	legacy_batch_begin(&ob)
	batch_begin(&nb)
	legacy_request_begin(&ob, 1, "one")
	request_begin(&nb, 1, "one")
	legacy_request_end(&ob)
	request_end(&nb)
	legacy_request_begin(&ob, max(u64), "two")
	request_begin(&nb, max(u64), "two")
	legacy_param_null(&ob)
	param_null(&nb)
	legacy_request_end(&ob)
	request_end(&nb)
	legacy_batch_end(&ob)
	batch_end(&nb)
	compat_equal(t, &ob, &nb)
}
