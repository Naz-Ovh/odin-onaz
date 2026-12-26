// Request_Builder ownership, capacity, and allocation-failure sweep tests.
package jsonrpc

import "base:runtime"
import "core:mem"
import "core:strings"
import "core:testing"

@(private)
Rb_Alloc_State :: struct {
	track:   ^mem.Tracking_Allocator,
	fail_at: int,
	calls:   int,
}

@(private)
rb_alloc_proc :: proc(
	ad: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> ([]u8, runtime.Allocator_Error) {
	st := (^Rb_Alloc_State)(ad)
	is_alloc := mode == .Alloc || mode == .Alloc_Non_Zeroed || mode == .Resize || mode == .Resize_Non_Zeroed
	if is_alloc {
		idx := st.calls
		st.calls += 1
		if st.fail_at >= 0 && idx == st.fail_at {
			return nil, .Out_Of_Memory
		}
	}
	backing := mem.tracking_allocator(st.track)
	return backing.procedure(backing.data, mode, size, alignment, old_memory, old_size, location)
}

@(private)
rb_alloc :: proc(st: ^Rb_Alloc_State) -> runtime.Allocator {
	return runtime.Allocator{procedure = rb_alloc_proc, data = st}
}

@(test)
test_request_builder_hands_over_exact_buffer :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	state := Rb_Alloc_State{track = &track, fail_at = -1}
	alloc := rb_alloc(&state)
	rb: Request_Builder
	request_builder_init(&rb, alloc)
	defer request_builder_destroy(&rb)
	testing.expect(t, !request_builder_failed(&rb))
	b := request_builder_builder(&rb)
	request_begin(b, 1, "eth_chainId")
	request_end(b)
	text, err := request_builder_finish(&rb)
	testing.expect(t, err == nil)
	testing.expect_value(t, text, `{"jsonrpc":"2.0","id":1,"method":"eth_chainId","params":[]}`)
	testing.expect(t, state.calls <= 2)
	testing.expect_value(t, track.peak_memory_allocated, i64(REQUEST_BUILDER_INITIAL_CAPACITY))
	delete(text, alloc)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(private)
Rb_Transport_State :: struct {
	called:         bool,
	calls_at_send:  int,
	alloc_state:    ^Rb_Alloc_State,
	response:       string,
}

@(private)
rb_transport_send :: proc(user: rawptr, request: []u8, allocator: runtime.Allocator) -> ([]u8, Error) {
	_ = request
	st := (^Rb_Transport_State)(user)
	st.called = true
	st.calls_at_send = st.alloc_state.calls
	out, err := make([]u8, len(st.response), allocator)
	if err != nil {
		return nil, Decode_Error.Allocation_Failed
	}
	copy(out, st.response)
	return out, nil
}

@(test)
test_single_call_allocation_failure_sends_nothing :: proc(t: ^testing.T) {
	response := `{"jsonrpc":"2.0","id":1,"result":"ok"}`
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	state := Rb_Alloc_State{track = &track, fail_at = -1}
	alloc := rb_alloc(&state)
	ts := Rb_Transport_State{alloc_state = &state, response = response}
	c := client_init(Custom_Transport{user = &ts, send = rb_transport_send})
	defer client_destroy(&c)
	result, err := call(&c, "hello", "[]", alloc)
	testing.expect(t, err == nil)
	testing.expect_value(t, result, `"ok"`)
	build_calls := ts.calls_at_send
	testing.expect(t, build_calls > 0)
	if len(result) > 0 { delete(result, alloc) }
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)

	for fail_idx in 0 ..< build_calls {
		track2: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track2, context.allocator)
		state2 := Rb_Alloc_State{track = &track2, fail_at = fail_idx}
		alloc2 := rb_alloc(&state2)
		ts2 := Rb_Transport_State{alloc_state = &state2, response = response}
		c2 := client_init(Custom_Transport{user = &ts2, send = rb_transport_send})
		res2, err2 := call(&c2, "hello", "[]", alloc2)
		testing.expect_value(t, err2, Error(Decode_Error.Allocation_Failed))
		testing.expect_value(t, len(res2), 0)
		testing.expect(t, !ts2.called)
		client_destroy(&c2)
		testing.expect_value(t, len(track2.allocation_map), 0)
		testing.expect_value(t, len(track2.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track2)
	}
}

@(private)
build_batch_request :: proc(rb: ^Request_Builder, alloc: runtime.Allocator) -> (string, Error) {
	request_builder_init(rb, alloc)
	b := request_builder_builder(rb)
	batch_begin(b)
	request_begin(b, 1, "one")
	request_end(b)
	request_begin(b, 2, "two")
	request_end(b)
	batch_end(b)
	return request_builder_finish(rb)
}

@(test)
test_batch_builder_allocation_failure_sends_nothing :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	state := Rb_Alloc_State{track = &track, fail_at = -1}
	alloc := rb_alloc(&state)
	rb: Request_Builder
	text, err := build_batch_request(&rb, alloc)
	testing.expect(t, err == nil)
	testing.expect(t, len(text) > 0)
	build_calls := state.calls
	request_builder_destroy(&rb)
	if len(text) > 0 { delete(text, alloc) }
	testing.expect_value(t, len(track.allocation_map), 0)

	for fail_idx in 0 ..< build_calls {
		track2: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track2, context.allocator)
		state2 := Rb_Alloc_State{track = &track2, fail_at = fail_idx}
		alloc2 := rb_alloc(&state2)
		ts := Rb_Transport_State{alloc_state = &state2, response = `[]`}
		c := client_init(Custom_Transport{user = &ts, send = rb_transport_send})
		rb2: Request_Builder
		out2, err2 := build_batch_request(&rb2, alloc2)
		if err2 == nil {
			_, _ = call_batch(&c, transmute([]u8)out2, alloc2)
		}
		testing.expect_value(t, err2, Error(Decode_Error.Allocation_Failed))
		testing.expect_value(t, len(out2), 0)
		testing.expect(t, !ts.called)
		request_builder_destroy(&rb2)
		client_destroy(&c)
		testing.expect_value(t, len(track2.allocation_map), 0)
		testing.expect_value(t, len(track2.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track2)
	}
}

@(private)
Rb_Ws_Frames :: struct {
	response:      string,
	sent:          bool,
	calls_at_send: int,
	alloc_state:   ^Rb_Alloc_State,
	send_calls:    int,
}

@(private)
rb_ws_send :: proc(user: rawptr, text: string) -> Error {
	_ = text
	st := (^Rb_Ws_Frames)(user)
	st.sent = true
	st.send_calls += 1
	st.calls_at_send = st.alloc_state.calls
	return nil
}

@(private)
rb_ws_recv :: proc(user: rawptr, allocator: runtime.Allocator) -> ([]u8, Error) {
	st := (^Rb_Ws_Frames)(user)
	out, err := make([]u8, len(st.response), allocator)
	if err != nil {
		return nil, Decode_Error.Allocation_Failed
	}
	copy(out, st.response)
	return out, nil
}

@(test)
test_subscription_request_allocation_failure_sends_nothing :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	state := Rb_Alloc_State{track = &track, fail_at = -1}
	alloc := rb_alloc(&state)
	frames := Rb_Ws_Frames{}
	frames.response = `{"jsonrpc":"2.0","id":1,"result":true}`
	frames.alloc_state = &state
	transport := ws_transport_init_frames(Ws_Frame_Source{
		user = &frames,
		send_text = rb_ws_send,
		recv_text = rb_ws_recv,
	})
	c := client_init(transport)
	defer client_destroy(&c)
	err := unsubscribe(&c, "stop", `"sub"`, alloc)
	testing.expect(t, err == nil)
	build_calls := frames.calls_at_send
	testing.expect(t, build_calls > 0)
	testing.expect_value(t, len(track.allocation_map), 0)

	for fail_idx in 0 ..< build_calls {
		track2: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track2, context.allocator)
		state2 := Rb_Alloc_State{track = &track2, fail_at = fail_idx}
		alloc2 := rb_alloc(&state2)
		frames2 := Rb_Ws_Frames{}
		frames2.response = frames.response
		frames2.alloc_state = &state2
		transport2 := ws_transport_init_frames(Ws_Frame_Source{
			user = &frames2,
			send_text = rb_ws_send,
			recv_text = rb_ws_recv,
		})
		c2 := client_init(transport2)
		err2 := unsubscribe(&c2, "stop", `"sub"`, alloc2)
		testing.expect_value(t, err2, Error(Decode_Error.Allocation_Failed))
		testing.expect(t, !frames2.sent)
		client_destroy(&c2)
		testing.expect_value(t, len(track2.allocation_map), 0)
		testing.expect_value(t, len(track2.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track2)
	}
}

@(test)
test_request_begin_skips_reservation_with_existing_capacity :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	state := Rb_Alloc_State{track = &track, fail_at = -1}
	alloc := rb_alloc(&state)
	b := strings.builder_make_len_cap(0, 64, alloc)
	defer strings.builder_destroy(&b)
	state.calls = 0
	request_begin(&b, 1, "eth_chainId")
	request_end(&b)
	testing.expect_value(t, state.calls, 0)
	testing.expect_value(t, cap(b.buf), 64)
	testing.expect_value(t, strings.to_string(b), `{"jsonrpc":"2.0","id":1,"method":"eth_chainId","params":[]}`)
}
