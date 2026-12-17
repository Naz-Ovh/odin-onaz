// Tests for the flat-DOM JSON parser, DOM getters, iterators, error paths,
// leak freedom, and the on-disk JSONTestSuite parsing corpus.
package onaz_json

import "core:mem"
import "core:os"
import "core:testing"

@(private, require_results)
has_suffix :: proc(s, suffix: string) -> bool {
	if len(s) < len(suffix) {
		return false
	}
	return s[len(s) - len(suffix):] == suffix
}

@(private, require_results)
parse_ok :: proc(t: ^testing.T, src: string, opts := OPTS_DEFAULT) -> Document {
	doc, err := parse(src, opts)
	testing.expectf(t, err.code == .None, "parse(%q) failed: %v at offset %d", src, err.code, err.offset)
	return doc
}

@(test)
test_parse_scalars_and_object :: proc(t: ^testing.T) {
	src := "{\"null\":null,\"true\":true,\"false\":false,\"int\":-42,\"zero\":0," +
		"\"umax\":18446744073709551615,\"big\":9223372036854775808," +
		"\"imin\":-9223372036854775808,\"float\":1.5,\"exp\":-2.5e3," +
		"\"str\":\"hello\",\"esc\":\"a\\nb\"}"
	doc := parse_ok(t, src)
	defer document_destroy(&doc)
	testing.expect_value(t, doc.root, Node_Id(1))
	testing.expect(t, node_valid(&doc, doc.root))
	testing.expect(t, !node_valid(&doc, NO_NODE))
	testing.expect(t, !node_valid(&doc, Node_Id(9999)))
	testing.expect_value(t, node_kind(&doc, doc.root), Kind.Object)
	testing.expect_value(t, node_len(&doc, doc.root), 12)

	null_id, nok := object_get(&doc, doc.root, "null")
	testing.expect(t, nok)
	testing.expect_value(t, node_kind(&doc, null_id), Kind.Null)
	_, bad_bool := node_as_bool(&doc, null_id)
	testing.expect(t, !bad_bool)

	true_id, tok := object_get(&doc, doc.root, "true")
	testing.expect(t, tok)
	bv, bok := node_as_bool(&doc, true_id)
	testing.expect(t, bok && bv)
	false_id, fok := object_get(&doc, doc.root, "false")
	testing.expect(t, fok)
	fbv, fbok := node_as_bool(&doc, false_id)
	testing.expect(t, fbok && !fbv)

	int_id, iok := object_get(&doc, doc.root, "int")
	testing.expect(t, iok)
	iv, ivok := node_as_i64(&doc, int_id)
	testing.expect(t, ivok && iv == -42)
	_, u_neg_ok := node_as_u64(&doc, int_id)
	testing.expect(t, !u_neg_ok)

	zero_id, zok := object_get(&doc, doc.root, "zero")
	testing.expect(t, zok)
	zv, zvok := node_as_u64(&doc, zero_id)
	testing.expect(t, zvok && zv == 0)

	umax_id, uok := object_get(&doc, doc.root, "umax")
	testing.expect(t, uok)
	umax, umax_ok := node_as_u64(&doc, umax_id)
	testing.expect(t, umax_ok && umax == max(u64))
	_, umax_i_ok := node_as_i64(&doc, umax_id)
	testing.expect(t, !umax_i_ok)

	big_id, bok2 := object_get(&doc, doc.root, "big")
	testing.expect(t, bok2)
	big, big_ok := node_as_u64(&doc, big_id)
	testing.expect(t, big_ok && big == (u64(1) << 63))
	testing.expect_value(t, node_kind(&doc, big_id), Kind.Uint)

	imin_id, minok := object_get(&doc, doc.root, "imin")
	testing.expect(t, minok)
	imin, imin_ok := node_as_i64(&doc, imin_id)
	testing.expect(t, imin_ok && imin == min(i64))
	_, imin_u_ok := node_as_u64(&doc, imin_id)
	testing.expect(t, !imin_u_ok)

	float_id, flok := object_get(&doc, doc.root, "float")
	testing.expect(t, flok)
	fv, fvok := node_as_f64(&doc, float_id)
	testing.expect(t, fvok && fv == 1.5)
	exp_id, eok := object_get(&doc, doc.root, "exp")
	testing.expect(t, eok)
	ev, evok := node_as_f64(&doc, exp_id)
	testing.expect(t, evok && ev == -2500.0)

	str_id, sok := object_get(&doc, doc.root, "str")
	testing.expect(t, sok)
	sv, svok := node_as_string(&doc, str_id)
	testing.expect(t, svok && sv == "hello")
	esc_id, esok := object_get(&doc, doc.root, "esc")
	testing.expect(t, esok)
	esv, esvok := node_as_string(&doc, esc_id)
	testing.expect(t, esvok && esv == "a\nb")
	miss_id, miss_ok := object_get(&doc, doc.root, "missing")
	testing.expect(t, !miss_ok && miss_id == NO_NODE)
}

@(test)
test_parse_arrays_and_navigation :: proc(t: ^testing.T) {
	src := "{\"arr\":[10,{\"x\":[true,false]},30],\"nested\":{\"a\":1,\"b\":{\"c\":2}}," +
		"\"empty\":[],\"eo\":{}}"
	doc := parse_ok(t, src)
	defer document_destroy(&doc)
	testing.expect_value(t, node_len(&doc, doc.root), 4)

	obj_it := object_iter(&doc, doc.root)
	keys: [4]string
	key_idx := 0
	for {
		k, val_id, ok := object_iter_next(&obj_it)
		if !ok {
			break
		}
		testing.expectf(t, key_idx < len(keys), "too many object keys")
		if key_idx < len(keys) {
			keys[key_idx] = k
		}
		testing.expect(t, node_valid(&doc, val_id))
		key_idx += 1
	}
	testing.expect_value(t, key_idx, 4)
	testing.expect_value(t, keys[0], "arr")
	testing.expect_value(t, keys[1], "nested")
	testing.expect_value(t, keys[2], "empty")
	testing.expect_value(t, keys[3], "eo")

	arr_id, aok := object_get(&doc, doc.root, "arr")
	testing.expect(t, aok)
	testing.expect_value(t, node_kind(&doc, arr_id), Kind.Array)
	testing.expect_value(t, node_len(&doc, arr_id), 3)
	a0, a0ok := array_at(&doc, arr_id, 0)
	testing.expect(t, a0ok)
	v0, v0ok := node_as_i64(&doc, a0)
	testing.expect(t, v0ok && v0 == 10)
	a1, a1ok := array_at(&doc, arr_id, 1)
	testing.expect(t, a1ok)
	testing.expect_value(t, node_kind(&doc, a1), Kind.Object)
	a2, a2ok := array_at(&doc, arr_id, 2)
	testing.expect(t, a2ok)
	v2, v2ok := node_as_i64(&doc, a2)
	testing.expect(t, v2ok && v2 == 30)
	_, a3ok := array_at(&doc, arr_id, 3)
	testing.expect(t, !a3ok)
	_, aneg_ok := array_at(&doc, arr_id, -1)
	testing.expect(t, !aneg_ok)
	_, root_arr_ok := array_at(&doc, doc.root, 0)
	testing.expect(t, !root_arr_ok)

	x_id, xok := object_get(&doc, a1, "x")
	testing.expect(t, xok)
	xt, xtok := array_at(&doc, x_id, 0)
	testing.expect(t, xtok)
	xtv, xtbool := node_as_bool(&doc, xt)
	testing.expect(t, xtbool && xtv)
	xf, xfok := array_at(&doc, x_id, 1)
	testing.expect(t, xfok)
	xfv, xfbool := node_as_bool(&doc, xf)
	testing.expect(t, xfbool && !xfv)

	empty_id, emok := object_get(&doc, doc.root, "empty")
	testing.expect(t, emok)
	empty_it := array_iter(&doc, empty_id)
	_, empty_ok := array_iter_next(&empty_it)
	testing.expect(t, !empty_ok)
	_, empty_at_ok := array_at(&doc, empty_id, 0)
	testing.expect(t, !empty_at_ok)

	eo_id, eook := object_get(&doc, doc.root, "eo")
	testing.expect(t, eook)
	_, eo_val_ok := object_get(&doc, eo_id, "anything")
	testing.expect(t, !eo_val_ok)
	eo_it := object_iter(&doc, eo_id)
	_, _, eo_next_ok := object_iter_next(&eo_it)
	testing.expect(t, !eo_next_ok)

	nested_id, nok := object_get(&doc, doc.root, "nested")
	testing.expect(t, nok)
	b_id, bok := object_get(&doc, nested_id, "b")
	testing.expect(t, bok)
	c_id, cok := object_get(&doc, b_id, "c")
	testing.expect(t, cok)
	cv, cvok := node_as_i64(&doc, c_id)
	testing.expect(t, cvok && cv == 2)
	_, array_get_ok := object_get(&doc, arr_id, "x")
	testing.expect(t, !array_get_ok)
	_, miss_ok := object_get(&doc, doc.root, "missing_key")
	testing.expect(t, !miss_ok)
}

@(test)
test_parse_escapes_and_utf8 :: proc(t: ^testing.T) {
	doc := parse_ok(t, "\"a\\nb\\t\\u0041\\uD83D\\uDE00\"")
	defer document_destroy(&doc)
	s, ok := node_as_string(&doc, doc.root)
	testing.expect(t, ok)
	testing.expect_value(t, s, "a\nb\tA\xf0\x9f\x98\x80")

	key_doc := parse_ok(t, "{\"a\\nb\":1,\"emoji\\uD83D\\uDE00\":2}")
	defer document_destroy(&key_doc)
	v1, ok1 := object_get(&key_doc, key_doc.root, "a\nb")
	testing.expect(t, ok1)
	n1, n1ok := node_as_i64(&key_doc, v1)
	testing.expect(t, n1ok && n1 == 1)
	v2, ok2 := object_get(&key_doc, key_doc.root, "emoji\xf0\x9f\x98\x80")
	testing.expect(t, ok2)
	n2, n2ok := node_as_i64(&key_doc, v2)
	testing.expect(t, n2ok && n2 == 2)

	bad, berr := parse("\"\\uD800\"")
	testing.expect_value(t, berr.code, Error_Code.Escape)
	document_destroy(&bad)

	bad_utf8 := []u8{'"', 0xFF, '"'}
	ub, uerr := parse_bytes(bad_utf8)
	testing.expect_value(t, uerr.code, Error_Code.Utf8)
	document_destroy(&ub)

	type_doc := parse_ok(t, "[[],{},1]")
	defer document_destroy(&type_doc)
	_, kind_err := node_as_string(&type_doc, type_doc.root)
	testing.expect(t, !kind_err)
}

@(test)
test_parse_limits_and_errors :: proc(t: ^testing.T) {
	doc, empty_err := parse("")
	testing.expect_value(t, empty_err.code, Error_Code.Eof)
	document_destroy(&doc)

	ws_doc, ws_err := parse(" \t\r\n")
	testing.expect_value(t, ws_err.code, Error_Code.Eof)
	document_destroy(&ws_doc)

	tr_doc, tr_err := parse("{} trailing")
	testing.expect_value(t, tr_err.code, Error_Code.Trailing)
	document_destroy(&tr_doc)

	tr2_doc, tr2_err := parse("[1] 2")
	testing.expect_value(t, tr2_err.code, Error_Code.Trailing)
	document_destroy(&tr2_doc)

	lim_opts := OPTS_DEFAULT
	lim_opts.max_size = 2
	lim_doc, lim_err := parse("[1]", lim_opts)
	testing.expect_value(t, lim_err.code, Error_Code.Limit)
	document_destroy(&lim_doc)
	lim_opts.max_size = 3
	ok_doc, ok_err := parse("[1]", lim_opts)
	testing.expect_value(t, ok_err.code, Error_Code.None)
	document_destroy(&ok_doc)

	// 600 nested arrays: default depth rejects, explicit 600 succeeds through heap frames.
	buf: [1201]u8
	for k in 0 ..< 600 {
		buf[k] = '['
	}
	buf[600] = '0'
	for k in 0 ..< 600 {
		buf[601 + k] = ']'
	}
	deep_src := string(buf[:])
	deep_doc, deep_err := parse(deep_src)
	testing.expect_value(t, deep_err.code, Error_Code.Depth)
	document_destroy(&deep_doc)

	depth_opts := OPTS_DEFAULT
	depth_opts.max_depth = 600
	ok_deep, ok_deep_err := parse(deep_src, depth_opts)
	testing.expect_value(t, ok_deep_err.code, Error_Code.None)
	testing.expect_value(t, node_kind(&ok_deep, ok_deep.root), Kind.Array)
	document_destroy(&ok_deep)

	depth_opts.max_depth = 599
	short_deep, short_err := parse(deep_src, depth_opts)
	testing.expect_value(t, short_err.code, Error_Code.Depth)
	document_destroy(&short_deep)

	invalid_cases := []string{
		"[", "{", "{\"a\":}", "[1,]", "{\"a\":1,}", "[1,,2]", "01", "-", "1.",
		"tru", "falsee", "nullx", "\"unterminated", "{a:1}", "{\"a\" 1}",
	}
	for s in invalid_cases {
		idoc, ierr := parse(s)
		testing.expectf(t, ierr.code != .None, "expected failure for %q", s)
		document_destroy(&idoc)
	}
}

@(test)
test_parse_extensions_options :: proc(t: ^testing.T) {
	both := OPTS_DEFAULT
	both.allow_comments = true
	both.allow_trailing_comma = true
	src := "// header\n{\"a\": [1, 2,], /* mid */ \"b\": 3,}\n// tail"
	doc, err := parse(src, both)
	testing.expect_value(t, err.code, Error_Code.None)
	a_id, aok := object_get(&doc, doc.root, "a")
	testing.expect(t, aok)
	testing.expect_value(t, node_len(&doc, a_id), 2)
	b_id, bok := object_get(&doc, doc.root, "b")
	testing.expect(t, bok)
	bv, bvok := node_as_i64(&doc, b_id)
	testing.expect(t, bvok && bv == 3)
	document_destroy(&doc)

	comments_only := OPTS_DEFAULT
	comments_only.allow_comments = true
	c_doc, c_err := parse("[1, 2, /* comment */]", comments_only)
	testing.expect_value(t, c_err.code, Error_Code.Syntax)
	document_destroy(&c_doc)
	c_ok, c_ok_err := parse("/* c */ [1, /* x */ 2] // done", comments_only)
	testing.expect_value(t, c_ok_err.code, Error_Code.None)
	document_destroy(&c_ok)

	trailing_only := OPTS_DEFAULT
	trailing_only.allow_trailing_comma = true
	t_doc, t_err := parse("{\"a\": [1, 2,],}", trailing_only)
	testing.expect_value(t, t_err.code, Error_Code.None)
	document_destroy(&t_doc)
	_, bad_trailing := parse("[1, /* no comments */]", trailing_only)
	testing.expect_value(t, bad_trailing.code, Error_Code.Syntax)
	_, bad_comment := parse("[1] // no comments", trailing_only)
	testing.expect_value(t, bad_comment.code, Error_Code.Trailing)

	default_doc, default_err := parse("[1,]", OPTS_DEFAULT)
	testing.expect_value(t, default_err.code, Error_Code.Syntax)
	document_destroy(&default_doc)

	unterminated_doc, unterm_err := parse("[1] /* open", both)
	testing.expect_value(t, unterm_err.code, Error_Code.Syntax)
	document_destroy(&unterminated_doc)

	line_only_doc, line_err := parse("// only a comment\n", both)
	testing.expect_value(t, line_err.code, Error_Code.Eof)
	document_destroy(&line_only_doc)
}

@(test)
test_parse_bytes_borrows :: proc(t: ^testing.T) {
	bytes := []u8{'[', '1', ',', ' ', '"', 'x', '"', ']'}
	doc, err := parse_bytes(bytes)
	testing.expect_value(t, err.code, Error_Code.None)
	testing.expect_value(t, node_kind(&doc, doc.root), Kind.Array)
	s_id, sok := array_at(&doc, doc.root, 1)
	testing.expect(t, sok)
	s, s_ok := node_as_string(&doc, s_id)
	testing.expect(t, s_ok && s == "x")
	testing.expect(t, raw_data(s) == &bytes[5])
	document_destroy(&doc)
}

@(test)
test_parse_error_leaks :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)

	bad_cases := []string{
		"", "[", "{\"a\":}", "[\"\\uD800\"]", "[\"ok\\n\\uD800\"]",
		"[1,2", "{\"a\":1,}", "[1] x", "{\"a\":[\"long\\n\\u12\"]}",
		"[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[",
	}
	for s in bad_cases {
		doc, err := parse(s, OPTS_DEFAULT, alloc)
		testing.expectf(t, err.code != .None, "expected error for %q", s)
		if err.code == .None {
			document_destroy(&doc)
		}
	}
	valid := "{\"k\":[\"a\\nb\",1,2,3],\"z\":\"hello\"}"
	vdoc, verr := parse(valid, OPTS_DEFAULT, alloc)
	testing.expect_value(t, verr.code, Error_Code.None)
	if verr.code == .None {
		document_destroy(&vdoc)
	}

	buf: [1201]u8
	for k in 0 ..< 600 {
		buf[k] = '['
	}
	buf[600] = '0'
	for k in 0 ..< 600 {
		buf[601 + k] = ']'
	}
	opts := OPTS_DEFAULT
	opts.max_depth = 600
	h_doc, h_err := parse(string(buf[:]), opts, alloc)
	testing.expect_value(t, h_err.code, Error_Code.None)
	if h_err.code == .None {
		document_destroy(&h_doc)
	}
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
test_parse_json_test_suite :: proc(t: ^testing.T) {
	dir := "/tmp/onaz-json-ref/yyjson/test/data/json/test_parsing"
	infos, derr := os.read_all_directory_by_path(dir, context.allocator)
	if derr != nil {
		return
	}
	defer os.file_info_slice_delete(infos, context.allocator)
	checked := 0
	for info in infos {
		name := info.name
		if !has_suffix(name, ".json") || len(name) < 3 {
			continue
		}
		is_yes := name[0] == 'y' && name[1] == '_'
		is_no := name[0] == 'n' && name[1] == '_'
		if !is_yes && !is_no {
			continue
		}
		data, rerr := os.read_entire_file_from_path(info.fullpath, context.allocator)
		if rerr != nil {
			testing.expectf(t, false, "cannot read %s: %v", info.fullpath, rerr)
			continue
		}
		doc, perr := parse_bytes(data)
		if is_yes {
			testing.expectf(t, perr.code == .None, "%s should parse, got %v at %d", name, perr.code, perr.offset)
			if perr.code == .None {
				document_destroy(&doc)
			}
		} else {
			testing.expectf(t, perr.code != .None, "%s should fail parsing", name)
			if perr.code == .None {
				document_destroy(&doc)
			}
		}
		delete(data, context.allocator)
		checked += 1
	}
	testing.expectf(t, checked >= 200, "expected full JSONTestSuite run, checked %d", checked)
}
