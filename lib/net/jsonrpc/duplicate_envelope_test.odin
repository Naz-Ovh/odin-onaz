// Duplicate top-level JSON-RPC envelope key rejection tests.
package jsonrpc

import "core:strings"
import "core:testing"

@(test)
test_duplicate_envelope_keys_rejected :: proc(t: ^testing.T) {
	bad := []string{
		`{"jsonrpc":"2.0","jsonrpc":"2.0","id":1,"result":null}`,
		`{"jsonrpc":"2.0","json\u0072pc":"2.0","id":1,"result":null}`,
		`{"jsonrpc":"2.0","id":1,"id":2,"result":null}`,
		"{\"jsonrpc\":\"2.0\",\"id\":1,\"\\u0069d\":2,\"result\":null}",
		`{"jsonrpc":"2.0","id":1,"result":1,"result":2}`,
		`{"jsonrpc":"2.0","id":1,"result":1,"res\u0075lt":2}`,
		`{"jsonrpc":"2.0","id":1,"error":{"code":1,"message":"a"},"error":{"code":2,"message":"b"}}`,
		`{"jsonrpc":"2.0","id":1,"error":{"code":1,"message":"a"},"\u0065rror":{"code":2,"message":"b"}}`,
	}
	for s in bad {
		r, err := parse_response(s)
		testing.expect_value(t, err, Error(Decode_Error.Invalid_Envelope))
		rpc_response_destroy(&r)
		sb := strings.builder_make()
		strings.write_byte(&sb, '[')
		strings.write_string(&sb, s)
		strings.write_byte(&sb, ']')
		batch, berr := parse_batch_responses(strings.to_string(sb))
		strings.builder_destroy(&sb)
		testing.expect_value(t, berr, Error(Decode_Error.Invalid_Envelope))
		batch_responses_destroy(&batch)
	}
	ok, err := parse_response(`{"jsonrpc":"2.0","id":1,"result":1,"extra":2}`)
	testing.expect(t, err == nil)
	rpc_response_destroy(&ok)
}
