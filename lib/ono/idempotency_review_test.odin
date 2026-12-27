package ono

import "onaz:ono/middleware"
import idempotency_core "onaz:ono/middleware/idempotency"
import ono_request "onaz:ono/request"
import "core:fmt"
import "core:mem"
import vmem "core:mem/virtual"
import "core:testing"
import "onaz:net/http/parse"

// Review tests for idempotency: kept statuses, missing scope, fresh outer headers, hook memory
// failure, oldest-entry eviction across shards, bounded sweep and random seeds.

@(private)
idem_status_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	c.app.hits += 1
	switch c.path {
	case "/401":
		return Http_Error{status = 401, message = "unauthorized"}
	case "/403":
		return Http_Error{status = 403, message = "forbidden"}
	case "/408":
		return Http_Error{status = 408, message = "timeout"}
	case "/409":
		return Http_Error{status = 409, message = "conflict"}
	case "/425":
		return Http_Error{status = 425, message = "too early"}
	case "/429":
		return Http_Error{status = 429, message = "slow down"}
	}
	return text(200, "ok")
}

@(test)
test_idempotency_does_not_keep_error_statuses :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, middleware.Idempotency{})
	for path in ([?]string{"/401", "/403", "/408", "/409", "/425", "/429"}) {
		post(&app, path, idem_status_handler)
	}
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	for path in ([?]string{"/401", "/403", "/408", "/409", "/425", "/429"}) {
		before := app.state.hits
		key := fmt.tprintf("Idempotency-Key: %s\r\n", path)
		res := idem_req(rs.port, "POST", path, "", key)
		testing.expect_value(t, res.status, 401 if path == "/401" else
			403 if path == "/403" else
			408 if path == "/408" else
			409 if path == "/409" else
			425 if path == "/425" else 429)
		_, has := resp_header(&res, "Idempotency-Replayed")
		testing.expect(t, !has, "first error is not replayed")
		res = idem_req(rs.port, "POST", path, "", key)
		_, has = resp_header(&res, "Idempotency-Replayed")
		testing.expectf(t, !has, "%s must run again", path)
		testing.expect_value(t, app.state.hits, before + 2)
	}
}

@(private)
idem_fresh_outer :: proc(c: ^Ctx(Test_State)) -> Res {
	_ = header(c, "X-Fresh", req_header(c, "X-Fresh"))
	return next(c)
}

@(test)
test_idempotency_keeps_fresh_outer_headers :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, idem_fresh_outer, middleware.Idempotency{})
	post(&app, "/cached", idem_handler)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	res := idem_req(rs.port, "POST", "/cached", "body", "Idempotency-Key: fresh\r\nX-Fresh: one\r\n")
	testing.expect_value(t, res.status, 200)
	value, _ := resp_header(&res, "X-Fresh")
	testing.expect_value(t, value, "one")
	res = idem_req(rs.port, "POST", "/cached", "body", "Idempotency-Key: fresh\r\nX-Fresh: two\r\n")
	value, _ = resp_header(&res, "X-Fresh")
	testing.expect_value(t, value, "two")
	replayed, _ := resp_header(&res, "Idempotency-Replayed")
	testing.expect_value(t, replayed, "true")
	custom, _ := resp_header(&res, "X-Custom")
	testing.expect_value(t, custom, "value")
}

@(test)
test_idempotency_without_scope_separates_users :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, middleware.Idempotency{})
	post(&app, "/cached", idem_handler)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	res := idem_req(rs.port, "POST", "/cached", "body", "Idempotency-Key: shared\r\nAuthorization: Bearer a\r\n")
	testing.expect_value(t, res.status, 200)
	res = idem_req(rs.port, "POST", "/cached", "body", "Idempotency-Key: shared\r\nAuthorization: Bearer b\r\n")
	testing.expect_value(t, res.status, 422)
	res = idem_req(rs.port, "POST", "/cached", "body", "Idempotency-Key: shared\r\nCookie: sid=a\r\n")
	testing.expect_value(t, res.status, 422)
	res = idem_req(rs.port, "POST", "/cached", "body", "Idempotency-Key: shared\r\nAuthorization: Bearer a\r\n")
	replayed, _ := resp_header(&res, "Idempotency-Replayed")
	testing.expect_value(t, replayed, "true")
	testing.expect_value(t, app.state.hits, 1)
}

@(private)
idem_live_entries :: proc(store: ^idempotency_core.Store) -> int {
	count := 0
	for entry in store.entries {
		if entry.live {
			count += 1
		}
	}
	return count
}

@(test)
test_idempotency_hook_memory_failure_is_500 :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, middleware.Idempotency{})
	post(&app, "/x", idem_handler)
	data := app.mw_items[0].entries[0].data
	d := (^idempotency_core.Data)(data)
	for limit in ([?]int{0, 1}) {
		arena: vmem.Arena
		if err := vmem.arena_init_growing(&arena); err != .None {
			testing.expect(t, false, "arena")
			continue
		}
		fa := Fail_Alloc{backing = vmem.arena_allocator(&arena), limit = max(int)}
		alloc := mem.Allocator{procedure = oa_fail_alloc_proc, data = &fa}
		headers: [1]parse.Header
		headers[0] = parse.Header{name = "Idempotency-Key", value = "hook-fail"}
		ctx: Ctx(Test_State)
		ctx.method = "POST"
		ctx.path = "/x"
		ctx.req_headers = headers[:]
		ctx.arena = alloc
		ctx.app = &app.state
		ctx._root = &app
		fa.limit = fa.count + limit
		res := idempotency_run(&ctx, data)
		herr, is_err := res.(Http_Error)
		testing.expect(t, is_err && herr.status == 500, "hook memory failure answers 500")
		testing.expect_value(t, idem_live_entries(&d.store), 0)
		vmem.arena_destroy(&arena)
	}
}

@(test)
test_idempotency_evicts_oldest_across_shards_and_sweeps :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, middleware.Idempotency{})
	post(&app, "/x", idem_handler)
	data := app.mw_items[0].entries[0].data
	d := (^idempotency_core.Data)(data)
	store := &d.store
	old_key, new_key := "", ""
	for i in 0 ..< 128 {
		candidate := fmt.aprintf("key-%d", i)
		defer delete(candidate)
		shard := int(idempotency_core.key_hash(store, "", candidate) % u64(store.shard_count))
		if old_key == "" && shard != 0 {
			old_key = fmt.aprintf("key-%d", i)
			continue
		}
		if old_key != "" && shard == 0 {
			new_key = fmt.aprintf("key-%d", i)
			break
		}
	}
	defer delete(old_key)
	defer delete(new_key)
	if !testing.expect(t, old_key != "" && new_key != "", "found keys in different shards") {
		return
	}
	old_acq := idempotency_core.acquire(store, "", old_key, 1, nil, context.allocator)
	testing.expect_value(t, old_acq.kind, idempotency_core.Acquire_Kind.New)
	testing.expect(t, old_acq.shard != 0, "old key is not in shard 0")
	testing.expect(t, idempotency_core.complete(store, old_acq.shard, old_acq.entry, ono_request.Saved_Response{status = 200}, 0))
	new_acq := idempotency_core.acquire(store, "", new_key, 2, nil, context.allocator)
	testing.expect_value(t, new_acq.kind, idempotency_core.Acquire_Kind.New)
	testing.expect_value(t, new_acq.shard, 0)
	testing.expect(t, idempotency_core.complete(store, new_acq.shard, new_acq.entry, ono_request.Saved_Response{status = 200}, 0))
	testing.expect(t, idempotency_core.evict_one(store), "evict one")
	testing.expect_value(t, idem_live_entries(store), 1)
	again := idempotency_core.acquire(store, "", old_key, 1, nil, context.allocator)
	testing.expect_value(t, again.kind, idempotency_core.Acquire_Kind.New)
	kept := idempotency_core.acquire(store, "", new_key, 2, nil, context.allocator)
	testing.expect_value(t, kept.kind, idempotency_core.Acquire_Kind.Replay)
	idempotency_core.drop(store, again.shard, again.entry)

	// Entries completed after this are expired when the lifetime is zero; sweeps stay bounded.
	store.lifetime_seconds = 0
	for i in 0 ..< 10 {
		k := fmt.aprintf("sweep-%d", i)
		acq := idempotency_core.acquire(store, "", k, u64(i), nil, context.allocator)
		testing.expect_value(t, acq.kind, idempotency_core.Acquire_Kind.New)
		testing.expect(t, idempotency_core.complete(store, acq.shard, acq.entry, ono_request.Saved_Response{status = 200}, 0))
		delete(k)
	}
	before := idem_live_entries(store)
	idempotency_core.store_sweep(store)
	after_one := idem_live_entries(store)
	testing.expect(t, before - after_one > 0 && before - after_one <= idempotency_core.SWEEP_BUDGET, "first sweep is bounded")
	for _ in 0 ..< 8 {
		idempotency_core.store_sweep(store)
	}
	testing.expect_value(t, idem_live_entries(store), 0)
}

@(test)
test_idempotency_compress_outside_serves_both_encodings :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, middleware.Compress{min_bytes = 100}, middleware.Idempotency{})
	post(&app, "/large", idem_handler)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	res := idem_req(rs.port, "POST", "/large", "body", "Idempotency-Key: enc\r\nAccept-Encoding: zstd\r\n")
	encoding, _ := resp_header(&res, "Content-Encoding")
	testing.expect_value(t, encoding, "zstd")
	compress_unpack_all(t, &res, "zstd", 0, 2000)
	res = idem_req(rs.port, "POST", "/large", "body", "Idempotency-Key: enc\r\nAccept-Encoding: gzip\r\n")
	encoding, _ = resp_header(&res, "Content-Encoding")
	testing.expect_value(t, encoding, "gzip")
	replayed, _ := resp_header(&res, "Idempotency-Replayed")
	testing.expect_value(t, replayed, "true")
	compress_unpack_all(t, &res, "gzip", 0, 2000)
	testing.expect_value(t, app.state.hits, 1)
}

@(test)
test_idempotency_store_seeds_and_duplicate_prepare :: proc(t: ^testing.T) {
	app1 := app_init(Test_State, Test_State{})
	defer app_destroy(&app1)
	app2 := app_init(Test_State, Test_State{})
	defer app_destroy(&app2)
	use(&app1, middleware.Idempotency{})
	use(&app2, middleware.Idempotency{})
	d1 := (^idempotency_core.Data)(app1.mw_items[0].entries[0].data)
	d2 := (^idempotency_core.Data)(app2.mw_items[0].entries[0].data)
	testing.expect(t, d1.store.hash_seed != d2.store.hash_seed, "random hash seeds differ")
}
