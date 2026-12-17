// In-memory zero-alloc validation/KV rows and multicore batch scaling sweep.
package main

import "core:fmt"
import "core:strings"
import "core:time"
import v "onaz:valo"

@(private)
Bench_Kv :: struct {
	name:   string,
	email:  string,
	age:    i32,
	port:   u16,
	ratio:  f64,
	active: bool,
}

@(private)
bench_validate_into :: proc(iters: int) {
	item := Bench_Kv{
		name   = "ada",
		email  = "ada@example.com",
		age    = 30,
		port   = 443,
		ratio  = 2.5,
		active = true,
	}
	fields := [6]v.Field{
		v.field("name", &item.name, .Required, .Trim, v.min(2), v.max(64)),
		v.field("email", &item.email, .Required, .Email),
		v.field("age", &item.age, .Required, v.range(0, 120)),
		v.field("port", &item.port, .Required, .Positive),
		v.field("ratio", &item.ratio, .Required, .Finite, .Non_Negative),
		v.field("active", &item.active, .Required),
	}
	issues: [8]v.Issue
	scratch: [256]u8
	acc: u64
	t0 := time.tick_now()
	for i in 0 ..< iters {
		item.age = i32(i & 63)
		r := v.validate_into(fields[:], issues[:], scratch[:])
		acc += u64(item.age) + (1 if r.ok else 0)
	}
	elapsed := time.tick_since(t0)
	blackhole(acc)
	report_row("validate_into (0-alloc)", iters, 6 * 8, elapsed)
}

@(private)
bench_parse_kv_into :: proc(iters: int) {
	target: Bench_Kv
	fields := [6]v.Field{
		v.field("name", &target.name, .Required, .Trim, .Lower, v.min(2), v.max(64)),
		v.field("email", &target.email, .Required, .Email),
		v.field("age", &target.age, .Required, v.range(0, 120)),
		v.field("port", &target.port, .Required, .Positive),
		v.field("ratio", &target.ratio, .Required, .Finite, .Non_Negative),
		v.field("active", &target.active, .Required),
	}
	pairs := [6]v.Pair{
		{"name", "  Ada  "},
		{"email", "ada@example.com"},
		{"age", "30"},
		{"port", "443"},
		{"ratio", "2.5"},
		{"active", "true"},
	}
	issues: [8]v.Issue
	scratch: [256]u8
	acc: u64
	t0 := time.tick_now()
	for _ in 0 ..< iters {
		r := v.parse_kv_into(pairs[:], fields[:], issues[:], scratch[:])
		acc += u64(len(target.name)) + (1 if r.ok else 0)
	}
	elapsed := time.tick_since(t0)
	blackhole(acc)
	report_row("parse_kv_into (0-alloc)", iters, 6 * 12, elapsed)
}

run_memory_bench :: proc(iters: int) {
	fmt.printfln("=== In-memory zero-alloc validation and KV (%d iters) ===", iters)
	bench_validate_into(iters)
	bench_parse_kv_into(iters)
}

@(private)
Bench_Batch_Item :: struct {
	id:   i64,
	name: string,
	qty:  i32,
}

@(private)
bench_bind_item :: proc(item: ^Bench_Batch_Item, buf: []v.Field) -> []v.Field {
	buf[0] = v.field("id", &item.id, .Required, .Positive)
	buf[1] = v.field("name", &item.name, .Required, .Non_Empty)
	buf[2] = v.field("qty", &item.qty, .Required, v.min(1))
	return buf[:3]
}

@(private)
build_batch_sources :: proc(count: int) -> (ndjson, json_array: []u8) {
	nb: strings.Builder
	jb: strings.Builder
	strings.builder_init_len_cap(&nb, 0, count * 34, context.allocator)
	strings.builder_init_len_cap(&jb, 0, count * 35 + 2, context.allocator)
	strings.write_byte(&jb, '[')
	for i in 0 ..< count {
		strings.write_string(&nb, `{"id":`)
		strings.write_int(&nb, i + 1)
		strings.write_string(&nb, `,"name":"ok","qty":1}`)
		strings.write_byte(&nb, '\n')
		if i > 0 {
			strings.write_byte(&jb, ',')
		}
		strings.write_string(&jb, `{"id":`)
		strings.write_int(&jb, i + 1)
		strings.write_string(&jb, `,"name":"ok","qty":1}`)
	}
	strings.write_byte(&jb, ']')
	return transmute([]u8)strings.to_string(nb), transmute([]u8)strings.to_string(jb)
}

@(private)
SWEEP_SIZES :: [8]int{64, 128, 256, 512, 1024, 4096, 16384, 65536}

@(private)
sweep_validate :: proc(pool: ^v.Pool, items: []Bench_Batch_Item) -> int {
	fmt.printfln("\n-- validate_batch --")
	fmt.printfln("%8s %12s %12s %9s %8s", "items", "1-core ns/it", "pool ns/it", "speedup", "shards")
	crossover := 0
	for size in SWEEP_SIZES {
		reps := max(4, 131072 / size)
		warm := v.validate_batch(pool, items[:size], bench_bind_item)
		v.batch_report_destroy(&warm)
		acc_s: u64
		t0 := time.tick_now()
		for _ in 0 ..< reps {
			r := v.validate_batch(nil, items[:size], bench_bind_item)
			acc_s += u64(r.total_items)
			v.batch_report_destroy(&r)
		}
		ed_s := time.tick_since(t0)
		acc_p: u64
		shards := 0
		used := false
		t1 := time.tick_now()
		for _ in 0 ..< reps {
			r := v.validate_batch(pool, items[:size], bench_bind_item)
			acc_p += u64(r.total_items)
			shards = r.shards
			used = r.used_parallel
			v.batch_report_destroy(&r)
		}
		ed_p := time.tick_since(t1)
		blackhole(acc_s + acc_p)
		single := ns_per_item(ed_s, reps * size)
		par := ns_per_item(ed_p, reps * size)
		if crossover == 0 && used && par < single {
			crossover = size
		}
		fmt.printfln("%8d %12.1f %12.1f %8.2fx %8d", size, single, par, single / par, shards)
	}
	fmt.printfln("validate_batch crossover: %d items", crossover)
	return crossover
}

@(private)
sweep_ndjson :: proc(pool: ^v.Pool, sources: [8][]u8, out: []Bench_Batch_Item) -> int {
	fmt.printfln("\n-- parse_ndjson_batch --")
	fmt.printfln("%8s %12s %12s %9s %8s", "items", "1-core ns/it", "pool ns/it", "speedup", "shards")
	crossover := 0
	for size, si in SWEEP_SIZES {
		src := sources[si]
		reps := max(4, 131072 / size)
		warm, wr := v.parse_ndjson_batch(pool, src, out[:size], bench_bind_item)
		assert(warm == size && wr.ok)
		v.batch_report_destroy(&wr)
		acc_s: u64
		t0 := time.tick_now()
		for _ in 0 ..< reps {
			n, r := v.parse_ndjson_batch(nil, src, out[:size], bench_bind_item)
			acc_s += u64(n)
			v.batch_report_destroy(&r)
		}
		ed_s := time.tick_since(t0)
		acc_p: u64
		shards := 0
		used := false
		t1 := time.tick_now()
		for _ in 0 ..< reps {
			n, r := v.parse_ndjson_batch(pool, src, out[:size], bench_bind_item)
			acc_p += u64(n)
			shards = r.shards
			used = r.used_parallel
			v.batch_report_destroy(&r)
		}
		ed_p := time.tick_since(t1)
		blackhole(acc_s + acc_p)
		single := ns_per_item(ed_s, reps * size)
		par := ns_per_item(ed_p, reps * size)
		if crossover == 0 && used && par < single {
			crossover = size
		}
		fmt.printfln("%8d %12.1f %12.1f %8.2fx %8d", size, single, par, single / par, shards)
	}
	fmt.printfln("parse_ndjson_batch crossover: %d items", crossover)
	return crossover
}

@(private)
sweep_json_array :: proc(pool: ^v.Pool, sources: [8][]u8, out: []Bench_Batch_Item) -> int {
	fmt.printfln("\n-- parse_json_array_batch --")
	fmt.printfln("%8s %12s %12s %9s %8s", "items", "1-core ns/it", "pool ns/it", "speedup", "shards")
	crossover := 0
	for size, si in SWEEP_SIZES {
		src := sources[si]
		reps := max(4, 131072 / size)
		warm, wr := v.parse_json_array_batch(pool, src, out[:size], bench_bind_item)
		assert(warm == size && wr.ok)
		v.batch_report_destroy(&wr)
		acc_s: u64
		t0 := time.tick_now()
		for _ in 0 ..< reps {
			n, r := v.parse_json_array_batch(nil, src, out[:size], bench_bind_item)
			acc_s += u64(n)
			v.batch_report_destroy(&r)
		}
		ed_s := time.tick_since(t0)
		acc_p: u64
		shards := 0
		used := false
		t1 := time.tick_now()
		for _ in 0 ..< reps {
			n, r := v.parse_json_array_batch(pool, src, out[:size], bench_bind_item)
			acc_p += u64(n)
			shards = r.shards
			used = r.used_parallel
			v.batch_report_destroy(&r)
		}
		ed_p := time.tick_since(t1)
		blackhole(acc_s + acc_p)
		single := ns_per_item(ed_s, reps * size)
		par := ns_per_item(ed_p, reps * size)
		if crossover == 0 && used && par < single {
			crossover = size
		}
		fmt.printfln("%8d %12.1f %12.1f %8.2fx %8d", size, single, par, single / par, shards)
	}
	fmt.printfln("parse_json_array_batch crossover: %d items", crossover)
	return crossover
}

run_multicore_bench :: proc() {
	max_items := SWEEP_SIZES[len(SWEEP_SIZES) - 1]
	items := make([]Bench_Batch_Item, max_items)
	for i in 0 ..< max_items {
		items[i] = Bench_Batch_Item{id = i64(i + 1), name = "ok", qty = 1}
	}
	ndjson_sources: [8][]u8
	json_sources: [8][]u8
	for size, si in SWEEP_SIZES {
		ndjson_sources[si], json_sources[si] = build_batch_sources(size)
	}
	pool: v.Pool
	ok := v.pool_init(&pool, v.Pool_Config{})
	assert(ok, "pool_init failed")
	defer v.pool_destroy(&pool)
	fmt.printfln(
		"\n=== Multicore scaling (workers=%d, min_items=%d, min_bytes=%d, min_shard_items=%d) ===",
		pool.worker_count,
		v.DEFAULT_PARALLEL_MIN_ITEMS,
		v.DEFAULT_PARALLEL_MIN_BYTES,
		v.DEFAULT_MIN_SHARD_ITEMS,
	)
	_ = sweep_validate(&pool, items)
	_ = sweep_ndjson(&pool, ndjson_sources, items)
	_ = sweep_json_array(&pool, json_sources, items)
}
