// Tests for single-pass streaming JSON parsing and validation.
package valo

import "core:mem"
import "core:testing"

@(private)
Pj_Item :: struct {
	name:  string,
	qty:   i32,
	price: f64,
}

@(private)
Pj_Address :: struct {
	street: string,
	zip:    string,
}

@(private)
Pj_Order :: struct {
	id:      u64,
	qty:     i32,
	total:   uint,
	ratio:   f32,
	amount:  f64,
	active:  bool,
	code:    [4]u8,
	tags:    []string,
	scores:  []i32,
	ports:   [dynamic]u16,
	address: Pj_Address,
	items:   []Pj_Item,
}

@(private)
pj_bind_item :: proc(item: ^Pj_Item, buf: []Field) -> []Field {
	buf[0] = field("name", &item.name, .Required, .Trim)
	buf[1] = field("qty", &item.qty, .Required, .Positive)
	buf[2] = field("price", &item.price, .Required, .Finite, .Non_Negative)
	return buf[:3]
}

@(private)
PJ_ORDER_JSON :: `{
  "id": 18446744073709551615,
  "qty": -7,
  "total": 99,
  "ratio": 0.5,
  "amount": 2.5,
  "active": true,
  "code": [1, 2, 3, 4],
  "tags": ["  Alpha ", "beta", "GAMMA"],
  "scores": [10, 20, 30],
  "ports": [80, 443],
  "address": {"street": " Main ", "zip": "12345"},
  "items": [{"name": " One ", "qty": 2, "price": 1.5}]
}`

@(test)
test_parse_json_full_order :: proc(t: ^testing.T) {
	o: Pj_Order
	addr_fields := [2]Field{
		field("street", &o.address.street, .Required, .Trim),
		field("zip", &o.address.zip, .Required, .Digits, exact_len(5)),
	}
	fields := [12]Field{
		field("id", &o.id, .Required),
		field("qty", &o.qty, .Required),
		field("total", &o.total, .Required),
		field("ratio", &o.ratio, .Required, .Finite),
		field("amount", &o.amount, .Required, .Finite),
		field("active", &o.active, .Required, .Must_Be_True),
		field("code", &o.code, .Required, exact_len(4), each_uint(.Positive)),
		field("tags", &o.tags, .Required, .Unique, each_str(.Trim, .Lower, range_i(2, 24))),
		field("scores", &o.scores, .Required, min_i(1), max_i(3), each_int(.Non_Negative)),
		field("ports", &o.ports, .Required, each_uint(.Positive)),
		object("address", addr_fields[:], .Required),
		array_of("items", &o.items, pj_bind_item, .Required),
	}
	r := parse_json_string(PJ_ORDER_JSON, fields[:])
	testing.expectf(t, r.ok && len(r.issues) == 0, "order failed: %d issues", len(r.issues))
	if len(r.issues) > 0 {
		testing.expectf(t, false, "first issue %s/%v", r.issues[0].path, r.issues[0].code)
	}
	testing.expect(t, o.id == 18446744073709551615)
	testing.expect(t, o.qty == -7 && o.total == 99)
	testing.expect(t, o.ratio == f32(0.5) && o.amount == 2.5 && o.active)
	testing.expect(t, o.code == [4]u8{1, 2, 3, 4})
	testing.expect(t, len(o.tags) == 3 && o.tags[0] == "alpha" && o.tags[1] == "beta" && o.tags[2] == "gamma")
	testing.expect(t, len(o.scores) == 3 && o.scores[0] == 10 && o.scores[2] == 30)
	testing.expect(t, len(o.ports) == 2 && o.ports[0] == 80 && o.ports[1] == 443)
	testing.expect(t, o.address.street == "Main" && o.address.zip == "12345")
	testing.expect(t, len(o.items) == 1 && o.items[0].name == "One" && o.items[0].qty == 2 && o.items[0].price == 1.5)
	delete(o.tags)
	delete(o.scores)
	delete(o.ports)
	delete(o.items)
	report_destroy(&r)
}

@(private)
Pj_Zero_Addr :: struct {
	street: string,
	zip:    string,
}

@(private)
Pj_Zero_Obj :: struct {
	name:    string,
	note:    string,
	score:   i64,
	active:  bool,
	code:    [4]u8,
	address: Pj_Zero_Addr,
}

@(test)
test_parse_json_into_zero_alloc_and_scratch :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	defer context.allocator = old

	z: Pj_Zero_Obj
	addr_fields := [2]Field{
		field("street", &z.address.street, .Required, .Trim),
		field("zip", &z.address.zip, default_str("00000")),
	}
	fields := [6]Field{
		field("name", &z.name, .Required, .Trim, .Lower),
		field("note", &z.note, .Required),
		field("score", &z.score, default_i64(7)),
		field("active", &z.active, default_bool(true)),
		field("code", &z.code, .Required, exact_len(4), each_uint(.Positive)),
		object("address", addr_fields[:], .Required),
	}
	src := `{"name":"  ALICE  ","note":"line\nnext","code":[9,8,7,6],"address":{"street":"  Main  "}}`
	issues: [8]Issue
	scratch: [512]u8
	r := parse_json_string_into(src, fields[:], issues[:], scratch[:])
	testing.expectf(t, r.ok && len(r.issues) == 0, "zero-alloc parse failed: %d", len(r.issues))
	testing.expect(t, track.total_allocation_count == 0)
	testing.expect(t, z.name == "alice")
	testing.expect(t, z.note == "line\nnext")
	testing.expect(t, z.score == 7 && z.active)
	testing.expect(t, z.code == [4]u8{9, 8, 7, 6})
	testing.expect(t, z.address.street == "Main" && z.address.zip == "00000")

	keep := [1]string{"keep"}
	tags := keep[:]
	slice_fields := [1]Field{field("tags", &tags, .Required)}
	r = parse_json_string_into(`{"tags":["a","b"]}`, slice_fields[:], issues[:], scratch[:])
	testing.expect(t, !r.ok && len(r.issues) == 1 && r.issues[0].code == .Out_Of_Memory)
	testing.expect(t, len(tags) == 1 && tags[0] == "keep")
	testing.expect(t, track.total_allocation_count == 0)

	orig := "orig"
	tiny: [2]u8
	tiny_fields := [1]Field{field("name", &orig, .Required, .Lower)}
	r = parse_json_string_into(`{"name":"ABC"}`, tiny_fields[:], issues[:], tiny[:])
	testing.expect(t, !r.ok && len(r.issues) == 1 && r.issues[0].code == .Scratch_Too_Small)
	testing.expect(t, orig == "orig")

	escaped := "orig"
	esc_fields := [1]Field{field("note", &escaped, .Required)}
	r = parse_json_string_into(`{"note":"a\nb"}`, esc_fields[:], issues[:], nil)
	testing.expect(t, !r.ok && len(r.issues) == 1 && r.issues[0].code == .Scratch_Too_Small)
	testing.expect(t, escaped == "orig")
	testing.expect(t, track.total_allocation_count == 0)
}

@(test)
test_validate_json_into_and_alloc_pure_rules :: proc(t: ^testing.T) {
	rules := [4]Rule{
		str("name", .Required, .Trim, min_i(2), .Alpha),
		i32_rule("age", .Required, .Positive),
		u64_rule("id", .Required, min_u64(1)),
		array_str("tags", .Required, .Unique, each_str(.Lower, .Non_Empty)),
	}
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)

	issues: [8]Issue
	scratch: [256]u8
	r := validate_json_string_into(`{"name":"ab","age":21,"id":5,"tags":["ab","cd"]}`, rules[:], issues[:], scratch[:])
	testing.expectf(t, r.ok && len(r.issues) == 0, "pure validate failed: %d", len(r.issues))
	testing.expect(t, track.total_allocation_count == 0)

	r = validate_json_string_into(`{"name":"a","age":-1,"id":0,"tags":["x","x"]}`, rules[:], issues[:], scratch[:])
	testing.expect(t, !r.ok && len(r.issues) == 4)
	want_paths := [4]string{"name", "age", "id", "tags"}
	want_codes := [4]Code{.Too_Short, .Min, .Min, .Duplicate_Item}
	for issue, idx in r.issues {
		testing.expectf(t, issue.path == want_paths[idx] && issue.code == want_codes[idx],
			"issue %d got %s/%v want %s/%v", idx, issue.path, issue.code, want_paths[idx], want_codes[idx])
	}
	testing.expect(t, track.total_allocation_count == 0)

	alloc := mem.tracking_allocator(&track)
	alloc_src := `{"name":"ab","age":21,"id":5,"tags":["AB","AB"]}`
	r = validate_json(transmute([]u8)alloc_src, rules[:], {}, alloc)
	testing.expect(t, !r.ok && len(r.issues) == 1 && r.issues[0].code == .Duplicate_Item)
	report_destroy(&r)
	testing.expect(t, track.current_memory_allocated == 0 && len(track.allocation_map) == 0)
}

@(test)
test_parse_json_fail_fast :: proc(t: ^testing.T) {
	a, c: i32
	b: string
	issues: [8]Issue
	scratch: [256]u8
	fields := [3]Field{
		field("a", &a, .Required, .Positive),
		field("b", &b, .Required, .Email),
		field("c", &c, .Required),
	}
	r := parse_json_string_into(`{"a":-1,"b":"bad","c":-2}`, fields[:], issues[:], scratch[:], Options{flags = {.Fail_Fast}})
	testing.expect(t, !r.ok && len(r.issues) == 1 && r.issues[0].path == "a" && r.issues[0].code == .Min)
	r = parse_json_string_into(`{"a":-1,`, fields[:], issues[:], scratch[:], Options{flags = {.Fail_Fast}})
	testing.expect(t, !r.ok && len(r.issues) == 1 && r.issues[0].code == .Min)
	missing := [2]Field{field("x", &a, .Required), field("y", &b, .Required)}
	r = parse_json_string_into(`{}`, missing[:], issues[:], scratch[:], Options{flags = {.Fail_Fast}})
	testing.expect(t, !r.ok && len(r.issues) == 1 && r.issues[0].path == "x" && r.issues[0].code == .Required)
}

@(test)
test_parse_json_strict_fields :: proc(t: ^testing.T) {
	issues: [8]Issue
	scratch: [256]u8
	name := ""
	strict_fields := [1]Field{field("name", &name, .Required)}
	strict_json := `{"name":"a","extra":{"nested":[1,2,{"x":true}]},"z":3}`
	r := parse_json_string_into(strict_json, strict_fields[:], issues[:], scratch[:])
	testing.expect(t, r.ok && name == "a")
	r = parse_json_string_into(strict_json, strict_fields[:], issues[:], scratch[:], Options{flags = {.Strict}})
	testing.expect(t, !r.ok && len(r.issues) == 2 && name == "a")
	testing.expect(t, r.issues[0].path == "extra" && r.issues[0].code == .Unknown_Field)
	testing.expect(t, r.issues[1].path == "z" && r.issues[1].code == .Unknown_Field)
	street := ""
	child := [1]Field{field("street", &street, .Required)}
	obj_fields := [1]Field{object("addr", child[:], .Required, .Strict)}
	r = parse_json_string_into(`{"addr":{"street":"Main","wat":1}}`, obj_fields[:], issues[:], scratch[:])
	testing.expect(t, !r.ok && len(r.issues) == 1)
	testing.expect(t, r.issues[0].path == "addr.wat" && r.issues[0].code == .Unknown_Field)
}

@(test)
test_parse_json_nullable_fields :: proc(t: ^testing.T) {
	issues: [8]Issue
	scratch: [256]u8
	s := "keep"
	var_i := i32(5)
	null_fields := [2]Field{
		field("s", &s, .Required, .Nullable),
		field("i", &var_i, .Required),
	}
	r := parse_json_string_into(`{"s":null,"i":null}`, null_fields[:], issues[:], scratch[:])
	testing.expect(t, !r.ok && len(r.issues) == 1 && r.issues[0].path == "i" && r.issues[0].code == .Null_Not_Allowed)
	testing.expect(t, s == "keep" && var_i == 5)
}

@(test)
test_parse_json_coerce_and_width_overflow :: proc(t: ^testing.T) {
	iv: i32
	fv: f64
	bv: bool
	issues: [8]Issue
	scratch: [128]u8
	fields := [3]Field{
		field("i", &iv, .Required, type_msg("need number")),
		field("f", &fv, .Required, type_msg("need float")),
		field("b", &bv, .Required, type_msg("need bool")),
	}
	coerce_json := `{"i":"42","f":"3.14","b":"true"}`
	r := parse_json_string_into(coerce_json, fields[:], issues[:], scratch[:], Options{flags = {.Coerce}})
	testing.expect(t, r.ok && iv == 42 && fv == 3.14 && bv)
	iv = 0
	fv = 0
	bv = false
	r = parse_json_string_into(coerce_json, fields[:], issues[:], scratch[:])
	testing.expect(t, !r.ok && len(r.issues) == 3 && !bv && iv == 0 && fv == 0)
	testing.expect(t, r.issues[0].path == "i" && r.issues[0].code == .Wrong_Type && r.issues[0].message == "need number")
	testing.expect(t, r.issues[1].path == "f" && r.issues[1].code == .Wrong_Type && r.issues[1].message == "need float")
	testing.expect(t, r.issues[2].path == "b" && r.issues[2].code == .Wrong_Type && r.issues[2].message == "need bool")

	u8v := u8(1)
	u32v := u32(2)
	i8v := i8(3)
	width_fields := [3]Field{
		field("u8", &u8v, .Required),
		field("u32", &u32v, .Required),
		field("i8", &i8v, .Required),
	}
	r = parse_json_string_into(`{"u8":300,"u32":-1,"i8":200}`, width_fields[:], issues[:], scratch[:])
	testing.expect(t, !r.ok && len(r.issues) == 3)
	testing.expect(t, r.issues[0].path == "u8" && r.issues[0].code == .Out_Of_Range)
	testing.expect(t, r.issues[1].path == "u32" && r.issues[1].code == .Out_Of_Range)
	testing.expect(t, r.issues[2].path == "i8" && r.issues[2].code == .Out_Of_Range)
	testing.expect(t, u8v == 1 && u32v == 2 && i8v == 3)
}

@(test)
test_parse_json_failed_arrays_cleanup_and_targets :: proc(t: ^testing.T) {
	o: Pj_Order
	orig_tags := [1]string{"keep"}
	orig_items := [1]Pj_Item{{name = "keep", qty = 1, price = 2}}
	o.tags = orig_tags[:]
	o.items = orig_items[:]
	o.code = [4]u8{9, 9, 9, 9}
	fields := [3]Field{
		field("tags", &o.tags, .Required, .Unique),
		array_of("items", &o.items, pj_bind_item, .Required),
		field("code", &o.code, .Required, exact_len(4), each_uint(.Positive)),
	}
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	src := `{"tags":["dup","dup"],"items":[{"name":"ok","qty":1,"price":1.5},{"name":"bad","qty":-1,"price":1.5}],"code":[1,-2,3,4]}`
	r := parse_json(transmute([]u8)src, fields[:], {}, alloc)
	testing.expectf(t, !r.ok && len(r.issues) == 3, "issues=%d", len(r.issues))
	if len(r.issues) == 3 {
		testing.expect(t, r.issues[0].path == "tags" && r.issues[0].code == .Duplicate_Item)
		testing.expect(t, r.issues[1].path == "items[1].qty" && r.issues[1].code == .Min)
		testing.expect(t, r.issues[2].path == "code[1]" && r.issues[2].code == .Out_Of_Range)
	}
	testing.expect(t, len(o.tags) == 1 && o.tags[0] == "keep")
	testing.expect(t, len(o.items) == 1 && o.items[0].name == "keep" && o.items[0].qty == 1)
	testing.expect(t, o.code == [4]u8{9, 9, 9, 9})
	report_destroy(&r)
	testing.expect(t, track.current_memory_allocated == 0 && len(track.allocation_map) == 0)
}

@(test)
test_parse_json_syntax_and_root_kind :: proc(t: ^testing.T) {
	val := i32(0)
	fields := [1]Field{field("a", &val, .Required)}
	issues: [4]Issue
	scratch: [128]u8
	bad := [?]string{`{`, `{"a":1,}`, `{"a":1} trailing`, `{"a":01}`, `{"a":"unterminated`}
	for src in bad {
		r := parse_json_string_into(src, fields[:], issues[:], scratch[:])
		testing.expectf(t, !r.ok && len(r.issues) >= 1 && r.issues[0].code == .Syntax, "src %s got %v", src, r.issues)
	}
	r := parse_json_string_into(`[]`, fields[:], issues[:], scratch[:])
	testing.expect(t, !r.ok && len(r.issues) == 1 && r.issues[0].code == .Wrong_Type)
	r = parse_json_string_into(`42`, fields[:], issues[:], scratch[:])
	testing.expect(t, !r.ok && len(r.issues) == 1 && r.issues[0].code == .Wrong_Type)
}
