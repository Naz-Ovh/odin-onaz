// Comprehensive tests for onaz:encoding/toml: unit tests for TOML 1.1 syntax/DOM/emit/
// builder/edit, plus optional 720-case official toml-test 1.1 corpus runner driven
// by -define:TOML_TEST_DIR=<toml-test-checkout>.
package toml

import "core:encoding/json"
import "core:fmt"
import "core:log"
import "core:math"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"

TOML_TEST_DIR :: #config(TOML_TEST_DIR, "")

@(private)
corpus_join_rel :: proc(base, rel: string, allocator := context.temp_allocator) -> string {
	parts := strings.split(rel, "/", context.temp_allocator)
	segs := make([dynamic]string, 0, len(parts) + 1, context.temp_allocator)
	append(&segs, base)
	for part in parts {
		if len(part) > 0 {
			append(&segs, part)
		}
	}
	joined, jerr := os.join_path(segs[:], allocator)
	assert(jerr == nil)
	return joined
}

@(test)
test_toml11_features_and_dom :: proc(t: ^testing.T) {
	src := strings.concatenate({
		"\xEF\xBB\xBF",
		"# Header comment\r\n",
		"esc = \"\\e[32m\\x41\\u0042\\U00000043\"\r\n",
		"lit = 'raw\\n\\ttext'\r\n",
		"ml = \"\"\"\r\n",
		"hello\\\r\n",
		"   world\"\"\"\"\"\r\n",
		"min_i = -9223372036854775808\r\n",
		"hex_i = 0xdead_beef\r\n",
		"nan_v = nan\r\n",
		"inf_v = -inf\r\n",
		"short_time = 07:32\r\n",
		"short_dt = 1979-05-27 07:32-05:00\r\n",
		"inline_ml = {\r\n",
		"  # comment inside inline table\r\n",
		"  a.b = 1,\r\n",
		"  a.c = 2,\r\n",
		"}\r\n",
		"[[items]]\r\n",
		"name = \"first\"\r\n",
		"[[items]]\r\n",
		"name = \"second\"\r\n",
	})
	defer delete(src)

	doc, st := parse(src)
	defer document_destroy(&doc)
	testing.expect_value(t, st, Status.Ok)
	root := document_root(&doc)
	testing.expect(t, root != nil)

	s, sok := as_string(table_get(root, "esc"))
	testing.expect(t, sok && s == "\x1B[32mABC")
	ml, mlok := as_string(table_get(root, "ml"))
	testing.expect(t, mlok && ml == "helloworld\"\"")
	mi, mok := as_int(table_get(root, "min_i"))
	testing.expect(t, mok && mi == min(i64))
	hx, hxok := as_int(table_get(root, "hex_i"))
	testing.expect(t, hxok && hx == 0xdeadbeef)

	nv, nok := as_float(table_get(root, "nan_v"))
	testing.expect(t, nok && math.is_nan(nv))
	iv, iok := as_float(table_get(root, "inf_v"))
	testing.expect(t, iok && math.is_inf(iv, -1))

	dt1, k1, ok1 := as_datetime(table_get(root, "short_time"))
	testing.expect(t, ok1 && k1 == .Time_Local && dt1.hour == 7 && dt1.minute == 32 && dt1.second == 0)
	dt2, k2, ok2 := as_datetime(table_get(root, "short_dt"))
	testing.expect(t, ok2 && k2 == .Datetime_Offset && dt2.offset_seconds == -5 * 3600 && dt2.second == 0)

	cval, cok := as_int(seek(root, "inline_ml.a.c"))
	testing.expect(t, cok && cval == 2)

	items := table_get(root, "items")
	testing.expect_value(t, array_len(items), 2)
	second_name, snok := as_string(table_get(array_at(items, 1), "name"))
	testing.expect(t, snok && second_name == "second")
}

@(test)
test_errors_and_limits :: proc(t: ^testing.T) {
	bad_utf8 := "k = \"\xff\"\n"
	d1, s1 := parse(bad_utf8)
	defer document_destroy(&d1)
	testing.expect_value(t, s1, Status.Err_Encoding)
	testing.expect(t, document_error(&d1).line == 1)

	deep := "a.b.c = 1\n"
	d2, s2 := parse(deep, Options{max_depth = 2})
	defer document_destroy(&d2)
	testing.expect_value(t, s2, Status.Err_Depth)

	bad_quotes := "s = \"\"\"six\"\"\"\"\"\"\n"
	d3, s3 := parse(bad_quotes)
	defer document_destroy(&d3)
	testing.expect_value(t, s3, Status.Err_Syntax)

	bad_redef := "[a]\nx = 1\n[a]\ny = 2\n"
	d4, s4 := parse(bad_redef)
	defer document_destroy(&d4)
	testing.expect_value(t, s4, Status.Err_Semantic)

	_, _, dt_st := datetime_from_str("2025-02-29")
	testing.expect_value(t, dt_st, Status.Err_Syntax)
	dt, dt_k, dt_ok := datetime_from_str("2024-02-29T12:00:00.25000Z")
	testing.expect(t, dt_ok == .Ok && dt_k == .Datetime_Offset && dt.nanosecond == 250_000_000)
}

@(test)
test_builder_emit_and_edit :: proc(t: ^testing.T) {
	b: Builder
	testing.expect_value(t, builder_init(&b), Status.Ok)
	defer builder_destroy(&b)

	testing.expect_value(t, builder_put_string(&b, "title", "FDM\nLine"), Status.Ok)
	testing.expect_value(t, builder_put_float(&b, "ratio", 300.0), Status.Ok)
	testing.expect_value(t, builder_open_array(&b, "servers"), Status.Ok)
	testing.expect_value(t, builder_open_table(&b, ""), Status.Ok)
	testing.expect_value(t, builder_put_int(&b, "port", 8080), Status.Ok)
	testing.expect_value(t, builder_put_bool(&b, "tls", true), Status.Ok)
	testing.expect_value(t, builder_close(&b), Status.Ok)
	testing.expect_value(t, builder_close(&b), Status.Ok)

	doc, fst := builder_finish(&b)
	defer document_destroy(&doc)
	testing.expect_value(t, fst, Status.Ok)

	emitted, est := emit(&doc)
	defer delete(emitted)
	testing.expect_value(t, est, Status.Ok)

	nat, nst := emit_json_natural(&doc)
	defer delete(nat)
	testing.expect(t, nst == .Ok && strings.contains(nat, `"ratio":300.0`))

	reparsed, rst := parse(emitted)
	defer document_destroy(&reparsed)
	testing.expect_value(t, rst, Status.Ok)
	port, pok := as_int(table_get(array_at(table_get(document_root(&reparsed), "servers"), 0), "port"))
	testing.expect(t, pok && port == 8080)

	orig := "# keep\r\n[net]\r\nport = 80\r\nhosts = [\"a\", \"b\"]\r\n"
	e1, es1 := edit_scalar(orig, "net.port", "443")
	defer delete(e1)
	testing.expect(t, es1 == .Ok && e1 == "# keep\r\n[net]\r\nport = 443\r\nhosts = [\"a\", \"b\"]\r\n")

	e2, es2 := edit_scalar(e1, "net.hosts", "[\n  \"c\",\n]")
	defer delete(e2)
	testing.expect(t, es2 == .Ok && strings.contains(e2, "\"c\""))

	bad_edit, bad_es := edit_scalar(orig, "net.port", "not_valid_toml")
	defer delete(bad_edit)
	testing.expect_value(t, bad_es, Status.Err_Arg)
}

@(private, require_results)
days_from_civil :: proc(year, month, day: i64) -> i64 {
	y := year - (1 if month <= 2 else 0)
	era := (y if y >= 0 else y - 399) / 400
	yoe := y - era * 400
	m := month + (-3 if month > 2 else 9)
	doy := (153 * m + 2) / 5 + day - 1
	doe := yoe * 365 + yoe / 4 - yoe / 100 + doy
	return era * 146097 + doe - 719468
}

@(private, require_results)
dt_instant_eq :: proc(a, b: Datetime, kind: Kind) -> bool {
	if kind != .Datetime_Offset {
		return a == b
	}
	da := days_from_civil(i64(a.year), i64(a.month), i64(a.day))
	db := days_from_civil(i64(b.year), i64(b.month), i64(b.day))
	sa := da * 86400 + i64(a.hour) * 3600 + i64(a.minute) * 60 + i64(a.second) - i64(a.offset_seconds)
	sb := db * 86400 + i64(b.hour) * 3600 + i64(b.minute) * 60 + i64(b.second) - i64(b.offset_seconds)
	return sa == sb && a.nanosecond == b.nanosecond
}

@(private, require_results)
toml_leaf_eq :: proc(typ, a, b: string) -> bool {
	if typ == "float" {
		la := strings.trim_left(a, "+-")
		lb := strings.trim_left(b, "+-")
		if strings.equal_fold(la, "nan") || strings.equal_fold(lb, "nan") {
			return strings.equal_fold(la, "nan") && strings.equal_fold(lb, "nan")
		}
		fa, oka := strconv.parse_f64(a)
		fb, okb := strconv.parse_f64(b)
		return oka && okb && fa == fb
	}
	if typ == "bool" {
		return strings.equal_fold(a, b)
	}
	if typ == "datetime" || typ == "datetime-local" || typ == "date-local" || typ == "time-local" {
		da, ka, ska := datetime_from_str(a)
		db, kb, skb := datetime_from_str(b)
		if ska != .Ok || skb != .Ok || ka != kb {
			return false
		}
		return dt_instant_eq(da, db, ka)
	}
	return a == b
}

@(private, require_results)
toml_json_eq :: proc(got, want: json.Value) -> bool {
	#partial switch g in got {
	case json.Object:
		w, wok := want.(json.Object)
		if !wok || len(g) != len(w) {
			return false
		}
		if len(g) == 2 && "type" in g && "value" in g {
			if "type" in w && "value" in w {
				gt, gtok := g["type"].(json.String)
				gv, gvok := g["value"].(json.String)
				wt, wtok := w["type"].(json.String)
				wv, wvok := w["value"].(json.String)
				if gtok && gvok && wtok && wvok {
					return gt == wt && toml_leaf_eq(gt, gv, wv)
				}
			}
		}
		for k, gv in g {
			wv, exists := w[k]
			if !exists || !toml_json_eq(gv, wv) {
				return false
			}
		}
		return true
	case json.Array:
		w, wok := want.(json.Array)
		if !wok || len(g) != len(w) {
			return false
		}
		for i in 0 ..< len(g) {
			if !toml_json_eq(g[i], w[i]) {
				return false
			}
		}
		return true
	case json.String:
		w, wok := want.(json.String)
		return wok && g == w
	}
	return false
}

@(private)
verify_valid_corpus_file :: proc(t: ^testing.T, toml_path: string) -> bool {
	json_path := fmt.tprintf("%s.json", strings.trim_suffix(toml_path, ".toml"))
	toml_bytes, terr := os.read_entire_file_from_path(toml_path, context.allocator)
	if terr != nil {
		testing.expectf(t, false, "failed to read %s", toml_path)
		return false
	}
	defer delete(toml_bytes)

	want_bytes, jerr := os.read_entire_file_from_path(json_path, context.allocator)
	if jerr != nil {
		testing.expectf(t, false, "failed to read %s", json_path)
		return false
	}
	defer delete(want_bytes)

	doc, st := parse(string(toml_bytes))
	defer document_destroy(&doc)
	if st != .Ok {
		err := document_error(&doc)
		testing.expectf(t, false, "valid failed: %s (line %d col %d: %s)", toml_path, err.line, err.column, err.message)
		return false
	}
	got_str, gst := emit_json(&doc)
	defer delete(got_str)
	if gst != .Ok {
		testing.expectf(t, false, "emit_json failed: %s", toml_path)
		return false
	}

	got_val, gperr := json.parse_string(got_str, .JSON, false, context.allocator)
	defer json.destroy_value(got_val)
	want_val, wperr := json.parse_bytes(want_bytes, .JSON, false, context.allocator)
	defer json.destroy_value(want_val)
	if gperr != nil || wperr != nil || !toml_json_eq(got_val, want_val) {
		testing.expectf(t, false, "JSON mismatch on %s\ngot:  %s\nwant: %s", toml_path, got_str, string(want_bytes))
		return false
	}

	emitted_toml, est := emit(&doc)
	defer delete(emitted_toml)
	if est != .Ok {
		testing.expectf(t, false, "emit TOML failed: %s", toml_path)
		return false
	}
	rdoc, rst := parse(emitted_toml)
	defer document_destroy(&rdoc)
	if rst != .Ok {
		rerr := document_error(&rdoc)
		testing.expectf(t, false, "reparse failed: %s (%s)\n%s", toml_path, rerr.message, emitted_toml)
		return false
	}
	rgot_str, rgst := emit_json(&rdoc)
	defer delete(rgot_str)
	rgot_val, rgperr := json.parse_string(rgot_str, .JSON, false, context.allocator)
	defer json.destroy_value(rgot_val)
	if rgst != .Ok || rgperr != nil || !toml_json_eq(rgot_val, want_val) {
		testing.expectf(t, false, "round-trip JSON mismatch on %s", toml_path)
		return false
	}
	return true
}

@(test)
test_official_toml_test_1_1_corpus :: proc(t: ^testing.T) {
	if len(TOML_TEST_DIR) == 0 {
		log.warn("toml-test 1.1 corpus skipped: clone https://github.com/toml-lang/toml-test <dir> and pass -define:TOML_TEST_DIR=<dir> to enable")
		return
	}
	tests_dir, derr := os.join_path({TOML_TEST_DIR, "tests"}, context.allocator)
	if derr != nil {
		testing.expectf(t, false, "failed to join TOML_TEST_DIR path %q", TOML_TEST_DIR)
		return
	}
	defer delete(tests_dir)
	manifest_path, jerr := os.join_path({tests_dir, "files-toml-1.1.0"}, context.allocator)
	if jerr != nil {
		testing.expectf(t, false, "failed to join manifest path under %q", tests_dir)
		return
	}
	defer delete(manifest_path)
	manifest_bytes, merr := os.read_entire_file_from_path(manifest_path, context.allocator)
	if merr != nil {
		testing.expectf(t, false, "TOML_TEST_DIR=%q: failed to read manifest %s (%v)", TOML_TEST_DIR, manifest_path, merr)
		return
	}
	defer delete(manifest_bytes)

	valid_count := 0
	invalid_count := 0
	rest := string(manifest_bytes)
	for len(rest) > 0 {
		line: string
		nl := strings.index_byte(rest, '\n')
		if nl >= 0 {
			line = rest[:nl]
			rest = rest[nl + 1:]
		} else {
			line = rest
			rest = ""
		}
		rel := strings.trim_right(line, "\r \t")
		if len(rel) == 0 || !strings.has_suffix(rel, ".toml") {
			continue
		}
		full_path := corpus_join_rel(tests_dir, rel)
		if strings.has_prefix(rel, "valid/") {
			valid_count += 1
			_ = verify_valid_corpus_file(t, full_path)
		} else if strings.has_prefix(rel, "invalid/") {
			invalid_count += 1
			data, rerr := os.read_entire_file_from_path(full_path, context.allocator)
			if rerr != nil {
				testing.expectf(t, false, "failed reading %s", full_path)
				continue
			}
			doc, st := parse(string(data))
			document_destroy(&doc)
			delete(data)
			if st == .Ok {
				testing.expectf(t, false, "invalid accepted: %s", rel)
			}
		}
		free_all(context.temp_allocator)
	}
	log.infof("toml-test 1.1 corpus verified: valid=%d invalid=%d total=%d", valid_count, invalid_count, valid_count + invalid_count)
	testing.expect(t, valid_count == 218)
	testing.expect(t, invalid_count == 502)
}
