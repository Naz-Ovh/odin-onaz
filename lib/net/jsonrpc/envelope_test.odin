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


@(test)
test_envelope_strict_validation_and_escaped_error :: proc(t: ^testing.T) {
	raw := "{\"jsonrpc\":\"2.0\",\"id\":5,\"error\":{\"code\":-32000,\"message\":\"bad \\ud83d\\ude00\",\"data\":{\"k\":\"v\"}}}"
	r, err := parse_response(raw)
	testing.expect(t, err == nil)
	id, idok := r.id.?
	testing.expect(t, idok && id == 5)
	rerr, has_err := r.error.?
	testing.expect(t, has_err && rerr.code == -32000)
	testing.expect_value(t, rerr.message, "bad \U0001F600")
	testing.expect_value(t, rerr.data, "{\"k\":\"v\"}")
	rpc_response_destroy(&r)

	str_data := "{\"jsonrpc\":\"2.0\",\"id\":6,\"error\":{\"code\":1,\"message\":\"m\",\"data\":\"\\u0041\"}}"
	rs, serr := parse_response(str_data)
	testing.expect(t, serr == nil)
	sr, s_has := rs.error.?
	testing.expect(t, s_has && sr.data == "A")
	rpc_response_destroy(&rs)

	ws_result := "{\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{ \"a\" : [1, 2] }}"
	rw, werr := parse_response(ws_result)
	testing.expect(t, werr == nil)
	testing.expect_value(t, rw.result, "{ \"a\" : [1, 2] }")
	rpc_response_destroy(&rw)

	invalid_json := []string{
		"",
		"{",
		"{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":\"bad\"]}",
		"{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":\"\\ud800\"}",
		"{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":\"\xff\"}",
		"{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":\"a\tb\"}",
		"{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":null,}",
		"{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":null} trailing",
	}
	for s in invalid_json {
		rb, berr := parse_response(s)
		testing.expect_value(t, berr, Error(Decode_Error.Invalid_Json))
		rpc_response_destroy(&rb)
	}

	envelope_errors := []string{
		"[]",
		"123",
		"{}",
		"{\"jsonrpc\":2.0,\"id\":1,\"result\":null}",
		"{\"jsonrpc\":\"2.0\",\"result\":null}",
		"{\"jsonrpc\":\"2.0\",\"id\":1,\"error\":{\"message\":\"x\"}}",
		"{\"jsonrpc\":\"2.0\",\"id\":1,\"error\":{\"code\":1}}",
		"{\"jsonrpc\":\"2.0\",\"id\":1,\"error\":{\"code\":1,\"message\":2}}",
	}
	for s in envelope_errors {
		rb, berr := parse_response(s)
		testing.expect_value(t, berr, Error(Decode_Error.Invalid_Envelope))
		rpc_response_destroy(&rb)
	}

	over, oerr := parse_response("{\"jsonrpc\":\"2.0\",\"id\":18446744073709551616,\"result\":null}")
	testing.expect_value(t, oerr, Error(Decode_Error.Invalid_Id))
	rpc_response_destroy(&over)
}

@(test)
test_batch_validation_and_destroy :: proc(t: ^testing.T) {
	raw := " [ {\"jsonrpc\":\"2.0\",\"id\":9,\"error\":{\"code\":-1,\"message\":\"\\ud83d\\udca9\",\"data\":[1,2]}} , {\"jsonrpc\":\"2.0\",\"id\":8,\"result\":true} ] "
	responses, err := parse_batch_responses(raw)
	testing.expect(t, err == nil)
	testing.expect_value(t, len(responses), 2)
	p9, ok9 := batch_response_find(responses, 9)
	p8, ok8 := batch_response_find(responses, 8)
	testing.expect(t, ok9 && ok8)
	e9, has9 := p9.error.?
	testing.expect(t, has9 && e9.code == -1 && e9.message == "\U0001F4A9" && e9.data == "[1,2]")
	testing.expect_value(t, p8.result, "true")
	batch_responses_destroy(&responses)

	bad, berr := parse_batch_responses("[{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":null},")
	testing.expect_value(t, berr, Error(Decode_Error.Invalid_Json))
	batch_responses_destroy(&bad)
	non_array, nerr := parse_batch_responses("{}")
	testing.expect_value(t, nerr, Error(Decode_Error.Invalid_Envelope))
	batch_responses_destroy(&non_array)
}
