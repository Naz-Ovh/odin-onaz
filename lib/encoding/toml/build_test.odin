// Focused tests for procedural TOML Document construction via Builder: every
// value Kind, nested tables, arrays of tables, builder->emit->parse equality,
// and builder error/validation paths.
package toml

import "core:math"
import "core:testing"

@(test)
test_builder_all_value_kinds :: proc(t: ^testing.T) {
	b: Builder
	testing.expect(t, builder_init(&b) == .Ok)
	defer builder_destroy(&b)

	testing.expect(t, builder_put_string(&b, "plain", "hello world") == .Ok)
	testing.expect(t, builder_put_string(&b, "escaped", "line1\nline2\t\"quoted\"") == .Ok)
	testing.expect(t, builder_put_int(&b, "neg_int", -42) == .Ok)
	testing.expect(t, builder_put_int(&b, "zero_int", 0) == .Ok)
	testing.expect(t, builder_put_float(&b, "pi", 3.25) == .Ok)
	testing.expect(t, builder_put_float(&b, "pos_inf", math.inf_f64(1)) == .Ok)
	testing.expect(t, builder_put_float(&b, "neg_inf", math.inf_f64(-1)) == .Ok)
	testing.expect(t, builder_put_float(&b, "not_num", math.nan_f64()) == .Ok)
	testing.expect(t, builder_put_bool(&b, "enabled", true) == .Ok)

	dt_off := Datetime{year = 2026, month = 4, day = 15, hour = 8, minute = 30, second = 5, nanosecond = 120_000_000, offset_seconds = -18000}
	dt_loc := Datetime{year = 2026, month = 4, day = 15, hour = 8, minute = 30, second = 5}
	d_loc := Datetime{year = 2026, month = 4, day = 15}
	t_loc := Datetime{hour = 21, minute = 45, second = 9}
	testing.expect(t, builder_put_datetime(&b, "dt_off", .Datetime_Offset, dt_off) == .Ok)
	testing.expect(t, builder_put_datetime(&b, "dt_loc", .Datetime_Local, dt_loc) == .Ok)
	testing.expect(t, builder_put_datetime(&b, "d_loc", .Date_Local, d_loc) == .Ok)
	testing.expect(t, builder_put_datetime(&b, "t_loc", .Time_Local, t_loc) == .Ok)

	testing.expect(t, builder_open_inline_array(&b, "nums") == .Ok)
	testing.expect(t, builder_put_int(&b, "", 10) == .Ok)
	testing.expect(t, builder_put_int(&b, "", 20) == .Ok)
	testing.expect(t, builder_close(&b) == .Ok)

	testing.expect(t, builder_open_inline_array(&b, "inline_objs") == .Ok)
	testing.expect(t, builder_open_table(&b, "") == .Ok)
	testing.expect(t, builder_put_string(&b, "tag", "x") == .Ok)
	testing.expect(t, builder_close(&b) == .Ok)
	testing.expect(t, builder_close(&b) == .Ok)

	doc, fst := builder_finish(&b)
	testing.expect(t, fst == .Ok)
	defer document_destroy(&doc)

	expected_json, ejst := emit_json(&doc)
	testing.expect(t, ejst == .Ok)
	defer delete(expected_json)

	text, est := emit(&doc)
	testing.expect(t, est == .Ok)
	defer delete(text)

	reparsed, pst := parse(text)
	testing.expect(t, pst == .Ok)
	defer document_destroy(&reparsed)

	got_json, gjst := emit_json(&reparsed)
	testing.expect(t, gjst == .Ok)
	defer delete(got_json)
	testing.expect(t, got_json == expected_json)
}

@(test)
test_builder_nested_tables_and_aot :: proc(t: ^testing.T) {
	b: Builder
	testing.expect(t, builder_init(&b) == .Ok)
	defer builder_destroy(&b)

	testing.expect(t, builder_open_table(&b, "app") == .Ok)
	testing.expect(t, builder_put_string(&b, "name", "fdm") == .Ok)
	testing.expect(t, builder_open_table(&b, "tls") == .Ok)
	testing.expect(t, builder_put_bool(&b, "strict", true) == .Ok)
	testing.expect(t, builder_close(&b) == .Ok)
	testing.expect(t, builder_close(&b) == .Ok)

	testing.expect(t, builder_open_array(&b, "routes") == .Ok)
	for i in 0 ..< 2 {
		testing.expect(t, builder_open_table(&b, "") == .Ok)
		testing.expect(t, builder_put_int(&b, "id", i64(i + 1)) == .Ok)
		testing.expect(t, builder_open_inline_array(&b, "ports") == .Ok)
		testing.expect(t, builder_put_int(&b, "", 80) == .Ok)
		testing.expect(t, builder_put_int(&b, "", 443) == .Ok)
		testing.expect(t, builder_close(&b) == .Ok)
		testing.expect(t, builder_close(&b) == .Ok)
	}
	testing.expect(t, builder_close(&b) == .Ok)

	doc, fst := builder_finish(&b)
	testing.expect(t, fst == .Ok)
	defer document_destroy(&doc)

	text, est := emit(&doc)
	testing.expect(t, est == .Ok)
	defer delete(text)

	reparsed, pst := parse(text)
	testing.expect(t, pst == .Ok)
	defer document_destroy(&reparsed)

	want_json, wjst := emit_json(&doc)
	got_json, gjst := emit_json(&reparsed)
	testing.expect(t, wjst == .Ok && gjst == .Ok)
	defer delete(want_json)
	defer delete(got_json)
	testing.expect(t, got_json == want_json)

	strict, sok := as_bool(seek(document_root(&reparsed), "app.tls.strict"))
	testing.expect(t, sok && strict)
	routes := table_get(document_root(&reparsed), "routes")
	testing.expect(t, array_len(routes) == 2)
}

@(test)
test_builder_validation_and_errors :: proc(t: ^testing.T) {
	b: Builder
	testing.expect(t, builder_close(&b) == .Err_State)

	testing.expect(t, builder_init(&b) == .Ok)
	defer builder_destroy(&b)

	testing.expect(t, builder_close(&b) == .Err_State)
	testing.expect(t, builder_put_int(&b, "x", 1) == .Ok)
	testing.expect(t, builder_put_int(&b, "x", 2) == .Err_Arg)

	bad_dt := Datetime{year = 2026, month = 2, day = 30}
	testing.expect(t, builder_put_datetime(&b, "bad", .Date_Local, bad_dt) == .Err_Arg)
	testing.expect(t, builder_put_datetime(&b, "bad_kind", .String, bad_dt) == .Err_Arg)

	testing.expect(t, builder_open_table(&b, "open_tbl") == .Ok)
	bad_doc, fst := builder_finish(&b)
	testing.expect(t, fst == .Err_State)
	document_destroy(&bad_doc)

	testing.expect(t, builder_close(&b) == .Ok)
	doc, ok_st := builder_finish(&b)
	testing.expect(t, ok_st == .Ok)
	document_destroy(&doc)
}
