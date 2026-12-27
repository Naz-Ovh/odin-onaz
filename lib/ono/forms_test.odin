package ono

import "base:runtime"
import "core:strings"
import "core:testing"
import vmem "core:mem/virtual"
import "onaz:net/http/multipart"
import "onaz:net/http/parse"
import "onaz:valo"

@(private)
Form_Test_Env :: struct {
	arena:        vmem.Arena,
	alloc:        runtime.Allocator,
	headers:      [4]parse.Header,
	header_count: int,
}

@(private)
form_test_env_init :: proc(env: ^Form_Test_Env) -> bool {
	if vmem.arena_init_growing(&env.arena) != .None {
		return false
	}
	env.alloc = vmem.arena_allocator(&env.arena)
	return true
}

@(private)
form_test_env_destroy :: proc(env: ^Form_Test_Env) {
	if env.arena.curr_block != nil || env.alloc.procedure != nil {
		vmem.arena_destroy(&env.arena)
	}
}

@(private)
form_test_reset :: proc(env: ^Form_Test_Env) {
	vmem.arena_free_all(&env.arena)
	env.header_count = 0
}

@(private)
form_test_header :: proc(env: ^Form_Test_Env, name, value: string) {
	if env.header_count < len(env.headers) {
		env.headers[env.header_count] = parse.Header{name = name, value = value}
		env.header_count += 1
	}
}

@(private)
form_test_ctx :: proc(env: ^Form_Test_Env) -> Ctx(Test_State) {
	c: Ctx(Test_State)
	c.arena = env.alloc
	c.req_headers = env.headers[:env.header_count]
	return c
}

@(test)
test_query_all_and_pairs :: proc(t: ^testing.T) {
	env: Form_Test_Env
	if !testing.expect(t, form_test_env_init(&env), "arena init") {
		return
	}
	defer form_test_env_destroy(&env)

	c := form_test_ctx(&env)
	c.query = "tag=a&tag=hello+world%21&na%6De=v&tag=&bad=%ZZ&flag"
	all := query_all(&c, "tag")
	testing.expect_value(t, len(all), 3)
	if len(all) == 3 {
		testing.expect_value(t, all[0], "a")
		testing.expect_value(t, all[1], "hello world!")
		testing.expect_value(t, all[2], "")
	}
	values := query_all(&c, "name")
	testing.expect_value(t, len(values), 1)
	if len(values) == 1 {
		testing.expect_value(t, values[0], "v")
	}
	bad := query_all(&c, "bad")
	testing.expect_value(t, len(bad), 1)
	if len(bad) == 1 {
		testing.expect_value(t, bad[0], "%ZZ")
	}
	testing.expect_value(t, len(query_all(&c, "missing")), 0)

	names: [8]string
	vals: [8]string
	count := 0
	pairs_1 := query_pairs(&c)
	for name, value in query_next(&pairs_1) {
		if count < len(names) {
			names[count] = name
			vals[count] = value
		}
		count += 1
	}
	testing.expect_value(t, count, 6)
	if count >= 6 {
		testing.expect_value(t, names[0], "tag")
		testing.expect_value(t, vals[0], "a")
		testing.expect_value(t, names[1], "tag")
		testing.expect_value(t, vals[1], "hello world!")
		testing.expect_value(t, names[2], "name")
		testing.expect_value(t, vals[2], "v")
		testing.expect_value(t, vals[3], "")
		testing.expect_value(t, vals[4], "%ZZ")
		testing.expect_value(t, vals[5], "")
	}
	again := 0
	pairs_2 := query_pairs(&c)
	for _ in query_next(&pairs_2) {
		again += 1
	}
	testing.expect_value(t, again, 6)
}

@(test)
test_query_limits :: proc(t: ^testing.T) {
	env: Form_Test_Env
	if !testing.expect(t, form_test_env_init(&env), "arena init") {
		return
	}
	defer form_test_env_destroy(&env)

	b := strings.builder_make(env.alloc)
	for i in 0 ..< MAX_QUERY_PAIRS + 5 {
		if i > 0 {
			strings.write_byte(&b, '&')
		}
		strings.write_string(&b, "a=1")
	}
	c := form_test_ctx(&env)
	c.query = strings.to_string(b)
	count := 0
	pairs_3 := query_pairs(&c)
	for _ in query_next(&pairs_3) {
		count += 1
	}
	testing.expect_value(t, count, MAX_QUERY_PAIRS)
	vals := query_all(&c, "a")
	testing.expect_value(t, len(vals), MAX_QUERY_PAIRS)

	long_name := "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
	testing.expect(t, len(long_name) > MAX_FIELD_NAME, "long name setup")
	c2 := form_test_ctx(&env)
	c2.query = strings.concatenate([]string{long_name, "=1&b=2"}, env.alloc)
	count = 0
	pairs_4 := query_pairs(&c2)
	for _ in query_next(&pairs_4) {
		count += 1
	}
	testing.expect_value(t, count, 0)
	testing.expect_value(t, len(query_all(&c2, long_name)), 0)
}

@(test)
test_form_urlencoded :: proc(t: ^testing.T) {
	env: Form_Test_Env
	if !testing.expect(t, form_test_env_init(&env), "arena init") {
		return
	}
	defer form_test_env_destroy(&env)

	form_test_header(&env, "Content-Type", "application/x-www-form-urlencoded; charset=UTF-8")
	c := form_test_ctx(&env)
	c.body = transmute([]u8)string("a=1&a=2&empty=&flag&enc=hello+world%21&na%6De=v&bad=%ZZ")
	v, ok := form_value(&c, "a")
	testing.expect(t, ok, "first a")
	testing.expect_value(t, v, "1")
	first_state := c._form
	all := form_all(&c, "a")
	testing.expect_value(t, len(all), 2)
	if len(all) == 2 {
		testing.expect_value(t, all[0], "1")
		testing.expect_value(t, all[1], "2")
	}
	testing.expect(t, c._form == first_state, "form parsed once")
	empty, eok := form_value(&c, "empty")
	testing.expect(t, eok && empty == "", "empty value")
	flag, fok := form_value(&c, "flag")
	testing.expect(t, fok && flag == "", "flag value")
	enc, enok := form_value(&c, "enc")
	testing.expect(t, enok && enc == "hello world!", "decoded value")
	name, nok := form_value(&c, "name")
	testing.expect(t, nok && name == "v", "decoded name")
	bad, bok := form_value(&c, "bad")
	testing.expect(t, bok && bad == "%ZZ", "bad escape keeps raw")
	_, missing := form_value(&c, "missing")
	testing.expect(t, !missing, "missing field")

	form_test_reset(&env)
	form_test_header(&env, "Content-Type", "text/plain")
	c = form_test_ctx(&env)
	c.body = transmute([]u8)string("a=1")
	_, wrong := form_value(&c, "a")
	testing.expect(t, !wrong, "wrong content type")
	first_state = c._form
	_, wrong2 := form_value(&c, "b")
	testing.expect(t, !wrong2 && c._form == first_state, "failed form parsed once")
}

@(test)
test_form_multipart :: proc(t: ^testing.T) {
	env: Form_Test_Env
	if !testing.expect(t, form_test_env_init(&env), "arena init") {
		return
	}
	defer form_test_env_destroy(&env)

	body: [dynamic]u8
	body.allocator = env.alloc
	w: multipart.Writer
	testing.expect_value(t, multipart.writer_init(&w, &body, "ono-form-boundary"), multipart.Error.None)
	testing.expect_value(t, multipart.writer_write_field(&w, "tag", transmute([]u8)string("one")), multipart.Error.None)
	testing.expect_value(t, multipart.writer_write_field(&w, "tag", transmute([]u8)string("two")), multipart.Error.None)
	testing.expect_value(t, multipart.writer_write_field(&w, "title", transmute([]u8)string("hello")), multipart.Error.None)
	bin := []u8{0, 1, 2, 127, 128, 254, 255, 42}
	testing.expect_value(t, multipart.writer_write_file(&w, "upload", "blob.bin", "application/octet-stream", bin), multipart.Error.None)
	testing.expect_value(t, multipart.writer_close(&w), multipart.Error.None)
	_, ct_err := multipart.writer_content_type(&w, env.alloc)
	testing.expect_value(t, ct_err, multipart.Error.None)

	form_test_header(&env, "Content-Type", "multipart/form-data; boundary=ono-form-boundary")
	c := form_test_ctx(&env)
	c.body = body[:]
	tags := form_all(&c, "tag")
	testing.expect_value(t, len(tags), 2)
	if len(tags) == 2 {
		testing.expect_value(t, tags[0], "one")
		testing.expect_value(t, tags[1], "two")
	}
	title, tok := form_value(&c, "title")
	testing.expect(t, tok && title == "hello", "multipart text")
	file, fok := form_file(&c, "upload")
	testing.expect(t, fok, "multipart file")
	if fok {
		testing.expect_value(t, file.name, "blob.bin")
		testing.expect_value(t, file.content_type, "application/octet-stream")
		testing.expect_value(t, len(file.data), len(bin))
		inside := false
		if len(file.data) > 0 && len(c.body) > 0 {
			base := uintptr(raw_data(c.body))
			ptr := uintptr(raw_data(file.data))
			inside = ptr >= base && ptr < base + uintptr(len(c.body))
		}
		testing.expect(t, inside, "file data points into body")
	}
	_, no_file := form_file(&c, "title")
	testing.expect(t, !no_file, "text field is not a file")

	form_test_reset(&env)
	form_test_header(&env, "Content-Type", "multipart/form-data; boundary=ono-form-boundary")
	c = form_test_ctx(&env)
	c.body = transmute([]u8)string("not multipart")
	_, bad := form_value(&c, "title")
	testing.expect(t, !bad, "malformed multipart")
	_, bad_file := form_file(&c, "upload")
	testing.expect(t, !bad_file, "malformed multipart file")
}

@(test)
test_form_limits :: proc(t: ^testing.T) {
	env: Form_Test_Env
	if !testing.expect(t, form_test_env_init(&env), "arena init") {
		return
	}
	defer form_test_env_destroy(&env)

	b := strings.builder_make(env.alloc)
	for i in 0 ..< MAX_FORM_PAIRS + 1 {
		if i > 0 {
			strings.write_byte(&b, '&')
		}
		strings.write_string(&b, "a=1")
	}
	form_test_header(&env, "Content-Type", "application/x-www-form-urlencoded")
	c := form_test_ctx(&env)
	c.body = transmute([]u8)strings.to_string(b)
	_, ok := form_value(&c, "a")
	testing.expect(t, !ok, "too many form fields")
	target: int
	fields := [1]valo.Field{valo.field("a", &target, .Optional)}
	res := valid_form(&c, fields[:])
	body, is_body := res.(Body)
	testing.expect(t, is_body && body.status == 413, "too many pairs status")
	if is_body {
		testing.expect(t, strings.contains(string(body.data), `"code":"too_many_items"`), "limit code")
	}

	form_test_reset(&env)
	long_name := "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
	form_test_header(&env, "Content-Type", "application/x-www-form-urlencoded")
	c = form_test_ctx(&env)
	c.body = transmute([]u8)strings.concatenate([]string{long_name, "=1"}, env.alloc)
	_, long_ok := form_value(&c, long_name)
	testing.expect(t, !long_ok, "too long name")
	res = valid_form(&c, fields[:])
	body, is_body = res.(Body)
	testing.expect(t, is_body && body.status == 413, "too long name status")
}

@(private)
form_e2e_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	v, ok := form_value(c, "a")
	if !ok {
		return err(400, "missing")
	}
	return text(200, v)
}

@(test)
test_form_state_resets_per_request :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	post(&app, "/f", form_e2e_handler)
	rs, serr := start(&app, "127.0.0.1", 0)
	if serr != .None {
		testing.expectf(t, false, "start failed: %v", serr)
		return
	}
	defer stop(&rs)
	req1 := "POST /f HTTP/1.1\r\nHost: x\r\nContent-Type: application/x-www-form-urlencoded\r\nContent-Length: 5\r\nConnection: close\r\n\r\na=one"
	res := raw_request(rs.port, req1)
	testing.expectf(t, res.ok && res.status == 200, "first status=%d", res.status)
	if res.ok && res.status == 200 {
		testing.expect_value(t, string(res.body[:res.body_len]), "one")
	}
	req2 := "POST /f HTTP/1.1\r\nHost: x\r\nContent-Type: application/x-www-form-urlencoded\r\nContent-Length: 5\r\nConnection: close\r\n\r\na=two"
	res = raw_request(rs.port, req2)
	testing.expectf(t, res.ok && res.status == 200, "second status=%d", res.status)
	if res.ok && res.status == 200 {
		testing.expect_value(t, string(res.body[:res.body_len]), "two")
	}
}

@(test)
test_forms_fuzz_seeded :: proc(t: ^testing.T) {
	env: Form_Test_Env
	if !testing.expect(t, form_test_env_init(&env), "arena init") {
		return
	}
	defer form_test_env_destroy(&env)

	buf: [512]u8
	state: u64 = 0x9e3779b97f4a7c15
	rng :: proc(s: ^u64) -> u64 {
		x := s^
		x ~= x >> 12
		x ~= x << 25
		x ~= x >> 27
		s^ = x
		return x * 2685821657736338717
	}
	specials := "&=%+%ZZ\r\n--b;\"'\\"
	iterations :: 60000
	for iter in 0 ..< iterations {
		form_test_reset(&env)
		n := int(rng(&state) % 257)
		for i in 0 ..< n {
			buf[i] = u8(rng(&state) & 0xff)
		}
		for _ in 0 ..< 4 {
			if n > 0 {
				pos := int(rng(&state) % u64(n))
				buf[pos] = specials[int(rng(&state) % u64(len(specials)))]
			}
		}
		sval: string
		ival: i32
		fields := [2]valo.Field{
			valo.field("a", &sval, .Optional),
			valo.field("n", &ival, .Optional),
		}
		c := form_test_ctx(&env)
		c.query = transmute(string)buf[:n]
		_ = query_all(&c, "a")
		pairs_5 := query_pairs(&c)
		for name, value in query_next(&pairs_5) {
			_ = name
			_ = value
		}
		_ = valid_query(&c, fields[:])
		if iter % 3 == 0 {
			form_test_header(&env, "Content-Type", "multipart/form-data; boundary=b")
		} else {
			form_test_header(&env, "Content-Type", "application/x-www-form-urlencoded")
		}
		c = form_test_ctx(&env)
		c.body = buf[:n]
		_, _ = form_value(&c, "a")
		_ = form_all(&c, "a")
		_, _ = form_file(&c, "f")
		_ = valid_form(&c, fields[:])
	}
}

@(test)
test_query_walk_starts_again_after_a_break :: proc(t: ^testing.T) {
	env: Form_Test_Env
	if !testing.expect(t, form_test_env_init(&env), "arena init") {
		return
	}
	defer form_test_env_destroy(&env)
	c := form_test_ctx(&env)
	c.query = "a=1&b=2&c=3"
	outer := 0
	want := [3]string{"a", "b", "c"}
	walk := query_pairs(&c)
	for name in query_next(&walk) {
		inner := query_pairs(&c)
		for first in query_next(&inner) {
			testing.expect_value(t, first, "a")
			break
		}
		testing.expect_value(t, name, want[outer])
		outer += 1
	}
	testing.expect_value(t, outer, 3)
}

@(test)
test_error_text_is_always_utf8 :: proc(t: ^testing.T) {
	env: Form_Test_Env
	if !testing.expect(t, form_test_env_init(&env), "arena init") {
		return
	}
	defer form_test_env_destroy(&env)
	b := strings.builder_make(env.alloc)
	write_json_string(&b, "a\xffb\x00\"")
	testing.expect_value(t, strings.to_string(b), "\"a\uFFFDb\\u0000\\\"\"")
}
