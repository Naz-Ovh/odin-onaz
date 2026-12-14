// Unit and performance tests for TOML Go-style marshal and unmarshal APIs
// (structs, tags, embedded structs, slices, maps, Maybe, enums, bit_sets,
// Datetime, error cases, and arena bulk-free).
package toml

import "base:runtime"
import "core:fmt"
import vmem "core:mem/virtual"
import "core:strconv"
import "core:strings"
import "core:testing"

@(private)
Test_Mode :: enum {
	Fast,
	Balanced,
	Slow,
}

@(private)
Test_Perm :: enum {
	Read,
	Write,
	Exec,
}

@(private)
Test_Perms :: bit_set[Test_Perm]

@(private)
Test_Embed :: struct {
	id:      i64,
	enabled: bool,
}

@(private)
Test_Mirror :: struct {
	url:    string,
	weight: u16,
	tls:    Maybe(bool),
}

@(private)
Test_Config :: struct {
	using base:  Test_Embed,
	app_name:    string `toml:"name"`,
	ignored:     string `toml:"-"`,
	opt_empty:   string `toml:"opt_empty,omitempty"`,
	threads:     u8,
	ratio:       f32,
	mode:        Test_Mode,
	perms:       Test_Perms,
	released:    Datetime,
	ports:       [2]u16,
	tags:        []string,
	scores:      [dynamic]int,
	mirrors:     []Test_Mirror,
	labels:      map[string]string,
	extra_ptr:   ^int,
}

@(private)
free_test_config :: proc(cfg: ^Test_Config) {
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
}

@(test)
test_toml_marshal_unmarshal_full :: proc(t: ^testing.T) {
	p_val := new(int)
	p_val^ = 77
	src_cfg := Test_Config{
		base      = Test_Embed{id = 42, enabled = true},
		app_name  = strings.clone("FDM"),
		ignored   = strings.clone("secret-skip-me"),
		threads   = 16,
		ratio     = 1.5,
		mode      = .Balanced,
		perms     = {.Read, .Exec},
		released  = Datetime{year = 2026, month = 12, day = 14, hour = 9, minute = 30, second = 0, offset_seconds = 0},
		ports     = {80, 443},
		tags      = make([]string, 2),
		scores    = make([dynamic]int, 0, 2),
		mirrors   = make([]Test_Mirror, 2),
		labels    = make(map[string]string, 2),
		extra_ptr = p_val,
	}
	src_cfg.tags[0] = strings.clone("fast")
	src_cfg.tags[1] = strings.clone("cross-os")
	append(&src_cfg.scores, 10, 20)
	src_cfg.mirrors[0] = Test_Mirror{url = strings.clone("https://a.example"), weight = 10, tls = true}
	src_cfg.mirrors[1] = Test_Mirror{url = strings.clone("https://b.example"), weight = 5}
	src_cfg.labels[strings.clone("env")] = strings.clone("prod")
	src_cfg.labels[strings.clone("tier")] = strings.clone("edge")
	defer free_test_config(&src_cfg)

	opts := MARSHAL_DEFAULT
	opts.sort_maps_by_key = true
	raw, merr := marshal_string(src_cfg, opts)
	defer delete(raw)
	testing.expect_value(t, merr, Marshal_Error.None)
	testing.expect(t, !strings.contains(raw, "secret-skip-me"))
	testing.expect(t, !strings.contains(raw, "opt_empty"))
	testing.expect(t, strings.contains(raw, `name = 'FDM'`))
	testing.expect(t, strings.contains(raw, "released = 2026-12-14T09:30:00"))
	testing.expect(t, strings.contains(raw, "[[mirrors]]"))

	dst_cfg: Test_Config
	defer free_test_config(&dst_cfg)
	uerr := unmarshal_string(raw, &dst_cfg)
	testing.expect_value(t, uerr.kind, Unmarshal_Error_Kind.None)
	testing.expect_value(t, dst_cfg.id, i64(42))
	testing.expect_value(t, dst_cfg.enabled, true)
	testing.expect_value(t, dst_cfg.app_name, "FDM")
	testing.expect_value(t, dst_cfg.threads, u8(16))
	testing.expect_value(t, dst_cfg.mode, Test_Mode.Balanced)
	testing.expect(t, .Read in dst_cfg.perms && .Exec in dst_cfg.perms && !(.Write in dst_cfg.perms))
	testing.expect_value(t, dst_cfg.released.year, i32(2026))
	testing.expect_value(t, dst_cfg.ports[1], u16(443))
	testing.expect_value(t, len(dst_cfg.tags), 2)
	testing.expect_value(t, dst_cfg.scores[1], 20)
	testing.expect_value(t, len(dst_cfg.mirrors), 2)
	tls0, has_tls0 := dst_cfg.mirrors[0].tls.?
	testing.expect(t, has_tls0 && tls0)
	_, has_tls1 := dst_cfg.mirrors[1].tls.?
	testing.expect(t, !has_tls1)
	testing.expect_value(t, dst_cfg.labels["env"], "prod")
	testing.expect(t, dst_cfg.extra_ptr != nil && dst_cfg.extra_ptr^ == 77)
}

@(test)
test_toml_unmarshal_errors_and_arena :: proc(t: ^testing.T) {
	Small :: struct {
		port: u8,
	}
	s: Small
	overflow_err := unmarshal_string("port = 300\n", &s)
	testing.expect_value(t, overflow_err.kind, Unmarshal_Error_Kind.Integer_Overflow)

	unknown_err := unmarshal_string("port = 80\nextra = 1\n", &s, Unmarshal_Options{disallow_unknown_fields = true})
	testing.expect_value(t, unknown_err.kind, Unmarshal_Error_Kind.Unknown_Field)
	testing.expect_value(t, unmarshal_error_path(&unknown_err), "extra")

	arena: vmem.Arena
	testing.expect_value(t, vmem.arena_init_growing(&arena), vmem.Allocator_Error.None)
	defer vmem.arena_destroy(&arena)
	alloc := vmem.arena_allocator(&arena)

	cfg: Test_Config
	toml_txt := `
name = "arena-cfg"
id = 99
threads = 4
tags = ["one", "two"]
[labels]
k = "v"
[[mirrors]]
url = "https://m1.example"
weight = 3
`
	uerr := unmarshal(transmute([]byte)toml_txt, &cfg, UNMARSHAL_DEFAULT, alloc)
	testing.expect_value(t, uerr.kind, Unmarshal_Error_Kind.None)
	testing.expect_value(t, cfg.app_name, "arena-cfg")
	testing.expect_value(t, cfg.labels["k"], "v")
}

@(test)
test_toml_marshal_unmarshal_1000_items_arena :: proc(t: ^testing.T) {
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
Custom_Hex :: distinct u32

@(private)
marshal_hex_u32 :: proc(b: ^strings.Builder, v: any, opts: ^Marshal_Options) -> Marshal_Error {
	_ = opts
	val := (^Custom_Hex)(v.data)^
	fmt.sbprintf(b, "'0x%04x'", u32(val))
	return .None
}

@(private)
unmarshal_hex_u32 :: proc(node: ^Node, dst: any, alloc: runtime.Allocator) -> Unmarshal_Error {
	_ = alloc
	s, ok := as_string(node)
	if !ok || !strings.has_prefix(s, "0x") {
		return Unmarshal_Error{kind = .Type_Mismatch, message = "expected 0x hex string"}
	}
	v, pok := strconv.parse_u64_of_base(s[2:], 16)
	if !pok || v > u64(max(u32)) {
		return Unmarshal_Error{kind = .Integer_Overflow, message = "hex out of u32 range"}
	}
	(^Custom_Hex)(dst.data)^ = Custom_Hex(v)
	return {}
}

@(test)
test_toml_error_paths_hooks_unions_int_maps :: proc(t: ^testing.T) {
	// 1. Exact nested error path (e.g. "mirrors[1].weight")
	Nested :: struct {
		mirrors: []Test_Mirror,
	}
	bad_txt := `
[[mirrors]]
url = "https://ok.example"
weight = 10

[[mirrors]]
url = "https://bad.example"
weight = 99999
`
	n: Nested
	defer for m in n.mirrors {
		delete(m.url)
	}
	defer delete(n.mirrors)
	nerr := unmarshal_string(bad_txt, &n)
	testing.expect_value(t, nerr.kind, Unmarshal_Error_Kind.Integer_Overflow)
	testing.expect_value(t, unmarshal_error_path(&nerr), "mirrors[1].weight")

	// 2. Multi-variant union + integer-keyed map + custom marshaler/unmarshaler
	Endpoint_A :: struct {
		host: string,
	}
	Endpoint_B :: struct {
		socket: string,
		chmod:  u16,
	}
	Target_Union :: union {
		string,
		i64,
		Endpoint_A,
		Endpoint_B,
	}
	Full_Ext :: struct {
		color:    Custom_Hex,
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
		color    = Custom_Hex(0x1A2B),
		primary  = Endpoint_B{socket = "/run/fdm.sock", chmod = 660},
		fallback = "https://direct.example",
		num      = i64(1234),
		routes   = make(map[u16]string, 2, alloc),
	}
	src.routes[80] = "http"
	src.routes[443] = "https"

	m_hooks := [?]Custom_Marshal_Entry{{id = typeid_of(Custom_Hex), fn = marshal_hex_u32}}
	u_hooks := [?]Custom_Unmarshal_Entry{{id = typeid_of(Custom_Hex), fn = unmarshal_hex_u32}}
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
	testing.expect_value(t, dst.color, Custom_Hex(0x1A2B))
	ep_b, is_b := dst.primary.(Endpoint_B)
	testing.expect(t, is_b && ep_b.socket == "/run/fdm.sock" && ep_b.chmod == 660)
	fb_s, is_s := dst.fallback.(string)
	testing.expect(t, is_s && fb_s == "https://direct.example")
	num_v, is_i := dst.num.(i64)
	testing.expect(t, is_i && num_v == 1234)
	testing.expect_value(t, dst.routes[80], "http")
	testing.expect_value(t, dst.routes[443], "https")
}
