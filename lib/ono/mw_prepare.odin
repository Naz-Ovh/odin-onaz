package ono

import "core:mem"
import vmem "core:mem/virtual"

// PREP_BLOCK_BYTES is the size of one block of the arena that holds prepared data.
@(private)
PREP_BLOCK_BYTES :: 64 * 1024

// Prepare_Env is what a prepare procedure gets: where to put its data and the options of the app.
// The allocator is an arena that app_compile frees as a whole, so a prepare procedure never frees.
Prepare_Env :: struct {
	allocator: mem.Allocator,
	options:   ^App_Options,
}

// Prepared is what a prepare procedure returns: its data, or a problem in plain words.
Prepared :: struct {
	data:    rawptr,
	problem: string,
}

// prepared_new makes the prepared data of a middleware: one zeroed T in the allocator of env.
@(private)
prepared_new :: proc(env: ^Prepare_Env, $T: typeid) -> (^T, Prepared) {
	data, err := new(T, env.allocator)
	if err != nil {
		return nil, Prepared{problem = "out of memory"}
	}
	return data, Prepared{data = data}
}

// mw_add appends the entry of a built-in middleware, or notes the problem its prepare procedure found.
@(private)
mw_add :: proc(
	root: ^App($S),
	out: ^[dynamic]Chain_Entry(S),
	name: string,
	run: proc(c: ^Ctx(S), data: rawptr) -> Res,
	p: Prepared,
) -> bool {
	if len(p.problem) > 0 {
		app_note(root, "middleware", name, p.problem)
		return false
	}
	if _, err := append(out, Chain_Entry(S){run = run, data = p.data}); err != nil {
		app_note(root, "middleware", name, "out of memory")
		return false
	}
	return true
}

// mw_add_plain appends the entry of a plain procedure. A nil procedure adds nothing.
@(private)
mw_add_plain :: proc(root: ^App($S), out: ^[dynamic]Chain_Entry(S), plain: proc(c: ^Ctx(S)) -> Res) -> bool {
	if plain == nil {
		return true
	}
	if _, err := append(out, Chain_Entry(S){plain = plain}); err != nil {
		app_note(root, "middleware", "procedure", "out of memory")
		return false
	}
	return true
}

// mw_prepare_all prepares every registered middleware once and builds the request environment.
// The old prepared data is freed first, so start may be called again. It returns false on a problem.
@(private)
mw_prepare_all :: proc(root: ^App($S)) -> bool {
	if root._prep_ready {
		vmem.arena_destroy(&root._prep)
		root._prep = {}
		root._prep_ready = false
	}
	if err := vmem.arena_init_growing(&root._prep, PREP_BLOCK_BYTES); err != nil {
		return false
	}
	root._prep_ready = true
	alloc := vmem.arena_allocator(&root._prep)
	env := Prepare_Env{allocator = alloc, options = &root.options}
	ok := true
	problem: string
	if root._env, problem = env_prepare(root.options, alloc); len(problem) > 0 {
		app_note(root, "App_Options", "trusted_proxies and proxy_header", problem)
		ok = false
	}
	for &item in root.mw_items {
		list := make([dynamic]Chain_Entry(S), 0, 2, alloc)
		ok = mw_prepare_one(root, item.mw, &env, &list) && ok
		item.entries = list[:]
	}
	return ok
}

// mw_is_nil tells if a registered value is nothing: a nil union or a nil procedure.
@(private)
mw_is_nil :: proc(mw: Middleware($S)) -> bool {
	if mw == nil {
		return true
	}
	if plain, is_plain := mw.(proc(c: ^Ctx(S)) -> Res); is_plain {
		return plain == nil
	}
	return false
}

// mw_register keeps a middleware in the app and returns its index.
@(private)
mw_register :: proc(root: ^App($S), mw: Middleware(S)) -> (id: int, ok: bool) {
	if mw_is_nil(mw) {
		return 0, false
	}
	if _, err := append(&root.mw_items, Mw_Item(S){mw = mw}); err != nil {
		app_note(root, "middleware", "registration", "out of memory")
		return 0, false
	}
	return len(root.mw_items) - 1, true
}

// mw_register_all registers each middleware and puts its index on ids.
@(private)
mw_register_all :: proc(root: ^App($S), ids: ^[dynamic]int, mws: []Middleware(S)) {
	for mw in mws {
		id, ok := mw_register(root, mw)
		if !ok {
			continue
		}
		if _, err := append(ids, id); err != nil {
			app_note(root, "middleware", "registration", "out of memory")
		}
	}
}

// mw_items_destroy frees the registered middleware, the parts of combinations and the prepared data.
@(private)
mw_items_destroy :: proc(root: ^App($S), allocator: mem.Allocator) {
	for parts in root.mw_parts {
		delete(parts, allocator)
	}
	delete(root.mw_parts)
	root.mw_parts = nil
	delete(root.mw_items)
	root.mw_items = nil
	if root._prep_ready {
		vmem.arena_destroy(&root._prep)
		root._prep_ready = false
	}
}
