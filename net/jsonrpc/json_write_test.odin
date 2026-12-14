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
