package jsonrpc

import "core:strings"
import "core:testing"

@(test)
test_nested_request :: proc(t: ^testing.T) {
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	request_begin(&b, 1, "query")
	param_object_begin(&b)
	write_object_key(&b, "items")
	param_array_begin(&b)
	param_int(&b, min(i64))
	param_uint(&b, max(u64))
	param_string(&b, "a\"b\n")
	param_bool(&b, true)
	param_null(&b)
	param_array_end(&b)
	param_object_end(&b)
	request_end(&b)
	testing.expect(t, strings.to_string(b) == `{"jsonrpc":"2.0","id":1,"method":"query","params":[{"items":[-9223372036854775808,18446744073709551615,"a\"b\n",true,null]}]}`)
}

@(test)
test_batch :: proc(t: ^testing.T) {
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	batch_begin(&b)
	request_begin(&b, 1, "one")
	request_end(&b)
	request_begin(&b, 2, "two")
	param_raw(&b, `{"x":1}`)
	request_end(&b)
	batch_end(&b)
	testing.expect(t, strings.to_string(b) == `[{"jsonrpc":"2.0","id":1,"method":"one","params":[]},{"jsonrpc":"2.0","id":2,"method":"two","params":[{"x":1}]}]`)
}

@(private)
reference_write_json_string :: proc(b: ^strings.Builder, s: string) {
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

@(test)
test_write_json_string_matches_reference_across_chunk_edges :: proc(t: ^testing.T) {
	specials := []u8{'"', '\\', 0x00, 0x08, 0x0c, '\n', '\r', '\t', 0x1f, 'x'}
	base := strings.builder_make()
	defer strings.builder_destroy(&base)
	for n in 0 ..= 80 {
		for pos in 0 ..= n {
			if pos == n {
				for sp in specials {
					strings.builder_reset(&base)
					ref := strings.builder_make()
					defer strings.builder_destroy(&ref)
					payload := make([]u8, n + 1)
					defer delete(payload)
					for i in 0 ..< n {
						payload[i] = 'a'
					}
					payload[pos] = sp
					write_json_string(&base, string(payload))
					reference_write_json_string(&ref, string(payload))
					testing.expect_value(t, strings.to_string(base), strings.to_string(ref))
				}
				continue
			}
			strings.builder_reset(&base)
			ref := strings.builder_make()
			defer strings.builder_destroy(&ref)
			payload := make([]u8, n)
			defer delete(payload)
			for i in 0 ..< n {
				payload[i] = 'b'
			}
			payload[pos] = specials[pos % len(specials)]
			if payload[pos] == 'x' {
				payload[pos] = '"'
			}
			write_json_string(&base, string(payload))
			reference_write_json_string(&ref, string(payload))
			testing.expect_value(t, strings.to_string(base), strings.to_string(ref))
		}
	}

	// A long clean string exercises the 32-byte SIMD path and capacity growth.
	strings.builder_reset(&base)
	long := make([]u8, 513)
	defer delete(long)
	for i in 0 ..< len(long) {
		long[i] = 'z'
	}
	long[0] = '"'
	long[31] = '\\'
	long[32] = '\n'
	long[255] = 0x01
	long[256] = 'x'
	ref := strings.builder_make()
	defer strings.builder_destroy(&ref)
	write_json_string(&base, string(long))
	reference_write_json_string(&ref, string(long))
	testing.expect_value(t, strings.to_string(base), strings.to_string(ref))
}

@(test)
test_request_begin_long_escaped_method_and_batch_separator :: proc(t: ^testing.T) {
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	method := "method_with_a_long_name_at_least_32_bytes_\"quoted\"\n"
	request_begin(&b, max(u64), method)
	param_string(&b, "value")
	request_end(&b)
	ref := strings.builder_make()
	defer strings.builder_destroy(&ref)
	strings.write_string(&ref, `{"jsonrpc":"2.0","id":18446744073709551615,"method":`)
	reference_write_json_string(&ref, method)
	strings.write_string(&ref, `,"params":["value"]}`)
	testing.expect_value(t, strings.to_string(b), strings.to_string(ref))

	strings.write_string(&b, "  ")
	request_begin(&b, 2, "m")
	request_end(&b)
	strings.write_string(&ref, "  ,{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"m\",\"params\":[]}")
	testing.expect_value(t, strings.to_string(b), strings.to_string(ref))
}
