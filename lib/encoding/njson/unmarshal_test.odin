// Unit and edge-case tests for direct-from-Cursor JSON struct unmarshaling.
package njson

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"

@(private)
Ut_Mode :: enum {
	Fast,
	Balanced,
	Slow,
}

@(private)
Ut_Perm :: enum {
	Read,
	Write,
	Exec,
}

@(private)
Ut_Perms :: bit_set[Ut_Perm]

@(private)
Ut_Embed :: struct {
	id:      i64,
	enabled: bool,
}

@(private)
Ut_Mirror :: struct {
	url:    string,
	weight: u16,
	tls:    Maybe(bool),
}

@(private)
Ut_U :: union {
	i64,
	string,
	bool,
	Ut_Mirror,
}

@(private)
Ut_Config :: struct {
	using base:  Ut_Embed,
	app_name:    string `json:"name"`,
	ignored:     string `json:"-"`,
	threads:     u8,
	ratio:       f64,
	mode:        Ut_Mode,
	perms:       Ut_Perms,
	ports:       [2]u16,
	tags:        []string,
	scores:      [dynamic]int,
	mirrors:     []Ut_Mirror,
	labels:      map[string]string,
	extra_ptr:   ^int,
	nil_ptr:     ^int,
	maybe_some:  Maybe(int),
	maybe_nil:   Maybe(int),
	union_val:   Ut_U,
}

@(private)
ut_free_config :: proc(cfg: ^Ut_Config) {
	delete(cfg.app_name)
	delete(cfg.ignored)
	for s in cfg.tags {
		delete(s)
	}
	delete(cfg.tags)
	delete(cfg.scores)
	for &m in cfg.mirrors {
		delete(m.url)
	}
	delete(cfg.mirrors)
	for k, v in cfg.labels {
		delete(k)
		delete(v)
	}
	delete(cfg.labels)
	if cfg.extra_ptr != nil {
		free(cfg.extra_ptr)
	}
	if cfg.nil_ptr != nil {
		free(cfg.nil_ptr)
	}
	if m, ok := cfg.union_val.(Ut_Mirror); ok {
		delete(m.url)
	}
}

@(test)
test_json_unmarshal_full_struct :: proc(t: ^testing.T) {
	raw := `{
  "id": 42,
  "enabled": true,
  "name": "svc-json",
  "ignored": "drop-me",
  "threads": 16,
  "ratio": 1.5,
  "mode": "Balanced",
  "perms": ["Read", "Exec"],
  "ports": [80, 443],
  "tags": ["alpha", "beta"],
  "scores": [10, 20, 30],
  "mirrors": [
    {"url": "https://a.example", "weight": 10, "tls": true},
    {"url": "https://b.example", "weight": 5, "tls": null}
  ],
  "labels": {"env": "prod", "zone": "eu"},
  "extra_ptr": 77,
  "nil_ptr": null,
  "maybe_some": 5,
  "maybe_nil": null,
  "union_val": {"url": "https://u.example", "weight": 2}
}`
	cfg: Ut_Config
	defer ut_free_config(&cfg)
	err := unmarshal_string(raw, &cfg)
	testing.expect_value(t, err.kind, Unmarshal_Error_Kind.None)
	testing.expect_value(t, cfg.id, i64(42))
	testing.expect_value(t, cfg.enabled, true)
	testing.expect_value(t, cfg.app_name, "svc-json")
	testing.expect_value(t, cfg.ignored, "")
	testing.expect_value(t, cfg.threads, u8(16))
	testing.expect(t, math.abs(cfg.ratio - 1.5) < 1e-9)
	testing.expect_value(t, cfg.mode, Ut_Mode.Balanced)
	testing.expect(t, .Read in cfg.perms && .Exec in cfg.perms && !(.Write in cfg.perms))
	testing.expect_value(t, cfg.ports[0], u16(80))
	testing.expect_value(t, cfg.ports[1], u16(443))
	testing.expect_value(t, len(cfg.tags), 2)
	testing.expect_value(t, cfg.tags[0], "alpha")
	testing.expect_value(t, cfg.tags[1], "beta")
	testing.expect_value(t, len(cfg.scores), 3)
	testing.expect_value(t, cfg.scores[2], 30)
	testing.expect_value(t, len(cfg.mirrors), 2)
	testing.expect_value(t, cfg.mirrors[0].url, "https://a.example")
	testing.expect_value(t, cfg.mirrors[0].weight, u16(10))
	t0, ok0 := cfg.mirrors[0].tls.?
	testing.expect(t, ok0 && t0)
	_, ok1 := cfg.mirrors[1].tls.?
	testing.expect(t, !ok1)
	testing.expect_value(t, cfg.labels["env"], "prod")
	testing.expect_value(t, cfg.labels["zone"], "eu")
	testing.expect(t, cfg.extra_ptr != nil && cfg.extra_ptr^ == 77)
	testing.expect(t, cfg.nil_ptr == nil)
	ms, okms := cfg.maybe_some.?
	testing.expect(t, okms && ms == 5)
	_, okmn := cfg.maybe_nil.?
	testing.expect(t, !okmn)
	um, okum := cfg.union_val.(Ut_Mirror)
	testing.expect(t, okum && um.url == "https://u.example" && um.weight == 2)
}

@(private)
Ut_Escape_Doc :: struct {
	name:   string,
	mode:   Ut_Mode,
	opt:    string `json:"opt,omitempty"`,
	cstr:   cstring,
	tags:   []string,
	labels: map[string]string,
}

@(test)
test_json_unmarshal_escapes_and_tags :: proc(t: ^testing.T) {
	raw := `{
  "na\u006de": "line\nbreak \"quoted\" \u00e9",
  "mode": "Balanced",
  "opt": "tagged",
  "cs\u0074r": "cs-value",
  "tags": ["esc\u0061ped", "plain"],
  "labels": {"a\"b": "v\t1"}
}`
	doc: Ut_Escape_Doc
	defer {
		delete(doc.name)
		delete(doc.opt)
		delete(doc.cstr)
		for s in doc.tags {
			delete(s)
		}
		delete(doc.tags)
		for k, v in doc.labels {
			delete(k)
			delete(v)
		}
		delete(doc.labels)
	}
	err := unmarshal_string(raw, &doc)
	testing.expect_value(t, err.kind, Unmarshal_Error_Kind.None)
	testing.expect_value(t, doc.name, "line\nbreak \"quoted\" é")
	testing.expect_value(t, doc.mode, Ut_Mode.Balanced)
	testing.expect_value(t, doc.opt, "tagged")
	testing.expect_value(t, string(doc.cstr), "cs-value")
	testing.expect_value(t, len(doc.tags), 2)
	testing.expect_value(t, doc.tags[0], "escaped")
	testing.expect_value(t, doc.tags[1], "plain")
	testing.expect_value(t, doc.labels["a\"b"], "v\t1")
}

@(private)
Ut_All :: struct {
	b:         bool,
	i8v:       i8,
	i16v:      i16,
	i32v:      i32,
	i64v:      i64,
	i128v:     i128,
	u8v:       u8,
	u16v:      u16,
	u32v:      u32,
	u64v:      u64,
	u128v:     u128,
	iv:        int,
	uv:        uint,
	f16v:      f16,
	f32v:      f32,
	f64v:      f64,
	be:        u32be,
	s:         string,
	cs:        cstring,
	e_str:     Ut_Mode,
	e_num:     Ut_Mode,
	perms:     Ut_Perms,
	perms_num: Ut_Perms,
	arr:       [3]int,
	sl:        []int,
	dyn:       [dynamic]int,
	mstr:      map[string]int,
	mint:      map[i32]string,
	mcstr:     map[cstring]int,
	ptr:       ^int,
	maybe:     Maybe(int),
	nested:    Ut_Mirror,
}

@(private)
ut_free_all :: proc(a: ^Ut_All) {
	delete(a.s)
	delete(a.cs)
	delete(a.sl)
	delete(a.dyn)
	for k, v in a.mstr {
		delete(k)
		_ = v
	}
	delete(a.mstr)
	for _, v in a.mint {
		delete(v)
	}
	delete(a.mint)
	for k, v in a.mcstr {
		delete(k)
		_ = v
	}
	delete(a.mcstr)
	if a.ptr != nil {
		free(a.ptr)
	}
	delete(a.nested.url)
}

@(test)
test_json_unmarshal_all_types :: proc(t: ^testing.T) {
	raw := `{
  "b": true,
  "i8v": -8, "i16v": -1600, "i32v": -100000, "i64v": -9000000000,
  "i128v": -170141183460469231731687303715884105728,
  "u8v": 250, "u16v": 60000, "u32v": 4000000000, "u64v": 12000000000,
  "u128v": 340282366920938463463374607431768211455,
  "iv": -123, "uv": 456,
  "f16v": 2.5, "f32v": -1.25, "f64v": 3.5,
  "be": 305419896,
  "s": "hello", "cs": "cstring-value",
  "e_str": "Slow", "e_num": 1,
  "perms": ["Read", "Exec"], "perms_num": [0, 2],
  "arr": [1, -2, 3],
  "sl": [4, 5, 6],
  "dyn": [7, 8, 9],
  "mstr": {"one": 1, "two": 2},
  "mint": {"-5": "minus", "12": "twelve"},
  "mcstr": {"a": 7},
  "ptr": 77,
  "maybe": 42,
  "nested": {"url": "https://nested.example", "weight": 9, "tls": false}
}`
	a: Ut_All
	defer ut_free_all(&a)
	err := unmarshal_string(raw, &a)
	testing.expect_value(t, err.kind, Unmarshal_Error_Kind.None)
	testing.expect_value(t, a.b, true)
	testing.expect_value(t, a.i8v, i8(-8))
	testing.expect_value(t, a.i16v, i16(-1600))
	testing.expect_value(t, a.i32v, i32(-100000))
	testing.expect_value(t, a.i64v, i64(-9000000000))
	testing.expect_value(t, a.i128v, min(i128))
	testing.expect_value(t, a.u8v, u8(250))
	testing.expect_value(t, a.u16v, u16(60000))
	testing.expect_value(t, a.u32v, u32(4000000000))
	testing.expect_value(t, a.u64v, u64(12000000000))
	testing.expect_value(t, a.u128v, max(u128))
	testing.expect_value(t, a.iv, -123)
	testing.expect_value(t, a.uv, uint(456))
	testing.expect_value(t, a.f16v, f16(2.5))
	testing.expect_value(t, a.f32v, f32(-1.25))
	testing.expect_value(t, a.f64v, f64(3.5))
	testing.expect_value(t, u32(a.be), u32(305419896))
	testing.expect_value(t, a.s, "hello")
	testing.expect_value(t, string(a.cs), "cstring-value")
	testing.expect_value(t, a.e_str, Ut_Mode.Slow)
	testing.expect_value(t, a.e_num, Ut_Mode.Balanced)
	testing.expect(t, .Read in a.perms && .Exec in a.perms)
	testing.expect(t, .Read in a.perms_num && .Exec in a.perms_num)
	testing.expect_value(t, a.arr[0], 1)
	testing.expect_value(t, a.arr[1], -2)
	testing.expect_value(t, a.arr[2], 3)
	testing.expect_value(t, len(a.sl), 3)
	testing.expect_value(t, a.sl[2], 6)
	testing.expect_value(t, len(a.dyn), 3)
	testing.expect_value(t, a.dyn[1], 8)
	testing.expect_value(t, a.mstr["one"], 1)
	testing.expect_value(t, a.mstr["two"], 2)
	testing.expect_value(t, a.mint[-5], "minus")
	testing.expect_value(t, a.mint[12], "twelve")
	testing.expect_value(t, a.mcstr[cstring("a")], 7)
	testing.expect(t, a.ptr != nil && a.ptr^ == 77)
	mv, mok := a.maybe.?
	testing.expect(t, mok && mv == 42)
	testing.expect_value(t, a.nested.url, "https://nested.example")
	testing.expect_value(t, a.nested.weight, u16(9))
	nt, ntok := a.nested.tls.?
	testing.expect(t, ntok && !nt)
}

@(test)
test_json_unmarshal_maybe_union_null :: proc(t: ^testing.T) {
	Ptr_Doc :: struct {
		num:  Maybe(int),
		text: Maybe(string),
		ptr:  Maybe(^int),
		list: []int,
		mp:   map[string]int,
		p:    ^int,
	}
	d: Ptr_Doc
	defer {
		if s, ok := d.text.?; ok {
			delete(s)
		}
		if p, ok := d.ptr.?; ok && p != nil {
			free(p)
		}
	}
	err := unmarshal_string(`{"num":5,"text":"hi","ptr":9,"list":null,"mp":null,"p":null}`, &d)
	testing.expect_value(t, err.kind, Unmarshal_Error_Kind.None)
	n, nok := d.num.?
	testing.expect(t, nok && n == 5)
	sv, sok := d.text.?
	testing.expect(t, sok && sv == "hi")
	pv, pok := d.ptr.?
	testing.expect(t, pok && pv != nil && pv^ == 9)
	testing.expect(t, d.list == nil && len(d.mp) == 0 && d.p == nil)

	cleared: Maybe(int) = 7
	cerr := unmarshal_string("null", &cleared)
	testing.expect_value(t, cerr.kind, Unmarshal_Error_Kind.None)
	_, cok := cleared.?
	testing.expect(t, !cok)

	Keep :: struct {
		x: i64,
		s: string,
	}
	k := Keep{x = 42, s = "keep"}
	nerr := unmarshal_string(`{"x":null,"s":null}`, &k)
	testing.expect_value(t, nerr.kind, Unmarshal_Error_Kind.None)
	testing.expect_value(t, k.x, i64(42))
	testing.expect_value(t, k.s, "keep")

	ui: Ut_U
	e1 := unmarshal_string("123", &ui)
	vi, oki := ui.(i64)
	testing.expect(t, e1.kind == .None && oki && vi == 123)
	us: Ut_U
	e2 := unmarshal_string(`"hello"`, &us)
	vs, oks := us.(string)
	testing.expect(t, e2.kind == .None && oks && vs == "hello")
	delete(vs)
	ub: Ut_U
	e3 := unmarshal_string("true", &ub)
	vb, okb := ub.(bool)
	testing.expect(t, e3.kind == .None && okb && vb)
	um: Ut_U
	e4 := unmarshal_string(`{"url":"http://m","weight":4}`, &um)
	vm, okm := um.(Ut_Mirror)
	testing.expect(t, e4.kind == .None && okm && vm.url == "http://m" && vm.weight == 4)
	delete(vm.url)
}

@(private)
Ut_Hex :: distinct u32

@(private)
ut_unmarshal_hex :: proc(c: ^Cursor, dst: any, alloc: runtime.Allocator) -> Unmarshal_Error {
	scratch: [dynamic]u8
	scratch.allocator = alloc
	defer delete(scratch)
	s, _, err := cursor_read_string(c, &scratch)
	if err.code != .None {
		return Unmarshal_Error{kind = .Parse_Error, line = int(err.line), column = int(err.col), message = err.msg}
	}
	if !strings.has_prefix(s, "0x") {
		return Unmarshal_Error{kind = .Type_Mismatch, message = "expected 0x hex string"}
	}
	v, ok := strconv.parse_u64_of_base(s[2:], 16)
	if !ok || v > u64(max(u32)) {
		return Unmarshal_Error{kind = .Integer_Overflow, message = "hex out of u32 range"}
	}
	(^Ut_Hex)(dst.data)^ = Ut_Hex(v)
	return {}
}

@(test)
test_json_unmarshal_errors_paths_hooks :: proc(t: ^testing.T) {
	Hex_Doc :: struct {
		color: Ut_Hex,
		tag:   string,
	}
	hooks := [?]Custom_Unmarshal_Entry{{id = typeid_of(Ut_Hex), fn = ut_unmarshal_hex}}
	opts := UNMARSHAL_DEFAULT
	opts.custom_unmarshalers = hooks[:]
	hd: Hex_Doc
	err := unmarshal_string(`{"color":"0xbeef","tag":"ok"}`, &hd, opts)
	testing.expect_value(t, err.kind, Unmarshal_Error_Kind.None)
	testing.expect_value(t, u32(hd.color), u32(0xBEEF))
	testing.expect_value(t, hd.tag, "ok")
	delete(hd.tag)
	bad: Hex_Doc
	berr := unmarshal_string(`{"color":"xyz"}`, &bad, opts)
	testing.expect_value(t, berr.kind, Unmarshal_Error_Kind.Type_Mismatch)
	testing.expect_value(t, unmarshal_error_path(&berr), "color")

	Err_Entry :: struct {
		name: string,
		port: u16,
	}
	Err_Doc :: struct {
		entries: []Err_Entry,
	}
	doc: Err_Doc
	defer {
		for e in doc.entries {
			delete(e.name)
		}
		delete(doc.entries)
	}
	oerr := unmarshal_string(
		`{"entries":[{"name":"a","port":80},{"name":"b","port":70000}]}`,
		&doc,
	)
	testing.expect_value(t, oerr.kind, Unmarshal_Error_Kind.Integer_Overflow)
	testing.expect_value(t, unmarshal_error_path(&oerr), "entries[1].port")

	Simple :: struct {
		port: u16,
	}
	s: Simple
	uerr := unmarshal_string(`{"port":80,"extra":1}`, &s, Unmarshal_Options{disallow_unknown_fields = true})
	testing.expect_value(t, uerr.kind, Unmarshal_Error_Kind.Unknown_Field)
	testing.expect_value(t, unmarshal_error_path(&uerr), "extra")
	skip_err := unmarshal_string(`{"port":80,"extra":{"a":[1,2,3]}}`, &s)
	testing.expect_value(t, skip_err.kind, Unmarshal_Error_Kind.None)
	testing.expect_value(t, s.port, u16(80))

	overflow := unmarshal_string(`{"port":65536}`, &s)
	testing.expect_value(t, overflow.kind, Unmarshal_Error_Kind.Integer_Overflow)
	neg := unmarshal_string(`{"port":-1}`, &s)
	testing.expect_value(t, neg.kind, Unmarshal_Error_Kind.Integer_Overflow)
	frac := unmarshal_string(`{"port":1.5}`, &s)
	testing.expect_value(t, frac.kind, Unmarshal_Error_Kind.Type_Mismatch)
	huge: u64
	huge_err := unmarshal_string("999999999999999999999999999", &huge)
	testing.expect_value(t, huge_err.kind, Unmarshal_Error_Kind.Integer_Overflow)
	tiny: i8
	tiny_err := unmarshal_string("300", &tiny)
	testing.expect_value(t, tiny_err.kind, Unmarshal_Error_Kind.Integer_Overflow)
	trail := unmarshal_string(`{"port":80} x`, &s)
	testing.expect_value(t, trail.kind, Unmarshal_Error_Kind.Parse_Error)
	malformed := unmarshal_string(`{"port":}`, &s)
	testing.expect_value(t, malformed.kind, Unmarshal_Error_Kind.Parse_Error)
	nil_err := unmarshal_any([]u8{}, any{})
	testing.expect_value(t, nil_err.kind, Unmarshal_Error_Kind.Invalid_Target)
	Any_Holder :: struct {
		value: any,
	}
	ah: Any_Holder
	any_err := unmarshal_string(`{"value":1}`, &ah)
	testing.expect_value(t, any_err.kind, Unmarshal_Error_Kind.Unsupported_Type)
	testing.expect_value(t, unmarshal_error_path(&any_err), "value")
}

@(test)
test_json_unmarshal_file_and_any :: proc(t: ^testing.T) {
	dir, derr := os.make_directory_temp("", "onaz-njson-unmarshal-*", context.allocator)
	testing.expectf(t, derr == nil, "make_directory_temp: %v", derr)
	if derr != nil {
		return
	}
	defer delete(dir, context.allocator)
	defer os.remove_all(dir)
	path := fmt.aprintf("%s/doc.json", dir)
	defer delete(path, context.allocator)
	missing_path := fmt.aprintf("%s/missing.json", dir)
	defer delete(missing_path, context.allocator)
	write_err := os.write_entire_file_from_string(path, `{"name":"from-file","port":8080}`)
	testing.expect_value(t, write_err, os.Error(nil))
	File_Doc :: struct {
		name: string,
		port: u16,
	}
	doc: File_Doc
	err := unmarshal_file(path, &doc)
	testing.expect_value(t, err.kind, Unmarshal_Error_Kind.None)
	testing.expect_value(t, doc.name, "from-file")
	testing.expect_value(t, doc.port, u16(8080))
	delete(doc.name)
	rm_err := os.remove(path)
	testing.expect_value(t, rm_err, os.Error(nil))
	missing: File_Doc
	merr := unmarshal_file(missing_path, &missing)
	testing.expect_value(t, merr.kind, Unmarshal_Error_Kind.Io_Error)

	n: i64
	raw := transmute([]u8)string("42")
	aerr := unmarshal_any(raw, any{&n, typeid_of(i64)})
	testing.expect(t, aerr.kind == .None && n == 42)
}

@(private)
Ut_Bench_Entry :: struct {
	id:       i64,
	name:     string,
	host:     string,
	port:     u16,
	weight:   f64,
	enabled:  bool,
	protocol: string,
}

@(private)
Ut_Bench_Config :: struct {
	version: string,
	threads: int,
	entries: []Ut_Bench_Entry,
}

@(private)
ut_build_bench_json :: proc(b: ^strings.Builder) {
	strings.write_string(b, `{"version":"2.1.0","threads":16,"entries":[`)
	for i in 0 ..< 1000 {
		if i > 0 {
			strings.write_byte(b, ',')
		}
		strings.write_byte(b, '{')
		fmt.sbprintf(
			b,
			`"id":%d,"name":"mirror-node-%04d","host":"cdn%02d.example.org","port":%d,"weight":%g,"enabled":%t,"protocol":"%s"`,
			1000 + i,
			i,
			i % 32,
			8000 + (i % 1000),
			1.25 + f64(i % 10) * 0.5,
			(i % 3) != 0,
			"https" if (i % 2) == 0 else "http3",
		)
		strings.write_byte(b, '}')
	}
	strings.write_string(b, "]}")
}

@(test)
test_json_unmarshal_bench_config_1000 :: proc(t: ^testing.T) {
	b: strings.Builder
	strings.builder_init(&b)
	defer strings.builder_destroy(&b)
	ut_build_bench_json(&b)
	src := strings.to_string(b)
	cfg: Ut_Bench_Config
	defer {
		delete(cfg.version)
		for e in cfg.entries {
			delete(e.name)
			delete(e.host)
			delete(e.protocol)
		}
		delete(cfg.entries)
	}
	err := unmarshal_string(src, &cfg)
	testing.expect_value(t, err.kind, Unmarshal_Error_Kind.None)
	testing.expect_value(t, cfg.version, "2.1.0")
	testing.expect_value(t, cfg.threads, 16)
	testing.expect_value(t, len(cfg.entries), 1000)
	testing.expect_value(t, cfg.entries[0].id, i64(1000))
	testing.expect_value(t, cfg.entries[0].name, "mirror-node-0000")
	testing.expect_value(t, cfg.entries[0].port, u16(8000))
	testing.expect_value(t, cfg.entries[0].enabled, false)
	testing.expect_value(t, cfg.entries[1].protocol, "http3")
	testing.expect_value(t, cfg.entries[999].id, i64(1999))
	testing.expect_value(t, cfg.entries[999].name, "mirror-node-0999")
	testing.expect_value(t, cfg.entries[999].host, "cdn07.example.org")
	testing.expect_value(t, cfg.entries[999].port, u16(8999))
	testing.expect(t, math.abs(cfg.entries[999].weight - 5.75) < 1e-9)
	testing.expect_value(t, cfg.entries[999].enabled, false)
	testing.expect_value(t, cfg.entries[999].protocol, "http3")
}

@(test)
test_json_unmarshal_string_scan_boundaries :: proc(t: ^testing.T) {
	Str_Doc :: struct {
		s: string,
	}

	for n in 0 ..= 40 {
		buf: [48]u8
		for i in 0 ..< n { buf[i] = u8('a' + i % 26) }
		body := string(buf[:n])
		jb: strings.Builder
		strings.builder_init(&jb)
		strings.write_string(&jb, `{"s":"`)
		strings.write_string(&jb, body)
		strings.write_string(&jb, `"}`)
		doc: Str_Doc
		err := unmarshal_string(strings.to_string(jb), &doc)
		strings.builder_destroy(&jb)
		testing.expect_value(t, err.kind, Unmarshal_Error_Kind.None)
		testing.expect_value(t, doc.s, body)
		if len(doc.s) > 0 { delete(doc.s) }
	}

	offsets := [?]int{0, 7, 8, 15, 16, 30, 31, 32}
	for off in offsets {
		jb: strings.Builder
		strings.builder_init(&jb)
		strings.write_string(&jb, `{"s":"`)
		for _ in 0 ..< off { strings.write_byte(&jb, 'a') }
		strings.write_string(&jb, `\n`)
		for _ in 0 ..< 40 - off - 1 { strings.write_byte(&jb, 'b') }
		strings.write_string(&jb, `"}`)
		doc: Str_Doc
		err := unmarshal_string(strings.to_string(jb), &doc)
		strings.builder_destroy(&jb)
		testing.expect_value(t, err.kind, Unmarshal_Error_Kind.None)
		testing.expect_value(t, len(doc.s), 40)
		testing.expect_value(t, doc.s[off], u8('\n'))
		delete(doc.s)
	}

	for off in offsets {
		jb: strings.Builder
		strings.builder_init(&jb)
		strings.write_string(&jb, `{"s":"`)
		for _ in 0 ..< off { strings.write_byte(&jb, 'a') }
		strings.write_byte(&jb, 0xC3)
		strings.write_byte(&jb, 0xA9)
		for _ in 0 ..< 40 - off - 2 { strings.write_byte(&jb, 'b') }
		strings.write_string(&jb, `"}`)
		doc: Str_Doc
		err := unmarshal_string(strings.to_string(jb), &doc)
		strings.builder_destroy(&jb)
		testing.expect_value(t, err.kind, Unmarshal_Error_Kind.None)
		testing.expect_value(t, len(doc.s), 40)
		testing.expect_value(t, doc.s[off], u8(0xC3))
		testing.expect_value(t, doc.s[off + 1], u8(0xA9))
		delete(doc.s)
	}

	for off in offsets {
		jb: strings.Builder
		strings.builder_init(&jb)
		strings.write_string(&jb, `{"s":"`)
		for _ in 0 ..< off { strings.write_byte(&jb, 'a') }
		strings.write_byte(&jb, 0x1F)
		strings.write_string(&jb, `"}`)
		doc: Str_Doc
		err := unmarshal_string(strings.to_string(jb), &doc)
		strings.builder_destroy(&jb)
		testing.expect_value(t, err.kind, Unmarshal_Error_Kind.Parse_Error)
	}
}
