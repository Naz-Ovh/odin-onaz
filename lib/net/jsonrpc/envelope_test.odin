package jsonrpc

import "core:testing"

@(test)
test_response_parse_and_error_data :: proc(t: ^testing.T) {
	raw := "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"ok\":true,\"n\":2}}"
	r, err := parse_response(raw)
	testing.expect(t, err == nil)
	id, idok := r.id.?
	testing.expect(t, idok && id == 1)
	testing.expect_value(t, r.result, "{\"ok\":true,\"n\":2}")
	_, has_err := r.error.?
	testing.expect(t, !has_err)
	rpc_response_destroy(&r)

	null_raw := "{\"jsonrpc\":\"2.0\",\"id\":2,\"result\":null}"
	rn, nerr := parse_response(null_raw)
	testing.expect(t, nerr == nil)
	testing.expect_value(t, rn.result, "null")
	rpc_response_destroy(&rn)

	err_raw := "{\"jsonrpc\":\"2.0\",\"id\":3,\"error\":{\"code\":3,\"message\":\"operation failed\",\"data\":\"details\"}}"
	re, eerr := parse_response(err_raw)
	testing.expect(t, eerr == nil)
	rerr, has := re.error.?
	testing.expect(t, has && rerr.code == 3)
	testing.expect_value(t, rerr.message, "operation failed")
	testing.expect_value(t, rerr.data, "details")
	rpc_response_destroy(&re)

	bad_inputs := []string{
		"not json",
		"{\"jsonrpc\":\"1.0\",\"id\":1,\"result\":\"one\"}",
		"{\"jsonrpc\":\"2.0\",\"id\":1}",
		"{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":\"one\",\"error\":{\"code\":1,\"message\":\"x\"}}",
		"{\"jsonrpc\":\"2.0\",\"id\":-1,\"result\":\"one\"}",
	}
	for s in bad_inputs {
		rb, berr := parse_response(s)
		testing.expect(t, berr != nil)
		rpc_response_destroy(&rb)
	}
}

@(test)
test_batch_out_of_order_ids :: proc(t: ^testing.T) {
	raw := "[{\"jsonrpc\":\"2.0\",\"id\":2,\"result\":\"ten\"},{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":\"one\"}]"
	responses, err := parse_batch_responses(raw)
	testing.expect(t, err == nil)
	testing.expect_value(t, len(responses), 2)
	p1, ok1 := batch_response_find(responses, 1)
	p2, ok2 := batch_response_find(responses, 2)
	testing.expect(t, ok1 && ok2)
	testing.expect_value(t, p1.result, "\"one\"")
	testing.expect_value(t, p2.result, "\"ten\"")
	batch_responses_destroy(&responses)
	testing.expect(t, responses == nil)
}

