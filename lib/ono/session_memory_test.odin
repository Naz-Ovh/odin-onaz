package ono

import "onaz:ono/middleware"
import session_core "onaz:ono/middleware/session"
import "core:testing"
import "core:mem"
import "core:thread"

@(test)
test_session_memory_limits_and_expiry :: proc(t: ^testing.T) {
	store: session_core.Memory
	if !testing.expect(t, session_core.memory_init(&store, 2, 5, context.allocator), "initialize store") {
		return
	}
	defer session_core.memory_destroy(&store)
	a, b, c: [32]u8
	a[0], b[0], c[0] = 1, 2, 3
	testing.expect(t, session_core.memory_put(&store, &a, 100, 1, transmute([]u8)string("aa")), "put a")
	testing.expect(t, session_core.memory_put(&store, &b, 100, 2, transmute([]u8)string("bb")), "put b")
	out: [8]u8
	n, ok := session_core.memory_get(&store, &a, 3, out[:])
	testing.expect(t, ok && string(out[:n]) == "aa", "read a")
	testing.expect(t, session_core.memory_put(&store, &c, 100, 4, transmute([]u8)string("cc")), "put c")
	_, ok = session_core.memory_get(&store, &b, 4, out[:])
	testing.expect(t, !ok, "oldest record was evicted")
	_, ok = session_core.memory_get(&store, &a, 100, out[:])
	testing.expect(t, !ok, "expired record was removed")
	testing.expect(t, !session_core.memory_put(&store, &a, 100, 5, out[:]), "oversized record rejected")
	session_core.memory_delete(&store, &c)
	_, ok = session_core.memory_get(&store, &c, 5, out[:])
	testing.expect(t, !ok, "deleted record is absent")
}

@(test)
test_session_memory_multiblock_values :: proc(t: ^testing.T) {
	store: session_core.Memory
	if !testing.expect(t, session_core.memory_init_owned(&store, 4, 1024), "initialize store") {
		return
	}
	defer session_core.memory_destroy(&store)
	id: [32]u8
	id[0] = 9
	first: [300]u8
	for &b, i in first { b = u8(i * 3 + 1) }
	if !testing.expect(t, session_core.memory_put(&store, &id, 100, 1, first[:]), "put multiblock") {
		return
	}
	out: [512]u8
	n, ok := session_core.memory_get(&store, &id, 2, out[:])
	testing.expect(t, ok && n == len(first), "read multiblock")
	if ok && n == len(first) {
		same := true
		for b, i in first {
			if out[i] != b { same = false }
		}
		testing.expect(t, same, "multiblock bytes match")
	}
	second: [500]u8
	for &b, i in second { b = u8(i * 5 + 2) }
	if !testing.expect(t, session_core.memory_put(&store, &id, 100, 3, second[:]), "update multiblock") {
		return
	}
	n, ok = session_core.memory_get(&store, &id, 4, out[:])
	testing.expect(t, ok && n == len(second), "read updated multiblock")
	if ok && n == len(second) {
		same := true
		for b, i in second {
			if out[i] != b { same = false }
		}
		testing.expect(t, same, "updated multiblock bytes match")
	}
	session_core.memory_delete(&store, &id)
	_, ok = session_core.memory_get(&store, &id, 5, out[:])
	testing.expect(t, !ok, "deleted multiblock record is absent")
}

@(private)
Session_Store_Worker :: struct {
	store:  ^session_core.Memory,
	index:  u8,
	failed: bool,
}

@(private)
session_store_worker :: proc(data: rawptr) {
	w := (^Session_Store_Worker)(data)
	id: [32]u8
	id[0] = w.index
	input := [1]u8{w.index}
	output: [1]u8
	for i in 0 ..< 100 {
		if !session_core.memory_put(w.store, &id, 1000, u64(i + 1), input[:]) {
			w.failed = true
			return
		}
		n, ok := session_core.memory_get(w.store, &id, u64(i + 1), output[:])
		if !ok || n != 1 || output[0] != input[0] {
			w.failed = true
			return
		}
	}
}

@(test)
test_session_memory_shared_threads :: proc(t: ^testing.T) {
	store: session_core.Memory
	if !testing.expect(t, session_core.memory_init(&store, 2, 2, context.allocator), "initialize store") {
		return
	}
	defer session_core.memory_destroy(&store)
	workers := [2]Session_Store_Worker{{store = &store, index = 1}, {store = &store, index = 2}}
	threads: [2]^thread.Thread
	for &worker, i in workers {
		threads[i] = thread.create_and_start_with_data(&worker, session_store_worker)
	}
	for th, i in threads {
		if th == nil {
			testing.expect(t, false, "start store worker")
			continue
		}
		thread.join(th)
		thread.destroy(th)
		testing.expect(t, !workers[i].failed, "shared record remains intact")
	}
}

@(test)
test_session_memory_retry_after_allocation_failure :: proc(t: ^testing.T) {
	failure := Fail_Alloc{backing = context.allocator, limit = 1}
	alloc := mem.Allocator{procedure = oa_fail_alloc_proc, data = &failure}
	store: session_core.Memory
	testing.expect(t, session_core.memory_init(&store, 2, 16, alloc), "initialize store")
	id: [32]u8
	value := [1]u8{1}
	testing.expect(t, !session_core.memory_put(&store, &id, 10, 1, value[:]), "first allocation failure")
	shard := &store.shards[0]
	original := raw_data(shard.records)
	testing.expect(t, original != nil && shard.table == nil && shard.blocks == nil, "records are retained for retry")
	testing.expect(t, !session_core.memory_put(&store, &id, 10, 1, value[:]), "second allocation failure")
	testing.expect(t, raw_data(shard.records) == original, "retry does not allocate records again")
	failure.limit = 100
	testing.expect(t, session_core.memory_put(&store, &id, 10, 1, value[:]), "retry succeeds")
	session_core.memory_destroy(&store)
}

@(test)
test_session_memory_owned_arena_released :: proc(t: ^testing.T) {
	store: session_core.Memory
	if !testing.expect(t, session_core.memory_init_owned(&store, 2, 1024), "initialize owned store") {
		return
	}
	defer session_core.memory_destroy(&store)
	shard := &store.shards[0]
	testing.expect(t, !shard.arena_ready, "idle store has no arena")
	id: [32]u8
	data := [1]u8{7}
	testing.expect(t, session_core.memory_put(&store, &id, 100, 1, data[:]), "create record")
	testing.expect(t, shard.arena_ready && shard.active_count == 1, "first write allocates arena")
	session_core.memory_delete(&store, &id)
	testing.expect(t, !shard.arena_ready && shard.records == nil && shard.blocks == nil, "last deletion releases arena")
	testing.expect(t, session_core.memory_put(&store, &id, 2, 1, data[:]), "create another record")
	out: [1]u8
	_, ok := session_core.memory_get(&store, &id, 2, out[:])
	testing.expect(t, !ok && !shard.arena_ready, "expiry releases the last record")
}

@(test)
test_session_memory_tag_collision_checks_full_identifier :: proc(t: ^testing.T) {
	store: session_core.Memory
	if !testing.expect(t, session_core.memory_init_owned(&store, 9, 128), "initialize store") {
		return
	}
	defer session_core.memory_destroy(&store)
	a, b: [32]u8
	a[0], b[0] = 1, 2
	data := [1]u8{7}
	if !testing.expect(t, session_core.memory_put(&store, &a, 10, 1, data[:]), "create record") {
		return
	}
	tag := session_core.memory_tag(&store, &a)
	shard := &store.shards[int(tag[0] & u64(store.shard_count - 1))]
	_, _, found := session_core.memory_table_find(shard, tag, &a)
	testing.expect(t, found, "lookup finds the record")
	_, _, found = session_core.memory_table_find(shard, tag, &b)
	testing.expect(t, !found, "matching lookup tag does not authenticate a different id")
	out: [1]u8
	_, found_get := session_core.memory_get(&store, &b, 1, out[:])
	testing.expect(t, !found_get, "matching lookup tag does not authenticate a different id")
}

@(test)
test_session_memory_sweep_removes_expired_without_request :: proc(t: ^testing.T) {
	store: session_core.Memory
	if !testing.expect(t, session_core.memory_init_owned(&store, 15, 1024), "initialize store") {
		return
	}
	defer session_core.memory_destroy(&store)
	data := transmute([]u8)string("value")
	for i in 0 ..< 10 {
		id: [32]u8
		id[0] = u8(i + 1)
		if !testing.expect(t, session_core.memory_put(&store, &id, 5, 1, data), "create record") {
			return
		}
	}
	shard := &store.shards[0]
	testing.expect_value(t, shard.active_count, 10)
	state: session_core.Loop_State
	session_core.memory_sweep(&store, &state, 5)
	testing.expect_value(t, shard.active_count, 6)
	session_core.memory_sweep(&store, &state, 5)
	testing.expect_value(t, shard.active_count, 2)
	session_core.memory_sweep(&store, &state, 5)
	testing.expect_value(t, shard.active_count, 0)
	testing.expect(t, !shard.arena_ready && shard.records == nil, "empty shard gives memory back")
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
