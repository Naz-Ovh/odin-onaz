// Allocation-parity checks across every start length at capacity 160.
package jsonrpc

import "base:runtime"
import "core:mem"
import "core:strings"
import "core:testing"

@(private)
Compat_Json_Case :: enum u8 {
	Raw_Small,
	Raw_Large,
	Null,
	Bool_True,
	Bool_False,
	String_Small,
	String_Large,
	Int_Small,
	Int_Large,
	Uint_Small,
	Uint_Large,
	Array_Begin,
	Array_End,
	Object_Begin,
	Object_End,
	Key_Small,
	Key_Large,
	Request_Begin,
	Request_End,
}

@(private)
COMPAT_JSON_LARGE :: "a long string value with \"quotes\", backslashes \\, newlines \n and enough bytes to cross small copies 0123456789abcdefghijklmnopqrstuvwxyz"

@(private)
compat_apply_legacy_json :: proc(b: ^strings.Builder, c: Compat_Json_Case) {
	switch c {
	case .Raw_Small:
		legacy_param_raw(b, "null")
	case .Raw_Large:
		legacy_param_raw(b, `{"a":[1,2,3]}`)
	case .Null:
		legacy_param_null(b)
	case .Bool_True:
		legacy_param_bool(b, true)
	case .Bool_False:
		legacy_param_bool(b, false)
	case .String_Small:
		legacy_param_string(b, "x")
	case .String_Large:
		legacy_param_string(b, COMPAT_JSON_LARGE)
	case .Int_Small:
		legacy_param_int(b, -7)
	case .Int_Large:
		legacy_param_int(b, min(i64))
	case .Uint_Small:
		legacy_param_uint(b, 7)
	case .Uint_Large:
		legacy_param_uint(b, max(u64))
	case .Array_Begin:
		legacy_param_array_begin(b)
	case .Array_End:
		legacy_param_array_end(b)
	case .Object_Begin:
		legacy_param_object_begin(b)
	case .Object_End:
		legacy_param_object_end(b)
	case .Key_Small:
		legacy_object_key(b, "k")
	case .Key_Large:
		legacy_object_key(b, "a long key with \"quotes\" and \\ slash and more tail bytes")
	case .Request_Begin:
		legacy_request_begin(b, max(u64), "eth_getBalance")
	case .Request_End:
		legacy_request_end(b)
	}
}

@(private)
compat_apply_new_json :: proc(b: ^strings.Builder, c: Compat_Json_Case) {
	switch c {
	case .Raw_Small:
		param_raw(b, "null")
	case .Raw_Large:
		param_raw(b, `{"a":[1,2,3]}`)
	case .Null:
		param_null(b)
	case .Bool_True:
		param_bool(b, true)
	case .Bool_False:
		param_bool(b, false)
	case .String_Small:
		param_string(b, "x")
	case .String_Large:
		param_string(b, COMPAT_JSON_LARGE)
	case .Int_Small:
		param_int(b, -7)
	case .Int_Large:
		param_int(b, min(i64))
	case .Uint_Small:
		param_uint(b, 7)
	case .Uint_Large:
		param_uint(b, max(u64))
	case .Array_Begin:
		param_array_begin(b)
	case .Array_End:
		param_array_end(b)
	case .Object_Begin:
		param_object_begin(b)
	case .Object_End:
		param_object_end(b)
	case .Key_Small:
		write_object_key(b, "k")
	case .Key_Large:
		write_object_key(b, "a long key with \"quotes\" and \\ slash and more tail bytes")
	case .Request_Begin:
		request_begin(b, max(u64), "eth_getBalance")
	case .Request_End:
		request_end(b)
	}
}

@(private)
compat_make_start_builder :: proc(start: int, alloc: runtime.Allocator) -> strings.Builder {
	b := strings.builder_make_len_cap(start, 160, alloc)
	for i in 0 ..< start {
		// #no_bounds_check proof: len(b.buf) == start before filling.
		b.buf[i] = 'a'
	}
	return b
}

@(test)
test_jsonrpc_params_do_not_grow_earlier_than_legacy :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	state := Rb_Alloc_State{track = &track, fail_at = -1}
	alloc := rb_alloc(&state)
	for start in 0 ..= 160 {
		for c in Compat_Json_Case {
			ob := compat_make_start_builder(start, alloc)
			state.calls = 0
			compat_apply_legacy_json(&ob, c)
			old_calls := state.calls
			strings.builder_destroy(&ob)
			nb := compat_make_start_builder(start, alloc)
			state.calls = 0
			compat_apply_new_json(&nb, c)
			new_calls := state.calls
			strings.builder_destroy(&nb)
			if old_calls == 0 {
				testing.expectf(t, new_calls == 0, "start=%d case=%v new_calls=%d", start, c, new_calls)
			}
			testing.expectf(t, new_calls <= old_calls, "start=%d case=%v old=%d new=%d", start, c, old_calls, new_calls)
		}
	}
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}
