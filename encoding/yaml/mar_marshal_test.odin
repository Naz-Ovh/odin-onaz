// Unit and performance tests for YAML Go-style marshal and unmarshal APIs
// (structs, tags, embedded structs, anchors/aliases, null handling, slices,
// maps, Maybe, enums, bit sets, error cases, round-trip tables, and arena use).
package yaml

import "base:runtime"
import "core:fmt"
import "core:math"
import vmem "core:mem/virtual"
import "core:strconv"
import "core:strings"
import "core:testing"

@(private)
Mar_Mode :: enum {
	Fast,
	Balanced,
	Slow,
}

@(private)
Mar_Perm :: enum {
	Read,
	Write,
	Exec,
}

@(private)
Mar_Perms :: bit_set[Mar_Perm]

@(private)
Mar_Embed :: struct {
	id:      i64,
	enabled: bool,
}

@(private)
Mar_Mirror :: struct {
	url:    string,
	weight: u16,
	tls:    Maybe(bool),
}

@(private)
Mar_Config :: struct {
	using base:  Mar_Embed,
	app_name:    string `yaml:"name"`,
	ignored:     string `yaml:"-"`,
	opt_empty:   string `yaml:"opt_empty,omitempty"`,
	threads:     u8,
	ratio:       f64,
	mode:        Mar_Mode,
	perms:       Mar_Perms,
	ports:       [2]u16,
	tags:        []string,
	scores:      [dynamic]int,
	mirrors:     []Mar_Mirror,
	labels:      map[string]string,
	extra_ptr:   ^int,
	nil_ptr:     ^int,
}

@(private)
mar_free_config :: proc(cfg: ^Mar_Config) {
	delete(cfg.app_name)
	delete(cfg.ignored)
	delete(cfg.opt_empty)
	for s in cfg.tags {
		delete(s)
	}
	delete(cfg.tags)
	delete(cfg.scores)
	for m in cfg.mirrors {
		delete(m.url)
	}
	delete(cfg.mirrors)
	for k, val in cfg.labels {
		delete(k)
		delete(val)
	}
	delete(cfg.labels)
	free(cfg.extra_ptr)
	free(cfg.nil_ptr)
}

@(test)
test_yaml_marshal_unmarshal_full :: proc(t: ^testing.T) {
	p_val := new(int)
	p_val^ = 77
	src_cfg := Mar_Config{
		base      = Mar_Embed{id = 42, enabled = true},
		app_name  = strings.clone("123"),
		ignored   = strings.clone("secret-skip-me"),
		threads   = 16,
		ratio     = 1.5,
		mode      = .Balanced,
		perms     = {.Read, .Exec},
		ports     = {80, 443},
		tags      = make([]string, 2),
		scores    = make([dynamic]int, 0, 2),
		mirrors   = make([]Mar_Mirror, 2),
		labels    = make(map[string]string, 2),
		extra_ptr = p_val,
	}
	src_cfg.tags[0] = strings.clone("true")
	src_cfg.tags[1] = strings.clone("a: b")
	append(&src_cfg.scores, 10, 20)
	src_cfg.mirrors[0] = Mar_Mirror{url = strings.clone("https://a.example"), weight = 10, tls = true}
	src_cfg.mirrors[1] = Mar_Mirror{url = strings.clone("https://b.example"), weight = 5}
	src_cfg.labels[strings.clone("env")] = strings.clone("prod")
	src_cfg.labels[strings.clone("null_like")] = strings.clone("null")
	defer mar_free_config(&src_cfg)

	opts := MARSHAL_DEFAULT
	opts.sort_maps_by_key = true
	raw, merr := marshal_string(src_cfg, opts)
	defer delete(raw)
	testing.expect_value(t, merr, Marshal_Error.None)
	testing.expect(t, !strings.contains(raw, "secret-skip-me"))
	testing.expect(t, !strings.contains(raw, "opt_empty"))
	testing.expect(t, strings.contains(raw, `name: "123"`))
	testing.expect(t, strings.contains(raw, "nil_ptr: null"))

	dst_cfg: Mar_Config
	defer mar_free_config(&dst_cfg)
	uerr := unmarshal_string(raw, &dst_cfg)
	testing.expect_value(t, uerr.kind, Unmarshal_Error_Kind.None)
	testing.expect_value(t, dst_cfg.id, i64(42))
	testing.expect_value(t, dst_cfg.enabled, true)
	testing.expect_value(t, dst_cfg.app_name, "123")
	testing.expect_value(t, dst_cfg.threads, u8(16))
	testing.expect(t, math.abs(dst_cfg.ratio - 1.5) < 1e-9)
	testing.expect_value(t, dst_cfg.mode, Mar_Mode.Balanced)
	testing.expect(t, .Read in dst_cfg.perms && .Exec in dst_cfg.perms && !(.Write in dst_cfg.perms))
	testing.expect_value(t, dst_cfg.ports[1], u16(443))
	testing.expect_value(t, dst_cfg.tags[0], "true")
	testing.expect_value(t, dst_cfg.tags[1], "a: b")
	testing.expect_value(t, dst_cfg.scores[1], 20)
	testing.expect_value(t, len(dst_cfg.mirrors), 2)
	tls0, has_tls0 := dst_cfg.mirrors[0].tls.?
	testing.expect(t, has_tls0 && tls0)
	_, has_tls1 := dst_cfg.mirrors[1].tls.?
	testing.expect(t, !has_tls1)
	testing.expect_value(t, dst_cfg.labels["env"], "prod")
	testing.expect_value(t, dst_cfg.labels["null_like"], "null")
	testing.expect(t, dst_cfg.extra_ptr != nil && dst_cfg.extra_ptr^ == 77)
	testing.expect(t, dst_cfg.nil_ptr == nil)
}

@(test)
test_yaml_anchors_errors_and_arena :: proc(t: ^testing.T) {
	Small :: struct {
		port: u8,
	}
	s: Small
	overflow_err := unmarshal_string("port: 300\n", &s)
	testing.expect_value(t, overflow_err.kind, Unmarshal_Error_Kind.Integer_Overflow)
	testing.expect(t, overflow_err.line == 1 && overflow_err.column >= 1)

	unknown_err := unmarshal_string("port: 80\nextra: 1\n", &s, Unmarshal_Options{disallow_unknown_fields = true})
	testing.expect_value(t, unknown_err.kind, Unmarshal_Error_Kind.Unknown_Field)
	testing.expect_value(t, unmarshal_error_path(&unknown_err), "extra")
	testing.expect_value(t, unknown_err.line, 2)

	arena: vmem.Arena
	testing.expect_value(t, vmem.arena_init_growing(&arena), vmem.Allocator_Error.None)
	defer vmem.arena_destroy(&arena)
	alloc := vmem.arena_allocator(&arena)

	cfg: Mar_Config
	yml := `
base_mirror: &base
  url: https://cdn.example
  weight: 25
name: arena-yaml
id: 99
mirrors:
  - *base
  - *base
`
	uerr := unmarshal(transmute([]byte)yml, &cfg, UNMARSHAL_DEFAULT, alloc)
	testing.expect_value(t, uerr.kind, Unmarshal_Error_Kind.None)
	testing.expect_value(t, cfg.app_name, "arena-yaml")
	testing.expect_value(t, len(cfg.mirrors), 2)
	testing.expect_value(t, cfg.mirrors[0].url, "https://cdn.example")
	testing.expect_value(t, cfg.mirrors[1].weight, u16(25))
}

@(test)
test_yaml_marshal_unmarshal_1000_items_arena :: proc(t: ^testing.T) {
	Item :: struct {
		name:   string,
		index:  int,
		active: bool,
	}
	Doc_Wrap :: struct {
		items: []Item,
	}

	arena: vmem.Arena
	testing.expect_value(t, vmem.arena_init_growing(&arena), vmem.Allocator_Error.None)
	defer vmem.arena_destroy(&arena)
	alloc := vmem.arena_allocator(&arena)

	src := Doc_Wrap{items = make([]Item, 1000, alloc)}
	for i in 0 ..< 1000 {
		src.items[i] = Item{
			name   = fmt.aprintf("mirror-%d", i, allocator = alloc),
			index  = i,
			active = (i % 2) == 0,
		}
	}
	encoded, merr := marshal(src, MARSHAL_DEFAULT, alloc)
	testing.expect_value(t, merr, Marshal_Error.None)

	decoded: Doc_Wrap
	uerr := unmarshal(encoded, &decoded, UNMARSHAL_DEFAULT, alloc)
	testing.expect_value(t, uerr.kind, Unmarshal_Error_Kind.None)
	testing.expect_value(t, len(decoded.items), 1000)
	testing.expect_value(t, decoded.items[999].name, "mirror-999")
	testing.expect_value(t, decoded.items[500].active, true)
}

@(private)
Mar_Hex :: distinct u32

@(private)
mar_marshal_hex :: proc(b: ^strings.Builder, v: any, opts: ^Marshal_Options) -> Marshal_Error {
	_ = opts
	fmt.sbprintf(b, `"0x%04x"`, u32((^Mar_Hex)(v.data)^))
	return .None
}

@(private)
mar_unmarshal_hex :: proc(tree: ^Tree, node: Node_Id, dst: any, alloc: runtime.Allocator) -> Unmarshal_Error {
	_ = alloc
	n := mar_deref(tree, node)
	if n == NO_NODE || node_kind(tree, n) != .Scalar {
		return Unmarshal_Error{kind = .Type_Mismatch, message = "expected scalar string"}
	}
	s := val_text(tree, n)
	if !strings.has_prefix(s, "0x") {
		return Unmarshal_Error{kind = .Type_Mismatch, message = "expected 0x hex string"}
	}
	v, pok := strconv.parse_u64_of_base(s[2:], 16)
	if !pok || v > u64(max(u32)) {
		return Unmarshal_Error{kind = .Integer_Overflow, message = "hex out of u32 range"}
	}
	(^Mar_Hex)(dst.data)^ = Mar_Hex(v)
	return {}
}

@(test)
test_yaml_error_paths_hooks_unions_int_maps :: proc(t: ^testing.T) {
	Nested :: struct {
		mirrors: []Mar_Mirror,
	}
	bad_yml := `
mirrors:
  - url: https://ok.example
    weight: 10
  - url: https://bad.example
    weight: 99999
`
	n: Nested
	defer for m in n.mirrors {
		delete(m.url)
	}
	defer delete(n.mirrors)
	nerr := unmarshal_string(bad_yml, &n)
	testing.expect_value(t, nerr.kind, Unmarshal_Error_Kind.Integer_Overflow)
	testing.expect_value(t, unmarshal_error_path(&nerr), "mirrors[1].weight")
	testing.expect_value(t, nerr.line, 6)

	Ep_A :: struct {
		host: string,
	}
	Ep_B :: struct {
		socket: string,
		chmod:  u16,
	}
	Target_Union :: union {
		string,
		i64,
		Ep_A,
		Ep_B,
	}
	Full_Ext :: struct {
		color:    Mar_Hex,
		primary:  Target_Union,
		fallback: Target_Union,
		num:      Target_Union,
		routes:   map[u16]string,
	}

	arena: vmem.Arena
	testing.expect_value(t, vmem.arena_init_growing(&arena), vmem.Allocator_Error.None)
	defer vmem.arena_destroy(&arena)
	alloc := vmem.arena_allocator(&arena)

	src := Full_Ext{
		color    = Mar_Hex(0xBEEF),
		primary  = Ep_B{socket = "/run/fdm.sock", chmod = 660},
		fallback = "https://direct.example",
		num      = i64(1234),
		routes   = make(map[u16]string, 2, alloc),
	}
	src.routes[80] = "http"
	src.routes[443] = "https"

	m_hooks := [?]Custom_Marshal_Entry{{id = typeid_of(Mar_Hex), fn = mar_marshal_hex}}
	u_hooks := [?]Custom_Unmarshal_Entry{{id = typeid_of(Mar_Hex), fn = mar_unmarshal_hex}}
	mopts := MARSHAL_DEFAULT
	mopts.sort_maps_by_key = true
	mopts.custom_marshalers = m_hooks[:]
	uopts := UNMARSHAL_DEFAULT
	uopts.custom_unmarshalers = u_hooks[:]

	encoded, merr := marshal_string(src, mopts, alloc)
	testing.expect_value(t, merr, Marshal_Error.None)

	dst: Full_Ext
	uerr := unmarshal_string(encoded, &dst, uopts, alloc)
	testing.expect_value(t, uerr.kind, Unmarshal_Error_Kind.None)
	testing.expect_value(t, dst.color, Mar_Hex(0xBEEF))
	ep_b, is_b := dst.primary.(Ep_B)
	testing.expect(t, is_b && ep_b.socket == "/run/fdm.sock" && ep_b.chmod == 660)
	fb_s, is_s := dst.fallback.(string)
	testing.expect(t, is_s && fb_s == "https://direct.example")
	num_v, is_i := dst.num.(i64)
	testing.expect(t, is_i && num_v == 1234)
	testing.expect_value(t, dst.routes[80], "http")
	testing.expect_value(t, dst.routes[443], "https")
}

@(test)
test_yaml_multiline_blocks :: proc(t: ^testing.T) {
	Notes :: struct {
		strip:    string,
		clip:     string,
		keep:     string,
		indented: string,
		empty_l:  string,
	}
	src := Notes{
		strip    = "line1\nline2",
		clip     = "line1\nline2\n",
		keep     = "line1\nline2\n\n",
		indented = "  indented\nnext line\n",
		empty_l  = "\n  after blank\n",
	}
	out, merr := marshal_string(src)
	defer delete(out)
	testing.expect_value(t, merr, Marshal_Error.None)
	testing.expect(t, strings.contains(out, "strip: |-"))
	testing.expect(t, strings.contains(out, "clip: |\n"))
	testing.expect(t, strings.contains(out, "keep: |+"))

	arena: vmem.Arena
	testing.expect_value(t, vmem.arena_init_growing(&arena), vmem.Allocator_Error.None)
	defer vmem.arena_destroy(&arena)
	alloc := vmem.arena_allocator(&arena)

	dst: Notes
	uerr := unmarshal_string(out, &dst, UNMARSHAL_DEFAULT, alloc)
	testing.expect_value(t, uerr.kind, Unmarshal_Error_Kind.None)
	testing.expect_value(t, dst.strip, src.strip)
	testing.expect_value(t, dst.clip, src.clip)
	testing.expect_value(t, dst.keep, src.keep)
	testing.expect_value(t, dst.indented, src.indented)
	testing.expect_value(t, dst.empty_l, src.empty_l)
}

@(private)
Mar_String_Wrap :: struct {
	value: string,
}

@(test)
test_yaml_string_roundtrip_table :: proc(t: ^testing.T) {
	cases := [?]string{
		"",
		" ",
		"  lead",
		"trail  ",
		"\t",
		"\tlead",
		"trail\t",
		"yes", "Yes", "YES", "no", "No", "on", "off", "y", "n",
		"true", "True", "false", "FALSE", "null", "Null", "~",
		"1", "-1", "+1", "1.0", "1e3", ".5", ".inf", "-.inf", ".nan", "0x10", "0o17", "0123",
		"-", "- item", "?", "? item", ":", ": item", "a: b", "a:b", "a # b", "a#b",
		"#x", "&a", "*a", "!tag", "|", ">", "'quoted'", "\"dquoted\"", "%TAG", "@at", "`bt",
		"---", "...", "---x", "...x", "[x]", "{x}", "a,b", "a]b",
		"line1\nline2", "line1\nline2\n", "line1\nline2\n\n",
		"  indented\nnext\n", "\n  after blank\n", "a\n\nb", "a \nb", "a\n \nb", "\tindent\nline\n",
		"unicode \u00e9 \u4e16\u754c", "emoji \U0001F600", "back\\slash", "quote\"inside",
		"colon:no-space", "hash#no-space", "end:", "123abc", "true-ish", "yes-no",
		"a\rb", "a\r\nb",
	}
	for c in cases {
		raw, merr := marshal_string(Mar_String_Wrap{value = c})
		testing.expect_value(t, merr, Marshal_Error.None)
		if merr == .None {
			dst: Mar_String_Wrap
			uerr := unmarshal_string(raw, &dst)
			testing.expectf(t, uerr.kind == .None, "wrapped case %q: %v", c, uerr.kind)
			if uerr.kind == .None {
				testing.expect_value(t, dst.value, c)
				delete(dst.value)
			}
			delete(raw)
		}
		root_raw, rmerr := marshal_string(c)
		testing.expect_value(t, rmerr, Marshal_Error.None)
		if rmerr == .None {
			out: string
			uerr := unmarshal_string(root_raw, &out)
			testing.expectf(t, uerr.kind == .None, "root case %q: %v", c, uerr.kind)
			if uerr.kind == .None {
				testing.expect_value(t, out, c)
				delete(out)
			}
			delete(root_raw)
		}
	}
}

@(private)
Mar_All_Union :: union {
	int,
	string,
	Mar_Embed,
}

@(private)
Mar_All_Types :: struct {
	b:          bool,
	i8v:        i8,
	u8v:        u8,
	i16v:       i16,
	u16v:       u16,
	i32v:       i32,
	u32v:       u32,
	i64v:       i64,
	u64v:       u64,
	f32v:       f32,
	f64v:       f64,
	s:          string,
	e:          Mar_Mode,
	bits:       Mar_Perms,
	arr:        [3]int,
	slice:      []int,
	dyn:        [dynamic]int,
	mstr:       map[string]int,
	mint:       map[i32]string,
	maybe_some: Maybe(int),
	maybe_none: Maybe(int),
	ptr:        ^int,
	nested:     Mar_Mirror,
	u:          Mar_All_Union,
}

@(test)
test_yaml_all_types_roundtrip :: proc(t: ^testing.T) {
	arena: vmem.Arena
	testing.expect_value(t, vmem.arena_init_growing(&arena), vmem.Allocator_Error.None)
	defer vmem.arena_destroy(&arena)
	alloc := vmem.arena_allocator(&arena)

	pv := new(int, alloc)
	pv^ = 77
	src := Mar_All_Types{
		b          = true,
		i8v        = -8,
		u8v        = 250,
		i16v       = -1600,
		u16v       = 60000,
		i32v       = -100000,
		u32v       = 4000000000,
		i64v       = -9000000000,
		u64v       = 12000000000,
		f32v       = 1.25,
		f64v       = -2.5,
		s          = "hello: yes",
		e          = .Slow,
		bits       = {.Read, .Exec},
		arr        = {1, -2, 3},
		slice      = make([]int, 3, alloc),
		dyn        = make([dynamic]int, 0, 3, alloc),
		mstr       = make(map[string]int, 2, alloc),
		mint       = make(map[i32]string, 2, alloc),
		maybe_some = 42,
		ptr        = pv,
		nested     = Mar_Mirror{url = "https://nested.example", weight = 9, tls = false},
		u          = Mar_Embed{id = 7, enabled = true},
	}
	src.slice[0] = 4
	src.slice[1] = 5
	src.slice[2] = 6
	append(&src.dyn, 7, 8, 9)
	src.mstr["one"] = 1
	src.mstr["two"] = 2
	src.mint[-5] = "minus"
	src.mint[12] = "twelve"

	raw, merr := marshal_string(src, MARSHAL_DEFAULT, alloc)
	testing.expect_value(t, merr, Marshal_Error.None)

	dst: Mar_All_Types
	uerr := unmarshal_string(raw, &dst, UNMARSHAL_DEFAULT, alloc)
	testing.expect_value(t, uerr.kind, Unmarshal_Error_Kind.None)
	testing.expect_value(t, dst.b, true)
	testing.expect_value(t, dst.i8v, i8(-8))
	testing.expect_value(t, dst.u8v, u8(250))
	testing.expect_value(t, dst.i16v, i16(-1600))
	testing.expect_value(t, dst.u16v, u16(60000))
	testing.expect_value(t, dst.i32v, i32(-100000))
	testing.expect_value(t, dst.u32v, u32(4000000000))
	testing.expect_value(t, dst.i64v, i64(-9000000000))
	testing.expect_value(t, dst.u64v, u64(12000000000))
	testing.expect(t, math.abs(f64(dst.f32v) - 1.25) < 1e-6)
	testing.expect(t, math.abs(dst.f64v + 2.5) < 1e-9)
	testing.expect_value(t, dst.s, "hello: yes")
	testing.expect_value(t, dst.e, Mar_Mode.Slow)
	testing.expect(t, .Read in dst.bits && .Exec in dst.bits && !(.Write in dst.bits))
	testing.expect_value(t, dst.arr[1], -2)
	testing.expect_value(t, dst.slice[2], 6)
	testing.expect_value(t, dst.dyn[2], 9)
	testing.expect_value(t, dst.mstr["two"], 2)
	testing.expect_value(t, dst.mint[-5], "minus")
	testing.expect_value(t, dst.mint[12], "twelve")
	ms, ms_ok := dst.maybe_some.?
	testing.expect(t, ms_ok && ms == 42)
	_, mn_ok := dst.maybe_none.?
	testing.expect(t, !mn_ok)
	testing.expect(t, dst.ptr != nil && dst.ptr^ == 77)
	testing.expect_value(t, dst.nested.url, "https://nested.example")
	tls, tls_ok := dst.nested.tls.?
	testing.expect(t, tls_ok && !tls)
	u_embed, u_ok := dst.u.(Mar_Embed)
	testing.expect(t, u_ok && u_embed.id == 7 && u_embed.enabled)
}

@(test)
test_yaml_alias_budget_and_error_positions :: proc(t: ^testing.T) {
	Aliases :: struct {
		a: []int,
		b: []int,
	}
	yml := "a: &a [1, 2]\nb: *a\n"
	dst: Aliases
	uerr := unmarshal_string(yml, &dst)
	testing.expect_value(t, uerr.kind, Unmarshal_Error_Kind.None)
	testing.expect_value(t, len(dst.b), 2)
	testing.expect_value(t, dst.b[1], 2)
	delete(dst.a)
	delete(dst.b)

	opts := UNMARSHAL_DEFAULT
	opts.max_alias_nodes = 1
	limited: Aliases
	lerr := unmarshal_string(yml, &limited, opts)
	testing.expect_value(t, lerr.kind, Unmarshal_Error_Kind.Parse_Error)
	testing.expect(t, lerr.line > 0 && lerr.column > 0)

	Bad :: struct {
		port: u8,
		name: string,
	}
	b: Bad
	type_err := unmarshal_string("port: [1]\n", &b)
	testing.expect_value(t, type_err.kind, Unmarshal_Error_Kind.Type_Mismatch)
	testing.expect(t, type_err.line == 1 && type_err.column >= 1)
	neg_err := unmarshal_string("port: -1\n", &b)
	testing.expect_value(t, neg_err.kind, Unmarshal_Error_Kind.Integer_Overflow)
	testing.expect(t, neg_err.line == 1 && neg_err.column >= 1)
	parse_err := unmarshal_string("port: [1, 2\n", &b)
	testing.expect_value(t, parse_err.kind, Unmarshal_Error_Kind.Parse_Error)
	testing.expect(t, parse_err.line > 0 && parse_err.column > 0)
}
