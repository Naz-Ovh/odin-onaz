package ono

import "onaz:ono/middleware"
import cache_core "onaz:ono/middleware/cache"
import idempotency_core "onaz:ono/middleware/idempotency"
import secure_headers_core "onaz:ono/middleware/secure_headers"
import session_core "onaz:ono/middleware/session"
import ono_request "onaz:ono/request"
import "core:fmt"
import "core:mem"
import vmem "core:mem/virtual"
import "core:strings"
import "core:testing"
import "onaz:net/http/parse"

// Tests that need prepared middleware internals of this package: prepared chain
// entries and their data, destroy hooks, a fabricated chain, and timeout_setting.

@(private)
cache_req :: proc(port: int, method, path, extra: string) -> Test_Response {
	buf: [768]u8
	n := copy(buf[:], method)
	n += copy(buf[n:], " ")
	n += copy(buf[n:], path)
	n += copy(buf[n:], " HTTP/1.1\r\nHost: x\r\n")
	n += copy(buf[n:], extra)
	n += copy(buf[n:], "Connection: close\r\n\r\n")
	return raw_request(port, string(buf[:n]))
}

@(private)
cache_xcache :: proc(res: ^Test_Response) -> string {
	value, _ := resp_header(res, "X-Cache")
	return value
}

@(private)
cache_purge_during_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	c.app.hits += 1
	cache_purge(c._root, "/purge")
	return text(200, "purged")
}

@(test)
test_cache_does_not_store_after_a_purge_in_the_handler :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, middleware.Cache{})
	get(&app, "/purge", cache_purge_during_handler)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	res := cache_req(rs.port, "GET", "/purge", "")
	testing.expect_value(t, cache_xcache(&res), "MISS")
	res = cache_req(rs.port, "GET", "/purge", "")
	testing.expect_value(t, cache_xcache(&res), "MISS")
	testing.expect_value(t, app.state.hits, 2)
}

@(private)
cache_scratch_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	c.app.hits += 1
	data := c._root.mw_items[0].entries[0].data
	d := (^cache_core.Data)(data)
	if store := (^cache_core.Store)(loop_state(c, d.loop_slot)); store != nil {
		for i in 0 ..< len(store.key_buf) {
			store.key_buf[i] = 'x'
		}
	}
	return text(200, "scratch")
}

@(test)
test_cache_miss_key_survives_scratch_overwrite :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, middleware.Cache{})
	get(&app, "/item", cache_scratch_handler)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	res := cache_req(rs.port, "GET", "/item", "")
	testing.expect_value(t, cache_xcache(&res), "MISS")
	res = cache_req(rs.port, "GET", "/item", "")
	testing.expect_value(t, cache_xcache(&res), "HIT")
	testing.expect_value(t, app.state.hits, 1)
}

@(private)
idem_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	c.app.hits += 1
	switch c.path {
	case "/fail500":
		if c.app.hits == 1 {
			return Http_Error{status = 500, message = "boom"}
		}
		return text(200, "recovered")
	case "/cached":
		_ = header(c, "X-Custom", "value")
		return text(200, "answer")
	case "/large":
		data := make([]u8, 2000, c.arena)
		for i in 0 ..< len(data) {
			data[i] = 'L'
		}
		return bytes(200, "text/plain; charset=utf-8", data)
	case "/first":
		return text(200, "first")
	case "/second":
		return text(200, "second")
	}
	return text(200, "ok")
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

@(test)
test_idempotency_in_progress_409_and_422 :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, middleware.Idempotency{})
	post(&app, "/x", idem_handler)
	app_compile(&app)
	testing.expect(t, len(app.mw_items) == 1 && len(app.mw_items[0].entries) == 1, "prepared middleware")
	if len(app.mw_items) == 0 || len(app.mw_items[0].entries) == 0 {
		return
	}
	data := app.mw_items[0].entries[0].data
	d := (^idempotency_core.Data)(data)
	headers: [1]parse.Header
	headers[0] = parse.Header{name = "Idempotency-Key", value = "k"}
	ctx: Ctx(Test_State)
	ctx.method = "POST"
	ctx.path = "/x"
	ctx.query = ""
	ctx.req_headers = headers[:]
	ctx.arena = context.allocator
	ctx.app = &app.state
	fp := idempotency_core.fingerprint(&ctx.request, d.store.hash_seed, true)
	first := idempotency_core.acquire(&d.store, "", "k", fp, nil, context.allocator)
	testing.expect_value(t, first.kind, idempotency_core.Acquire_Kind.New)
	res := idempotency_run(&ctx, data)
	herr, is_err := res.(Http_Error)
	testing.expect(t, is_err && herr.status == 409, "same key while running gives 409")
	ctx.body = transmute([]u8)string("other")
	fp_other := idempotency_core.fingerprint(&ctx.request, d.store.hash_seed, true)
	conflict := idempotency_core.acquire(&d.store, "", "k", fp_other, nil, context.allocator)
	testing.expect_value(t, conflict.kind, idempotency_core.Acquire_Kind.Conflict)
	res = idempotency_run(&ctx, data)
	herr, is_err = res.(Http_Error)
	testing.expect(t, is_err && herr.status == 422, "same key with another body gives 422")
	idempotency_core.drop(&d.store, first.shard, first.entry)
	ctx.body = nil
}

@(private)
sh_never_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	c.app.hits += 1
	return text(200, "reached")
}

@(private)
sh_oom_alloc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]u8, mem.Allocator_Error) {
	_ = data
	_ = mode
	_ = size
	_ = alignment
	_ = old_memory
	_ = old_size
	_ = loc
	return nil, .Out_Of_Memory
}

@(private)
sh_size_alloc_data :: struct {
	backing:   mem.Allocator,
	fail_size: int,
}

@(private)
sh_size_alloc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]u8, mem.Allocator_Error) {
	a := cast(^sh_size_alloc_data)data
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if size == a.fail_size {
			return nil, .Out_Of_Memory
		}
	}
	return a.backing.procedure(a.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

@(private)
sh_run_failed :: proc(t: ^testing.T, data: rawptr, arena: mem.Allocator, label: string) {
	state := Test_State{}
	chain := [1]Chain_Entry(Test_State){Chain_Entry(Test_State){plain = sh_never_handler}}
	ctx := Ctx(Test_State){app = &state, arena = arena}
	ctx._chain = chain[:]
	res := secure_headers_run(&ctx, data)
	e, is_err := res.(Http_Error)
	testing.expectf(t, is_err && e.status == 500, "%s: answer %v", label, res)
	testing.expectf(t, state.hits == 0, "%s: next must not run", label)
}

@(test)
test_secure_headers_out_of_memory_answers_500 :: proc(t: ^testing.T) {
	prep: vmem.Arena
	if aerr := vmem.arena_init_growing(&prep); aerr != .None {
		testing.expectf(t, false, "arena init failed: %v", aerr)
		return
	}
	defer vmem.arena_destroy(&prep)
	env := Prepare_Env{allocator = vmem.arena_allocator(&prep)}

	nonce_cfg := middleware.Secure_Headers{content_security_policy = secure_headers_core.Csp{script_src = []string{secure_headers_core.CSP_NONCE}}}
	nonce_p := secure_headers_core.prepare(nonce_cfg, &env)
	if !testing.expect(t, len(nonce_p.problem) == 0, "prepare with nonce") {
		return
	}
	sh_run_failed(t, nonce_p.data, mem.Allocator{procedure = sh_oom_alloc}, "nonce")

	req: vmem.Arena
	if aerr := vmem.arena_init_growing(&req); aerr != .None {
		testing.expectf(t, false, "request arena init failed: %v", aerr)
		return
	}
	defer vmem.arena_destroy(&req)
	// "script-src " is 11 bytes, plus one 32-byte nonce phrase: 43 bytes for the CSP text.
	alloc_data := sh_size_alloc_data{backing = vmem.arena_allocator(&req), fail_size = 43}
	alloc := mem.Allocator{procedure = sh_size_alloc, data = &alloc_data}
	sh_run_failed(t, nonce_p.data, alloc, "CSP text")
}

// test_destroy_hook runs the prepared destroy of a middleware when one was registered.
@(private)
test_destroy_hook :: proc(a: ^App(Test_State), data: rawptr) -> bool {
	root := app_root(a)
	if root == nil {
		return false
	}
	for h in root._mw_destroys {
		if h.data == data && h.run != nil {
			h.run(h.data)
			return true
		}
	}
	return false
}

@(test)
test_session_prepared_cleanup_releases_active_store :: proc(t: ^testing.T) {
	key: [32]u8
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, middleware.Session{store = .Memory, secret = key[:], max_sessions = 2, max_bytes = 1024})
	get(&app, "/x", core_ok)
	app_compile(&app)
	if !testing.expect(t, len(app.mw_items) == 1 && len(app.mw_items[0].entries) == 1, "prepared session entry") {
		return
	}
	d := (^session_core.Data)(app.mw_items[0].entries[0].data)
	id: [32]u8
	data := [1]u8{1}
	if !testing.expect(t, session_core.memory_put(&d.store, &id, 10, 1, data[:]), "create active session") {
		return
	}
	shard := &d.store.shards[0]
	testing.expect(t, shard.arena_ready, "active store has arena")
	testing.expect(t, test_destroy_hook(&app, d), "prepared destroy hook")
	testing.expect(t, !shard.arena_ready && shard.records == nil, "preparation cleanup releases arena")
}

@(test)
test_session_cleanup_visits_nested_alternatives :: proc(t: ^testing.T) {
	key: [32]u8
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	part := some(&app, middleware.Session{store = .Memory, secret = key[:], max_sessions = 2, max_bytes = 1024}, core_need_a)
	use(&app, some(&app, part, core_need_b))
	get(&app, "/x", core_ok)
	app_compile(&app)
	if !testing.expect(t, len(app.mw_items) == 1 && len(app.mw_items[0].entries) == 1, "prepared outer alternative") {
		return
	}
	outer := (^Some_Data(Test_State))(app.mw_items[0].entries[0].data)
	if !testing.expect(t, len(outer.alts) > 0 && len(outer.alts[0]) > 0, "prepared inner alternative") {
		return
	}
	inner := (^Some_Data(Test_State))(outer.alts[0][0].data)
	if !testing.expect(t, len(inner.alts) > 0 && len(inner.alts[0]) > 0, "prepared session") {
		return
	}
	d := (^session_core.Data)(inner.alts[0][0].data)
	id: [32]u8
	data := [1]u8{1}
	if !testing.expect(t, session_core.memory_put(&d.store, &id, 10, 1, data[:]), "create active session") {
		return
	}
	testing.expect(t, test_destroy_hook(&app, d), "nested destroy hook")
	shard := &d.store.shards[0]
	testing.expect(t, !shard.arena_ready && shard.records == nil, "nested store is released")
}

@(test)
test_session_memory_store_freed_in_mounted_app :: proc(t: ^testing.T) {
	key: [32]u8
	inner := app_init(Test_State, Test_State{})
	defer app_destroy(&inner)
	use(&inner, middleware.Session{store = .Memory, secret = key[:], max_sessions = 2, max_bytes = 1024})
	get(&inner, "/x", core_ok)
	outer := app_init(Test_State, Test_State{})
	defer app_destroy(&outer)
	if !testing.expect(t, mount(&outer, "/sub", &inner), "mount") {
		return
	}
	app_compile(&outer)
	if !testing.expect(t, len(inner.mw_items) == 1 && len(inner.mw_items[0].entries) == 1, "prepared mounted session") {
		return
	}
	d := (^session_core.Data)(inner.mw_items[0].entries[0].data)
	id: [32]u8
	data := [1]u8{1}
	if !testing.expect(t, session_core.memory_put(&d.store, &id, 10, 1, data[:]), "create active session") {
		return
	}
	shard := &d.store.shards[0]
	testing.expect(t, shard.arena_ready, "mounted store has arena")
	testing.expect(t, test_destroy_hook(&inner, d), "mounted destroy hook")
	testing.expect(t, !shard.arena_ready && shard.records == nil, "mounted store is released")
}

@(private = "file")
Mwto_Show :: proc(c: ^Ctx(Test_State)) -> Res {
	d, ok := timeout_setting(c)
	if !ok {
		return text(200, "none")
	}
	return text(200, fmt.aprintf("%d|%d|%s", d.seconds, d.status, d.message, allocator = c.arena))
}

@(private = "file")
mwto_skip_path :: proc(r: ^Request) -> bool {
	return r.path == "/skip"
}

@(test)
test_timeout_settings_defaults_skip_and_stack_copy :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	buf: [16]u8 = ---
	copy(buf[:], "stack msg")
	cfg := middleware.Timeout{seconds = 7, status = 503, message = string(buf[:9])}
	use(&app, cfg)
	for i in 0 ..< 9 {
		buf[i] = 'x'
	}
	g := group(&app, "/g", middleware.Timeout{seconds = 2})
	get(&g, "/x", Mwto_Show)
	get(&app, "/root", Mwto_Show)
	client, err := test_client(&app, Test_Options{timeout_ms = 1000})
	if !testing.expect_value(t, err, .None) {
		return
	}
	a := test_send(client, "GET", "/root")
	testing.expect_value(t, string(a.body), "7|503|stack msg")
	a = test_send(client, "GET", "/g/x")
	testing.expect_value(t, string(a.body), "2|504|Gateway Timeout")
	test_end(client)

	app2 := app_init(Test_State, Test_State{})
	defer app_destroy(&app2)
	get(&app2, "/zero", Mwto_Show, middleware.Timeout{})
	get(&app2, "/route", Mwto_Show, middleware.Timeout{seconds = 4, status = 500, message = "route"})
	get(&app2, "/skip", Mwto_Show, middleware.Timeout{seconds = 1, skip = mwto_skip_path})
	c2, err2 := test_client(&app2, Test_Options{timeout_ms = 1000})
	if !testing.expect_value(t, err2, .None) {
		return
	}
	a = test_send(c2, "GET", "/zero")
	testing.expect_value(t, string(a.body), "30|504|Gateway Timeout")
	a = test_send(c2, "GET", "/route")
	testing.expect_value(t, string(a.body), "4|500|route")
	a = test_send(c2, "GET", "/skip")
	testing.expect_value(t, string(a.body), "none")
	test_end(c2)

	app3 := app_init(Test_State, Test_State{})
	defer app_destroy(&app3)
	use(&app3, middleware.Timeout{skip = mwto_skip_path})
	get(&app3, "/skip", Mwto_Show)
	c3, err3 := test_client(&app3, Test_Options{timeout_ms = 1000})
	if !testing.expect_value(t, err3, .None) {
		return
	}
	a = test_send(c3, "GET", "/skip")
	testing.expect_value(t, string(a.body), "none")
	test_end(c3)
}

@(test)
test_timeout_wrong_settings_are_app_error :: proc(t: ^testing.T) {
	bad := []middleware.Timeout{
		{seconds = -1},
		{status = 200},
		{status = 600},
	}
	for cfg in bad {
		app := app_init(Test_State, Test_State{})
		use(&app, cfg)
		get(&app, "/x", Mwto_Show)
		msg := app_error(&app)
		testing.expect(t, strings.contains(msg, "timeout"), "wrong timeout setting was accepted")
		_, err := start(&app, "127.0.0.1", 0, 1)
		testing.expect_value(t, err, .Invalid)
		app_destroy(&app)
	}
}
