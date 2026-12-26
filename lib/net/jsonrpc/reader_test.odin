package jsonrpc

import "core:mem"
import "core:testing"
import njson "onaz:encoding/njson"

@(test)
test_response_reader_result_orders :: proc(t: ^testing.T) {
	raw := `{"jsonrpc":"2.0","result":{"ok":true},"id":1,"extra":[1,2]}`
	r: Response_Reader = ---
	terr := response_open_into(&r, raw, 1, context.allocator)
	testing.expect(t, terr == nil)
	if terr != nil { return }
	c := r.cursor
	testing.expect(t, njson.cursor_skip(&c).code == .None)
	response_result_done(&r, c)
	testing.expect_value(t, response_result_length(&r), len(`{"ok":true}`))
	testing.expect(t, response_close(&r) == nil)

	err_raw := `{"jsonrpc":"2.0","error":{"code":-32000,"message":"boom","data":"0xdead"},"id":2}`
	r2: Response_Reader = ---
	oerr := response_open_into(&r2, err_raw, 2, context.allocator)
	testing.expect(t, oerr != nil)
	e: Error = oerr
	defer error_destroy(&e, context.allocator)
	if rerr, ok := oerr.(Rpc_Error); ok {
		testing.expect_value(t, rerr.code, i64(-32000))
		testing.expect_value(t, rerr.message, "boom")
		testing.expect_value(t, rerr.data, "0xdead")
	} else {
		testing.expect(t, false)
	}

	res_first := `{"result":"ok","id":1,"jsonrpc":"2.0"}`
	r3: Response_Reader = ---
	terr3 := response_open_into(&r3, res_first, 1, context.allocator)
	testing.expect(t, terr3 == nil)
	if terr3 == nil {
		c3 := r3.cursor
		testing.expect(t, njson.cursor_skip(&c3).code == .None)
		response_result_done(&r3, c3)
		testing.expect(t, response_close(&r3) == nil)
	}
}

@(test)
test_response_reader_close_failure_after_decode :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)

	raw := `{"jsonrpc":"2.0","id":1,"result":[1,2],"result":[3]}`
	r: Response_Reader = ---
	testing.expect(t, response_open_into(&r, raw, 1, ta) == nil)
	c := r.cursor
	testing.expect(t, njson.cursor_skip(&c).code == .None)
	response_result_done(&r, c)
	testing.expect_value(t, response_close(&r), Error(Decode_Error.Invalid_Envelope))

	raw_id := `{"jsonrpc":"2.0","result":null,"id":9}`
	r2: Response_Reader = ---
	testing.expect(t, response_open_into(&r2, raw_id, 1, ta) == nil)
	c2 := r2.cursor
	testing.expect(t, njson.cursor_skip(&c2).code == .None)
	response_result_done(&r2, c2)
	testing.expect_value(t, response_close(&r2), Error(Decode_Error.Invalid_Id))
}

@(test)
test_response_reader_skip_after_failed_decode :: proc(t: ^testing.T) {
	raw := `{"jsonrpc":"2.0","id":1,"result":{"bad":}}`
	r: Response_Reader = ---
	oerr := response_open_into(&r, raw, 1, context.allocator)
	testing.expect(t, oerr == nil)
	if oerr == nil {
		testing.expect_value(t, response_close(&r), Error(Decode_Error.Invalid_Json))
	}
}
