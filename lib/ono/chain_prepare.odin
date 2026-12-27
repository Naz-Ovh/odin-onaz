package ono

import "core:mem"
import "core:strings"
import prep "onaz:ono/middleware/prepare"
import vmem "core:mem/virtual"

// PREP_BLOCK_BYTES is the size of one block of the arena that holds prepared data.
@(private)
PREP_BLOCK_BYTES :: 64 * 1024

// Prepare_Env is what a prepare procedure gets: where to put its data and the options of the app.
// The allocator is an arena that lives as long as the app, so a prepare procedure never frees.
// Settings may point into the stack of the caller, so it copies each slice and text that it keeps.
// app_allocator is the allocator of the app, for memory that lives and is freed on its own.
// loop_parts is the list of per-loop parts that loop_part_add appends to.
Prepare_Env :: prep.Prepare_Env

// Prepared is what a prepare procedure returns: its data, or a problem in plain words. purge and
// destroy are optional: purge drops kept answers by prefix, destroy frees memory outside the arena.
Prepared :: prep.Prepared

// prepared_new makes the prepared data of a middleware: one zeroed T in the allocator of env.
prepared_new :: prep.prepared_new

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

// app_prep_allocator returns the arena allocator of an app for data that lives as long as the app.
// It returns false and notes the problem for app_error when registration is closed.
app_prep_allocator :: proc(a: ^App($S), what, subject: string) -> (mem.Allocator, bool) {
	root := app_root(a)
	if root == nil {
		return {}, false
	}
	if a._bad {
		app_note(root, what, subject, "the app view is bad")
		return {}, false
	}
	if !app_writable(root, what, subject) {
		return {}, false
	}
	env, ok := prepare_env(root)
	if !ok {
		return {}, false
	}
	return env.allocator, true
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
		cors_options = &root.options.cors,
		zstd_options = &root.options.zstd,
	}
	return env, true
}

// clone_text copies one text, so that settings may come from the stack of the caller.
clone_text :: prep.clone_text

// clone_texts copies a list of texts, so that settings may come from the stack of the caller.
clone_texts :: prep.clone_texts

// options_prepare copies the lists in the options of a new app and builds its request environment.
@(private)
options_prepare :: proc(root: ^App($S)) {
	root._env.proxy_header = DEFAULT_PROXY_HEADER
	defer root._env.late = late_bridge_for(S) // env_prepare below makes a new environment.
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
