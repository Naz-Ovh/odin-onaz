#+build !js
#+build !freestanding
// Multi-core batch validation and JSON batch parsing entry points.
package valo

import "base:runtime"
import "core:sync"
import "onaz:encoding/njson"

@(private)
Span :: struct {
	start: int,
	end:   int,
}

@(private)
Bind_Trampoline :: #type proc(item_ptr: rawptr, bind_fn: rawptr, buf: []Field) -> []Field

@(private)
Batch_Item_Ctx :: struct {
	items:     rawptr,
	stride:    int,
	bind_fn:   rawptr,
	bind_call: Bind_Trampoline,
	opts:      Options,
	allocator: runtime.Allocator,
}

@(private)
Parse_Shard_Ctx :: struct {
	item:  Batch_Item_Ctx,
	src:   []u8,
	spans: []Span,
}

// make_batch_item_ctx erases the item type to a raw base pointer, stride and
// trampoline so the non-generic worker procs can call the caller's bind proc.
@(private, require_results)
make_batch_item_ctx :: proc(
	items: []$T,
	bind: proc(item: ^T, buf: []Field) -> []Field,
	opts: Options,
	allocator: runtime.Allocator,
) -> Batch_Item_Ctx {
	return Batch_Item_Ctx{
		items = rawptr(raw_data(items)),
		stride = size_of(T),
		bind_fn = rawptr(bind),
		bind_call = proc(item_ptr: rawptr, bind_fn: rawptr, buf: []Field) -> []Field {
			if item_ptr == nil || bind_fn == nil {
				return nil
			}
			bf := cast(proc(item: ^T, buf: []Field) -> []Field)bind_fn
			return bf(cast(^T)item_ptr, buf)
		},
		opts = opts,
		allocator = allocator,
	}
}

@(private, require_results)
batch_item_ptr :: proc(base: rawptr, stride, index: int) -> rawptr {
	// Bounds: callers pass index in [0, count) and stride == size_of(T), so
	// base + index * stride stays inside the caller-provided slice memory and
	// remains aligned to T because size_of(T) is a multiple of align_of(T).
	return rawptr(uintptr(base) + uintptr(index) * uintptr(stride))
}

// adopt_report_into_shard moves allocator-backed report data into one shard.
// Returns whether the item failed validation.
@(private, require_results)
adopt_report_into_shard :: proc(
	state: ^Batch_Shard_State,
	item_index: int,
	rep: ^Report,
	allocator: runtime.Allocator,
) -> bool {
	failed := len(rep.issues) > 0
	if failed {
		state.failed_items += 1
	}
	for s in rep.owned_strings {
		if _, aerr := append(&state.strings, s); aerr != nil {
			delete(s, allocator)
		}
	}
	for issue in rep.issues {
		if _, aerr := append(&state.issues, Batch_Issue{item_index = item_index, issue = issue}); aerr != nil {
			break
		}
	}
	delete(rep.owned_issues)
	delete(rep.owned_strings)
	rep^ = {}
	return failed
}

// validate_shard_run validates bound items in [start, end), using a stack
// issue buffer first and an allocator fallback only for failing/overflowing
// records or strings that need scratch storage.
@(private)
validate_shard_run :: proc(
	ctx: rawptr,
	state: ^Batch_Shard_State,
	cancel: ^bool,
	start, end: int,
) {
	vc := cast(^Batch_Item_Ctx)ctx
	issues_buf: [8]Issue
	fields_buf: [MAX_BOUND_FIELDS]Field
	// Zero-length scratch: non-alloc validate would otherwise store Lower or
	// Upper results into this stack buffer and leave item strings dangling.
	// A zero scratch surfaces Scratch_Too_Small and takes the alloc path.
	scratch: []u8
	processed := 0
	for i := start; i < end; i += 1 {
		if cancel != nil && processed & 31 == 0 {
			// Ordering: Relaxed load is a best-effort stop hint; see Batch_Job.
			if sync.atomic_load_explicit(cancel, .Relaxed) {
				break
			}
		}
		processed += 1
		item_ptr := batch_item_ptr(vc.items, vc.stride, i)
		fields := vc.bind_call(item_ptr, vc.bind_fn, fields_buf[:])
		rep := validate_into(fields, issues_buf[:], scratch, vc.opts)
		if len(rep.issues) == 0 && !rep.overflowed {
			continue
		}
		fb := validate(fields, vc.opts, vc.allocator)
		failed := adopt_report_into_shard(state, i, &fb, vc.allocator)
		if failed && .Fail_Fast in vc.opts.flags {
			if cancel != nil {
				// Ordering: Relaxed store announces the early stop; see Batch_Job.
				sync.atomic_store_explicit(cancel, true, .Relaxed)
			}
			break
		}
	}
}

// parse_shard_run parses and validates JSON spans in [start, end), using a
// stack issue buffer first and parse_json allocation only when needed.
@(private)
parse_shard_run :: proc(
	ctx: rawptr,
	state: ^Batch_Shard_State,
	cancel: ^bool,
	start, end: int,
) {
	pc := cast(^Parse_Shard_Ctx)ctx
	issues_buf: [8]Issue
	fields_buf: [MAX_BOUND_FIELDS]Field
	// Zero-length scratch forces escaped/transformed owned strings and slice
	// fields onto the allocator-backed parse path; see validate_shard_run.
	scratch: []u8
	processed := 0
	for i := start; i < end; i += 1 {
		if cancel != nil && processed & 31 == 0 {
			// Ordering: Relaxed load is a best-effort stop hint; see Batch_Job.
			if sync.atomic_load_explicit(cancel, .Relaxed) {
				break
			}
		}
		processed += 1
		span := pc.spans[i]
		src := pc.src[span.start:span.end]
		item_ptr := batch_item_ptr(pc.item.items, pc.item.stride, i)
		fields := pc.item.bind_call(item_ptr, pc.item.bind_fn, fields_buf[:])
		rep := parse_json_into(src, fields, issues_buf[:], scratch, pc.item.opts)
		if len(rep.issues) == 0 && !rep.overflowed {
			continue
		}
		fb := parse_json(src, fields, pc.item.opts, pc.item.allocator)
		failed := adopt_report_into_shard(state, i, &fb, pc.item.allocator)
		if failed && .Fail_Fast in pc.item.opts.flags {
			if cancel != nil {
				// Ordering: Relaxed store announces the early stop; see Batch_Job.
				sync.atomic_store_explicit(cancel, true, .Relaxed)
			}
			break
		}
	}
}

// finish_batch_report merges shard state in deterministic shard order and
// releases each shard's dynamic array backing storage.
@(private, require_results)
finish_batch_report :: proc(
	states: []Batch_Shard_State,
	total_items: int,
	used_parallel: bool,
	shards: int,
	allocator: runtime.Allocator,
) -> Batch_Report {
	r := Batch_Report{
		total_items   = total_items,
		used_parallel = used_parallel,
		shards        = shards,
		allocator     = allocator,
	}
	r.owned_issues.allocator = allocator
	r.owned_strings.allocator = allocator
	oom := false
	for i in 0 ..< len(states) {
		s := &states[i]
		r.failed_items += s.failed_items
		for str in s.strings {
			if _, aerr := append(&r.owned_strings, str); aerr != nil {
				delete(str, allocator)
				oom = true
			}
		}
		for bi in s.issues {
			if _, aerr := append(&r.owned_issues, bi); aerr != nil {
				oom = true
			}
		}
		delete(s.issues)
		delete(s.strings)
		s.issues = {}
		s.strings = {}
	}
	r.issues = r.owned_issues[:]
	r.ok = r.failed_items == 0 && !oom
	return r
}

@(private)
batch_report_add_issue :: proc(r: ^Batch_Report, bi: Batch_Issue) {
	if _, aerr := append(&r.owned_issues, bi); aerr != nil {
		r.ok = false
		return
	}
	r.issues = r.owned_issues[:]
}

@(private, require_results)
batch_simple_failure :: proc(
	total_items: int,
	item_index: int,
	code: Code,
	allocator: runtime.Allocator,
) -> Batch_Report {
	r := Batch_Report{
		total_items  = total_items,
		failed_items = 1,
		shards       = 1,
		allocator    = allocator,
	}
	r.owned_issues.allocator = allocator
	r.owned_strings.allocator = allocator
	batch_report_add_issue(&r, Batch_Issue{
		item_index = item_index,
		issue      = Issue{code = code, message = default_message(code)},
	})
	r.ok = false
	return r
}

@(private)
batch_report_add_overflow :: proc(r: ^Batch_Report, out_len: int) {
	batch_report_add_issue(r, Batch_Issue{
		item_index = out_len,
		issue      = Issue{code = .Out_Of_Range, message = default_message(.Out_Of_Range)},
	})
	r.failed_items += 1
	r.ok = false
}

@(private, require_results)
validate_batch_single :: proc(
	ctx: ^Batch_Item_Ctx,
	count: int,
	allocator: runtime.Allocator,
) -> Batch_Report {
	state := Batch_Shard_State{}
	state.issues.allocator = allocator
	state.strings.allocator = allocator
	validate_shard_run(rawptr(ctx), &state, nil, 0, count)
	states := [1]Batch_Shard_State{state}
	return finish_batch_report(states[:], count, false, 1, allocator)
}

@(private, require_results)
validate_batch_parallel :: proc(
	pool: ^Pool,
	ctx: ^Batch_Item_Ctx,
	count, shards: int,
	allocator: runtime.Allocator,
) -> Batch_Report {
	job := Batch_Job{}
	job.run_shard = validate_shard_run
	job.ctx = rawptr(ctx)
	job.work_count = count
	job.shard_count = shards
	job.expected_workers = len(pool.threads)
	// Ordering: Relaxed store initializes cancel before the job is published
	// under pool.state_mutex; that mutex release/acquire orders it to workers.
	sync.atomic_store_explicit(&job.cancel, false, .Relaxed)
	pool_dispatch_job(pool, &job, allocator)
	return finish_batch_report(job.states[:shards], count, true, shards, allocator)
}

// validate_batch validates every item, running single-core below the pool
// thresholds and across pool shards otherwise. Issues are merged in ascending
// item_index order.
@(require_results)
validate_batch :: proc(
	pool: ^Pool,
	items: []$T,
	bind: proc(item: ^T, buf: []Field) -> []Field,
	opts: Options = {},
	allocator := context.allocator,
) -> Batch_Report {
	item_ctx := make_batch_item_ctx(items, bind, opts, allocator)
	count := len(items)
	if pool == nil || pool.worker_count <= 1 || count < pool.min_items {
		return validate_batch_single(&item_ctx, count, allocator)
	}
	shards := batch_shard_count(count, pool.min_shard_items, pool.worker_count)
	if shards <= 1 {
		return validate_batch_single(&item_ctx, count, allocator)
	}
	return validate_batch_parallel(pool, &item_ctx, count, shards, allocator)
}

@(private, require_results)
line_is_blank :: proc(line: []u8) -> bool {
	for b in line {
		if b != ' ' && b != '\t' && b != '\r' && b != '\n' && b != '\v' && b != '\f' {
			return false
		}
	}
	return true
}

@(private, require_results)
scan_ndjson_spans :: proc(
	src: []u8,
	out_len: int,
	allocator: runtime.Allocator,
) -> (spans: [dynamic]Span, total_records: int, ok: bool) {
	spans.allocator = allocator
	pos := 0
	n := len(src)
	for pos < n {
		start := pos
		for pos < n && src[pos] != '\n' {
			pos += 1
		}
		end := pos
		if pos < n {
			pos += 1
		}
		for end > start && src[end - 1] == '\r' {
			end -= 1
		}
		line := src[start:end]
		if line_is_blank(line) {
			continue
		}
		total_records += 1
		if len(spans) < out_len {
			if _, aerr := append(&spans, Span{start = start, end = end}); aerr != nil {
				return spans, total_records, false
			}
		}
	}
	return spans, total_records, true
}

@(private, require_results)
parse_batch_single :: proc(
	ctx: ^Parse_Shard_Ctx,
	work_count, total_records: int,
	allocator: runtime.Allocator,
) -> Batch_Report {
	state := Batch_Shard_State{}
	state.issues.allocator = allocator
	state.strings.allocator = allocator
	parse_shard_run(rawptr(ctx), &state, nil, 0, work_count)
	states := [1]Batch_Shard_State{state}
	return finish_batch_report(states[:], total_records, false, 1, allocator)
}

@(private, require_results)
parse_batch_parallel :: proc(
	pool: ^Pool,
	ctx: ^Parse_Shard_Ctx,
	work_count, shards, total_records: int,
	allocator: runtime.Allocator,
) -> Batch_Report {
	job := Batch_Job{}
	job.run_shard = parse_shard_run
	job.ctx = rawptr(ctx)
	job.work_count = work_count
	job.shard_count = shards
	job.expected_workers = len(pool.threads)
	// Ordering: Relaxed store initializes cancel before publication under
	// pool.state_mutex; that mutex release/acquire orders it to workers.
	sync.atomic_store_explicit(&job.cancel, false, .Relaxed)
	pool_dispatch_job(pool, &job, allocator)
	return finish_batch_report(job.states[:shards], total_records, true, shards, allocator)
}

// parse_ndjson_batch splits src by newline, trims trailing CR, skips blank
// lines, and parses up to len(out) records. Lines beyond len(out) are counted
// in total_items and reported as one .Out_Of_Range issue at item_index len(out).
@(require_results)
parse_ndjson_batch :: proc(
	pool: ^Pool,
	src: []u8,
	out: []$T,
	bind: proc(item: ^T, buf: []Field) -> []Field,
	opts: Options = {},
	allocator := context.allocator,
) -> (parsed_count: int, report: Batch_Report) {
	spans, total_records, ok := scan_ndjson_spans(src, len(out), allocator)
	if !ok {
		delete(spans)
		return 0, batch_simple_failure(total_records, 0, .Out_Of_Memory, allocator)
	}
	defer delete(spans)
	item_ctx := make_batch_item_ctx(out, bind, opts, allocator)
	parse_ctx := Parse_Shard_Ctx{item = item_ctx, src = src, spans = spans[:]}
	work_count := len(spans)
	parsed_count = work_count
	single := pool == nil || pool.worker_count <= 1 ||
		(total_records < pool.min_items && len(src) < pool.min_bytes)
	if single {
		report = parse_batch_single(&parse_ctx, work_count, total_records, allocator)
	} else {
		shards := batch_shard_count(work_count, pool.min_shard_items, pool.worker_count)
		if shards <= 1 {
			report = parse_batch_single(&parse_ctx, work_count, total_records, allocator)
		} else {
			report = parse_batch_parallel(pool, &parse_ctx, work_count, shards, total_records, allocator)
		}
	}
	if total_records > len(out) {
		batch_report_add_overflow(&report, len(out))
	}
	return parsed_count, report
}

@(private, require_results)
scan_json_array_spans :: proc(
	src: []u8,
	out_len: int,
	allocator: runtime.Allocator,
) -> (spans: [dynamic]Span, total_records, fail_index: int, fail_code: Code, ok: bool) {
	spans.allocator = allocator
	c := njson.cursor_init(src)
	if enter_err := njson.cursor_enter_array(&c); enter_err.code != .None {
		return spans, 0, 0, .Syntax, false
	}
	base := uintptr(raw_data(src))
	first := true
	for {
		more, nerr := njson.cursor_next_elem(&c, &first)
		if nerr.code != .None {
			return spans, total_records, total_records, .Syntax, false
		}
		if !more {
			break
		}
		raw, rerr := njson.cursor_read_raw(&c)
		if rerr.code != .None {
			return spans, total_records, total_records, .Syntax, false
		}
		if len(spans) < out_len {
			start := int(uintptr(raw_data(raw)) - base)
			end := start + len(raw)
			if _, aerr := append(&spans, Span{start = start, end = end}); aerr != nil {
				return spans, total_records, total_records, .Out_Of_Memory, false
			}
		}
		total_records += 1
	}
	if terr := njson.cursor_finish_trailing(&c); terr.code != .None {
		return spans, total_records, total_records, .Syntax, false
	}
	return spans, total_records, 0, .None, true
}
// parse_json_array_batch scans one root JSON array into element byte spans
// and parses up to len(out) records. Elements beyond len(out) are counted in
// total_items and reported as one .Out_Of_Range issue at item_index len(out).
@(require_results)
parse_json_array_batch :: proc(
	pool: ^Pool,
	src: []u8,
	out: []$T,
	bind: proc(item: ^T, buf: []Field) -> []Field,
	opts: Options = {},
	allocator := context.allocator,
) -> (parsed_count: int, report: Batch_Report) {
	spans, total_records, fail_index, fail_code, ok := scan_json_array_spans(src, len(out), allocator)
	if !ok {
		delete(spans)
		code := fail_code if fail_code != .None else .Syntax
		return 0, batch_simple_failure(total_records, fail_index, code, allocator)
	}
	defer delete(spans)
	item_ctx := make_batch_item_ctx(out, bind, opts, allocator)
	parse_ctx := Parse_Shard_Ctx{item = item_ctx, src = src, spans = spans[:]}
	work_count := len(spans)
	parsed_count = work_count
	single := pool == nil || pool.worker_count <= 1 ||
		(total_records < pool.min_items && len(src) < pool.min_bytes)
	if single {
		report = parse_batch_single(&parse_ctx, work_count, total_records, allocator)
	} else {
		shards := batch_shard_count(work_count, pool.min_shard_items, pool.worker_count)
		if shards <= 1 {
			report = parse_batch_single(&parse_ctx, work_count, total_records, allocator)
		} else {
			report = parse_batch_parallel(pool, &parse_ctx, work_count, shards, total_records, allocator)
		}
	}
	if total_records > len(out) {
		batch_report_add_overflow(&report, len(out))
	}
	return parsed_count, report
}

// validate_batch_mt is the pool-less convenience entry point. It runs
// single-core with zero OS threads when items are below the default item
// threshold or workers == 1, and otherwise creates and destroys a temporary
// pool around validate_batch.
@(require_results)
validate_batch_mt :: proc(
	items: []$T,
	bind: proc(item: ^T, buf: []Field) -> []Field,
	workers := 0,
	opts: Options = {},
	allocator := context.allocator,
) -> Batch_Report {
	if len(items) < DEFAULT_PARALLEL_MIN_ITEMS || workers == 1 {
		item_ctx := make_batch_item_ctx(items, bind, opts, allocator)
		return validate_batch_single(&item_ctx, len(items), allocator)
	}
	pool: Pool
	if !pool_init(&pool, Pool_Config{workers = workers}, allocator) {
		item_ctx := make_batch_item_ctx(items, bind, opts, allocator)
		return validate_batch_single(&item_ctx, len(items), allocator)
	}
	defer pool_destroy(&pool)
	return validate_batch(&pool, items, bind, opts, allocator)
}
