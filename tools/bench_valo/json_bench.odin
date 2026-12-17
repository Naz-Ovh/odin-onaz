// Single-object JSON parsing, validation and njson baseline rows.
package main

import "core:fmt"
import vmem "core:mem/virtual"
import "core:time"
import njson "onaz:encoding/njson"
import v "onaz:valo"

@(private)
Bench_Address :: struct {
	street: string,
	zip:    string,
}

@(private)
Bench_Order :: struct {
	id:      i64,
	name:    string,
	email:   string,
	qty:     i32,
	price:   f64,
	total:   u64,
	ratio:   f32,
	active:  bool,
	address: Bench_Address,
}

@(private)
ORDER_JSON :: `{"id":42,"name":"ada","email":"ada@example.com","qty":3,"price":19.5,"total":123456789,"ratio":0.75,"active":true,"address":{"street":"1 Main St","zip":"12345"}}`

@(private)
BAD_ORDER_JSON :: `{"id":0,"name":"x","email":"bad","qty":-1,"price":-1,"total":1,"ratio":1,"active":false,"address":{"street":"","zip":"123"}}`

@(private)
bench_parse_json_into :: proc(order: ^Bench_Order, fields: []v.Field, src: []u8, iters: int) {
	issues: [8]v.Issue
	scratch: [512]u8
	acc: u64
	t0 := time.tick_now()
	for _ in 0 ..< iters {
		r := v.parse_json_into(src, fields, issues[:], scratch[:])
		acc += u64(order.id) + (1 if r.ok else 0)
	}
	elapsed := time.tick_since(t0)
	blackhole(acc)
	report_row("parse_json_into (0-alloc)", iters, len(src), elapsed)
}

@(private)
bench_parse_json_alloc :: proc(order: ^Bench_Order, fields: []v.Field, src: []u8, iters: int) {
	acc: u64
	t0 := time.tick_now()
	for _ in 0 ..< iters {
		r := v.parse_json(src, fields)
		acc += u64(order.id) + (1 if r.ok else 0)
		v.report_destroy(&r)
	}
	elapsed := time.tick_since(t0)
	blackhole(acc)
	report_row("parse_json (allocator path)", iters, len(src), elapsed)
}

@(private)
bench_validate_json :: proc(
	label: string,
	rules: []v.Rule,
	src: []u8,
	opts: v.Options,
	iters: int,
) {
	issues: [8]v.Issue
	scratch: [512]u8
	acc: u64
	t0 := time.tick_now()
	for _ in 0 ..< iters {
		r := v.validate_json_into(src, rules, issues[:], scratch[:], opts)
		acc += u64(len(r.issues)) + (1 if r.ok else 0)
	}
	elapsed := time.tick_since(t0)
	blackhole(acc)
	report_row(label, iters, len(src), elapsed)
}

@(private)
bench_njson_unmarshal :: proc(src: []u8, iters: int) {
	arena: vmem.Arena
	_ = vmem.arena_init_growing(&arena, 4 * 1024 * 1024)
	defer vmem.arena_destroy(&arena)
	alloc := vmem.arena_allocator(&arena)
	acc: u64
	t0 := time.tick_now()
	for _ in 0 ..< iters {
		dst := Bench_Order{}
		uerr := njson.unmarshal(src, &dst, njson.UNMARSHAL_DEFAULT, alloc)
		acc += u64(dst.id) + (1 if uerr.kind == .None else 0)
		vmem.arena_free_all(&arena)
	}
	elapsed := time.tick_since(t0)
	blackhole(acc)
	report_row("njson.unmarshal (arena baseline)", iters, len(src), elapsed)
}

run_json_bench :: proc(iters: int) {
	order: Bench_Order
	addr_fields := [2]v.Field{
		v.field("street", &order.address.street, .Required, .Non_Empty),
		v.field("zip", &order.address.zip, .Required, .Digits, v.exact_len(5)),
	}
	order_fields := [9]v.Field{
		v.field("id", &order.id, .Required, .Positive),
		v.field("name", &order.name, .Required, .Trim, v.min(2), v.max(64)),
		v.field("email", &order.email, .Required, .Email),
		v.field("qty", &order.qty, .Required, v.min(1), v.max(1000)),
		v.field("price", &order.price, .Required, .Finite, .Non_Negative),
		v.field("total", &order.total, .Required),
		v.field("ratio", &order.ratio, .Required, .Finite),
		v.field("active", &order.active, .Required),
		v.object("address", addr_fields[:], .Required),
	}
	addr_rules := [2]v.Rule{
		v.str("street", .Required, .Non_Empty),
		v.str("zip", .Required, .Digits, v.exact_len(5)),
	}
	order_rules := [9]v.Rule{
		v.i64_rule("id", .Required, .Positive),
		v.str("name", .Required, .Trim, v.min(2), v.max(64)),
		v.str("email", .Required, .Email),
		v.i32_rule("qty", .Required, v.min(1), v.max(1000)),
		v.f64_rule("price", .Required, .Finite, .Non_Negative),
		v.u64_rule("total", .Required),
		v.f32_rule("ratio", .Required, .Finite),
		v.bool_rule("active", .Required),
		v.object("address", addr_rules[:], .Required),
	}
	good_text := ORDER_JSON
	bad_text := BAD_ORDER_JSON
	src := transmute([]u8)good_text
	bad_src := transmute([]u8)bad_text
	r_into := v.parse_json_into(src, order_fields[:], nil, nil)
	assert(r_into.ok, "parse_json_into warmup failed")
	r_alloc := v.parse_json(src, order_fields[:])
	assert(r_alloc.ok, "parse_json warmup failed")
	v.report_destroy(&r_alloc)
	r_val := v.validate_json_into(src, order_rules[:], nil, nil)
	assert(r_val.ok, "validate_json_into warmup failed")
	fmt.printfln("=== Single-object JSON (%d iters, %d B payload) ===", iters, len(src))
	bench_parse_json_into(&order, order_fields[:], src, iters)
	bench_parse_json_alloc(&order, order_fields[:], src, iters)
	bench_validate_json("validate_json_into (0-alloc)", order_rules[:], src, {}, iters)
	bench_validate_json("validate_json_into (Collect_All bad)", order_rules[:], bad_src, {}, iters)
	bench_validate_json(
		"validate_json_into (.Fail_Fast bad)",
		order_rules[:],
		bad_src,
		v.Options{flags = {.Fail_Fast}},
		iters,
	)
	bench_njson_unmarshal(src, iters)
}
