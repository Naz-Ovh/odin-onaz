// Unit and performance tests for YAML Go-style marshal and unmarshal APIs
// (structs, tags, embedded structs, anchors/aliases, null handling, slices,
// maps, Maybe, enums, bit_sets, error cases, and arena bulk-free).
package yaml

import "base:runtime"
import "core:fmt"
import "core:math"
import vmem "core:mem/virtual"
import "core:strconv"
import "core:strings"
import "core:testing"

@(private)
Y_Mode :: enum {
	Fast,
	Balanced,
	Slow,
}

@(private)
Y_Perm :: enum {
	Read,
	Write,
	Exec,
}

@(private)
Y_Perms :: bit_set[Y_Perm]

@(private)
Y_Embed :: struct {
	id:      i64,
	enabled: bool,
}

@(private)
Y_Mirror :: struct {
	url:    string,
	weight: u16,
	tls:    Maybe(bool),
}

@(private)
Y_Config :: struct {
	using base:  Y_Embed,
	app_name:    string `yaml:"name"`,
	ignored:     string `yaml:"-"`,
	opt_empty:   string `yaml:"opt_empty,omitempty"`,
	threads:     u8,
	ratio:       f64,
	mode:        Y_Mode,
	perms:       Y_Perms,
	ports:       [2]u16,
	tags:        []string,
	scores:      [dynamic]int,
	mirrors:     []Y_Mirror,
	labels:      map[string]string,
	extra_ptr:   ^int,
	nil_ptr:     ^int,
}

@(private)
free_y_config :: proc(cfg: ^Y_Config) {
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
	src_cfg := Y_Config{
		base      = Y_Embed{id = 42, enabled = true},
		app_name  = strings.clone("123"), // numeric string must stay string across round-trip
		ignored   = strings.clone("secret-skip-me"),
		threads   = 16,
		ratio     = 1.5,
		mode      = .Balanced,
		perms     = {.Read, .Exec},
		ports     = {80, 443},
		tags      = make([]string, 2),
		scores    = make([dynamic]int, 0, 2),
		mirrors   = make([]Y_Mirror, 2),
		labels    = make(map[string]string, 2),
		extra_ptr = p_val,
	}
	src_cfg.tags[0] = strings.clone("true")
	src_cfg.tags[1] = strings.clone("a: b")
	append(&src_cfg.scores, 10, 20)
	src_cfg.mirrors[0] = Y_Mirror{url = strings.clone("https://a.example"), weight = 10, tls = true}
	src_cfg.mirrors[1] = Y_Mirror{url = strings.clone("https://b.example"), weight = 5}
	src_cfg.labels[strings.clone("env")] = strings.clone("prod")
	src_cfg.labels[strings.clone("null_like")] = strings.clone("null")
	defer free_y_config(&src_cfg)

	opts := MARSHAL_DEFAULT
	opts.sort_maps_by_key = true
	raw, merr := marshal_string(src_cfg, opts)
	defer delete(raw)
	testing.expect_value(t, merr, Marshal_Error.None)
	testing.expect(t, !strings.contains(raw, "secret-skip-me"))
	testing.expect(t, !strings.contains(raw, "opt_empty"))
	testing.expect(t, strings.contains(raw, `name: "123"`))
	testing.expect(t, strings.contains(raw, "nil_ptr: null"))

	dst_cfg: Y_Config
	defer free_y_config(&dst_cfg)
	uerr := unmarshal_string(raw, &dst_cfg)
	testing.expect_value(t, uerr.kind, Unmarshal_Error_Kind.None)
	testing.expect_value(t, dst_cfg.id, i64(42))
	testing.expect_value(t, dst_cfg.enabled, true)
	testing.expect_value(t, dst_cfg.app_name, "123")
	testing.expect_value(t, dst_cfg.threads, u8(16))
	testing.expect(t, math.abs(dst_cfg.ratio - 1.5) < 1e-9)
	testing.expect_value(t, dst_cfg.mode, Y_Mode.Balanced)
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

	unknown_err := unmarshal_string("port: 80\nextra: 1\n", &s, Unmarshal_Options{disallow_unknown_fields = true})
	testing.expect_value(t, unknown_err.kind, Unmarshal_Error_Kind.Unknown_Field)
	testing.expect_value(t, unmarshal_error_path(&unknown_err), "extra")

	arena: vmem.Arena
	testing.expect_value(t, vmem.arena_init_growing(&arena), vmem.Allocator_Error.None)
	defer vmem.arena_destroy(&arena)
	alloc := vmem.arena_allocator(&arena)

	cfg: Y_Config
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
Y_Hex :: distinct u32

@(private)
y_marshal_hex :: proc(b: ^strings.Builder, v: any, opts: ^Marshal_Options) -> Marshal_Error {
	_ = opts
	fmt.sbprintf(b, `"0x%04x"`, u32((^Y_Hex)(v.data)^))
	return .None
}

@(private)
y_unmarshal_hex :: proc(doc: ^Document, node: ^Node, dst: any, alloc: runtime.Allocator) -> Unmarshal_Error {
	s, ok := scalar_string(doc, node, alloc)
	if !ok {
		return Unmarshal_Error{kind = .Type_Mismatch, message = "expected scalar string"}
	}
	defer delete(s, alloc)
	if !strings.has_prefix(s, "0x") {
		return Unmarshal_Error{kind = .Type_Mismatch, message = "expected 0x hex string"}
	}
	v, pok := strconv.parse_u64_of_base(s[2:], 16)
	if !pok || v > u64(max(u32)) {
		return Unmarshal_Error{kind = .Integer_Overflow, message = "hex out of u32 range"}
	}
	(^Y_Hex)(dst.data)^ = Y_Hex(v)
	return {}
}

@(test)
test_yaml_error_paths_hooks_unions_int_maps :: proc(t: ^testing.T) {
	Nested :: struct {
		mirrors: []Y_Mirror,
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
		color:    Y_Hex,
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
		color    = Y_Hex(0xBEEF),
		primary  = Ep_B{socket = "/run/fdm.sock", chmod = 660},
		fallback = "https://direct.example",
		num      = i64(1234),
		routes   = make(map[u16]string, 2, alloc),
	}
	src.routes[80] = "http"
	src.routes[443] = "https"

	m_hooks := [?]Custom_Marshal_Entry{{id = typeid_of(Y_Hex), fn = y_marshal_hex}}
	u_hooks := [?]Custom_Unmarshal_Entry{{id = typeid_of(Y_Hex), fn = y_unmarshal_hex}}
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
	testing.expect_value(t, dst.color, Y_Hex(0xBEEF))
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
test_yaml_multiline_blocks_and_edit_scalar :: proc(t: ^testing.T) {
	Notes :: struct {
		strip:   string,
		clip:    string,
		keep:    string,
		indented: string,
		empty_l: string,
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

	// Format-preserving YAML edit_scalar
	orig := "# keep top comment\r\nserver:\r\n  port: 80  # inline\r\n  name: \"old\"\r\n  note:\r\n"
	e1, err1 := edit_scalar(orig, "server.port", "443")
	defer delete(e1)
	testing.expect(t, err1.code == .None && e1 == "# keep top comment\r\nserver:\r\n  port: 443  # inline\r\n  name: \"old\"\r\n  note:\r\n")

	e2, err2 := edit_scalar(e1, "server.name", `"new-name"`)
	defer delete(e2)
	testing.expect(t, err2.code == .None && strings.contains(e2, `name: "new-name"`))

	e3, err3 := edit_scalar(e2, "server.note", "hello")
	defer delete(e3)
	testing.expect(t, err3.code == .None && strings.contains(e3, "note: hello\r\n"))

	bad_e, bad_err := edit_scalar(orig, "server.port", "[unclosed")
	defer delete(bad_e)
	testing.expect(t, bad_err.code != .None)
}
