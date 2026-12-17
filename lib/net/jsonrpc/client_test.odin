package jsonrpc

import "base:runtime"
import "core:strings"
import "core:testing"

@(test)
test_mock_call_and_batch :: proc(t: ^testing.T) {
	entries := []Mock_Entry{
		{method = "hello", params = `["world"]`, response = `{"jsonrpc":"2.0","id":0,"result":"hi"}`},
		{method = "number", response = `{"jsonrpc":"2.0","id":0,"result":42}`},
	}
	c := client_init(Mock_Transport{entries = entries, reverse_batch = true})
	defer client_destroy(&c)
	result, err := call(&c, "hello", `["world"]`)
	testing.expect(t, err == nil)
	testing.expect_value(t, result, `"hi"`)
	delete(result)
	_, invalid := call(&c, "hello", `{}`)
	testing.expect(t, invalid == Decode_Error.Wrong_Type)
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	batch_begin(&b)
	request_begin(&b, 7, "hello")
	param_string(&b, "world")
	request_end(&b)
	request_begin(&b, 8, "number")
	request_end(&b)
	batch_end(&b)
	responses, berr := call_batch(&c, b.buf[:])
	testing.expect(t, berr == nil)
	defer batch_responses_destroy(&responses)
	r, ok := batch_response_find(responses, 8)
	testing.expect(t, ok && r.result == "42")
}

@(test)
test_batch_id_validation_and_cap :: proc(t: ^testing.T) {
	ids := []u64{1, 2}
	responses := []Rpc_Response{{id = 1}, {id = 1}}
	testing.expect(t, !batch_ids_match(ids, responses))
	bad := `[{"jsonrpc":"2.0","id":1,"method":"x","params":[]},{"jsonrpc":"2.0","id":1,"method":"y","params":[]}]`
	parsed, err := batch_request_ids(bad)
	testing.expect(t, err == Decode_Error.Invalid_Id)
	delete(parsed)
	empty, empty_err := parse_batch_responses("[]")
	testing.expect(t, empty_err == nil && len(empty) == 0)
	batch_responses_destroy(&empty)
	entries := []Mock_Entry{{method = "x", response = `{"jsonrpc":"2.0","id":0,"result":12345}`}}
	c := client_init(Mock_Transport{entries = entries})
	defer client_destroy(&c)
	c.max_response_bytes = 4
	_, cap_err := call(&c, "x", "[]")
	testing.expect(t, cap_err == Transport_Error.Response_Too_Large)
}

@(private)
Test_Frames :: struct {
	frames: []string,
	index: int,
	numeric_unsubscribe: bool,
}

@(private)
test_send :: proc(user: rawptr, text: string) -> Error {
	state := (^Test_Frames)(user)
	if strings.contains(text, `"method":"stop"`) && strings.contains(text, `"params":[123]`) {
		state.numeric_unsubscribe = true
	}
	return nil
}

@(private)
test_recv :: proc(user: rawptr, allocator: runtime.Allocator) -> ([]u8, Error) {
	state := (^Test_Frames)(user)
	if state.index >= len(state.frames) {
		return nil, Transport_Error.Ws_Failed
	}
	frame := state.frames[state.index]
	state.index += 1
	out, err := make([]u8, len(frame), allocator)
	if err != nil {
		return nil, Decode_Error.Allocation_Failed
	}
	copy(out, transmute([]u8)frame)
	return out, nil
}

@(test)
test_ws_subscription_interleaving :: proc(t: ^testing.T) {
	frames := Test_Frames{frames = []string{
		`{"jsonrpc":"2.0","method":"updates","params":{"subscription":"sub","result":{"n":1}}}`,
		`{"jsonrpc":"2.0","id":1,"result":"sub"}`,
		`{"jsonrpc":"2.0","id":2,"result":true}`,
	}}
	transport := ws_transport_init_frames(Ws_Frame_Source{user = &frames, send_text = test_send, recv_text = test_recv})
	c := client_init(transport)
	defer client_destroy(&c)
	id, err := subscribe(&c, "watch", `[]`)
	testing.expect(t, err == nil && id == `"sub"`)
	defer delete(id)
	result, next_err := notification_next(&c, id)
	testing.expect(t, next_err == nil && result == `{"n":1}`)
	delete(result)
	testing.expect(t, unsubscribe(&c, "stop", id) == nil)
}

@(test)
test_numeric_subscription_id :: proc(t: ^testing.T) {
	frames := Test_Frames{frames = []string{
		`{"jsonrpc":"2.0","id":1,"result":123}`,
		`{"jsonrpc":"2.0","method":"updates","params":{"subscription":123,"result":7}}`,
		`{"jsonrpc":"2.0","id":2,"result":true}`,
	}}
	transport := ws_transport_init_frames(Ws_Frame_Source{user = &frames, send_text = test_send, recv_text = test_recv})
	c := client_init(transport)
	defer client_destroy(&c)
	id, err := subscribe(&c, "watch", `[]`)
	testing.expect(t, err == nil && id == "123")
	defer delete(id)
	result, next_err := notification_next(&c, id)
	testing.expect(t, next_err == nil && result == "7")
	delete(result)
	testing.expect(t, unsubscribe(&c, "stop", id) == nil)
	testing.expect(t, frames.numeric_unsubscribe)
}

@(test)
test_notification_queue_full :: proc(t: ^testing.T) {
	frames := Test_Frames{frames = []string{
		`{"jsonrpc":"2.0","method":"updates","params":{"subscription":1,"result":7}}`,
		`{"jsonrpc":"2.0","method":"updates","params":{"subscription":2,"result":8}}`,
		`{"jsonrpc":"2.0","id":1,"result":true}`,
	}}
	options := Ws_Transport_Options{queue_capacity = 1}
	transport := ws_transport_init_frames(Ws_Frame_Source{user = &frames, send_text = test_send, recv_text = test_recv}, options)
	c := client_init(transport)
	defer client_destroy(&c)
	_, err := call(&c, "example", `[]`)
	testing.expect(t, err == Transport_Error.Subscription_Queue_Full)
}

@(private)
wrong_ids :: proc(user: rawptr, request: []u8, allocator: runtime.Allocator) -> ([]u8, Error) {
	_ = user
	_ = request
	out, ok := clone_bytes_alloc(`[{"jsonrpc":"2.0","id":1,"result":1},{"jsonrpc":"2.0","id":1,"result":2}]`, allocator)
	if !ok {
		return nil, Decode_Error.Allocation_Failed
	}
	return out, nil
}

@(test)
test_batch_rejects_duplicate_response_ids :: proc(t: ^testing.T) {
	c := client_init(Custom_Transport{send = wrong_ids})
	defer client_destroy(&c)
	request := `[{"jsonrpc":"2.0","id":1,"method":"a","params":[]},{"jsonrpc":"2.0","id":2,"method":"b","params":[]}]`
	result, err := call_batch(&c, transmute([]u8)request)
	testing.expect(t, err == Decode_Error.Invalid_Id && result == nil)
}

// JSON-RPC 2.0 specification, section 7: positional-parameter example.
@(test)
test_specification_subtract_example :: proc(t: ^testing.T) {
	entries := []Mock_Entry{{
		method = "subtract",
		params = `[42,23]`,
		response = `{"jsonrpc":"2.0","result":19,"id":1}`,
	}}
	c := client_init(Mock_Transport{entries = entries})
	defer client_destroy(&c)
	result, err := call(&c, "subtract", `[42,23]`)
	testing.expect(t, err == nil && result == "19")
	delete(result)
}
