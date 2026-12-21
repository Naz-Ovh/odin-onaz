package evm_rpc

import "core:strings"
import "core:testing"

@(test)
test_provider_error_classification_and_borrowing :: proc(t: ^testing.T) {
	cases := []struct {
		code: i64,
		kind: Provider_Error_Kind,
	}{
		{4001, .User_Rejected},
		{4100, .Unauthorized},
		{4200, .Unsupported_Method},
		{4900, .Disconnected},
		{4901, .Chain_Disconnected},
		{4902, .Unrecognized_Chain},
		{-32603, .Internal},
		{-32000, .Unknown},
		{3, .Unknown},
	}
	for tc in cases {
		err: Error = Rpc_Error{
			code    = tc.code,
			message = strings.clone("provider message"),
			data    = strings.clone(`{"detail":1}`),
		}
		parsed, ok := provider_error_parse(err)
		testing.expect(t, ok)
		testing.expect_value(t, parsed.kind, tc.kind)
		testing.expect_value(t, parsed.code, tc.code)
		testing.expect_value(t, parsed.message, "provider message")
		testing.expect_value(t, parsed.data, `{"detail":1}`)
		source := err.(Rpc_Error)
		testing.expect(t, raw_data(parsed.message) == raw_data(source.message))
		testing.expect(t, raw_data(parsed.data) == raw_data(source.data))
		error_destroy(&err)
	}
}

@(test)
test_provider_error_non_rpc_and_empty_fields :: proc(t: ^testing.T) {
	non_rpc := []Error{
		nil,
		Transport_Error.Not_Configured,
		Transport_Error.Ws_Failed,
		Decode_Error.Invalid_Json,
		Decode_Error.Wrong_Type,
	}
	for err in non_rpc {
		_, ok := provider_error_parse(err)
		testing.expect(t, !ok)
	}

	err: Error = Rpc_Error{code = 4001}
	parsed, ok := provider_error_parse(err)
	testing.expect(t, ok)
	testing.expect_value(t, parsed.kind, Provider_Error_Kind.User_Rejected)
	testing.expect_value(t, len(parsed.message), 0)
	testing.expect_value(t, len(parsed.data), 0)
	error_destroy(&err)
}
