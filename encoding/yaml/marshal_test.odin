// Unit and performance tests for YAML Go-style marshal and unmarshal APIs
// (structs, tags, embedded structs, anchors/aliases, null handling, slices,
// maps, Maybe, enums, bit_sets, error cases, and arena bulk-free).
package yaml

import "core:fmt"
import "core:math"
import vmem "core:mem/virtual"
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
