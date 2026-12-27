package ono

import oa_core "onaz:ono/middleware/openapi"
import "core:strings"
import "core:testing"
import "onaz:valo"

@(private)
Valid_Scalars :: struct {
	name:  string,
	flag:  bool,
	i8v:   i8,
	i16v:  i16,
	i32v:  i32,
	i64v:  i64,
	intv:  int,
	u8v:   u8,
	u16v:  u16,
	u32v:  u32,
	u64v:  u64,
	uintv: uint,
	f32v:  f32,
	f64v:  f64,
	fixed: [2]i32,
}

@(private)
valid_scalar_fields :: proc(s: ^Valid_Scalars) -> [15]valo.Field {
	return [15]valo.Field{
		valo.field("name", &s.name, .Required),
		valo.field("flag", &s.flag, .Required),
		valo.field("i8", &s.i8v, .Required),
		valo.field("i16", &s.i16v, .Required),
		valo.field("i32", &s.i32v, .Required, valo.min(-100), valo.max(100)),
		valo.field("i64", &s.i64v, .Required),
		valo.field("int", &s.intv, .Required),
		valo.field("u8", &s.u8v, .Required),
		valo.field("u16", &s.u16v, .Required),
		valo.field("u32", &s.u32v, .Required),
		valo.field("u64", &s.u64v, .Required),
		valo.field("uint", &s.uintv, .Required),
		valo.field("f32", &s.f32v, .Required),
		valo.field("f64", &s.f64v, .Required),
		valo.field("fixed", &s.fixed, .Required, valo.exact_len(2)),
	}
}

@(private)
Valid_Collections :: struct {
	tags:       []string,
	nums:       [dynamic]i32,
	fixed_tags: [2]string,
	fixed_nums: [2]u8,
}

@(private)
valid_collection_fields :: proc(s: ^Valid_Collections) -> [4]valo.Field {
	return [4]valo.Field{
		valo.field("tags", &s.tags, .Required, valo.exact_len(2), valo.each_str(.Non_Empty)),
		valo.field("nums", &s.nums, .Required, valo.exact_len(2), valo.each_int(valo.min(0))),
		valo.field("fixed_tags", &s.fixed_tags, .Required),
		valo.field("fixed_nums", &s.fixed_nums, .Required),
	}
}

@(private)
Valid_Item :: struct {
	name: string,
	qty:  i32,
}

@(private)
valid_bind_item :: proc(item: ^Valid_Item, buf: []valo.Field) -> []valo.Field {
	buf[0] = valo.field("name", &item.name, .Required, valo.min(2))
	buf[1] = valo.field("qty", &item.qty, .Required, valo.min(1))
	return buf[:2]
}

@(private)
valid_custom_invalid :: proc(c: ^Request, issues: []valo.Issue) -> Res {
	_, _ = c, issues
	return text(409, "custom")
}

@(private)
valid_test_json_ctx :: proc(env: ^Form_Test_Env, body: string) -> Ctx(Test_State) {
	form_test_reset(env)
	form_test_header(env, "Content-Type", "application/json")
	c := form_test_ctx(env)
	c.body = transmute([]u8)body
	return c
}

@(private)
valid_body_text :: proc(res: Res) -> (string, u16, string, bool) {
	b, ok := res.(Body)
	if !ok {
		return "", 0, "", false
	}
	return string(b.data), b.status, b.content_type, true
}

@(private)
valid_count_sub :: proc(haystack, needle: string) -> int {
	count := 0
	if len(needle) == 0 || len(needle) > len(haystack) {
		return 0
	}
	for i in 0 ..= len(haystack) - len(needle) {
		if haystack[i:i + len(needle)] == needle {
			count += 1
		}
	}
	return count
}

@(private)
valid_fill_scalars_query :: proc(c: ^Ctx(Test_State)) {
	c.query = "name=ada&flag=true&i8=-8&i16=-16&i32=-32&i64=-64&int=-7&u8=8&u16=16&u32=32&u64=64&uint=7&f32=1.5&f64=2.5&fixed=1&fixed=2"
}

@(private)
valid_check_scalars :: proc(t: ^testing.T, s: ^Valid_Scalars) {
	testing.expect_value(t, s.name, "ada")
	testing.expect_value(t, s.flag, true)
	testing.expect_value(t, s.i8v, i8(-8))
	testing.expect_value(t, s.i16v, i16(-16))
	testing.expect_value(t, s.i32v, i32(-32))
	testing.expect_value(t, s.i64v, i64(-64))
	testing.expect_value(t, s.intv, -7)
	testing.expect_value(t, s.u8v, u8(8))
	testing.expect_value(t, s.u16v, u16(16))
	testing.expect_value(t, s.u32v, u32(32))
	testing.expect_value(t, s.u64v, u64(64))
	testing.expect_value(t, s.uintv, uint(7))
	testing.expect_value(t, s.f32v, f32(1.5))
	testing.expect_value(t, s.f64v, f64(2.5))
	testing.expect_value(t, s.fixed[0], i32(1))
	testing.expect_value(t, s.fixed[1], i32(2))
}

@(test)
test_valid_json_scalars_and_collections :: proc(t: ^testing.T) {
	env: Form_Test_Env
	if !testing.expect(t, form_test_env_init(&env), "arena init") {
		return
	}
	defer form_test_env_destroy(&env)

	s: Valid_Scalars
	c := valid_test_json_ctx(&env, `{"name":"ada","flag":true,"i8":-8,"i16":-16,"i32":-32,"i64":-64,"int":-7,"u8":8,"u16":16,"u32":32,"u64":64,"uint":7,"f32":1.5,"f64":2.5,"fixed":[1,2]}`)
	fields := valid_scalar_fields(&s)
	res := valid_json(&c, fields[:])
	testing.expect(t, res == nil, "json scalars valid")
	valid_check_scalars(t, &s)

	col: Valid_Collections
	c = valid_test_json_ctx(&env, `{"tags":["a","b"],"nums":[1,2],"fixed_tags":["x","y"],"fixed_nums":[3,4]}`)
	cfields := valid_collection_fields(&col)
	res = valid_json(&c, cfields[:])
	testing.expect(t, res == nil, "json collections valid")
	testing.expect_value(t, len(col.tags), 2)
	if len(col.tags) == 2 {
		testing.expect_value(t, col.tags[0], "a")
		testing.expect_value(t, col.tags[1], "b")
	}
	testing.expect_value(t, len(col.nums), 2)
	testing.expect_value(t, col.fixed_tags[0], "x")
	testing.expect_value(t, col.fixed_nums[1], u8(4))

	items: []Valid_Item
	item_fields := [1]valo.Field{valo.array_of("items", &items, valid_bind_item, .Required, valo.exact_len(2))}
	c = valid_test_json_ctx(&env, `{"items":[{"name":"aa","qty":1},{"name":"bb","qty":2}]}`)
	res = valid_json(&c, item_fields[:])
	testing.expect(t, res == nil, "json array_of valid")
	testing.expect_value(t, len(items), 2)
	if len(items) == 2 {
		testing.expect_value(t, items[0].name, "aa")
		testing.expect_value(t, items[1].qty, i32(2))
	}
}

@(test)
test_valid_query_form_params_scalars :: proc(t: ^testing.T) {
	env: Form_Test_Env
	if !testing.expect(t, form_test_env_init(&env), "arena init") {
		return
	}
	defer form_test_env_destroy(&env)

	s: Valid_Scalars
	fields := valid_scalar_fields(&s)
	c := form_test_ctx(&env)
	valid_fill_scalars_query(&c)
	testing.expect(t, valid_query(&c, fields[:]) == nil, "query scalars valid")
	valid_check_scalars(t, &s)

	s = {}
	form_test_reset(&env)
	form_test_header(&env, "Content-Type", "application/x-www-form-urlencoded")
	c = form_test_ctx(&env)
	c.body = transmute([]u8)string("name=ada&flag=true&i8=-8&i16=-16&i32=-32&i64=-64&int=-7&u8=8&u16=16&u32=32&u64=64&uint=7&f32=1.5&f64=2.5&fixed=1&fixed=2")
	testing.expect(t, valid_form(&c, fields[:]) == nil, "form scalars valid")
	valid_check_scalars(t, &s)

	s = {}
	c = form_test_ctx(&env)
	param_keys := [8]string{"name", "flag", "i8", "i16", "i32", "i64", "int", "u8"}
	param_vals := [8]string{"ada", "true", "-8", "-16", "-32", "-64", "-7", "8"}
	for i in 0 ..< 8 {
		c.params[i] = Param{key = param_keys[i], value = param_vals[i]}
	}
	c.param_count = 8
	testing.expect(t, valid_params(&c, fields[0:8]) == nil, "params part 1 valid")
	param_keys2 := [8]string{"u16", "u32", "u64", "uint", "f32", "f64", "fixed", "fixed"}
	param_vals2 := [8]string{"16", "32", "64", "7", "1.5", "2.5", "1", "2"}
	for i in 0 ..< 8 {
		c.params[i] = Param{key = param_keys2[i], value = param_vals2[i]}
	}
	c.param_count = 8
	testing.expect(t, valid_params(&c, fields[8:15]) == nil, "params part 2 valid")
	valid_check_scalars(t, &s)
}

@(test)
test_valid_collections_query_form_params :: proc(t: ^testing.T) {
	env: Form_Test_Env
	if !testing.expect(t, form_test_env_init(&env), "arena init") {
		return
	}
	defer form_test_env_destroy(&env)

	query_text := "tags=a&tags=b&nums=1&nums=2&fixed_tags=x&fixed_tags=y&fixed_nums=3&fixed_nums=4"
	col: Valid_Collections
	fields := valid_collection_fields(&col)
	c := form_test_ctx(&env)
	c.query = query_text
	testing.expect(t, valid_query(&c, fields[:]) == nil, "query collections valid")
	testing.expect_value(t, len(col.tags), 2)
	testing.expect_value(t, len(col.nums), 2)
	testing.expect_value(t, col.fixed_tags[1], "y")

	col = {}
	form_test_header(&env, "Content-Type", "application/x-www-form-urlencoded")
	c = form_test_ctx(&env)
	c.body = transmute([]u8)query_text
	testing.expect(t, valid_form(&c, fields[:]) == nil, "form collections valid")
	testing.expect_value(t, len(col.tags), 2)
	testing.expect_value(t, col.fixed_nums[0], u8(3))
}

@(test)
test_valid_errors_and_codes :: proc(t: ^testing.T) {
	env: Form_Test_Env
	if !testing.expect(t, form_test_env_init(&env), "arena init") {
		return
	}
	defer form_test_env_destroy(&env)

	zip: string
	children := [1]valo.Field{valo.field("zip", &zip, .Required, valo.min(5))}
	fields := [1]valo.Field{valo.object("address", children[:])}
	c := valid_test_json_ctx(&env, `{"address":{"zip":"12"}}`)
	res := valid_json(&c, fields[:])
	body, status, ctype, ok := valid_body_text(res)
	testing.expect(t, ok, "problem body")
	testing.expect_value(t, status, u16(422))
	testing.expect_value(t, ctype, oa_core.PROBLEM_TYPE)
	want := `{"title":"Unprocessable Entity","status":422,"errors":[{"path":"address.zip","code":"too_short","message":"is too short","min":5}]}`
	testing.expect_value(t, body, want)

	c = valid_test_json_ctx(&env, `{"address":`)
	res = valid_json(&c, fields[:])
	body, status, _, ok = valid_body_text(res)
	testing.expect(t, ok && status == 400, "json syntax status")
	testing.expect(t, strings.contains(body, `"code":"syntax"`), "json syntax code")

	form_test_reset(&env)
	form_test_header(&env, "Content-Type", "text/plain")
	c = form_test_ctx(&env)
	c.body = transmute([]u8)string("{}")
	res = valid_json(&c, fields[:])
	body, status, ctype, ok = valid_body_text(res)
	testing.expect(t, ok && status == 415 && ctype == oa_core.PROBLEM_TYPE, "json content type")
	testing.expect(t, strings.contains(body, `"code":"wrong_type"`), "415 code")

	c = valid_test_json_ctx(&env, `{"a\"b\\c\n":1}`)
	opts := Valid_Options{options = valo.Options{flags = {.Strict}}}
	res = valid_json(&c, fields[:], opts)
	body, status, _, ok = valid_body_text(res)
	testing.expect(t, ok && status == 422, "strict unknown status")
	testing.expect(t, strings.contains(body, `"code":"unknown_field"`), "unknown code")
	testing.expect(t, strings.contains(body, `\"`), "escaped quote")
	testing.expect(t, strings.contains(body, `\\`), "escaped backslash")
	testing.expect(t, strings.contains(body, `\n`), "escaped newline")

	zip = ""
	c = valid_test_json_ctx(&env, `{"address":{"zip":"short"}}`)
	res = valid_json(&c, fields[:])
	testing.expect(t, res == nil, "valid nested")
}

@(test)
test_valid_missing_empty_limits_escape :: proc(t: ^testing.T) {
	env: Form_Test_Env
	if !testing.expect(t, form_test_env_init(&env), "arena init") {
		return
	}
	defer form_test_env_destroy(&env)

	name: string
	nick: string
	age: i32
	fields := [3]valo.Field{
		valo.field("name", &name, .Required, valo.min(2), valo.max(4)),
		valo.field("nick", &nick, valo.min(2), valo.max(4)),
		valo.field("age", &age, .Required),
	}
	c := form_test_ctx(&env)
	c.query = "age=abc"
	res := valid_query(&c, fields[:])
	body, status, _, ok := valid_body_text(res)
	testing.expect(t, ok && status == 422, "query missing required")
	testing.expect(t, strings.contains(body, `"path":"name"`), "missing path")
	testing.expect(t, strings.contains(body, `"code":"required"`), "required code")
	testing.expect(t, strings.contains(body, `"path":"age"`), "wrong type path")
	testing.expect(t, strings.contains(body, `"code":"wrong_type"`), "wrong type code")

	c = form_test_ctx(&env)
	c.query = "name=ab&age=1&nick="
	res = valid_query(&c, fields[:])
	body, status, _, ok = valid_body_text(res)
	testing.expect(t, ok && status == 422, "empty short")
	testing.expect(t, strings.contains(body, `"code":"too_short"`), "too short code")
	testing.expect(t, strings.contains(body, `"min":2`), "too short min")

	c = form_test_ctx(&env)
	c.query = "name=ab&age=1&nick=abcde"
	res = valid_query(&c, fields[:])
	body, status, _, ok = valid_body_text(res)
	testing.expect(t, ok && status == 422, "too long")
	testing.expect(t, strings.contains(body, `"code":"too_long"`), "too long code")
	testing.expect(t, strings.contains(body, `"max":4`), "too long max")

	c = form_test_ctx(&env)
	c.query = "name=%ZZ&age=1"
	testing.expect(t, valid_query(&c, fields[:]) == nil, "bad query escape stays raw")
	testing.expect_value(t, name, "%ZZ")

	c = form_test_ctx(&env)
	c.query = "name=ab&age=1"
	c.param_count = 1
	c.params[0] = Param{key = "id", value = "%ZZ"}
	pid: string
	pfields := [1]valo.Field{valo.field("id", &pid, .Required)}
	res = valid_params(&c, pfields[:])
	body, status, _, ok = valid_body_text(res)
	testing.expect(t, ok && status == 400, "bad param escape status")
	testing.expect(t, strings.contains(body, `"code":"syntax"`), "bad param code")

	form_test_reset(&env)
	form_test_header(&env, "Content-Type", "application/x-www-form-urlencoded")
	c = form_test_ctx(&env)
	c.body = transmute([]u8)string("age=1")
	res = valid_form(&c, fields[:])
	body, status, _, ok = valid_body_text(res)
	testing.expect(t, ok && status == 422, "form missing required")
	testing.expect(t, strings.contains(body, `"path":"name"`), "form missing path")

	form_test_reset(&env)
	form_test_header(&env, "Content-Type", "application/x-www-form-urlencoded")
	c = form_test_ctx(&env)
	c.body = transmute([]u8)string("name=%ZZ&age=1")
	testing.expect(t, valid_form(&c, fields[:]) == nil, "bad form escape stays raw")
	testing.expect_value(t, name, "%ZZ")

	c = form_test_ctx(&env)
	c.req_headers = nil
	c.body = transmute([]u8)string("{}")
	res = valid_form(&c, fields[:])
	body, status, _, ok = valid_body_text(res)
	testing.expect(t, ok && status == 415, "form missing content type")
}

@(test)
test_valid_options_limits_and_callback :: proc(t: ^testing.T) {
	env: Form_Test_Env
	if !testing.expect(t, form_test_env_init(&env), "arena init") {
		return
	}
	defer form_test_env_destroy(&env)

	a, b, cc, d, e: string
	fields := [5]valo.Field{
		valo.field("a", &a, .Required),
		valo.field("b", &b, .Required),
		valo.field("c", &cc, .Required),
		valo.field("d", &d, .Required),
		valo.field("e", &e, .Required),
	}
	c := valid_test_json_ctx(&env, `{}`)
	opts := Valid_Options{max_errors = 2}
	res := valid_json(&c, fields[:], opts)
	body, status, _, ok := valid_body_text(res)
	testing.expect(t, ok && status == 422, "limited errors status")
	testing.expect_value(t, valid_count_sub(body, `"path":`), 2)

	c = valid_test_json_ctx(&env, `{}`)
	custom_opts := Valid_Options{on_invalid = valid_custom_invalid}
	res = valid_json(&c, fields[:], custom_opts)
	body, status, _, ok = valid_body_text(res)
	testing.expect(t, ok && status == 409 && body == "custom", "custom invalid answer")

	c = valid_test_json_ctx(&env, `{}`)
	learned := valo.Options{flags = {.Fail_Fast}}
	fail_fast := Valid_Options{options = learned}
	res = valid_json(&c, fields[:], fail_fast)
	body, status, _, ok = valid_body_text(res)
	testing.expect(t, ok && status == 422, "fail fast status")
	testing.expect_value(t, valid_count_sub(body, `"path":`), 1)

	// A local Valid_Options must not leave the answer pointing into the stack frame.
	c = valid_test_json_ctx(&env, `{}`)
	res = valid_test_stack_options(&c)
	body, status, _, ok = valid_body_text(res)
	testing.expect(t, ok && status == 422 && len(body) > 0, "stack options answer")
}

@(private)
valid_test_stack_options :: proc(c: ^Ctx(Test_State)) -> Res {
	opts := Valid_Options{max_errors = 1}
	name: string
	fields := [1]valo.Field{valo.field("x", &name, .Required)}
	return valid_json(c, fields[:], opts)
}
