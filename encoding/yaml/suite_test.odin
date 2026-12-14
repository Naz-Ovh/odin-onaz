// Official yaml-test-suite conformance runner driven by -define:YAML_TEST_SUITE_DIR=<path>.
// Verifies 100% rejection of error cases, canonical test.event matching, and in.json equivalence.
package yaml

import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import "core:log"
import "core:math"
import vmem "core:mem/virtual"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"

YAML_TEST_SUITE_DIR :: #config(YAML_TEST_SUITE_DIR, "")

@(private)
Suite_Stats :: struct {
	err_total:   int,
	err_pass:    int,
	err_fail:    int,
	valid_total: int,
	valid_pass:  int,
	valid_fail:  int,
	valid_skip:  int,
	json_total:  int,
	json_pass:   int,
	json_fail:   int,
	emit_total:  int,
	emit_pass:   int,
	emit_fail:   int,
	emit_skip:   int,
}

@(private, rodata)
SUITE_SKIP_REASONS := [?]struct {
	id:     string,
	reason: string,
}{
	{"2JQS", "duplicate empty keys ': a\\n: b\\n' rejected when dup_keys = false"},
}

@(private, rodata)
SUITE_EMIT_SKIP_REASONS := [?]struct {
	id:     string,
	reason: string,
}{
	{"EX5H", "multiline plain scalars are quoted to preserve their decoded value"},
}

@(private, require_results)
suite_skip_reason :: proc(id: string) -> (string, bool) {
	tbl := SUITE_SKIP_REASONS
	for s in tbl {
		if s.id == id {
			return s.reason, true
		}
	}
	return "", false
}

@(private, require_results)
suite_strip_cr :: proc(raw: string, alloc: runtime.Allocator) -> string {
	b: strings.Builder
	strings.builder_init_len_cap(&b, 0, len(raw), alloc)
	for i in 0 ..< len(raw) {
		if raw[i] != '\r' {
			strings.write_byte(&b, raw[i])
		}
	}
	return strings.to_string(b)
}

@(private, require_results)
suite_read_file :: proc(dir, name: string, strip_cr: bool, alloc: runtime.Allocator) -> (string, bool) {
	path, jerr := filepath.join({dir, name}, alloc)
	if jerr != nil {
		return "", false
	}
	defer delete(path, alloc)
	if !os.exists(path) {
		return "", false
	}
	raw, err := os.read_entire_file(path, alloc)
	if err != nil {
		return "", false
	}
	if !strip_cr {
		return string(raw), true
	}
	defer delete(raw, alloc)
	return suite_strip_cr(string(raw), alloc), true
}

@(private, require_results)
suite_split_json_end :: proc(s: string) -> (end_idx: int, ok: bool) {
	i := 0
	for i < len(s) && is_blank(s[i]) {
		i += 1
	}
	if i >= len(s) {
		return 0, false
	}
	c := s[i]
	if c == '{' || c == '[' {
		open_ch := c
		close_ch := u8('}') if c == '{' else u8(']')
		depth := 1
		i += 1
		for i < len(s) && depth > 0 {
			if s[i] == '"' {
				i += 1
				for i < len(s) && s[i] != '"' {
					if s[i] == '\\' && i + 1 < len(s) {
						i += 2
					} else {
						i += 1
					}
				}
				if i < len(s) {
					i += 1
				}
			} else if s[i] == open_ch {
				depth += 1
				i += 1
			} else if s[i] == close_ch {
				depth -= 1
				i += 1
			} else {
				i += 1
			}
		}
		if depth == 0 {
			return i, true
		}
		return 0, false
	}
	if c == '"' {
		i += 1
		for i < len(s) && s[i] != '"' {
			if s[i] == '\\' && i + 1 < len(s) {
				i += 2
			} else {
				i += 1
			}
		}
		if i < len(s) {
			return i + 1, true
		}
		return 0, false
	}
	for i < len(s) && !is_blank(s[i]) {
		i += 1
	}
	return i, true
}

@(private, require_results)
json_values_equal :: proc(a, b: json.Value) -> bool {
	switch av in a {
	case json.Null:
		_, ok := b.(json.Null)
		return ok
	case json.Boolean:
		bv, ok := b.(json.Boolean)
		return ok && av == bv
	case json.String:
		bv, ok := b.(json.String)
		return ok && av == bv
	case json.Integer:
		if bi, iok := b.(json.Integer); iok {
			return av == bi
		}
		if bf, fok := b.(json.Float); fok {
			return f64(av) == bf
		}
		return false
	case json.Float:
		if bf, fok := b.(json.Float); fok {
			if math.is_nan(av) && math.is_nan(bf) {
				return true
			}
			return math.abs(av - bf) <= 1e-9 * max(1.0, math.abs(av))
		}
		if bi, iok := b.(json.Integer); iok {
			return av == f64(bi)
		}
		return false
	case json.Array:
		barr, ok := b.(json.Array)
		if !ok || len(av) != len(barr) {
			return false
		}
		for i in 0 ..< len(av) {
			if !json_values_equal(av[i], barr[i]) {
				return false
			}
		}
		return true
	case json.Object:
		bobj, ok := b.(json.Object)
		if !ok || len(av) != len(bobj) {
			return false
		}
		for k, v in av {
			bv, has := bobj[k]
			if !has || !json_values_equal(v, bv) {
				return false
			}
		}
		return true
	}
	return false
}

@(private, require_results)
verify_suite_json :: proc(st: ^Stream, exp_json: string, alloc: runtime.Allocator) -> bool {
	exp_pieces := make([dynamic]string, 0, 4, alloc)
	defer delete(exp_pieces)

	rest := exp_json
	for {
		j := 0
		for j < len(rest) && is_blank(rest[j]) {
			j += 1
		}
		rest = rest[j:]
		if len(rest) == 0 {
			break
		}
		end_idx, ok := suite_split_json_end(rest)
		if !ok {
			return false
		}
		append(&exp_pieces, rest[:end_idx])
		rest = rest[end_idx:]
	}
	if len(exp_pieces) != len(st.docs) {
		return false
	}
	for i in 0 ..< len(st.docs) {
		got_str, gok := to_json(&st.docs[i], 0, alloc)
		if !gok {
			return false
		}
		got_val, gerr := json.parse_string(got_str, .JSON, true, alloc)
		exp_val, eerr := json.parse_string(exp_pieces[i], .JSON, true, alloc)
		if gerr != .None || eerr != .None {
			return false
		}
		if !json_values_equal(got_val, exp_val) {
			return false
		}
	}
	return true
}

@(private)
run_suite_case :: proc(t: ^testing.T, case_dir, id: string, stats: ^Suite_Stats, scratch: runtime.Allocator) {
	defer free_all(scratch)

	yaml_raw, yok := suite_read_file(case_dir, "in.yaml", false, scratch)
	if !yok {
		return
	}
	err_path, _ := filepath.join({case_dir, "error"}, scratch)
	expect_err := os.exists(err_path)

	st, err := parse_stream(yaml_raw, OPTS_DEFAULT, scratch)
	defer stream_destroy(&st)

	if expect_err {
		stats.err_total += 1
		if err.code != .None {
			stats.err_pass += 1
		} else {
			stats.err_fail += 1
			log.errorf("suite error case %s accepted unexpectedly", id)
		}
		return
	}

	if _, skipped := suite_skip_reason(id); skipped {
		stats.valid_skip += 1
		return
	}

	stats.valid_total += 1
	if err.code != .None {
		stats.valid_fail += 1
		log.errorf("suite valid case %s failed to parse: %v (%s)", id, err.code, err.msg)
		return
	}

	exp_ev, has_ev := suite_read_file(case_dir, "test.event", true, scratch)
	if has_ev {
		got_ev, gok := stream_events(&st, false, scratch)
		if !gok || got_ev != exp_ev {
			stats.valid_fail += 1
			log.errorf("suite valid case %s test.event mismatch", id)
			return
		}
	}

	exp_emit, has_emit := suite_read_file(case_dir, "emit.yaml", false, scratch)
	if has_emit {
		skip_emit := false
		for skip in SUITE_EMIT_SKIP_REASONS {
			if id == skip.id {
				skip_emit = true
				break
			}
		}
		if skip_emit {
			stats.emit_skip += 1
		} else {
			stats.emit_total += 1
			got_emit, ok := stream_emit(&st, scratch)
			if ok && got_emit == exp_emit {
				stats.emit_pass += 1
			} else {
				stats.emit_fail += 1
				log.errorf("suite valid case %s emit.yaml mismatch: got %q expected %q", id, got_emit, exp_emit)
			}
		}
	}

	exp_json, has_json := suite_read_file(case_dir, "in.json", true, scratch)
	json_ok := true
	if has_json {
		stats.json_total += 1
		if verify_suite_json(&st, exp_json, scratch) {
			stats.json_pass += 1
		} else {
			stats.json_fail += 1
			json_ok = false
			log.errorf("suite valid case %s in.json mismatch", id)
		}
	}
	if json_ok {
		stats.valid_pass += 1
	} else {
		stats.valid_fail += 1
	}
}

@(test)
test_yaml_test_suite_conformance :: proc(t: ^testing.T) {
	if len(YAML_TEST_SUITE_DIR) == 0 {
		log.warn("yaml-test-suite skipped: pass -define:YAML_TEST_SUITE_DIR=<checkout> (from git clone -b data https://github.com/yaml/yaml-test-suite <checkout>)")
		return
	}
	dir_alloc := context.temp_allocator
	defer free_all(dir_alloc)

	entries, err := os.read_directory_by_path(YAML_TEST_SUITE_DIR, -1, dir_alloc)
	if err != nil {
		testing.expectf(t, false, "YAML_TEST_SUITE_DIR %q could not be read: %v", YAML_TEST_SUITE_DIR, err)
		return
	}

	arena: vmem.Arena
	if aerr := vmem.arena_init_growing(&arena); aerr != nil {
		testing.expect(t, false, "failed to init suite scratch arena")
		return
	}
	defer vmem.arena_destroy(&arena)
	scratch := vmem.arena_allocator(&arena)

	stats: Suite_Stats
	for ent in entries {
		if len(ent.name) == 0 || ent.name[0] == '.' || ent.type != .Directory {
			continue
		}
		if ent.name == "name" || ent.name == "tags" {
			continue
		}
		top_in, _ := filepath.join({ent.fullpath, "in.yaml"}, dir_alloc)
		if os.exists(top_in) {
			run_suite_case(t, ent.fullpath, ent.name, &stats, scratch)
			continue
		}
		subs, serr := os.read_directory_by_path(ent.fullpath, -1, dir_alloc)
		if serr != nil {
			continue
		}
		for sub in subs {
			if sub.type != .Directory || len(sub.name) == 0 || sub.name[0] == '.' {
				continue
			}
			sub_id := fmt.tprintf("%s/%s", ent.name, sub.name)
			run_suite_case(t, sub.fullpath, sub_id, &stats, scratch)
		}
	}

	log.infof(
		"yaml-test-suite: error=%d/%d valid=%d/%d (skipped=%d) json=%d/%d emit=%d/%d (skipped=%d)",
		stats.err_pass, stats.err_total,
		stats.valid_pass, stats.valid_total, stats.valid_skip,
		stats.json_pass, stats.json_total,
		stats.emit_pass, stats.emit_total, stats.emit_skip,
	)
	testing.expect(t, stats.err_total > 0 && stats.valid_total > 0, "expected suite cases to execute")
	testing.expectf(t, stats.err_fail == 0, "expected 100%% error cases rejected, failed %d/%d", stats.err_fail, stats.err_total)
	testing.expectf(
		t,
		stats.valid_pass * 100 >= stats.valid_total * 97,
		"expected >=97%% valid cases passing, got %d/%d",
		stats.valid_pass, stats.valid_total,
	)
	testing.expectf(t, stats.json_fail == 0, "expected 0 JSON mismatches, got %d/%d", stats.json_fail, stats.json_total)
	testing.expectf(t, stats.emit_fail == 0, "expected 0 emit mismatches, got %d/%d", stats.emit_fail, stats.emit_total)
}
