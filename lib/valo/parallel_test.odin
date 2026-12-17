#+build !js
#+build !freestanding
// Tests for parallel batch validation and JSON batch parsing.
package valo

import "core:strings"
import "core:testing"

@(private)
P6_Item :: struct {
	id:   i64,
	name: string,
	qty:  i32,
}

@(private)
p6_bind :: proc(item: ^P6_Item, buf: []Field) -> []Field {
	buf[0] = field("id", &item.id, .Required, .Positive)
	buf[1] = field("name", &item.name, .Required, .Non_Empty)
	buf[2] = field("qty", &item.qty, .Required, min_i(0))
	return buf[:3]
}

@(private)
p6_expect_same_issues :: proc(t: ^testing.T, a, b: Batch_Report, label: string) {
	testing.expectf(t, a.ok == b.ok, "%s: ok differs", label)
	testing.expectf(t, a.total_items == b.total_items, "%s: total_items differs", label)
	testing.expectf(t, a.failed_items == b.failed_items, "%s: failed_items differs", label)
	testing.expectf(t, len(a.issues) == len(b.issues), "%s: issue count %d vs %d", label, len(a.issues), len(b.issues))
	n := len(a.issues) if len(a.issues) < len(b.issues) else len(b.issues)
	for i in 0 ..< n {
		ia := a.issues[i]
		ib := b.issues[i]
		testing.expectf(t, ia.item_index == ib.item_index, "%s: issue %d index", label, i)
		testing.expectf(t, ia.issue.code == ib.issue.code, "%s: issue %d code", label, i)
		testing.expectf(t, ia.issue.path == ib.issue.path, "%s: issue %d path", label, i)
		testing.expectf(t, ia.issue.message == ib.issue.message, "%s: issue %d message", label, i)
	}
}

@(private)
p6_append_item_json :: proc(b: ^strings.Builder, id, qty: int, escaped: bool) {
	strings.write_string(b, `{"id":`)
	strings.write_int(b, id)
	strings.write_string(b, `,"name":`)
	if escaped {
		strings.write_string(b, `"a\nb"`)
	} else {
		strings.write_string(b, `"ok"`)
	}
	strings.write_string(b, `,"qty":`)
	strings.write_int(b, qty)
	strings.write_string(b, `}`)
}

@(test)
test_validate_batch_small_stays_single_core :: proc(t: ^testing.T) {
	pool: Pool
	ok := pool_init(&pool, Pool_Config{workers = 4, min_items = 64, min_shard_items = 8})
	testing.expect(t, ok)
	defer pool_destroy(&pool)
	items: [20]P6_Item
	for i in 0 ..< len(items) {
		items[i] = P6_Item{id = i64(i + 1), name = "ok", qty = 1}
	}
	r := validate_batch(&pool, items[:], p6_bind)
	defer batch_report_destroy(&r)
	testing.expect(t, r.ok && !r.used_parallel && r.shards == 1)
	testing.expect(t, r.total_items == 20 && r.failed_items == 0 && len(r.issues) == 0)
}

@(test)
test_validate_batch_parallel_matches_single_deterministically :: proc(t: ^testing.T) {
	items: [2000]P6_Item
	for i in 0 ..< len(items) {
		items[i] = P6_Item{id = i64(i + 1), name = "ok", qty = 1}
		if i % 7 == 0 {
			items[i].qty = -1
		}
		if i % 97 == 0 {
			items[i].id = 0
		}
		if i % 131 == 0 {
			items[i].name = ""
		}
	}
	pool: Pool
	ok := pool_init(&pool, Pool_Config{workers = 4, min_items = 64, min_shard_items = 64})
	testing.expect(t, ok)
	defer pool_destroy(&pool)

	single := validate_batch(nil, items[:], p6_bind)
	defer batch_report_destroy(&single)
	par := validate_batch(&pool, items[:], p6_bind)
	defer batch_report_destroy(&par)
	testing.expect(t, single.ok == false && par.ok == false)
	testing.expect(t, single.used_parallel == false && single.shards == 1)
	testing.expect(t, par.used_parallel && par.shards > 1)
	testing.expect(t, single.total_items == 2000 && par.total_items == 2000)
	testing.expect(t, len(par.issues) > 0)
	p6_expect_same_issues(t, single, par, "validate")
	for i in 1 ..< len(par.issues) {
		testing.expect(t, par.issues[i - 1].item_index <= par.issues[i].item_index)
	}
}

@(test)
test_validate_batch_fail_fast_single_and_parallel :: proc(t: ^testing.T) {
	items: [2048]P6_Item
	for i in 0 ..< len(items) {
		items[i] = P6_Item{id = 1, name = "ok", qty = -1}
	}
	opts := Options{flags = {.Fail_Fast}}
	single := validate_batch(nil, items[:], p6_bind, opts)
	defer batch_report_destroy(&single)
	testing.expect(t, !single.ok && len(single.issues) == 1 && single.issues[0].item_index == 0)
	testing.expect(t, single.failed_items == 1 && single.total_items == 2048)

	pool: Pool
	ok := pool_init(&pool, Pool_Config{workers = 4, min_items = 64, min_shard_items = 64})
	testing.expect(t, ok)
	defer pool_destroy(&pool)
	par := validate_batch(&pool, items[:], p6_bind, opts)
	defer batch_report_destroy(&par)
	testing.expect(t, !par.ok && par.used_parallel && par.shards > 1)
	testing.expect(t, len(par.issues) >= 1 && len(par.issues) <= par.shards)
	testing.expect(t, par.total_items == 2048)
}

@(test)
test_parse_ndjson_batch_records_blank_and_overflow :: proc(t: ^testing.T) {
	src := "{\"id\":1,\"name\":\"a\",\"qty\":1}\r\n\n   \n" +
		"{\"id\":2,\"name\":\"\",\"qty\":-1}\r\n" +
		"{\"id\":3,\"name\":\"c\",\"qty\":3}\n" +
		"{\"id\":4,\"name\":\"d\",\"qty\":4}\n"
	out: [4]P6_Item
	parsed, r := parse_ndjson_batch(nil, transmute([]u8)src, out[:], p6_bind)
	defer batch_report_destroy(&r)
	testing.expect(t, parsed == 4 && r.total_items == 4)
	testing.expect(t, !r.ok && !r.used_parallel && r.shards == 1)
	testing.expect(t, r.failed_items == 1 && len(r.issues) == 2)
	testing.expect(t, r.issues[0].item_index == 1 && r.issues[1].item_index == 1)
	testing.expect(t, out[0].id == 1 && out[2].name == "c" && out[3].qty == 4)

	out2: [2]P6_Item
	parsed2, r2 := parse_ndjson_batch(nil, transmute([]u8)src, out2[:], p6_bind)
	defer batch_report_destroy(&r2)
	testing.expect(t, parsed2 == 2 && r2.total_items == 4 && !r2.ok)
	found_overflow := false
	for bi in r2.issues {
		if bi.issue.code == .Out_Of_Range && bi.item_index == 2 {
			found_overflow = true
		}
	}
	testing.expect(t, found_overflow)
}

@(test)
test_parse_ndjson_batch_parallel_deterministic :: proc(t: ^testing.T) {
	b: strings.Builder
	strings.builder_init(&b, context.allocator)
	defer strings.builder_destroy(&b)
	for i in 0 ..< 600 {
		if i % 50 == 0 {
			strings.write_string(&b, "\n")
		}
		qty := 1
		if i % 37 == 0 {
			qty = -1
		}
		p6_append_item_json(&b, i + 1, qty, i == 5)
		strings.write_string(&b, "\r\n")
	}
	src := transmute([]u8)strings.to_string(b)
	pool: Pool
	ok := pool_init(&pool, Pool_Config{workers = 4, min_items = 64, min_shard_items = 32})
	testing.expect(t, ok)
	defer pool_destroy(&pool)

	single_out: [600]P6_Item
	par_out: [600]P6_Item
	pc1, r1 := parse_ndjson_batch(nil, src, single_out[:], p6_bind)
	defer batch_report_destroy(&r1)
	pc2, r2 := parse_ndjson_batch(&pool, src, par_out[:], p6_bind)
	defer batch_report_destroy(&r2)
	testing.expect(t, pc1 == 600 && pc2 == 600)
	testing.expect(t, r2.used_parallel && r2.shards > 1)
	p6_expect_same_issues(t, r1, r2, "ndjson")
	testing.expect(t, single_out[5].name == "a\nb" && par_out[5].name == "a\nb")
	testing.expect(t, single_out[599].id == 600 && par_out[599].id == 600)
}

@(test)
test_parse_json_array_batch_valid_invalid_malformed_overflow :: proc(t: ^testing.T) {
	src := `[{"id":1,"name":"a","qty":1},{"id":2,"name":"","qty":-1},{"id":3,"name":"c","qty":3}]`
	out: [3]P6_Item
	parsed, r := parse_json_array_batch(nil, transmute([]u8)src, out[:], p6_bind)
	defer batch_report_destroy(&r)
	testing.expect(t, parsed == 3 && r.total_items == 3 && r.failed_items == 1)
	testing.expect(t, !r.ok && len(r.issues) == 2 && r.issues[0].item_index == 1)
	testing.expect(t, out[0].id == 1 && out[2].qty == 3)

	out2: [2]P6_Item
	parsed2, r2 := parse_json_array_batch(nil, transmute([]u8)src, out2[:], p6_bind)
	defer batch_report_destroy(&r2)
	testing.expect(t, parsed2 == 2 && r2.total_items == 3 && !r2.ok)
	testing.expect(t, r2.failed_items == 2)
	found_overflow := false
	for bi in r2.issues {
		if bi.issue.code == .Out_Of_Range && bi.item_index == 2 {
			found_overflow = true
		}
	}
	testing.expect(t, found_overflow)

	bad := `[{"id":1,"name":"a","qty":1},]`
	bad_out: [2]P6_Item
	parsed3, r3 := parse_json_array_batch(nil, transmute([]u8)bad, bad_out[:], p6_bind)
	defer batch_report_destroy(&r3)
	testing.expect(t, parsed3 == 0 && !r3.ok && len(r3.issues) >= 1)
	testing.expect(t, r3.issues[0].issue.code == .Syntax)

	empty := `[]`
	empty_out: [1]P6_Item
	parsed4, r4 := parse_json_array_batch(nil, transmute([]u8)empty, empty_out[:], p6_bind)
	defer batch_report_destroy(&r4)
	testing.expect(t, parsed4 == 0 && r4.ok && r4.total_items == 0)
}

@(test)
test_parse_json_array_batch_parallel_deterministic :: proc(t: ^testing.T) {
	b: strings.Builder
	strings.builder_init(&b, context.allocator)
	defer strings.builder_destroy(&b)
	strings.write_string(&b, "[")
	for i in 0 ..< 512 {
		if i > 0 {
			strings.write_string(&b, ",")
		}
		qty := 1
		if i % 41 == 0 {
			qty = -1
		}
		p6_append_item_json(&b, i + 1, qty, i == 7)
	}
	strings.write_string(&b, "]")
	src := transmute([]u8)strings.to_string(b)
	pool: Pool
	ok := pool_init(&pool, Pool_Config{workers = 4, min_items = 64, min_shard_items = 32})
	testing.expect(t, ok)
	defer pool_destroy(&pool)

	single_out: [512]P6_Item
	par_out: [512]P6_Item
	pc1, r1 := parse_json_array_batch(nil, src, single_out[:], p6_bind)
	defer batch_report_destroy(&r1)
	pc2, r2 := parse_json_array_batch(&pool, src, par_out[:], p6_bind)
	defer batch_report_destroy(&r2)
	testing.expect(t, pc1 == 512 && pc2 == 512)
	testing.expect(t, r2.used_parallel && r2.shards > 1)
	p6_expect_same_issues(t, r1, r2, "json-array")
	testing.expect(t, single_out[7].name == "a\nb" && par_out[7].name == "a\nb")
	testing.expect(t, single_out[511].id == 512 && par_out[511].id == 512)
}

@(test)
test_validate_batch_mt_threshold_and_pool_reuse :: proc(t: ^testing.T) {
	small: [100]P6_Item
	for i in 0 ..< len(small) {
		small[i] = P6_Item{id = i64(i + 1), name = "ok", qty = 0}
	}
	rs := validate_batch_mt(small[:], p6_bind, 4)
	defer batch_report_destroy(&rs)
	testing.expect(t, !rs.used_parallel && rs.shards == 1 && rs.ok)

	large: [2000]P6_Item
	for i in 0 ..< len(large) {
		large[i] = P6_Item{id = i64(i + 1), name = "ok", qty = 0}
		if i % 29 == 0 {
			large[i].qty = -1
		}
	}
	rl := validate_batch_mt(large[:], p6_bind, 4)
	defer batch_report_destroy(&rl)
	testing.expect(t, rl.used_parallel && rl.shards > 1 && !rl.ok)

	pool: Pool
	ok := pool_init(&pool, Pool_Config{workers = 4, min_items = 64, min_shard_items = 32})
	testing.expect(t, ok)
	defer pool_destroy(&pool)
	for round in 0 ..< 3 {
		items: [256]P6_Item
		for i in 0 ..< len(items) {
			items[i] = P6_Item{id = i64(i + 1), name = "ok", qty = i32(round)}
			if (i + round) % 53 == 0 {
				items[i].name = ""
			}
		}
		r := validate_batch(&pool, items[:], p6_bind)
		testing.expect(t, r.used_parallel && r.shards > 1)
		batch_report_destroy(&r)
		src := `[{"id":1,"name":"ok","qty":1},{"id":2,"name":"","qty":-1}]`
		out: [2]P6_Item
		parsed, pr := parse_json_array_batch(&pool, transmute([]u8)src, out[:], p6_bind)
		testing.expect(t, parsed == 2 && !pr.ok)
		batch_report_destroy(&pr)
	}
}

@(test)
test_pool_destroy_zero_init_safe :: proc(t: ^testing.T) {
	p: Pool
	pool_destroy(&p)
	pool_destroy(nil)
	testing.expect(t, p.worker_count == 0)
}
