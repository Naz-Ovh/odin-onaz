// Speed guard for onaz:encoding/njson against core:encoding/json fixtures.
// Run through tools/bench_njson/run.cjs; see README.md for the method.
package main

import "base:intrinsics"
import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import "core:mem"
import vmem "core:mem/virtual"
import "core:os"
import "core:strings"
import "core:time"
import njson "onaz:encoding/njson"

@(private) SAMPLES :: 5
@(private) SAMPLE_TARGET_NS :: 500_000
@(private) MAX_REPS :: 2_000_000

SHIFT_LAYOUT :: #config(LAYOUT_SHIFT, 0)
when SHIFT_LAYOUT != 0 {
	layout_shift_sink: i32
}


Byte_Ref :: struct {
	bytes: []u8,
}

Row_Op :: #type proc(user: rawptr, alloc: runtime.Allocator) -> bool

Row :: struct {
	name:     string,
	bytes:    int,
	user:     rawptr,
	op:       Row_Op,
	alloc_op: Row_Op,
}

Prepared :: struct {
	arena:      vmem.Arena,
	files:      [dynamic][]u8,
	njson_docs: [dynamic]^njson.Document,
	json_vals:  [dynamic]^json.Value,
	rows:       [dynamic]Row,
}

Data :: struct {
	twitter:     []u8,
	citm:        []u8,
	canada:      []u8,
	gsoc:        []u8,
	book:        []u8,
	bench_config: []u8,
	nested:      []u8,
	nested_rev:  []u8,
	flat:        []u8,
	map10k:      []u8,
	escaped:     []u8,
	tiny:        [len(TINY_SIZES)] []u8,
}

call_op_proc :: #force_inline proc(row: ^Row, op: Row_Op, alloc: runtime.Allocator) -> bool {
	prev := context.allocator
	context.allocator = alloc
	ok := op(row.user, alloc)
	context.allocator = prev
	return ok
}

call_op :: #force_inline proc(row: ^Row, alloc: runtime.Allocator) -> bool {
	return call_op_proc(row, row.op, alloc)
}

// ---- row operations ----

@(private)
op_njson_dom_parse :: proc(user: rawptr, alloc: runtime.Allocator) -> bool {
	ref := (^Byte_Ref)(user)
	doc, err := njson.parse_bytes(ref.bytes, njson.OPTS_DEFAULT, alloc)
	if err.code != .None { return false }
	njson.document_destroy(&doc)
	return true
}

@(private)
op_json_dom_parse :: proc(user: rawptr, alloc: runtime.Allocator) -> bool {
	ref := (^Byte_Ref)(user)
	val, err := json.parse(ref.bytes, .JSON, false, alloc)
	if err != .None { return false }
	json.destroy_value(val, alloc)
	return true
}

@(private)
op_njson_dom_serialize :: proc(user: rawptr, alloc: runtime.Allocator) -> bool {
	doc := (^njson.Document)(user)
	out, err := njson.emit_bytes(doc, njson.EMIT_DEFAULT, alloc)
	return err == .None && len(out) > 0
}

@(private)
op_json_dom_serialize :: proc(user: rawptr, alloc: runtime.Allocator) -> bool {
	val := (^json.Value)(user)
	out, err := json.unparse(val^, {spec = .JSON}, alloc)
	return err == nil && len(out) > 0
}

// Core JSON iterates Object maps in randomized order, which changes Builder
// growth peak; sorted keys make the allocation probe deterministic.
@(private)
op_json_dom_serialize_alloc :: proc(user: rawptr, alloc: runtime.Allocator) -> bool {
	val := (^json.Value)(user)
	out, err := json.unparse(val^, {spec = .JSON, sort_maps_by_key = true}, alloc)
	return err == nil && len(out) > 0
}

@(private)
op_njson_cursor_skip :: proc(user: rawptr, _: runtime.Allocator) -> bool {
	ref := (^Byte_Ref)(user)
	c := njson.cursor_init(ref.bytes)
	if err := njson.cursor_skip(&c); err.code != .None { return false }
	return njson.cursor_eof(&c)
}

@(private)
op_njson_nested_unmarshal :: proc(user: rawptr, alloc: runtime.Allocator) -> bool {
	ref := (^Byte_Ref)(user)
	dst: Nested_Config
	err := njson.unmarshal(ref.bytes, &dst, njson.UNMARSHAL_DEFAULT, alloc)
	return err.kind == .None && dst.version == "2.4.1" && len(dst.endpoints) > 0
}

@(private)
op_json_nested_unmarshal :: proc(user: rawptr, alloc: runtime.Allocator) -> bool {
	ref := (^Byte_Ref)(user)
	dst: Nested_Config
	err := json.unmarshal(ref.bytes, &dst, .JSON, alloc)
	return err == nil && dst.version == "2.4.1" && len(dst.endpoints) > 0
}

@(private)
op_njson_nested_unmarshal_reversed :: proc(user: rawptr, alloc: runtime.Allocator) -> bool {
	ref := (^Byte_Ref)(user)
	dst: Nested_Config_Reversed
	err := njson.unmarshal(ref.bytes, &dst, njson.UNMARSHAL_DEFAULT, alloc)
	return err.kind == .None && dst.version == "2.4.1" && len(dst.feature_flags) > 0
}

@(private)
op_json_nested_unmarshal_reversed :: proc(user: rawptr, alloc: runtime.Allocator) -> bool {
	ref := (^Byte_Ref)(user)
	dst: Nested_Config_Reversed
	err := json.unmarshal(ref.bytes, &dst, .JSON, alloc)
	return err == nil && dst.version == "2.4.1" && len(dst.feature_flags) > 0
}

@(private)
op_njson_nested_marshal :: proc(user: rawptr, alloc: runtime.Allocator) -> bool {
	cfg := (^Nested_Config)(user)
	out, err := njson.marshal_string(cfg^, njson.MARSHAL_DEFAULT, alloc)
	return err == .None && len(out) > 50
}

@(private)
op_json_nested_marshal :: proc(user: rawptr, alloc: runtime.Allocator) -> bool {
	cfg := (^Nested_Config)(user)
	out, err := json.marshal(cfg^, {spec = .JSON}, alloc)
	return err == nil && len(out) > 50
}

@(private)
op_njson_flat_unmarshal :: proc(user: rawptr, alloc: runtime.Allocator) -> bool {
	ref := (^Byte_Ref)(user)
	dst: []Flat_Record
	err := njson.unmarshal(ref.bytes, &dst, njson.UNMARSHAL_DEFAULT, alloc)
	return err.kind == .None && len(dst) > 0 && dst[0].id == 5000
}

@(private)
op_json_flat_unmarshal :: proc(user: rawptr, alloc: runtime.Allocator) -> bool {
	ref := (^Byte_Ref)(user)
	dst: []Flat_Record
	err := json.unmarshal(ref.bytes, &dst, .JSON, alloc)
	return err == nil && len(dst) > 0 && dst[0].id == 5000
}

@(private)
op_njson_flat_marshal :: proc(user: rawptr, alloc: runtime.Allocator) -> bool {
	recs := (^[]Flat_Record)(user)
	out, err := njson.marshal_string(recs^, njson.MARSHAL_DEFAULT, alloc)
	return err == .None && len(out) > 100
}

@(private)
op_json_flat_marshal :: proc(user: rawptr, alloc: runtime.Allocator) -> bool {
	recs := (^[]Flat_Record)(user)
	out, err := json.marshal(recs^, {spec = .JSON}, alloc)
	return err == nil && len(out) > 100
}

@(private)
op_njson_map_unmarshal :: proc(user: rawptr, alloc: runtime.Allocator) -> bool {
	ref := (^Byte_Ref)(user)
	dst: map[string]i64
	err := njson.unmarshal(ref.bytes, &dst, njson.UNMARSHAL_DEFAULT, alloc)
	return err.kind == .None && len(dst) > 0 && dst["key_00000"] == 0
}

@(private)
op_json_map_unmarshal :: proc(user: rawptr, alloc: runtime.Allocator) -> bool {
	ref := (^Byte_Ref)(user)
	dst: map[string]i64
	err := json.unmarshal(ref.bytes, &dst, .JSON, alloc)
	return err == nil && len(dst) > 0 && dst["key_00000"] == 0
}

@(private)
load_file :: proc(prep: ^Prepared, dir, name: string) -> ([]u8, bool) {
	path := fmt.aprintf("%s/%s", dir, name)
	defer delete(path)
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		fmt.eprintfln("bench_njson: row skipped, cannot read %s", name)
		return nil, false
	}
	append(&prep.files, data)
	return data, true
}

@(private)
add_row :: proc(prep: ^Prepared, name: string, bytes: int, user: rawptr, op: Row_Op, alloc_op: Row_Op = nil) {
	append(&prep.rows, Row{name, bytes, user, op, alloc_op})
}

Dataset_File :: struct {
	label:   string,
	bytes:   []u8,
	present: bool,
}

@(private)
prepare :: proc(dir: string, small := false) -> (prep: Prepared, ok: bool) {
	if err := vmem.arena_init_growing(&prep.arena); err != nil {
		return prep, false
	}
	arena := vmem.arena_allocator(&prep.arena)
	d: Data
	d.twitter, _ = load_file(&prep, dir, "twitter.json")
	d.citm, _ = load_file(&prep, dir, "citm_catalog.json")
	d.canada, _ = load_file(&prep, dir, "canada.json")
	d.gsoc, _ = load_file(&prep, dir, "gsoc-2018.json")
	d.book, _ = load_file(&prep, dir, "book.json")
	d.bench_config, _ = load_file(&prep, dir, "bench_config.json")
	d.nested, _ = load_file(&prep, dir, "nested_config.json")
	d.nested_rev, _ = load_file(&prep, dir, "nested_config_reversed.json")
	d.flat, _ = load_file(&prep, dir, "flat_records.json")
	d.map10k, _ = load_file(&prep, dir, "map_10k.json")
	d.escaped, _ = load_file(&prep, dir, "escaped_strings.json")
	for size, i in TINY_SIZES {
		d.tiny[i], _ = load_file(&prep, dir, fmt.aprintf("tiny_%d.json", size, allocator = arena))
	}

	files := [?]Dataset_File{
		{"twitter", d.twitter, d.twitter != nil},
		{"citm_catalog", d.citm, d.citm != nil},
		{"canada", d.canada, d.canada != nil},
		{"gsoc-2018", d.gsoc, d.gsoc != nil},
		{"book", d.book, d.book != nil},
		{"bench_config", d.bench_config, d.bench_config != nil},
	}
	for f in files {
		if !f.present { continue }
		ref := new(Byte_Ref, arena)
		ref^ = Byte_Ref{f.bytes}
		add_row(&prep, fmt.aprintf("njson.dom_parse/%s", f.label, allocator = arena), len(f.bytes), ref, op_njson_dom_parse)
		add_row(&prep, fmt.aprintf("json.dom_parse/%s", f.label, allocator = arena), len(f.bytes), ref, op_json_dom_parse)

		doc, perr := njson.parse_bytes(f.bytes, njson.OPTS_DEFAULT, context.allocator)
		if perr.code == .None {
			pdoc := new(njson.Document)
			pdoc^ = doc
			append(&prep.njson_docs, pdoc)
			add_row(&prep, fmt.aprintf("njson.dom_serialize/%s", f.label, allocator = arena), len(f.bytes), pdoc, op_njson_dom_serialize)
		} else {
			fmt.eprintfln("bench_njson: njson.dom_serialize/%s skipped: parse error", f.label)
		}
		val, jerr := json.parse(f.bytes, .JSON, false, context.allocator)
		if jerr == .None {
			pval := new(json.Value)
			pval^ = val
			append(&prep.json_vals, pval)
			add_row(&prep, fmt.aprintf("json.dom_serialize/%s", f.label, allocator = arena), len(f.bytes), pval, op_json_dom_serialize, op_json_dom_serialize_alloc)
		} else {
			fmt.eprintfln("bench_njson: json.dom_serialize/%s skipped: parse error", f.label)
		}
		if f.label == "twitter" {
			add_row(&prep, fmt.aprintf("njson.cursor_skip/twitter", allocator = arena), len(f.bytes), ref, op_njson_cursor_skip)
		}
	}

	if d.nested != nil {
		ref := new(Byte_Ref, arena)
		ref^ = Byte_Ref{d.nested}
		add_row(&prep, fmt.aprintf("njson.struct_unmarshal/nested_config", allocator = arena), len(d.nested), ref, op_njson_nested_unmarshal)
		add_row(&prep, fmt.aprintf("json.struct_unmarshal/nested_config", allocator = arena), len(d.nested), ref, op_json_nested_unmarshal)
		cfg := build_nested_config(arena, small)
		cfg_ptr := new(Nested_Config, arena)
		cfg_ptr^ = cfg
		add_row(&prep, fmt.aprintf("njson.struct_marshal/nested_config", allocator = arena), len(d.nested), cfg_ptr, op_njson_nested_marshal)
		add_row(&prep, fmt.aprintf("json.struct_marshal/nested_config", allocator = arena), len(d.nested), cfg_ptr, op_json_nested_marshal)
	}
	if d.nested_rev != nil {
		ref := new(Byte_Ref, arena)
		ref^ = Byte_Ref{d.nested_rev}
		add_row(&prep, fmt.aprintf("njson.struct_unmarshal_reversed/nested_config", allocator = arena), len(d.nested_rev), ref, op_njson_nested_unmarshal_reversed)
		add_row(&prep, fmt.aprintf("json.struct_unmarshal_reversed/nested_config", allocator = arena), len(d.nested_rev), ref, op_json_nested_unmarshal_reversed)
	}
	if d.flat != nil {
		ref := new(Byte_Ref, arena)
		ref^ = Byte_Ref{d.flat}
		add_row(&prep, fmt.aprintf("njson.struct_unmarshal/flat_1000", allocator = arena), len(d.flat), ref, op_njson_flat_unmarshal)
		add_row(&prep, fmt.aprintf("json.struct_unmarshal/flat_1000", allocator = arena), len(d.flat), ref, op_json_flat_unmarshal)
		flat := build_flat_records(arena, 4 if small else 1000)
		flat_ptr := new([]Flat_Record, arena)
		flat_ptr^ = flat
		add_row(&prep, fmt.aprintf("njson.struct_marshal/flat_1000", allocator = arena), len(d.flat), flat_ptr, op_njson_flat_marshal)
		add_row(&prep, fmt.aprintf("json.struct_marshal/flat_1000", allocator = arena), len(d.flat), flat_ptr, op_json_flat_marshal)
	}
	if d.map10k != nil {
		ref := new(Byte_Ref, arena)
		ref^ = Byte_Ref{d.map10k}
		add_row(&prep, fmt.aprintf("njson.map_unmarshal/10k_keys", allocator = arena), len(d.map10k), ref, op_njson_map_unmarshal)
		add_row(&prep, fmt.aprintf("json.map_unmarshal/10k_keys", allocator = arena), len(d.map10k), ref, op_json_map_unmarshal)
	}
	if d.escaped != nil {
		ref := new(Byte_Ref, arena)
		ref^ = Byte_Ref{d.escaped}
		add_row(&prep, fmt.aprintf("njson.dom_parse/escaped_strings", allocator = arena), len(d.escaped), ref, op_njson_dom_parse)
		add_row(&prep, fmt.aprintf("json.dom_parse/escaped_strings", allocator = arena), len(d.escaped), ref, op_json_dom_parse)
	}
	for size, i in TINY_SIZES {
		if d.tiny[i] == nil { continue }
		ref := new(Byte_Ref, arena)
		ref^ = Byte_Ref{d.tiny[i]}
		add_row(&prep, fmt.aprintf("njson.dom_parse/tiny_%d", size, allocator = arena), len(d.tiny[i]), ref, op_njson_dom_parse)
		add_row(&prep, fmt.aprintf("json.dom_parse/tiny_%d", size, allocator = arena), len(d.tiny[i]), ref, op_json_dom_parse)
	}
	return prep, true
}

@(private)
cleanup_prepared :: proc(prep: ^Prepared) {
	prev := context.allocator
	for doc in prep.njson_docs {
		njson.document_destroy(doc)
		free(doc)
	}
	for val in prep.json_vals {
		json.destroy_value(val^, context.allocator)
		free(val)
	}
	context.allocator = prev
	for file in prep.files {
		delete(file)
	}
	delete(prep.rows)
	delete(prep.njson_docs)
	delete(prep.json_vals)
	delete(prep.files)
	vmem.arena_destroy(&prep.arena)
}

@(private, require_results)
measure_alloc :: proc(row: ^Row) -> (allocs: i64, peak: i64) {
	arena: vmem.Arena
	if err := vmem.arena_init_growing(&arena, 1 << 20); err != nil { return 0, 0 }
	defer vmem.arena_destroy(&arena)
	aalloc := vmem.arena_allocator(&arena)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, aalloc)
	defer mem.tracking_allocator_destroy(&track)
	talloc := mem.tracking_allocator(&track)
	op := row.alloc_op if row.alloc_op != nil else row.op
	if !call_op_proc(row, op, talloc) {
		fmt.eprintfln("bench_njson: allocation probe failed for %s", row.name)
	}
	return track.total_allocation_count, track.peak_memory_allocated
}

@(private)
measure_row :: proc(row: ^Row, timing_buf: []u8) {
	arena: mem.Arena
	mem.arena_init(&arena, timing_buf)
	alloc := mem.arena_allocator(&arena)
	for _ in 0 ..< 2 {
		assert(call_op(row, alloc))
	}
	mem.arena_free_all(&arena)

	t0 := time.tick_now()
	assert(call_op(row, alloc))
	one := time.duration_seconds(time.tick_since(t0))
	mem.arena_free_all(&arena)
	reps := 1
	if one > 0 {
		reps = int((f64(SAMPLE_TARGET_NS) * 1e-9) / one)
	}
	if reps < 1 {
		reps = 1
	} else if reps > MAX_REPS {
		reps = MAX_REPS
	}
	samples := SAMPLES
	if one >= 0.005 {
		samples = 1
	} else if one >= 0.0015 {
		samples = 2
	}
	best := f64(1e30)
	for _ in 0 ..< samples {
		start := time.tick_now()
		for _ in 0 ..< reps {
			assert(call_op(row, alloc))
		}
		ns := time.duration_seconds(time.tick_since(start)) * 1e9 / f64(reps)
		if ns < best { best = ns }
		mem.arena_free_all(&arena)
	}
	fmt.printfln("RESULT\t%s\t%d\t%.6f", row.name, row.bytes, best)
}

@(private)
run_count_mode :: proc(prep: ^Prepared) -> int {
	COUNT_REPS :: 1
	arena: vmem.Arena
	if err := vmem.arena_init_growing(&arena, 1 << 20); err != nil { return 2 }
	defer vmem.arena_destroy(&arena)
	alloc := vmem.arena_allocator(&arena)
	for &row in prep.rows {
		assert(call_op(&row, alloc))
		vmem.arena_free_all(&arena)
		intrinsics.debug_trap()
		for _ in 0 ..< COUNT_REPS { assert(call_op(&row, alloc)) }
		intrinsics.debug_trap()
		vmem.arena_free_all(&arena)
		intrinsics.debug_trap()
		for _ in 0 ..< 2 * COUNT_REPS { assert(call_op(&row, alloc)) }
		intrinsics.debug_trap()
		vmem.arena_free_all(&arena)
	}
	return 0
}

@(private)
run_alloc_mode :: proc(prep: ^Prepared, row_filter: string) -> int {
	for &row in prep.rows {
		if row_filter != "" && row.name != row_filter { continue }
		allocs, peak := measure_alloc(&row)
		fmt.printfln("ALLOC\t%s\t%d\t%d", row.name, allocs, peak)
	}
	return 0
}

@(private)
run :: proc() -> int {
	when SHIFT_LAYOUT != 0 {
		layout_shift_sink = layout_shift_anchor(i32(len(os.args)))
	}
	data_dir := ""
	write_dir := ""
	row_filter := ""
	alloc_mode := false
	count_mode := false
	list_rows := false
	for i in 1 ..< len(os.args) {
		arg := os.args[i]
		switch {
		case arg == "--alloc":
			alloc_mode = true
		case arg == "--count":
			count_mode = true
		case arg == "--list-rows":
			list_rows = true
		case strings.has_prefix(arg, "--write-fixtures="):
			write_dir = arg[len("--write-fixtures="):]
		case strings.has_prefix(arg, "--data="):
			data_dir = arg[len("--data="):]
		case strings.has_prefix(arg, "--row="):
			row_filter = arg[len("--row="):]
		case:
			fmt.eprintfln("bench_njson: unknown argument: %s", arg)
			return 2
		}
	}
	if write_dir != "" {
		return write_fixtures(write_dir)
	}
	if data_dir == "" {
		fmt.eprintln("usage: bench_njson --data=<dir> [--row=<name>] [--alloc] | --write-fixtures=<dir>")
		return 2
	}
	prep, ok := prepare(data_dir, count_mode || list_rows)
	if !ok { return 2 }
	defer cleanup_prepared(&prep)
	if list_rows {
		for row in prep.rows {
			fmt.printfln("ROW\t%s\t%d", row.name, row.bytes)
		}
		return 0
	}
	if count_mode {
		return run_count_mode(&prep)
	}
	if alloc_mode {
		return run_alloc_mode(&prep, row_filter)
	}
	timing_buf := make([]u8, 64 * mem.Megabyte)
	defer delete(timing_buf)
	for &b in timing_buf { b = 1 }
	for &row in prep.rows {
		if row_filter != "" && row.name != row_filter { continue }
		measure_row(&row, timing_buf)
	}
	return 0
}

main :: proc() {
	os.exit(run())
}
