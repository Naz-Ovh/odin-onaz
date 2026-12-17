package valo

import "core:math"
import "core:mem"
import "core:testing"

@(private)
vt_expect_str :: proc(t: ^testing.T, input: string, steps: []Str_Step, want: Code) {
	_, err := run_str_pipe(input, steps)
	testing.expectf(t, err.code == want, "str %q: got %v want %v", input, err.code, want)
}
@(private)
vt_expect_i64 :: proc(t: ^testing.T, val: i64, steps: []Int_Step, want: Code) {
	err := run_i64_pipe(val, steps)
	testing.expectf(t, err.code == want, "i64 %d: got %v want %v", val, err.code, want)
}
@(private)
vt_expect_u64 :: proc(t: ^testing.T, val: u64, steps: []Uint_Step, want: Code) {
	err := run_u64_pipe(val, steps)
	testing.expectf(t, err.code == want, "u64 %d: got %v want %v", val, err.code, want)
}
@(private)
vt_expect_f64 :: proc(t: ^testing.T, val: f64, steps: []Float_Step, want: Code) {
	err := run_f64_pipe(val, steps)
	testing.expectf(t, err.code == want, "f64 %v: got %v want %v", val, err.code, want)
}
@(private)
vt_is_ok_str :: proc(s: string) -> bool {
	return s == "ok"
}
@(private)
vt_is_even_i64 :: proc(v: i64) -> bool {
	return v % 2 == 0
}
@(private)
vt_is_small_u64 :: proc(v: u64) -> bool {
	return v < 10
}
@(private)
vt_is_half_f64 :: proc(v: f64) -> bool {
	return v == 0.5
}
@(private)
vt_is_true_bool :: proc(v: bool) -> bool {
	return v
}
@(test)
test_str_pipe_formats_and_actions :: proc(t: ^testing.T) {
	vt_expect_str(t, "a@b.co", {Str_Action.Email}, .None)
	vt_expect_str(t, "bad", {Str_Action.Email}, .Invalid_Email)
	vt_expect_str(t, "https://example.com/x", {Str_Action.Url}, .None)
	vt_expect_str(t, "ftp://x", {Str_Action.Url}, .Invalid_Url)
	vt_expect_str(t, "550e8400-e29b-41d4-a716-446655440000", {Str_Action.Uuid}, .None)
	vt_expect_str(t, "550e8400", {Str_Action.Uuid}, .Invalid_Uuid)
	vt_expect_str(t, "127.0.0.1", {Str_Action.Ipv4}, .None)
	vt_expect_str(t, "256.1.1.1", {Str_Action.Ipv4}, .Invalid_Ipv4)
	vt_expect_str(t, "::1", {Str_Action.Ipv6}, .None)
	vt_expect_str(t, ":::", {Str_Action.Ipv6}, .Invalid_Ipv6)
	vt_expect_str(t, "2024-02-29", {Str_Action.Date_Iso}, .None)
	vt_expect_str(t, "2023-02-29", {Str_Action.Date_Iso}, .Invalid_Date)
	vt_expect_str(t, "2024-01-01T00:00:00Z", {Str_Action.Rfc3339}, .None)
	vt_expect_str(t, "2024-01-01", {Str_Action.Rfc3339}, .Invalid_Datetime)
	vt_expect_str(t, "hello-world", {Str_Action.Slug}, .None)
	vt_expect_str(t, "-bad-", {Str_Action.Slug}, .Invalid_Slug)
	vt_expect_str(t, "1.2.3-rc.1", {Str_Action.Semver}, .None)
	vt_expect_str(t, "01.2.3", {Str_Action.Semver}, .Invalid_Semver)
	vt_expect_str(t, "deadBEEF", {Str_Action.Hex}, .None)
	vt_expect_str(t, "xyz", {Str_Action.Hex}, .Invalid_Hex)
	vt_expect_str(t, "0123", {Str_Action.Digits}, .None)
	vt_expect_str(t, "12a", {Str_Action.Digits}, .Invalid_Digits)
	vt_expect_str(t, "abcZ", {Str_Action.Alpha}, .None)
	vt_expect_str(t, "a1", {Str_Action.Alpha}, .Invalid_Alpha)
	vt_expect_str(t, "a1Z", {Str_Action.Alnum}, .None)
	vt_expect_str(t, "a-1", {Str_Action.Alnum}, .Invalid_Alnum)
	vt_expect_str(t, "", {Str_Action.Required}, .Required)
	vt_expect_str(t, "x", {Str_Action.Required}, .None)
	vt_expect_str(t, "", {Str_Action.Non_Empty}, .Too_Short)
	vt_expect_str(t, "", {Str_Action.Optional, Str_Action.Nullable}, .None)
}
@(test)
test_str_pipe_length_steps_and_messages :: proc(t: ^testing.T) {
	_, err := run_str_pipe("a", {Min_I64{value = 2}})
	testing.expect(t, err.code == .Too_Short && err.limit_i64 == 2)
	_, err = run_str_pipe("abc", {Max_I64{value = 2}})
	testing.expect(t, err.code == .Too_Long && err.limit_i64 == 2)
	_, err = run_str_pipe("a", {Range_I64{min = 2, max = 4}})
	testing.expect(t, err.code == .Range && err.limit_i64 == 2 && err.limit_hi_i64 == 4)
	_, err = run_str_pipe("ab", {Range_I64{min = 2, max = 2}})
	testing.expect(t, err.code == .None)
	_, err = run_str_pipe("abc", {Exact_Len{value = 2}})
	testing.expect(t, err.code == .Exact_Len && err.limit_i64 == 2)
	_, err = run_str_pipe("é", {Min_I64{value = 2}})
	testing.expect(t, err.code == .None)
	_, err = run_str_pipe("é", {Min_I64{value = 2}}, nil, {.Rune_Len})
	testing.expect(t, err.code == .Too_Short)
	_, err = run_str_pipe("é", {Max_I64{value = 1}}, nil, {.Rune_Len})
	testing.expect(t, err.code == .None)
	_, err = run_str_pipe("abc", {Prefix{value = "ab"}, Suffix{value = "bc"}, Contains{value = "b"}})
	testing.expect(t, err.code == .None)
	_, err = run_str_pipe("abc", {Prefix{value = "zz", msg = "pre"}})
	testing.expect(t, err.code == .Prefix && err.message == "pre")
	_, err = run_str_pipe("abc", {Suffix{value = "zz"}})
	testing.expect(t, err.code == .Suffix)
	_, err = run_str_pipe("abc", {Contains{value = "zz"}})
	testing.expect(t, err.code == .Contains)
	_, err = run_str_pipe("b", {One_Of{choices = []string{"a", "b"}}})
	testing.expect(t, err.code == .None)
	_, err = run_str_pipe("c", {One_Of{choices = []string{"a", "b"}}})
	testing.expect(t, err.code == .Not_In_Choices)
	_, err = run_str_pipe("x", {Str_Action.Email, Email_Msg{msg = "email msg"}})
	testing.expect(t, err.message == "email msg")
	_, err = run_str_pipe("x", {Str_Action.Required, Required_Msg{msg = "need it"}})
	testing.expect(t, err.message == "")
	_, err = run_str_pipe("", {Str_Action.Required, Required_Msg{msg = "need it"}})
	testing.expect(t, err.code == .Required && err.message == "need it")
	_, err = run_str_pipe("x", {Prefix{value = "a", msg = "step"}, Step_Msg{msg = "override"}})
	testing.expect(t, err.message == "override")
	_, err = run_str_pipe("", {required("custom")})
	testing.expect(t, err.code == .Required && err.message == "custom")
	_, err = run_str_pipe("bad", {email("custom")})
	testing.expect(t, err.code == .Invalid_Email && err.message == "custom")
	_, err = run_str_pipe("bad", {url("custom")})
	testing.expect(t, err.code == .Invalid_Url && err.message == "custom")
	_, err = run_str_pipe("bad", {uuid("custom")})
	testing.expect(t, err.code == .Invalid_Uuid && err.message == "custom")
	// Standalone Step_Msg after a passing step is a no-op.
	_, err = run_str_pipe("x", {Str_Action.Trim, Step_Msg{msg = "ignored"}, Str_Action.Email})
	testing.expect(t, err.code == .Invalid_Email && err.message == "")
	_, err = run_str_pipe("ok", {Check_Str{fn = vt_is_ok_str, msg = "must be ok"}})
	testing.expect(t, err.code == .None)
	_, err = run_str_pipe("no", {Check_Str{fn = vt_is_ok_str, msg = "must be ok"}})
	testing.expect(t, err.code == .Custom && err.message == "must be ok")
	_, err = run_str_pipe("x", {Default_Str{value = "d"}})
	testing.expect(t, err.code == .None)
}
@(test)
test_str_pipe_transforms_and_scratch :: proc(t: ^testing.T) {
	out, err := run_str_pipe("  hello  ", {Str_Action.Trim})
	testing.expect(t, err.code == .None && out == "hello")
	out, err = run_str_pipe("abc", {Str_Action.Lower})
	testing.expect(t, err.code == .None && out == "abc")
	out, err = run_str_pipe("ABC", {Str_Action.Lower})
	testing.expect(t, err.code == .Scratch_Too_Small && out == "ABC")
	buf: [4]u8
	out, err = run_str_pipe("ABC", {Str_Action.Lower}, buf[:2])
	testing.expect(t, err.code == .Scratch_Too_Small)
	out, err = run_str_pipe("ABC", {Str_Action.Lower}, buf[:3])
	testing.expect(t, err.code == .None && out == "abc")
	out, err = run_str_pipe("ABC", {Str_Action.Upper})
	testing.expect(t, err.code == .None && out == "ABC")
	out, err = run_str_pipe("abc", {Str_Action.Upper}, buf[:2])
	testing.expect(t, err.code == .Scratch_Too_Small)
	out, err = run_str_pipe("abc", {Str_Action.Upper}, buf[:3])
	testing.expect(t, err.code == .None && out == "ABC")
}
@(test)
test_int_and_uint_pipes :: proc(t: ^testing.T) {
	vt_expect_i64(t, 0, {Int_Action.Positive}, .Min)
	vt_expect_i64(t, 1, {Int_Action.Positive}, .None)
	vt_expect_i64(t, -1, {Int_Action.Non_Negative}, .Min)
	vt_expect_i64(t, 0, {Int_Action.Non_Negative}, .None)
	vt_expect_i64(t, 0, {Int_Action.Negative}, .Max)
	vt_expect_i64(t, -1, {Int_Action.Negative}, .None)
	vt_expect_i64(t, 1, {Int_Action.Required, Int_Action.Optional, Int_Action.Nullable}, .None)
	vt_expect_i64(t, 1, {Min_I64{value = 2}}, .Min)
	vt_expect_i64(t, 3, {Max_I64{value = 2}}, .Max)
	vt_expect_i64(t, 1, {Range_I64{min = 2, max = 4}}, .Range)
	vt_expect_i64(t, 2, {Gt_I64{value = 2}}, .Gt)
	vt_expect_i64(t, 2, {Lt_I64{value = 2}}, .Lt)
	vt_expect_i64(t, 4, {Multiple_Of_I64{value = 2}}, .None)
	vt_expect_i64(t, 5, {Multiple_Of_I64{value = 2}}, .Multiple_Of)
	vt_expect_i64(t, 0, {Multiple_Of_I64{value = 0}}, .Multiple_Of)
	vt_expect_i64(t, 7, {Multiple_Of_I64{value = 0}}, .Multiple_Of)
	vt_expect_i64(t, min(i64), {Multiple_Of_I64{value = -1}}, .None)
	vt_expect_i64(t, -4, {Multiple_Of_I64{value = -2}}, .None)
	vt_expect_i64(t, -3, {Multiple_Of_I64{value = -2}}, .Multiple_Of)
	vt_expect_i64(t, 1, {Default_I64{value = 3}}, .None)
	err := run_i64_pipe(3, {Check_I64{fn = vt_is_even_i64, msg = "even"}})
	testing.expect(t, err.code == .Custom && err.message == "even")
	err = run_i64_pipe(3, {Min_I64{value = 5, msg = "small"}, Step_Msg{msg = "override"}})
	testing.expect(t, err.code == .Min && err.message == "override")

	vt_expect_u64(t, 0, {Uint_Action.Positive}, .Min)
	vt_expect_u64(t, 1, {Uint_Action.Positive}, .None)
	vt_expect_u64(t, 0, {Uint_Action.Required, Uint_Action.Optional, Uint_Action.Nullable}, .None)
	vt_expect_u64(t, 0, {Min_I64{value = -5}}, .None)
	vt_expect_u64(t, 1, {Min_I64{value = 2}}, .Min)
	vt_expect_u64(t, 5, {Max_I64{value = -1}}, .Max)
	vt_expect_u64(t, 5, {Max_I64{value = 4}}, .Max)
	vt_expect_u64(t, 0, {Range_I64{min = -2, max = -1}}, .Range)
	vt_expect_u64(t, 3, {Range_I64{min = 2, max = 4}}, .None)
	vt_expect_u64(t, 1, {Gt_I64{value = 2}}, .Gt)
	vt_expect_u64(t, 3, {Gt_I64{value = -2}}, .None)
	vt_expect_u64(t, 0, {Lt_I64{value = 0}}, .Lt)
	vt_expect_u64(t, 2, {Lt_I64{value = 3}}, .None)
	vt_expect_u64(t, 4, {Multiple_Of_I64{value = -2}}, .None)
	vt_expect_u64(t, 5, {Multiple_Of_I64{value = -2}}, .Multiple_Of)
	vt_expect_u64(t, 7, {Multiple_Of_I64{value = 0}}, .Multiple_Of)
	vt_expect_u64(t, 2, {Min_U64{value = 3}}, .Min)
	vt_expect_u64(t, 5, {Max_U64{value = 4}}, .Max)
	vt_expect_u64(t, 1, {Range_U64{min = 2, max = 4}}, .Range)
	vt_expect_u64(t, 1, {Default_I64{value = 2}, Default_U64{value = 3}}, .None)
	err = run_u64_pipe(11, {Check_U64{fn = vt_is_small_u64, msg = "small"}})
	testing.expect(t, err.code == .Custom && err.message == "small")
	err = run_u64_pipe(1, {Min_U64{value = 2}, Step_Msg{msg = "override"}})
	testing.expect(t, err.code == .Min && err.message == "override")
}
@(test)
test_float_and_bool_pipes :: proc(t: ^testing.T) {
	vt_expect_f64(t, 1.5, {Float_Action.Finite}, .None)
	vt_expect_f64(t, math.nan_f64(), {Float_Action.Finite}, .Not_Finite)
	vt_expect_f64(t, math.inf_f64(1), {Float_Action.Finite}, .Not_Finite)
	vt_expect_f64(t, math.inf_f64(-1), {Float_Action.Finite}, .Not_Finite)
	vt_expect_f64(t, 0, {Float_Action.Positive}, .Gt)
	vt_expect_f64(t, 0.25, {Float_Action.Positive}, .None)
	vt_expect_f64(t, -0.1, {Float_Action.Non_Negative}, .Min)
	vt_expect_f64(t, 0, {Float_Action.Non_Negative}, .None)
	vt_expect_f64(t, 0, {Float_Action.Negative}, .Lt)
	vt_expect_f64(t, -0.5, {Float_Action.Negative}, .None)
	vt_expect_f64(t, 1.5, {Min_I64{value = 2}}, .Min)
	vt_expect_f64(t, 3.5, {Max_I64{value = 2}}, .Max)
	vt_expect_f64(t, 1.5, {Range_I64{min = 2, max = 4}}, .Range)
	vt_expect_f64(t, 2.0, {Gt_I64{value = 2}}, .Gt)
	vt_expect_f64(t, 2.0, {Lt_I64{value = 2}}, .Lt)
	vt_expect_f64(t, 4.0, {Multiple_Of_I64{value = 2}}, .None)
	vt_expect_f64(t, 4.5, {Multiple_Of_I64{value = 2}}, .Multiple_Of)
	vt_expect_f64(t, 0.0, {Multiple_Of_I64{value = 0}}, .Multiple_Of)
	vt_expect_f64(t, 1.5, {Min_F64{value = 2}}, .Min)
	vt_expect_f64(t, 3.5, {Max_F64{value = 2}}, .Max)
	vt_expect_f64(t, 1.5, {Range_F64{min = 2, max = 4}}, .Range)
	vt_expect_f64(t, 2.0, {Gt_F64{value = 2}}, .Gt)
	vt_expect_f64(t, 2.0, {Lt_F64{value = 2}}, .Lt)
	vt_expect_f64(t, 0.5, {Default_I64{value = 1}, Default_F64{value = 2}}, .None)
	err := run_f64_pipe(2.0, {Check_F64{fn = vt_is_half_f64, msg = "half"}})
	testing.expect(t, err.code == .Custom && err.message == "half")
	err = run_f64_pipe(1.0, {Min_F64{value = 2}, Step_Msg{msg = "override"}})
	testing.expect(t, err.code == .Min && err.message == "override")

	berr := run_bool_pipe(false, {Bool_Action.Must_Be_True})
	testing.expect(t, berr.code == .Must_Be_True)
	berr = run_bool_pipe(true, {Bool_Action.Must_Be_True})
	testing.expect(t, berr.code == .None)
	berr = run_bool_pipe(true, {Bool_Action.Must_Be_False})
	testing.expect(t, berr.code == .Must_Be_False)
	berr = run_bool_pipe(false, {Bool_Action.Must_Be_False})
	testing.expect(t, berr.code == .None)
	berr = run_bool_pipe(true, {Bool_Action.Required, Bool_Action.Optional, Bool_Action.Nullable, Default_Bool{value = false}})
	testing.expect(t, berr.code == .None)
	berr = run_bool_pipe(false, {Check_Bool{fn = vt_is_true_bool, msg = "yes"}})
	testing.expect(t, berr.code == .Custom && berr.message == "yes")
	berr = run_bool_pipe(false, {Bool_Action.Must_Be_True, Step_Msg{msg = "override"}})
	testing.expect(t, berr.code == .Must_Be_True && berr.message == "override")
}
@(private)
Vt_Address :: struct {
	street: string,
	zip:    string,
}
@(private)
Vt_Order_Item :: struct {
	name:  string,
	qty:   i32,
	price: f64,
}
@(private)
Vt_Profile :: struct {
	s:      string,
	b:      bool,
	i8v:    i8,
	i16v:   i16,
	i32v:   i32,
	i64v:   i64,
	iv:     int,
	u8v:    u8,
	u16v:   u16,
	u32v:   u32,
	u64v:   u64,
	uv:     uint,
	f32v:   f32,
	f64v:   f64,
	tags:   []string,
	scores: [dynamic]i32,
	code:   [4]u8,
	address: Vt_Address,
	items:  []Vt_Order_Item,
}
@(private)
vt_bind_order_item :: proc(item: ^Vt_Order_Item, buf: []Field) -> []Field {
	buf[0] = field("name", &item.name, .Required, .Trim)
	buf[1] = field("qty", &item.qty, .Required, .Positive)
	buf[2] = field("price", &item.price, .Required, .Finite, .Non_Negative)
	return buf[:3]
}
@(private)
vt_global_msg :: proc(issue: Issue, user_data: rawptr) -> string {
	return "global error"
}
@(private)
vt_build_profile_fields :: proc(p: ^Vt_Profile, address_field: Field) -> [19]Field {
	return [19]Field{
		field("s", &p.s, .Required, .Trim),
		field("b", &p.b, .Required, .Must_Be_True),
		field("i8v", &p.i8v, .Required, .Positive),
		field("i16v", &p.i16v, .Required, .Positive),
		field("i32v", &p.i32v, .Required, .Positive),
		field("i64v", &p.i64v, .Required, .Positive),
		field("iv", &p.iv, .Required, .Positive),
		field("u8v", &p.u8v, .Required, .Positive),
		field("u16v", &p.u16v, .Required, .Positive),
		field("u32v", &p.u32v, .Required, .Positive),
		field("u64v", &p.u64v, .Required, .Positive),
		field("uv", &p.uv, .Required, .Positive),
		field("f32v", &p.f32v, .Required, .Finite, .Positive),
		field("f64v", &p.f64v, .Required, .Finite, .Positive),
		field("tags", &p.tags, .Required, .Unique, each_str(.Non_Empty)),
		field("scores", &p.scores, .Required, min(1), max(3), each_int(.Non_Negative)),
		field("code", &p.code, .Required, exact_len(4), each_uint(.Positive)),
		address_field,
		array_of("items", &p.items, vt_bind_order_item, .Required),
	}
}
@(test)
test_validate_into_zero_alloc_overflow_and_fail_fast :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	defer context.allocator = old

	s := "  ABC  "
	n := i64(0)
	bad := "x"
	fields := [3]Field{
		field("s", &s, .Required, .Trim, .Lower),
		field("n", &n, .Required, .Positive),
		field("bad", &bad, .Required, .Email),
	}
	issues: [4]Issue
	scratch: [64]u8
	r := validate_into(fields[:], issues[:], scratch[:])
	testing.expect(t, track.total_allocation_count == 0)
	testing.expect(t, !r.ok && len(r.issues) == 2 && r.issues[0].path == "n" && r.issues[0].code == .Min)
	testing.expect(t, r.issues[1].path == "bad" && r.issues[1].code == .Invalid_Email)
	testing.expect(t, s == "abc")
	testing.expect(t, track.total_allocation_count == 0)

	// Overflow marks the report without writing past the issue buffer.
	one: [1]Issue
	r = validate_into(fields[:], one[:], scratch[:])
	testing.expect(t, r.overflowed && len(r.issues) == 1 && !r.ok)

	// Fail_Fast stops on the first issue; Collect_All gathers every field.
	r = validate_into(fields[:], issues[:], scratch[:], Options{flags = {.Fail_Fast}})
	testing.expect(t, len(r.issues) == 1 && r.issues[0].path == "n" && !r.ok)
	r = validate_into(fields[:], issues[:], scratch[:])
	testing.expect(t, len(r.issues) == 2 && !r.ok)

	// Trim before Required catches whitespace-only input, and scratch failure is clean.
	blank := "   "
	req_fields := [1]Field{field("blank", &blank, .Trim, .Required)}
	r = validate_into(req_fields[:], issues[:], scratch[:])
	testing.expect(t, !r.ok && r.issues[0].code == .Required)
	tiny: [1]u8
	upper := "ABC"
	up_fields := [1]Field{field("upper", &upper, .Required, .Lower)}
	r = validate_into(up_fields[:], issues[:], tiny[:])
	testing.expect(t, !r.ok && r.issues[0].code == .Scratch_Too_Small)
	testing.expect(t, track.total_allocation_count == 0)
}
@(test)
test_validate_full_nested_struct :: proc(t: ^testing.T) {
	p: Vt_Profile
	p.s = "  alice  "
	p.b = true
	p.i8v = 1
	p.i16v = 2
	p.i32v = 3
	p.i64v = 4
	p.iv = 5
	p.u8v = 1
	p.u16v = 2
	p.u32v = 3
	p.u64v = 4
	p.uv = 5
	p.f32v = 1.5
	p.f64v = 2.5
	tag_arr := [3]string{"a", "b", "c"}
	p.tags = tag_arr[:]
	p.scores = make([dynamic]i32)
	defer delete(p.scores)
	append(&p.scores, 4)
	append(&p.scores, 5)
	p.code = [4]u8{1, 2, 3, 4}
	p.address = Vt_Address{street = "  Main  ", zip = "12345"}
	item_arr := [2]Vt_Order_Item{
		{name = "  one  ", qty = 1, price = 1.5},
		{name = "two", qty = 2, price = 2.5},
	}
	p.items = item_arr[:]
	addr_fields := [2]Field{
		field("street", &p.address.street, .Required, .Trim),
		field("zip", &p.address.zip, .Required, .Digits, exact_len(5)),
	}
	address_field := object("address", addr_fields[:], .Required)
	fields := vt_build_profile_fields(&p, address_field)

	r := validate(fields[:])
	testing.expectf(t, r.ok && len(r.issues) == 0, "valid profile failed: %d", len(r.issues))
	report_destroy(&r)
	testing.expect(t, p.s == "alice" && p.address.street == "Main")

	// Nested object, slice element and array_of child paths.
	p.address.zip = "1234"
	p.tags = []string{"ok", ""}
	item_arr[1].price = -1
	p.scores[0] = -3
	issues: [16]Issue
	scratch: [512]u8
	r = validate_into(fields[:], issues[:], scratch[:])
	testing.expect(t, !r.ok && len(r.issues) == 4)
	found_zip, found_tag, found_price, found_score := false, false, false, false
	for issue in r.issues {
		switch issue.path {
		case "address.zip":
			found_zip = issue.code == .Exact_Len
		case "tags[1]":
			found_tag = issue.code == .Too_Short
		case "items[1].price":
			found_price = issue.code == .Min
		case "scores[0]":
			found_score = issue.code == .Min
		}
	}
	testing.expect(t, found_zip && found_tag && found_price && found_score)

	// Custom message precedence and check_issue on an allocator-backed report.
	p.address.zip = "12345"
	p.tags = tag_arr[:]
	item_arr[1].price = 2.5
	p.scores[0] = 4
	p.s = "  alice  "
	dup_tags := []string{"dup", "dup"}
	bad_fields := [2]Field{
		field("tags", &dup_tags, .Unique),
		field("s", &p.s, .Required, .Email, Email_Msg{msg = "local email"}),
	}
	opts := Options{format_msg = vt_global_msg}
	r = validate(bad_fields[:], opts)
	testing.expect(t, !r.ok && len(r.issues) == 2)
	testing.expect(t, r.issues[0].message == "global error" && r.issues[1].message == "local email")
	testing.expect(t, check_issue(&r, "confirm", true))
	testing.expect(t, !check_issue(&r, "confirm", false, message = "must match"))
	testing.expect(t, !r.ok && len(r.issues) == 3 && r.issues[2].path == "confirm" && r.issues[2].message == "must match")
	report_destroy(&r)

	non_alloc := Report{ok = true}
	testing.expect(t, !check_issue(&non_alloc, "x", false))
	testing.expect(t, !non_alloc.ok)

	// No leaks from allocator-backed validation and report destruction.
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	p.address.zip = "abc"
	r = validate(fields[:], {}, alloc)
	testing.expect(t, !r.ok && len(r.issues) == 1)
	report_destroy(&r)
	testing.expect(t, track.current_memory_allocated == 0 && len(track.allocation_map) == 0)
}
@(test)
test_sink_join_and_field_presence :: proc(t: ^testing.T) {
	issues: [2]Issue
	scratch: [32]u8
	sink := sink_init_into(issues[:], scratch[:])
	testing.expect(t, sink_join_path(&sink, "", "name") == "name")
	testing.expect(t, sink_join_path(&sink, "parent", "child") == "parent.child")
	testing.expect(t, sink_join_path(&sink, "items", 12) == "items[12]")
	testing.expect(t, sink_join_path(&sink, "", 3) == "[3]")

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	asink := sink_init_alloc(alloc)
	joined := sink_join_path(&asink, "parent", "child")
	indexed := sink_join_path(&asink, "items", 7)
	testing.expect(t, joined == "parent.child" && indexed == "items[7]")
	r := sink_finish(&asink)
	testing.expect(t, r.ok && len(r.owned_strings) == 2)
	report_destroy(&r)
	testing.expect(t, track.current_memory_allocated == 0 && len(track.allocation_map) == 0)

	s: string
	f := field("s", &s, .Required, required("need it"), .Nullable, type_msg("wrong type"))
	req, nullable, req_msg, tmsg := field_presence(&f)
	testing.expect(t, req && nullable && req_msg == "need it" && tmsg == "wrong type")
}
@(test)
test_validate_array_steps_and_each :: proc(t: ^testing.T) {
	empty_s: []string
	dup_s := []string{"a", "a"}
	empty_i := []i32{}
	long_u := [4]u8{1, 2, 3, 4}
	short_u := [2]u8{1, 2}
	bad_f := []f64{1.5, math.nan_f64()}
	bad_b := []bool{true, false}
	bad_el := []string{"a@b.co", "bad"}
	fields := [8]Field{
		field("empty", &empty_s, .Required),
		field("dup", &dup_s, .Unique),
		field("empty_i", &empty_i, .Non_Empty),
		field("long", &long_u, .Required, max(2)),
		field("short", &short_u, .Required, exact_len(4)),
		field("bad_f", &bad_f, .Required, each_float(.Finite)),
		field("bad_b", &bad_b, .Required, each_bool(.Must_Be_True)),
		field("bad_el", &bad_el, .Required, each_str(.Email)),
	}
	issues: [16]Issue
	scratch: [256]u8
	r := validate_into(fields[:], issues[:], scratch[:])
	testing.expect(t, !r.ok && len(r.issues) == 8)
	want_paths := [8]string{
		"empty", "dup", "empty_i", "long",
		"short", "bad_f[1]", "bad_b[1]", "bad_el[1]",
	}
	want_codes := [8]Code{
		.Required, .Duplicate_Item, .Too_Few_Items, .Too_Many_Items,
		.Exact_Len, .Not_Finite, .Must_Be_True, .Invalid_Email,
	}
	for issue, idx in r.issues {
		testing.expectf(t, issue.path == want_paths[idx] && issue.code == want_codes[idx],
			"issue %d got %s/%v want %s/%v", idx, issue.path, issue.code, want_paths[idx], want_codes[idx])
	}
	r = validate_into(fields[:3], issues[:], scratch[:], Options{flags = {.Fail_Fast}})
	testing.expect(t, len(r.issues) == 1 && r.issues[0].code == .Required)
	// Lower+Trim writeback keeps later scratch paths from overwriting the stored string.
	sx := "  ABC  "
	bad := []string{"x"}
	two := [2]Field{
		field("x", &sx, .Required, .Lower, .Trim),
		field("tags", &bad, .Required, each_str(.Email)),
	}
	r = validate_into(two[:], issues[:], scratch[:])
	testing.expect(t, !r.ok && sx == "abc" && len(r.issues) == 1 && r.issues[0].path == "tags[0]")
}
