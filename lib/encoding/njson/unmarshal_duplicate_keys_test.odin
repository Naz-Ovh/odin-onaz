// Duplicate-key rejection and linear-time regression tests for direct unmarshal.
package njson

import "core:mem"
import "core:strings"
import "core:testing"
import "core:time"

@(test)
test_unmarshal_rejects_duplicate_struct_keys :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	Doc :: struct { s: string, n: int }
	src := "{\n  \"s\":\"first\",\n  \"s\":\"second\"\n}"
	d: Doc
	err := unmarshal_string(src, &d, UNMARSHAL_DEFAULT, alloc)
	testing.expect_value(t, err.kind, Unmarshal_Error_Kind.Duplicate_Key)
	testing.expect_value(t, err.line, 3)
	testing.expect_value(t, err.column, 3)
	testing.expect_value(t, d.s, "first")
	if len(d.s) > 0 { delete(d.s, alloc) }
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)

	d2: Doc
	esc_err := unmarshal_string(`{"s":"first","\u0073":"second"}`, &d2, UNMARSHAL_DEFAULT, alloc)
	testing.expect_value(t, esc_err.kind, Unmarshal_Error_Kind.Duplicate_Key)
	testing.expect_value(t, d2.s, "first")
	if len(d2.s) > 0 { delete(d2.s, alloc) }
	testing.expect_value(t, len(track.allocation_map), 0)
}

@(test)
test_unmarshal_rejects_nested_duplicates_and_skips_unknown_repeats :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	Inner :: struct { a: string }
	Doc :: struct { inner: Inner, ok: int }
	d: Doc
	err := unmarshal_string(`{"inner":{"a":"x","a":"y"}}`, &d, UNMARSHAL_DEFAULT, alloc)
	testing.expect_value(t, err.kind, Unmarshal_Error_Kind.Duplicate_Key)
	testing.expect_value(t, d.inner.a, "x")
	if len(d.inner.a) > 0 { delete(d.inner.a, alloc) }
	testing.expect_value(t, len(track.allocation_map), 0)

	u: Doc
	uerr := unmarshal_string(`{"unknown":1,"unknown":2,"ok":7}`, &u, UNMARSHAL_DEFAULT, alloc)
	testing.expect_value(t, uerr.kind, Unmarshal_Error_Kind.None)
	testing.expect_value(t, u.ok, 7)

	Out :: struct { a: int, b: int, c: int }
	o: Out
	oerr := unmarshal_string(`{"c":1,"b":2,"c":3}`, &o, UNMARSHAL_DEFAULT, alloc)
	testing.expect_value(t, oerr.kind, Unmarshal_Error_Kind.Duplicate_Key)
	testing.expect_value(t, o.c, 1)
	testing.expect_value(t, o.b, 2)
}

@(test)
test_unmarshal_map_duplicate_keys :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)

	m: map[string]string
	err := unmarshal_string(`{"a":"first","a":"second"}`, &m, UNMARSHAL_DEFAULT, alloc)
	testing.expect_value(t, err.kind, Unmarshal_Error_Kind.Duplicate_Key)
	testing.expect_value(t, m["a"], "first")
	for k, v in m {
		delete(k, alloc)
		delete(v, alloc)
	}
	delete(m)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)

	im: map[i32]int
	ierr := unmarshal_string(`{"1":10,"1":20}`, &im, UNMARSHAL_DEFAULT, alloc)
	testing.expect_value(t, ierr.kind, Unmarshal_Error_Kind.Duplicate_Key)
	testing.expect_value(t, im[1], 10)
	delete(im)
	testing.expect_value(t, len(track.allocation_map), 0)

	prefilled := make(map[string]int)
	prefilled["a"] = 0
	perr := unmarshal_string(`{"a":1,"a":2}`, &prefilled, UNMARSHAL_DEFAULT, alloc)
	testing.expect_value(t, perr.kind, Unmarshal_Error_Kind.None)
	testing.expect_value(t, prefilled["a"], 2)
	delete(prefilled)
}

@(private)
Ut_Linear_64 :: struct {
	f00: string,
	f01: string,
	f02: string,
	f03: string,
	f04: string,
	f05: string,
	f06: string,
	f07: string,
	f08: string,
	f09: string,
	f10: string,
	f11: string,
	f12: string,
	f13: string,
	f14: string,
	f15: string,
	f16: string,
	f17: string,
	f18: string,
	f19: string,
	f20: string,
	f21: string,
	f22: string,
	f23: string,
	f24: string,
	f25: string,
	f26: string,
	f27: string,
	f28: string,
	f29: string,
	f30: string,
	f31: string,
	f32: string,
	f33: string,
	f34: string,
	f35: string,
	f36: string,
	f37: string,
	f38: string,
	f39: string,
	f40: string,
	f41: string,
	f42: string,
	f43: string,
	f44: string,
	f45: string,
	f46: string,
	f47: string,
	f48: string,
	f49: string,
	f50: string,
	f51: string,
	f52: string,
	f53: string,
	f54: string,
	f55: string,
	f56: string,
	f57: string,
	f58: string,
	f59: string,
	f60: string,
	f61: string,
	f62: string,
	f63: string,
}

@(private)
ut_linear_free :: proc(d: ^Ut_Linear_64, alloc: mem.Allocator) {
	delete(d.f00, alloc)
	delete(d.f01, alloc)
	delete(d.f02, alloc)
	delete(d.f03, alloc)
	delete(d.f04, alloc)
	delete(d.f05, alloc)
	delete(d.f06, alloc)
	delete(d.f07, alloc)
	delete(d.f08, alloc)
	delete(d.f09, alloc)
	delete(d.f10, alloc)
	delete(d.f11, alloc)
	delete(d.f12, alloc)
	delete(d.f13, alloc)
	delete(d.f14, alloc)
	delete(d.f15, alloc)
	delete(d.f16, alloc)
	delete(d.f17, alloc)
	delete(d.f18, alloc)
	delete(d.f19, alloc)
	delete(d.f20, alloc)
	delete(d.f21, alloc)
	delete(d.f22, alloc)
	delete(d.f23, alloc)
	delete(d.f24, alloc)
	delete(d.f25, alloc)
	delete(d.f26, alloc)
	delete(d.f27, alloc)
	delete(d.f28, alloc)
	delete(d.f29, alloc)
	delete(d.f30, alloc)
	delete(d.f31, alloc)
	delete(d.f32, alloc)
	delete(d.f33, alloc)
	delete(d.f34, alloc)
	delete(d.f35, alloc)
	delete(d.f36, alloc)
	delete(d.f37, alloc)
	delete(d.f38, alloc)
	delete(d.f39, alloc)
	delete(d.f40, alloc)
	delete(d.f41, alloc)
	delete(d.f42, alloc)
	delete(d.f43, alloc)
	delete(d.f44, alloc)
	delete(d.f45, alloc)
	delete(d.f46, alloc)
	delete(d.f47, alloc)
	delete(d.f48, alloc)
	delete(d.f49, alloc)
	delete(d.f50, alloc)
	delete(d.f51, alloc)
	delete(d.f52, alloc)
	delete(d.f53, alloc)
	delete(d.f54, alloc)
	delete(d.f55, alloc)
	delete(d.f56, alloc)
	delete(d.f57, alloc)
	delete(d.f58, alloc)
	delete(d.f59, alloc)
	delete(d.f60, alloc)
	delete(d.f61, alloc)
	delete(d.f62, alloc)
	delete(d.f63, alloc)
}

@(test)
test_unmarshal_reversed_1mib_object_linear :: proc(t: ^testing.T) {
	alloc := context.allocator
	b: strings.Builder
	strings.builder_init(&b, alloc)
	value := strings.repeat("v", 16380, alloc)
	defer delete(value)
	strings.write_byte(&b, '{')
	for i := 63; i >= 0; i -= 1 {
		if i != 63 { strings.write_byte(&b, ',') }
		strings.write_string(&b, "\"f")
		if i < 10 { strings.write_byte(&b, '0') }
		strings.write_int(&b, i)
		strings.write_string(&b, "\":\"")
		strings.write_string(&b, value)
		strings.write_byte(&b, '"')
	}
	strings.write_byte(&b, '}')
	src := strings.to_string(b)
	testing.expect(t, len(src) >= 1024 * 1024)
	d: Ut_Linear_64
	start := time.tick_now()
	err := unmarshal_string(src, &d, UNMARSHAL_DEFAULT, alloc)
	elapsed := time.tick_since(start)
	testing.expect_value(t, err.kind, Unmarshal_Error_Kind.None)
	testing.expect_value(t, d.f00, value)
	testing.expect_value(t, d.f63, value)
	testing.expect(t, elapsed < 2 * time.Second)
	ut_linear_free(&d, alloc)
	strings.builder_destroy(&b)
}

@(test)
test_unmarshal_100k_repeated_key_rejected_early :: proc(t: ^testing.T) {
	alloc := context.allocator
	b: strings.Builder
	strings.builder_init(&b, alloc)
	strings.write_string(&b, `{"f00":"x"`)
	for _ in 0 ..< 100_000 {
		strings.write_string(&b, `,"f00":"x"`)
	}
	strings.write_byte(&b, '}')
	src := strings.to_string(b)
	d: Ut_Linear_64
	start := time.tick_now()
	err := unmarshal_string(src, &d, UNMARSHAL_DEFAULT, alloc)
	elapsed := time.tick_since(start)
	testing.expect_value(t, err.kind, Unmarshal_Error_Kind.Duplicate_Key)
	testing.expect_value(t, d.f00, "x")
	testing.expect(t, elapsed < 2 * time.Second)
	delete(d.f00, alloc)
	strings.builder_destroy(&b)
}

@(private)
Ut_Wide_65 :: struct {
	f00: int,
	f01: int,
	f02: int,
	f03: int,
	f04: int,
	f05: int,
	f06: int,
	f07: int,
	f08: int,
	f09: int,
	f10: int,
	f11: int,
	f12: int,
	f13: int,
	f14: int,
	f15: int,
	f16: int,
	f17: int,
	f18: int,
	f19: int,
	f20: int,
	f21: int,
	f22: int,
	f23: int,
	f24: int,
	f25: int,
	f26: int,
	f27: int,
	f28: int,
	f29: int,
	f30: int,
	f31: int,
	f32: int,
	f33: int,
	f34: int,
	f35: int,
	f36: int,
	f37: int,
	f38: int,
	f39: int,
	f40: int,
	f41: int,
	f42: int,
	f43: int,
	f44: int,
	f45: int,
	f46: int,
	f47: int,
	f48: int,
	f49: int,
	f50: int,
	f51: int,
	f52: int,
	f53: int,
	f54: int,
	f55: int,
	f56: int,
	f57: int,
	f58: int,
	f59: int,
	f60: int,
	f61: int,
	f62: int,
	f63: int,
	f64: int,
}

@(test)
test_unmarshal_wide_out_of_order_duplicate_keys :: proc(t: ^testing.T) {
	w: Ut_Wide_65
	err := unmarshal_string(`{"f64":1,"f63":2,"f00":3,"f64":4}`, &w, UNMARSHAL_DEFAULT, context.allocator)
	testing.expect_value(t, err.kind, Unmarshal_Error_Kind.Duplicate_Key)
	testing.expect_value(t, w.f64, 1)
	testing.expect_value(t, w.f63, 2)
	testing.expect_value(t, w.f00, 3)

	w2: Ut_Wide_65
	err2 := unmarshal_string(`{"f64":1,"f63":2,"f00":3}`, &w2, UNMARSHAL_DEFAULT, context.allocator)
	testing.expect_value(t, err2.kind, Unmarshal_Error_Kind.None)
	testing.expect_value(t, w2.f64, 1)
	testing.expect_value(t, w2.f63, 2)
	testing.expect_value(t, w2.f00, 3)
}
