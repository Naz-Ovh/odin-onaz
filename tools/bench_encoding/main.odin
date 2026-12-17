// Cross-platform CPU throughput benchmark comparing onaz:encoding/toml,
// onaz:encoding/yaml, and Odin's core:encoding/json on identical 1,000-item
// structured configuration data (~100 KB per payload).
package main

import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import vmem "core:mem/virtual"
import "core:strings"
import "core:time"
import onaz_json "onaz:encoding/json"
import toml "onaz:encoding/toml"
import yaml "onaz:encoding/yaml"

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

@(private)
build_sample_data :: proc(count: int, alloc: runtime.Allocator) -> Bench_Config {
	cfg := Bench_Config{
		version = "2.1.0",
		threads = 16,
		entries = make([]Bench_Entry, count, alloc),
	}
	for i in 0 ..< count {
		cfg.entries[i] = Bench_Entry{
			id       = i64(1000 + i),
			name     = fmt.aprintf("mirror-node-%04d", i, allocator = alloc),
			host     = fmt.aprintf("cdn%02d.example.org", i % 32, allocator = alloc),
			port     = u16(8000 + (i % 1000)),
			weight   = 1.25 + f64(i % 10) * 0.5,
			enabled  = (i % 3) != 0,
			protocol = "https" if (i % 2) == 0 else "http3",
		}
	}
	return cfg
}

@(private)
report_bench :: proc(label: string, payload_bytes, iters: int, elapsed: time.Duration) {
	secs := time.duration_seconds(elapsed)
	total_mb := (f64(payload_bytes) * f64(iters)) / (1024.0 * 1024.0)
	mb_s := total_mb / secs if secs > 0 else 0
	ms_op := (secs * 1000.0) / f64(iters)
	fmt.printfln("%-28s %8.2f MB/s   %7.3f ms/op   (%d KB, %d iters)", label, mb_s, ms_op, payload_bytes / 1024, iters)
}

// Builds the same block-YAML fixture that the old marshal benchmark used, so
// the parse row measures the 135 KB sample configuration without needing the
// marshal API (which returns in the next task).
@(private)
build_yaml_fixture :: proc(sample: Bench_Config, alloc: runtime.Allocator) -> string {
	b: strings.Builder
	strings.builder_init_len_cap(&b, 0, len(sample.entries) * 140 + 64, alloc)
	fmt.sbprintf(&b, "version: %s\nthreads: %d\nentries:\n", sample.version, sample.threads)
	for e in sample.entries {
		fmt.sbprintf(
			&b,
			"  - id: %d\n    name: %s\n    host: %s\n    port: %d\n    weight: %g\n    enabled: %t\n    protocol: %s\n",
			e.id, e.name, e.host, e.port, e.weight, e.enabled, e.protocol,
		)
	}
	return strings.to_string(b)
}

@(private)
bench_toml :: proc(src: string, sample: Bench_Config, iters: int) {
	arena: vmem.Arena
	_ = vmem.arena_init_growing(&arena)
	defer vmem.arena_destroy(&arena)
	alloc := vmem.arena_allocator(&arena)

	// Warmup
	wd, _ := toml.parse(src, {}, alloc)
	toml.document_destroy(&wd)
	vmem.arena_free_all(&arena)

	t0 := time.tick_now()
	for _ in 0 ..< iters {
		d, st := toml.parse(src)
		assert(st == .Ok)
		toml.document_destroy(&d)
	}
	report_bench("toml.parse (DOM)", len(src), iters, time.tick_since(t0))

	t1 := time.tick_now()
	for _ in 0 ..< iters {
		dst: Bench_Config
		uerr := toml.unmarshal_string(src, &dst, toml.UNMARSHAL_DEFAULT, alloc)
		assert(uerr.kind == .None)
		vmem.arena_free_all(&arena)
	}
	report_bench("toml.unmarshal (arena)", len(src), iters, time.tick_since(t1))

	t2 := time.tick_now()
	for _ in 0 ..< iters {
		enc, merr := toml.marshal_string(sample, toml.MARSHAL_DEFAULT, alloc)
		assert(merr == .None && len(enc) > 0)
		vmem.arena_free_all(&arena)
	}
	report_bench("toml.marshal (arena)", len(src), iters, time.tick_since(t2))
}

@(private)
bench_yaml :: proc(src: string, sample: Bench_Config, iters: int) {
	wd, werr := yaml.parse(src, yaml.OPTS_DEFAULT, context.allocator)
	assert(werr.code == .None)
	yaml.tree_destroy(&wd)

	t0 := time.tick_now()
	for _ in 0 ..< iters {
		d, err := yaml.parse(src)
		assert(err.code == .None)
		yaml.tree_destroy(&d)
	}
	report_bench("yaml.parse (DOM)", len(src), iters, time.tick_since(t0))

	// Reserve 4 MB so the parser's preallocated node array (about 1.1 MB for
	// this fixture) stays in one block instead of being unmapped and refaulted
	// by arena_free_all every iteration.
	arena: vmem.Arena
	_ = vmem.arena_init_growing(&arena, 4 * 1024 * 1024)
	defer vmem.arena_destroy(&arena)
	alloc := vmem.arena_allocator(&arena)

	// Warmup
	{
		dst: Bench_Config
		uerr := yaml.unmarshal_string(src, &dst, yaml.UNMARSHAL_DEFAULT, alloc)
		assert(uerr.kind == .None)
		vmem.arena_free_all(&arena)
	}

	t1 := time.tick_now()
	for _ in 0 ..< iters {
		dst: Bench_Config
		uerr := yaml.unmarshal_string(src, &dst, yaml.UNMARSHAL_DEFAULT, alloc)
		assert(uerr.kind == .None)
		vmem.arena_free_all(&arena)
	}
	report_bench("yaml.unmarshal (arena)", len(src), iters, time.tick_since(t1))

	{
		enc, merr := yaml.marshal_string(sample, yaml.MARSHAL_DEFAULT, alloc)
		assert(merr == .None && len(enc) > 0)
		vmem.arena_free_all(&arena)
	}

	t2 := time.tick_now()
	for _ in 0 ..< iters {
		enc, merr := yaml.marshal_string(sample, yaml.MARSHAL_DEFAULT, alloc)
		assert(merr == .None && len(enc) > 0)
		vmem.arena_free_all(&arena)
	}
	report_bench("yaml.marshal (arena)", len(src), iters, time.tick_since(t2))
}

@(private)
bench_json :: proc(src: []u8, sample: Bench_Config, iters: int) {
	arena: vmem.Arena
	_ = vmem.arena_init_growing(&arena)
	defer vmem.arena_destroy(&arena)
	alloc := vmem.arena_allocator(&arena)

	t1 := time.tick_now()
	for _ in 0 ..< iters {
		dst: Bench_Config
		uerr := json.unmarshal(src, &dst, .JSON, alloc)
		assert(uerr == nil)
		vmem.arena_free_all(&arena)
	}
	report_bench("json.unmarshal (arena)", len(src), iters, time.tick_since(t1))

	t2 := time.tick_now()
	for _ in 0 ..< iters {
		enc, merr := json.marshal(sample, {}, alloc)
		assert(merr == nil && len(enc) > 0)
		vmem.arena_free_all(&arena)
	}
	report_bench("json.marshal (arena)", len(src), iters, time.tick_since(t2))
}

@(private)
bench_onaz_json :: proc(src: []u8, sample: Bench_Config, iters: int) {
	arena: vmem.Arena
	_ = vmem.arena_init_growing(&arena, 4 * 1024 * 1024)
	defer vmem.arena_destroy(&arena)
	alloc := vmem.arena_allocator(&arena)

	// Warmup
	{
		doc, perr := onaz_json.parse_bytes(src, onaz_json.OPTS_DEFAULT, alloc)
		assert(perr.code == .None)
		out, eerr := onaz_json.emit_bytes(&doc, onaz_json.EMIT_DEFAULT, alloc)
		assert(eerr == .None && len(out) > 0)
		vmem.arena_free_all(&arena)
	}

	t0 := time.tick_now()
	for _ in 0 ..< iters {
		doc, perr := onaz_json.parse_bytes(src, onaz_json.OPTS_DEFAULT, alloc)
		assert(perr.code == .None)
		_ = doc
		vmem.arena_free_all(&arena)
	}
	report_bench("onaz_json.parse (DOM)", len(src), iters, time.tick_since(t0))

	doc, derr := onaz_json.parse_bytes(src, onaz_json.OPTS_DEFAULT, context.allocator)
	assert(derr.code == .None)
	defer onaz_json.document_destroy(&doc)

	te := time.tick_now()
	for _ in 0 ..< iters {
		out, eerr := onaz_json.emit_bytes(&doc, onaz_json.EMIT_DEFAULT, alloc)
		assert(eerr == .None && len(out) > 0)
		vmem.arena_free_all(&arena)
	}
	report_bench("onaz_json.emit (DOM)", len(src), iters, time.tick_since(te))

	t1 := time.tick_now()
	for _ in 0 ..< iters {
		dst: Bench_Config
		uerr := onaz_json.unmarshal(src, &dst, onaz_json.UNMARSHAL_DEFAULT, alloc)
		assert(uerr.kind == .None)
		vmem.arena_free_all(&arena)
	}
	report_bench("onaz_json.unmarshal (arena)", len(src), iters, time.tick_since(t1))

	t2 := time.tick_now()
	for _ in 0 ..< iters {
		enc, merr := onaz_json.marshal(sample, onaz_json.MARSHAL_DEFAULT, alloc)
		assert(merr == .None && len(enc) > 0)
		vmem.arena_free_all(&arena)
	}
	report_bench("onaz_json.marshal (arena)", len(src), iters, time.tick_since(t2))
}

main :: proc() {
	data_arena: vmem.Arena
	_ = vmem.arena_init_growing(&data_arena)
	defer vmem.arena_destroy(&data_arena)
	alloc := vmem.arena_allocator(&data_arena)

	sample := build_sample_data(1000, alloc)
	toml_src, tmerr := toml.marshal_string(sample, toml.MARSHAL_DEFAULT, alloc)
	assert(tmerr == .None)
	yaml_src := build_yaml_fixture(sample, alloc)
	json_src, jmerr := json.marshal(sample, {}, alloc)
	assert(jmerr == nil)

	iters := 100
	fmt.printfln("=== Encoding CPU Benchmark (1,000 entries x %d iters, -o:speed) ===", iters)
	bench_toml(toml_src, sample, iters)
	bench_yaml(yaml_src, sample, iters)
	bench_json(json_src, sample, iters)
	bench_onaz_json(json_src, sample, iters)
}
