// Comprehensive tests for the direct-to-buffer JSON struct marshaler.
package njson

import "core:fmt"
import "core:strings"
import "core:testing"

@(private)
Mt_Mode :: enum {
	Fast,
	Balanced,
	Slow,
}

@(private)
Mt_Code :: enum u8 {
	Ok  = 2,
	Big = 200,
}

@(private)
Mt_Perm :: enum {
	Read,
	Write,
	Exec,
}

@(private)
Mt_Perms :: bit_set[Mt_Perm]

@(private)
Mt_Int_Bits :: bit_set[1 ..= 3; u8]

@(private)
Mt_Inner :: struct {
	id:      i64,
	enabled: bool,
}

@(private)
Mt_Value :: union {
	string,
	i64,
	bool,
	Mt_Inner,
}

@(private)
Mt_Hex :: distinct u32

@(private)
Mt_Fail :: distinct u8

@(private)
Mt_Big :: distinct u8

@(private)
mt_shape :: proc(t: ^testing.T, v: any, want: string, opts := MARSHAL_DEFAULT) {
	out, err := marshal(v, opts)
	if err != .None {
		testing.expectf(t, false, "marshal error %v for want %q", err, want)
		return
	}
	defer delete(out)
	got := string(out)
	testing.expectf(t, got == want, "got %q want %q", got, want)
}

@(test)
test_marshal_scalars :: proc(t: ^testing.T) {
	mt_shape(t, true, "true")
	mt_shape(t, false, "false")
	mt_shape(t, any{}, "null")
	mt_shape(t, i8(-128), "-128")
	mt_shape(t, i16(-32768), "-32768")
	mt_shape(t, i32(-2147483648), "-2147483648")
	mt_shape(t, min(i64), "-9223372036854775808")
	mt_shape(t, max(i64), "9223372036854775807")
	mt_shape(t, int(-42), "-42")
	mt_shape(t, u8(255), "255")
	mt_shape(t, u16(65535), "65535")
	mt_shape(t, max(u32), "4294967295")
	mt_shape(t, max(u64), "18446744073709551615")
	mt_shape(t, uint(42), "42")
	mt_shape(t, uintptr(123), "123")
	mt_shape(t, i128(-999), "-999")
	mt_shape(t, u128(123456), "123456")
	mt_shape(t, f16(1.5), "1.5")
	mt_shape(t, f32(1.5), "1.5")
	mt_shape(t, f64(-2.25), "-2.25")
	mt_shape(t, f64(0), "0.0")

	be32: u32be = 0x01020304
	le32: u32le = 0x01020304
	be_i16: i16be = -2
	le_i64: i64le = -123456
	be_f32: f32be = 1.5
	be_f64: f64be = -2.25
	mt_shape(t, be32, "16909060")
	mt_shape(t, le32, "16909060")
	mt_shape(t, be_i16, "-2")
	mt_shape(t, le_i64, "-123456")
	mt_shape(t, be_f32, "1.5")
	mt_shape(t, be_f64, "-2.25")

	big_i: i128 = i128(max(i64)) + 1
	out, err := marshal(big_i)
	testing.expect_value(t, err, Marshal_Error.Unsupported_Type)
	delete(out)
	big_u: u128 = u128(max(u64)) + 1
	out2, err2 := marshal(big_u)
	testing.expect_value(t, err2, Marshal_Error.Unsupported_Type)
	delete(out2)
}

@(test)
test_marshal_strings_and_escape :: proc(t: ^testing.T) {
	mt_shape(t, "hello", "\"hello\"")
	mt_shape(t, "", "\"\"")
	mt_shape(t, "0123456789abcdef\"tail", "\"0123456789abcdef\\\"tail\"")
	raw := "a\"b\\c\n\t\x00\x1f<>&é"
	mt_shape(t, raw, "\"a\\\"b\\\\c\\n\\t\\u0000\\u001f<>&é\"")

	cs := cstring("cstr")
	mt_shape(t, cs, "\"cstr\"")
	nil_cs: cstring = nil
	mt_shape(t, nil_cs, "null")

	opts := MARSHAL_DEFAULT
	opts.escape_html = true
	mt_shape(t, "a<b>c&d", "\"a\\u003cb\\u003ec\\u0026d\"", opts)
}

@(test)
test_marshal_enum_and_bitset :: proc(t: ^testing.T) {
	mt_shape(t, Mt_Mode.Balanced, "\"Balanced\"")
	mt_shape(t, Mt_Code.Big, "\"Big\"")
	mt_shape(t, Mt_Mode(9), "9")

	no_names := MARSHAL_DEFAULT
	no_names.use_enum_names = false
	mt_shape(t, Mt_Mode.Balanced, "1", no_names)
	mt_shape(t, Mt_Code.Big, "200", no_names)
	mt_shape(t, Mt_Mode(9), "9", no_names)

	perms := Mt_Perms{.Read, .Exec}
	mt_shape(t, perms, "[\"Read\",\"Exec\"]")
	mt_shape(t, perms, "[0,2]", no_names)
	empty: Mt_Perms
	mt_shape(t, empty, "[]")
	int_bits := Mt_Int_Bits{1, 3}
	mt_shape(t, int_bits, "[1,3]")

	pretty := MARSHAL_DEFAULT
	pretty.indent = 2
	mt_shape(t, perms, "[\n  \"Read\",\n  \"Exec\"\n]", pretty)
}

@(test)
test_marshal_containers_and_maps :: proc(t: ^testing.T) {
	mt_shape(t, []int{1, 2, 3}, "[1,2,3]")
	empty_slice: []int
	mt_shape(t, empty_slice, "[]")
	mt_shape(t, [3]u16{4, 5, 6}, "[4,5,6]")
	dyn := make([dynamic]int)
	defer delete(dyn)
	append(&dyn, 7, 8)
	mt_shape(t, dyn, "[7,8]")
	mt_shape(t, [][]string{{"a", "b"}, {"c"}}, "[[\"a\",\"b\"],[\"c\"]]")

	sorted := MARSHAL_DEFAULT
	sorted.sort_maps_by_key = true
	ms := make(map[string]int)
	defer delete(ms)
	ms["b"] = 2
	ms["a"] = 1
	ms["c"] = 3
	mt_shape(t, ms, "{\"a\":1,\"b\":2,\"c\":3}", sorted)

	mu := make(map[string]int)
	defer delete(mu)
	mu["only"] = 7
	mt_shape(t, mu, "{\"only\":7}")

	mi := make(map[u16]string)
	defer delete(mi)
	mi[443] = "https"
	mi[80] = "http"
	mt_shape(t, mi, "{\"80\":\"http\",\"443\":\"https\"}", sorted)

	msigned := make(map[i8]int)
	defer delete(msigned)
	msigned[-1] = -1
	msigned[2] = 2
	mt_shape(t, msigned, "{\"-1\":-1,\"2\":2}", sorted)

	mc := make(map[cstring]int)
	defer delete(mc)
	mc[cstring("b")] = 2
	mc[cstring("a")] = 1
	mt_shape(t, mc, "{\"a\":1,\"b\":2}", sorted)

	mn := make(map[string]^int)
	defer delete(mn)
	mn["none"] = nil
	mt_shape(t, mn, "{\"none\":null}", sorted)
}

@(test)
test_marshal_pointers_maybe_unions :: proc(t: ^testing.T) {
	n := 5
	p := &n
	mt_shape(t, p, "5")
	nil_p: ^int
	mt_shape(t, nil_p, "null")

	maybe_none: Maybe(int)
	mt_shape(t, maybe_none, "null")
	maybe_some: Maybe(int) = 12
	mt_shape(t, maybe_some, "12")

	u: Mt_Value = "hi"
	mt_shape(t, u, "\"hi\"")
	u = i64(42)
	mt_shape(t, u, "42")
	u = true
	mt_shape(t, u, "true")
	u = Mt_Inner{id = 7, enabled = false}
	mt_shape(t, u, "{\"id\":7,\"enabled\":false}")
	empty_u: Mt_Value
	mt_shape(t, empty_u, "null")
}

@(test)
test_marshal_struct_tags_and_omit :: proc(t: ^testing.T) {
	Config :: struct {
		using base: Mt_Inner,
		name:       string `json:"name"`,
		secret:     string `json:"-"`,
		alias:      string `json:"alias"`,
		opt:        string `json:"opt,omitempty"`,
		zero:       int,
		tags:       []string,
		ports:      [2]u16,
		mode:       Mt_Mode,
		perms:      Mt_Perms,
		maybe_none: Maybe(int),
		nil_ptr:    ^int,
		ptr_val:    ^int,
		value:      Mt_Value,
	}
	n := 9
	cfg := Config{
		base       = Mt_Inner{id = 42, enabled = true},
		name       = "fdm",
		secret     = "hidden",
		alias      = "v",
		opt        = "",
		zero       = 0,
		tags       = []string{"a", "b"},
		ports      = {80, 443},
		mode       = .Balanced,
		perms      = {.Read, .Exec},
		maybe_none = nil,
		nil_ptr    = nil,
		ptr_val    = &n,
		value      = Mt_Inner{id = 3, enabled = false},
	}
	want := "{\"id\":42,\"enabled\":true,\"name\":\"fdm\",\"alias\":\"v\",\"zero\":0," +
		"\"tags\":[\"a\",\"b\"],\"ports\":[80,443],\"mode\":\"Balanced\"," +
		"\"perms\":[\"Read\",\"Exec\"],\"maybe_none\":null,\"nil_ptr\":null," +
		"\"ptr_val\":9,\"value\":{\"id\":3,\"enabled\":false}}"
	mt_shape(t, cfg, want)
	testing.expect(t, !strings.contains(want, "hidden"))

	Omit :: struct {
		a: int,
		b: string,
		c: bool,
		d: []int,
		e: Maybe(int),
		f: int,
	}
	zero := Omit{f = 5}
	mt_shape(t, zero, "{\"a\":0,\"b\":\"\",\"c\":false,\"d\":[],\"e\":null,\"f\":5}")
	omit_opts := MARSHAL_DEFAULT
	omit_opts.omit_empty_all = true
	mt_shape(t, zero, "{\"f\":5}", omit_opts)
	filled := Omit{b = "x", c = true, d = []int{1}, f = 5}
	mt_shape(t, filled, "{\"b\":\"x\",\"c\":true,\"d\":[1],\"f\":5}", omit_opts)
}

@(test)
test_marshal_pretty_and_options :: proc(t: ^testing.T) {
	Pretty :: struct {
		name:  string,
		nums:  []int,
		empty: []int,
		ok:    bool,
		inner: Mt_Inner,
	}
	p := Pretty{
		name  = "odin",
		nums  = []int{1, 2},
		empty = nil,
		ok    = true,
		inner = Mt_Inner{id = 3, enabled = false},
	}
	want := "{\n" +
		"  \"name\": \"odin\",\n" +
		"  \"nums\": [\n" +
		"    1,\n" +
		"    2\n" +
		"  ],\n" +
		"  \"empty\": [],\n" +
		"  \"ok\": true,\n" +
		"  \"inner\": {\n" +
		"    \"id\": 3,\n" +
		"    \"enabled\": false\n" +
		"  }\n" +
		"}"
	pretty := MARSHAL_DEFAULT
	pretty.indent = 2
	mt_shape(t, p, want, pretty)

	m := make(map[string]int)
	defer delete(m)
	m["b"] = 2
	m["a"] = 1
	popts := pretty
	popts.sort_maps_by_key = true
	mt_shape(t, m, "{\n  \"a\": 1,\n  \"b\": 2\n}", popts)

	em := make(map[string]string)
	defer delete(em)
	em["<k>"] = "<>&"
	eopts := MARSHAL_DEFAULT
	eopts.sort_maps_by_key = true
	mt_shape(t, em, "{\"<k>\":\"<>&\"}", eopts)
	eopts.escape_html = true
	mt_shape(t, em, "{\"\\u003ck\\u003e\":\"\\u003c\\u003e\\u0026\"}", eopts)
}

@(private)
mt_marshal_hex :: proc(b: ^strings.Builder, v: any, opts: ^Marshal_Options) -> Marshal_Error {
	_ = opts
	val := (^Mt_Hex)(v.data)^
	fmt.sbprintf(b, "\"0x%04x\"", u32(val))
	return .None
}

@(private)
mt_marshal_fail :: proc(b: ^strings.Builder, v: any, opts: ^Marshal_Options) -> Marshal_Error {
	_ = b
	_ = v
	_ = opts
	return .Invalid_Key
}

@(private)
mt_marshal_big :: proc(b: ^strings.Builder, v: any, opts: ^Marshal_Options) -> Marshal_Error {
	_ = v
	_ = opts
	strings.write_byte(b, '"')
	for _ in 0 ..< 3000 {
		strings.write_byte(b, 'a')
	}
	strings.write_byte(b, '"')
	return .None
}

@(test)
test_marshal_custom_hooks :: proc(t: ^testing.T) {
	hooks := [?]Custom_Marshal_Entry{
		{id = typeid_of(Mt_Hex), fn = mt_marshal_hex},
		{id = typeid_of(Mt_Fail), fn = mt_marshal_fail},
		{id = typeid_of(Mt_Big), fn = mt_marshal_big},
	}
	opts := MARSHAL_DEFAULT
	opts.custom_marshalers = hooks[:]

	Doc :: struct {
		name:  string,
		color: Mt_Hex `json:"color,omitempty"`,
		after: string,
	}
	doc := Doc{name = "x", color = Mt_Hex(0x1a2b), after = "y"}
	mt_shape(t, doc, "{\"name\":\"x\",\"color\":\"0x1a2b\",\"after\":\"y\"}", opts)

	zero_doc := Doc{name = "z", color = Mt_Hex(0), after = "t"}
	mt_shape(t, zero_doc, "{\"name\":\"z\",\"color\":\"0x0000\",\"after\":\"t\"}", opts)

	mt_shape(t, []Mt_Hex{1, 2}, "[\"0x0001\",\"0x0002\"]", opts)
	mt_shape(t, Mt_Hex(0x00ff), "\"0x00ff\"", opts)

	Big_Doc :: struct {
		big:  Mt_Big,
		tail: string,
	}
	out, err := marshal(Big_Doc{big = 1, tail = "done"}, opts)
	testing.expect_value(t, err, Marshal_Error.None)
	defer delete(out)
	got := string(out)
	testing.expect(t, strings.has_prefix(got, "{\"big\":\""))
	testing.expect(t, strings.has_suffix(got, "\",\"tail\":\"done\"}"))
	testing.expect_value(t, len(got), len("{\"big\":\"") + 3000 + len("\",\"tail\":\"done\"}"))

	err_out, ferr := marshal(Mt_Fail(1), opts)
	testing.expect_value(t, ferr, Marshal_Error.Invalid_Key)
	testing.expect_value(t, len(err_out), 0)
	delete(err_out)
}

@(test)
test_marshal_api_and_errors :: proc(t: ^testing.T) {
	s, serr := marshal_string(Mt_Mode.Slow)
	testing.expect_value(t, serr, Marshal_Error.None)
	testing.expect_value(t, s, "\"Slow\"")
	delete(s)

	dst: [dynamic]u8
	defer delete(dst)
	append(&dst, 'p', 'r', 'e', ':')
	berr := marshal_to_buffer(&dst, []int{1, 2})
	testing.expect_value(t, berr, Marshal_Error.None)
	testing.expect_value(t, string(dst[:]), "pre:[1,2]")

	nil_dst: ^[dynamic]u8
	testing.expect_value(t, marshal_to_buffer(nil_dst, 1), Marshal_Error.Unsupported_Type)

	bad_floats := []f64{
		transmute(f64)u64(0x7ff8_0000_0000_0000),
		transmute(f64)u64(0x7ff0_0000_0000_0000),
		transmute(f64)u64(0xfff0_0000_0000_0000),
	}
	for bad in bad_floats {
		out, err := marshal(bad)
		testing.expect_value(t, err, Marshal_Error.Invalid_Float)
		testing.expect_value(t, len(out), 0)
		delete(out)
	}

	Box :: struct {
		f: f64,
	}
	out, err := marshal(Box{f = bad_floats[0]})
	testing.expect_value(t, err, Marshal_Error.Invalid_Float)
	testing.expect_value(t, len(out), 0)
	delete(out)

	keep_dst: [dynamic]u8
	defer delete(keep_dst)
	append(&keep_dst, 'k', 'e', 'e', 'p')
	berr2 := marshal_to_buffer(&keep_dst, bad_floats[1])
	testing.expect_value(t, berr2, Marshal_Error.Invalid_Float)
	testing.expect_value(t, string(keep_dst[:]), "keep")
}

@(test)
test_marshal_bench_config_roundtrip :: proc(t: ^testing.T) {
	Bench_Entry :: struct {
		id:       i64,
		name:     string,
		host:     string,
		port:     u16,
		weight:   f64,
		enabled:  bool,
		protocol: string,
	}
	Bench_Config :: struct {
		version: string,
		threads: int,
		entries: []Bench_Entry,
	}
	cfg := Bench_Config{
		version = "2.1.0",
		threads = 16,
		entries = make([]Bench_Entry, 1000),
	}
	defer {
		for e in cfg.entries {
			delete(e.name)
			delete(e.host)
		}
		delete(cfg.entries)
	}
	for i in 0 ..< 1000 {
		cfg.entries[i] = Bench_Entry{
			id       = i64(1000 + i),
			name     = fmt.aprintf("mirror-node-%04d", i),
			host     = fmt.aprintf("cdn%02d.example.org", i % 32),
			port     = u16(8000 + (i % 1000)),
			weight   = 1.25 + f64(i % 10) * 0.5,
			enabled  = (i % 3) != 0,
			protocol = "https" if (i % 2) == 0 else "http3",
		}
	}

	raw, err := marshal(cfg)
	testing.expect_value(t, err, Marshal_Error.None)
	defer delete(raw)
	text := string(raw)
	testing.expect(t, len(raw) > 100000)
	testing.expect(t, strings.contains(text, "\"mirror-node-0000\""))
	testing.expect(t, strings.contains(text, "\"port\":8000"))
	testing.expect(t, strings.contains(text, "\"protocol\":\"http3\""))

	doc, perr := parse(text)
	testing.expect_value(t, perr.code, Error_Code.None)
	defer document_destroy(&doc)
	testing.expect(t, int(doc.root) < len(doc.nodes))
	root := doc.nodes[int(doc.root)]
	testing.expect_value(t, node_tag_kind(root.tag), Kind.Object)
	testing.expect_value(t, node_tag_len(root.tag), u32(3))
}

@(test)
test_marshal_string_vector_boundaries :: proc(t: ^testing.T) {
	for n in 0 ..= 40 {
		buf: [48]u8
		for i in 0 ..< n { buf[i] = u8('a' + i % 26) }
		s := string(buf[:n])
		out, err := marshal(s)
		testing.expect_value(t, err, Marshal_Error.None)
		expected: [52]u8
		expected[0] = '"'
		if n > 0 { copy(expected[1:1 + n], buf[:n]) }
		expected[1 + n] = '"'
		testing.expect_value(t, string(out), string(expected[:n + 2]))
		delete(out)
	}

	Case :: struct {
		raw: string,
		esc: string,
	}
	cases := [?]Case{
		{`"`, `\"`},
		{`\`, `\\`},
		{"\n", `\n`},
		{"é", "é"},
		{"<", "<"},
	}
	offsets := [?]int{0, 7, 8, 15, 16, 31, 32}
	totals := [?]int{24, 32, 40}
	for c in cases {
		for off in offsets {
			for total in totals {
				if off + len(c.raw) > total { continue }
				raw_buf: [64]u8
				for i in 0 ..< off { raw_buf[i] = 'x' }
				for i in 0 ..< len(c.raw) { raw_buf[off + i] = c.raw[i] }
				suffix := total - off - len(c.raw)
				for j in 0 ..< suffix { raw_buf[off + len(c.raw) + j] = 'x' }
				out, err := marshal(string(raw_buf[:total]))
				testing.expect_value(t, err, Marshal_Error.None)

				expected: [64]u8
				ep := 0
				expected[ep] = '"'
				ep += 1
				for _ in 0 ..< off {
					expected[ep] = 'x'
					ep += 1
				}
				for i in 0 ..< len(c.esc) {
					expected[ep] = c.esc[i]
					ep += 1
				}
				for _ in 0 ..< suffix {
					expected[ep] = 'x'
					ep += 1
				}
				expected[ep] = '"'
				ep += 1
				testing.expect_value(t, string(out), string(expected[:ep]))
				delete(out)
			}
		}
	}
}
