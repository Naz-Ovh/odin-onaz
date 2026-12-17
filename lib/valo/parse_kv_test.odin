// Tests for single-pass key-value and lookup parsing and validation.
package valo

import "core:mem"
import "core:testing"

@(private)
Kv_Query :: struct {
	name:    string,
	age:     i32,
	port:    u16,
	ratio:   f64,
	debug:   bool,
	code:    [4]u8,
	tags:    []string,
	scores:  []i32,
	aliases: [dynamic]string,
	note:    string,
}

@(test)
test_parse_kv_query_form_fields :: proc(t: ^testing.T) {
	q: Kv_Query
	fields := [10]Field{
		field_str("name", &q.name, .Required, .Trim, .Lower),
		field_int("age", &q.age, .Required, range(0, 120)),
		field_uint("port", &q.port, .Required),
		field_float("ratio", &q.ratio, .Required, .Finite),
		field_bool("debug", &q.debug, default_bool(false)),
		field_fixed_uint("code", &q.code, .Required, exact_len(4), each_uint(.Positive)),
		field_slice_str("tags", &q.tags, .Required, .Unique, each_str(.Trim, .Lower, min_i(2))),
		field_slice_int("scores", &q.scores, .Required, min_i(2), max_i(3), each_int(.Non_Negative)),
		field_dyn_str("alias", &q.aliases, each_str(.Trim)),
		field_str("note", &q.note, default_str("default-note")),
	}
	pairs := []Pair{
		{"name", "  ALICE  "},
		{"age", "42"},
		{"port", "8080"},
		{"ratio", "3.25"},
		{"debug", "1"},
		{"code", "1"},
		{"code", "2"},
		{"code", "3"},
		{"code", "4"},
		{"tags", " Odin "},
		{"tags", "valo"},
		{"scores", "10"},
		{"scores", "20"},
		{"scores", "30"},
		{"alias", " a "},
		{"alias", "b"},
	}
	r := parse_kv(pairs, fields[:])
	testing.expectf(t, r.ok && len(r.issues) == 0, "query failed: %d issues", len(r.issues))
	if len(r.issues) > 0 {
		testing.expectf(t, false, "first issue %s/%v", r.issues[0].path, r.issues[0].code)
	}
	testing.expect(t, q.name == "alice")
	testing.expect(t, q.age == 42 && q.port == 8080 && q.ratio == 3.25 && q.debug)
	testing.expect(t, q.code == [4]u8{1, 2, 3, 4})
	testing.expect(t, len(q.tags) == 2 && q.tags[0] == "odin" && q.tags[1] == "valo")
	testing.expect(t, len(q.scores) == 3 && q.scores[0] == 10 && q.scores[2] == 30)
	testing.expect(t, len(q.aliases) == 2 && q.aliases[0] == "a" && q.aliases[1] == "b")
	testing.expect(t, q.note == "default-note")
	delete(q.tags)
	delete(q.scores)
	delete(q.aliases)
	report_destroy(&r)
}

@(private)
Kv_Zero :: struct {
	name:   string,
	age:    i32,
	port:   u16,
	ratio:  f64,
	active: bool,
	code:   [4]u8,
}

@(test)
test_parse_kv_into_zero_alloc :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	defer context.allocator = old

	z: Kv_Zero
	fields := [6]Field{
		field_str("name", &z.name, .Required, .Trim, .Lower),
		field_int("age", &z.age, .Required, range(0, 120)),
		field_uint("port", &z.port, .Required),
		field_float("ratio", &z.ratio, .Required, .Finite),
		field_bool("active", &z.active, default_bool(true)),
		field_fixed_uint("code", &z.code, .Required, exact_len(4), each_uint(.Positive)),
	}
	pairs := []Pair{
		{"name", "  Ada  "},
		{"age", "30"},
		{"port", "443"},
		{"ratio", "2.5"},
		{"code", "9"},
		{"code", "8"},
		{"code", "7"},
		{"code", "6"},
	}
	issues: [8]Issue
	scratch: [128]u8
	r := parse_kv_into(pairs, fields[:], issues[:], scratch[:])
	testing.expectf(t, r.ok && len(r.issues) == 0, "zero-alloc kv failed: %d", len(r.issues))
	testing.expect(t, track.total_allocation_count == 0)
	testing.expect(t, z.name == "ada" && z.age == 30 && z.port == 443 && z.ratio == 2.5)
	testing.expect(t, z.active && z.code == [4]u8{9, 8, 7, 6})
}

@(private)
Kv_Env_Entry :: struct {
	key:   string,
	value: string,
}

@(private)
kv_test_lookup :: proc(user_data: rawptr, key: string) -> (string, bool) {
	if user_data == nil {
		return "", false
	}
	entries := (cast(^[]Kv_Env_Entry)user_data)^
	for e in entries {
		if e.key == key {
			return e.value, true
		}
	}
	return "", false
}

@(private)
Kv_Lookup :: struct {
	host:  string,
	port:  u16,
	ratio: f64,
	debug: bool,
	token: string,
}

@(test)
test_parse_lookup_defaults_required_type_and_width :: proc(t: ^testing.T) {
	entries := []Kv_Env_Entry{
		{"HOST", "  local  "},
		{"PORT", "70000"},
		{"RATIO", "abc"},
	}
	l: Kv_Lookup
	fields := [5]Field{
		field_str("HOST", &l.host, .Required, .Trim),
		field_uint("PORT", &l.port, .Required),
		field_float("RATIO", &l.ratio, type_msg("ratio must be a number")),
		field_bool("DEBUG", &l.debug, default_bool(true)),
		field_str("TOKEN", &l.token, .Required),
	}
	issues: [8]Issue
	scratch: [128]u8
	r := parse_lookup_into(kv_test_lookup, rawptr(&entries), fields[:], issues[:], scratch[:])
	testing.expect(t, !r.ok && len(r.issues) == 3)
	if len(r.issues) == 3 {
		testing.expect(t, r.issues[0].path == "PORT" && r.issues[0].code == .Out_Of_Range)
		testing.expect(t, r.issues[1].path == "RATIO" && r.issues[1].code == .Wrong_Type)
		testing.expect(t, r.issues[1].message == "ratio must be a number")
		testing.expect(t, r.issues[2].path == "TOKEN" && r.issues[2].code == .Required)
	}
	testing.expect(t, l.host == "local" && l.debug && l.port == 0 && l.ratio == 0)

	valid_entries := []Kv_Env_Entry{
		{"HOST", "  api  "},
		{"PORT", "443"},
		{"RATIO", "2.5"},
		{"TOKEN", "abc"},
	}
	l2: Kv_Lookup
	fields2 := [5]Field{
		field_str("HOST", &l2.host, .Required, .Trim, .Lower),
		field_uint("PORT", &l2.port, .Required),
		field_float("RATIO", &l2.ratio, type_msg("ratio must be a number")),
		field_bool("DEBUG", &l2.debug, default_bool(true)),
		field_str("TOKEN", &l2.token, .Required),
	}
	r = parse_lookup(kv_test_lookup, rawptr(&valid_entries), fields2[:])
	testing.expectf(t, r.ok && len(r.issues) == 0, "lookup valid failed: %d", len(r.issues))
	testing.expect(t, l2.host == "api" && l2.port == 443 && l2.ratio == 2.5 && l2.debug)
	testing.expect(t, l2.token == "abc")
	report_destroy(&r)
}

@(test)
test_parse_kv_fail_fast_and_strict :: proc(t: ^testing.T) {
	a: i32
	b: string
	c: i32
	issues: [8]Issue
	scratch: [128]u8
	fields := [3]Field{
		field_int("a", &a, .Required, .Positive),
		field_str("b", &b, .Required, .Email),
		field_int("c", &c, .Required),
	}
	pairs := []Pair{{"a", "-1"}, {"b", "bad"}, {"c", "-2"}}
	r := parse_kv_into(pairs, fields[:], issues[:], scratch[:], Options{flags = {.Fail_Fast}})
	testing.expect(t, !r.ok && len(r.issues) == 1)
	if len(r.issues) == 1 {
		testing.expect(t, r.issues[0].path == "a" && r.issues[0].code == .Min)
	}
	missing := [2]Field{
		field_int("x", &a, .Required),
		field_str("y", &b, .Required),
	}
	r = parse_kv_into(nil, missing[:], issues[:], scratch[:], Options{flags = {.Fail_Fast}})
	testing.expect(t, !r.ok && len(r.issues) == 1)
	if len(r.issues) == 1 {
		testing.expect(t, r.issues[0].path == "x" && r.issues[0].code == .Required)
	}

	name := ""
	strict_fields := [1]Field{field_str("name", &name, .Required)}
	strict_pairs := []Pair{{"name", "a"}, {"extra", "1"}, {"z", "3"}}
	r = parse_kv_into(strict_pairs, strict_fields[:], issues[:], scratch[:])
	testing.expect(t, r.ok && name == "a")
	r = parse_kv_into(strict_pairs, strict_fields[:], issues[:], scratch[:], Options{flags = {.Strict}})
	testing.expect(t, !r.ok && len(r.issues) == 2 && name == "a")
	if len(r.issues) == 2 {
		testing.expect(t, r.issues[0].path == "extra" && r.issues[0].code == .Unknown_Field)
		testing.expect(t, r.issues[1].path == "z" && r.issues[1].code == .Unknown_Field)
	}
}

@(test)
test_validate_kv_into_pure_rules :: proc(t: ^testing.T) {
	rules := [4]Rule{
		str("name", .Required, .Trim, min_i(2), .Alpha),
		i32_rule("age", .Required, .Positive),
		u64_rule("id", .Required, min_u64(1)),
		array_str("tags", .Required, .Unique, each_str(.Lower, .Non_Empty)),
	}
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	defer context.allocator = old

	issues: [8]Issue
	scratch: [512]u8
	valid_pairs := []Pair{
		{"name", "ab"},
		{"age", "21"},
		{"id", "5"},
		{"tags", "ab"},
		{"tags", "cd"},
	}
	r := validate_kv_into(valid_pairs, rules[:], issues[:], scratch[:])
	testing.expectf(t, r.ok && len(r.issues) == 0, "validate kv failed: %d", len(r.issues))
	testing.expect(t, track.total_allocation_count == 0)

	invalid_pairs := []Pair{
		{"name", "a"},
		{"age", "-1"},
		{"id", "0"},
		{"tags", "x"},
		{"tags", "x"},
	}
	r = validate_kv_into(invalid_pairs, rules[:], issues[:], scratch[:])
	testing.expect(t, !r.ok && len(r.issues) == 4)
	if len(r.issues) == 4 {
		want_paths := [4]string{"name", "age", "id", "tags"}
		want_codes := [4]Code{.Too_Short, .Min, .Min, .Duplicate_Item}
		for issue, idx in r.issues {
			testing.expectf(t, issue.path == want_paths[idx] && issue.code == want_codes[idx],
				"issue %d got %s/%v want %s/%v", idx, issue.path, issue.code, want_paths[idx], want_codes[idx])
		}
	}
	testing.expect(t, track.total_allocation_count == 0)
}

@(private)
Kv_Repeat_Fail :: struct {
	tags:   []string,
	labels: [dynamic]string,
	nums:   []i32,
}

@(test)
test_parse_kv_failed_repeated_arrays_cleanup :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)

	o: Kv_Repeat_Fail
	orig_tags := [1]string{"keep"}
	orig_nums := [1]i32{9}
	o.tags = orig_tags[:]
	o.nums = orig_nums[:]
	fields := [3]Field{
		field_slice_str("tags", &o.tags, .Required, .Unique, each_str(.Trim, .Lower)),
		field_dyn_str("labels", &o.labels, .Required, each_str(.Non_Empty)),
		field_slice_int("nums", &o.nums, .Required, each_int(.Non_Negative)),
	}
	pairs := []Pair{
		{"tags", " DUP "},
		{"tags", " dup "},
		{"labels", "ok"},
		{"labels", ""},
		{"nums", "1"},
		{"nums", "-1"},
	}
	r := parse_kv(pairs, fields[:], {}, alloc)
	testing.expectf(t, !r.ok && len(r.issues) == 3, "issues=%d", len(r.issues))
	if len(r.issues) == 3 {
		testing.expect(t, r.issues[0].path == "labels[1]" && r.issues[0].code == .Too_Short)
		testing.expect(t, r.issues[1].path == "nums[1]" && r.issues[1].code == .Min)
		testing.expect(t, r.issues[2].path == "tags" && r.issues[2].code == .Duplicate_Item)
	}
	testing.expect(t, len(o.tags) == 1 && o.tags[0] == "keep")
	testing.expect(t, len(o.labels) == 0)
	testing.expect(t, len(o.nums) == 1 && o.nums[0] == 9)
	report_destroy(&r)
	testing.expect(t, track.current_memory_allocated == 0 && len(track.allocation_map) == 0)
}
