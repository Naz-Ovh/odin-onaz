package ono

import "core:mem"
import "core:strings"
import vmem "core:mem/virtual"

// PREP_BLOCK_BYTES is the size of one block of the arena that holds prepared data.
@(private)
PREP_BLOCK_BYTES :: 64 * 1024

// Prepare_Env is what a prepare procedure gets: where to put its data and the options of the app.
// The allocator is an arena that lives as long as the app, so a prepare procedure never frees.
// Settings may point into the stack of the caller, so it copies each slice and text that it keeps.
// app_allocator is the allocator of the app, for memory that lives and is freed on its own.
// loop_parts is the list of per-loop parts that loop_part_add appends to.
Prepare_Env :: struct {
	allocator:     mem.Allocator,
	app_allocator: mem.Allocator,
	loop_parts:    ^[dynamic]Loop_Part_Entry,
	options:       ^App_Options,
}

// Prepared is what a prepare procedure returns: its data, or a problem in plain words. purge and
// destroy are optional: purge drops kept answers by prefix, destroy frees memory outside the arena.
Prepared :: struct {
	data:    rawptr,
	problem: string,
	purge:   proc(data: rawptr, prefix: string),
	destroy: proc(data: rawptr),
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
	if p.purge != nil {
		if _, err := append(&root._mw_purges, Purge_Hook{data = p.data, run = p.purge}); err != nil {
			app_note(root, "middleware", name, "out of memory")
			return false
		}
	}
	if p.destroy != nil {
		if _, err := append(&root._mw_destroys, Destroy_Hook{data = p.data, run = p.destroy}); err != nil {
			app_note(root, "middleware", name, "out of memory")
			return false
		}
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

// prepare_env returns the place for prepared data. The arena is made with the first middleware.
@(private)
prepare_env :: proc(root: ^App($S)) -> (env: Prepare_Env, ok: bool) {
	if !root._prep_ready {
		if err := vmem.arena_init_growing(&root._prep, PREP_BLOCK_BYTES); err != nil {
			app_note(root, "middleware", "settings", "out of memory")
			return {}, false
		}
		root._prep_ready = true
	}
	env = Prepare_Env{
		allocator = vmem.arena_allocator(&root._prep),
		app_allocator = root.allocator if root.allocator.procedure != nil else context.allocator,
		loop_parts = &root._loop_parts,
		options = &root.options,
	}
	return env, true
}

// clone_text copies one text, so that settings may come from the stack of the caller.
@(private, require_results)
clone_text :: proc(s: string, allocator: mem.Allocator) -> (string, bool) {
	if len(s) == 0 {
		return "", true
	}
	copied, err := strings.clone(s, allocator)
	if err != nil {
		return "", false
	}
	return copied, true
}

// clone_texts copies a list of texts, so that settings may come from the stack of the caller.
@(private)
clone_texts :: proc(list: []string, allocator: mem.Allocator) -> (copied: []string, ok: bool) {
	if len(list) == 0 {
		return nil, true
	}
	out, err := make([]string, len(list), allocator)
	if err != nil {
		return nil, false
	}
	for text, i in list {
		if out[i], err = strings.clone(text, allocator); err != nil {
			return nil, false
		}
	}
	return out, true
}

// options_prepare copies the lists in the options of a new app and builds its request environment.
@(private)
options_prepare :: proc(root: ^App($S)) {
	root._env.proxy_header = DEFAULT_PROXY_HEADER
	o := &root.options
	if len(o.trusted_proxies) == 0 && len(o.proxy_header) == 0 && len(o.cors.allow_origins) == 0 && len(o.method_override) == 0 {
		return
	}
	env, ok := prepare_env(root)
	if !ok {
		return
	}
	proxies, ok_proxies := clone_texts(o.trusted_proxies, env.allocator)
	origins, ok_origins := clone_texts(o.cors.allow_origins, env.allocator)
	header, err := strings.clone(o.proxy_header, env.allocator)
	override, oerr := strings.clone(o.method_override, env.allocator)
	if !ok_proxies || !ok_origins || err != nil || oerr != nil {
		app_note(root, "App_Options", "lists", "out of memory")
		return
	}
	o.trusted_proxies, o.cors.allow_origins, o.proxy_header, o.method_override = proxies, origins, header, override
	problem: string
	if root._env, problem = env_prepare(root.options, env.allocator); len(problem) > 0 {
		app_note(root, "App_Options", "trusted_proxies and proxy_header", problem)
	}
}

// mw_purge_app calls the purge hooks of an app and of its mounted apps.
@(private)
mw_purge_app :: proc(a: ^App($S), prefix: string) {
	root := app_root(a)
	if root == nil {
		return
	}
	for h in root._mw_purges {
		if h.run != nil && h.data != nil {
			h.run(h.data, prefix)
		}
	}
	for &m in root.mounts {
		if m.purge_all != nil {
			m.purge_all(m.sub, prefix)
		}
	}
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

// mw_register checks and prepares a middleware, keeps it in the app and returns its index. This happens
// at once and not at startup, because the settings may live on the stack of the caller.
@(private)
mw_register :: proc(root: ^App($S), mw: Middleware(S)) -> (id: int, ok: bool) {
	if mw_is_nil(mw) {
		return 0, false
	}
	env := prepare_env(root) or_return
	list := make([dynamic]Chain_Entry(S), 0, 2, env.allocator)
	mw_prepare_one(root, mw, &env, &list) or_return
	if _, err := append(&root.mw_items, Mw_Item(S){entries = list[:]}); err != nil {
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

// mw_items_destroy frees the registered middleware, the hooks they made and all prepared data.
@(private)
mw_items_destroy :: proc(root: ^App($S)) {
	for h in root._mw_destroys {
		if h.run != nil && h.data != nil {
			h.run(h.data)
		}
	}
	delete(root.mw_items)
	root.mw_items = nil
	delete(root._mw_purges)
	delete(root._mw_destroys)
	root._mw_purges = nil
	root._mw_destroys = nil
	if root._prep_ready {
		vmem.arena_destroy(&root._prep)
		root._prep_ready = false
	}
}
