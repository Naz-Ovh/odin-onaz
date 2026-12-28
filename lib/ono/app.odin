package ono

import "core:strings"
import "core:sync"
import ono_upload "onaz:ono/upload"

@(private)
app_root :: proc(a: ^App($S)) -> ^App(S) {
	if a == nil {
		return nil
	}
	if a._root != nil {
		return a._root
	}
	return a
}

// app_writable tells whether a change to the app is still allowed: not after start. It notes the
// problem under what and subject, so app_error says why the setup failed.
@(private)
app_writable :: proc(root: ^App($S), what, subject: string) -> bool {
	if root == nil {
		return false
	}
	if sync.atomic_load(&root._started) > 0 {
		app_note(root, what, subject, "the app is already started")
		return false
	}
	return true
}

// app_init creates an App that owns state, its router and its setup allocations in allocator. The option lists
// are copied, so opts may live on the stack. A wrong option is noted for app_error; there is no error return.
// Memory: free with app_destroy(&app). The app keeps no copy of state beyond the value given.
// Use: app := ono.app_init(App_State, App_State{name = "onaz"}); defer ono.app_destroy(&app)
// See: app_destroy, App_Options, start
app_init :: proc($State: typeid, state: State, opts := App_Options{}, allocator := context.allocator) -> App(State) {
	a: App(State)
	a.allocator = allocator
	a.options = opts
	a.state = state
	a._group_id = -1
	router_init(&a.router, allocator)
	a.routes = make([dynamic]Route_Record(State), 0, 8, allocator)
	a.groups = make([dynamic]Group_Record(State), 0, 4, allocator)
	a.static_mounts = make([dynamic]Static_Mount, 0, 2, allocator)
	a.mw_items = make([dynamic]Mw_Item(State), 0, 4, allocator)
	a.global_ids = make([dynamic]int, 0, 4, allocator)
	a.mounts = make([dynamic]Mount_Record(State), 0, 0, allocator)
	a._loop_parts = make([dynamic]Loop_Part_Entry, 0, 0, allocator)
	a._loop_tree = make([dynamic]Loop_Part_Entry, 0, 0, allocator)
	a._late_loops = make([dynamic]^Late_Loop, 0, 0, allocator)
	a._live_loops = make([dynamic]^Live_Loop, 0, 0, allocator)
	a._channels = channel_registry_make(allocator)
	a._url_redirect_targets = make([dynamic]string, 0, 0, allocator)
	a._url_redirect_statuses = make([dynamic]u16, 0, 0, allocator)
	a._url_rewrite_targets = make([dynamic]string, 0, 0, allocator)
	blocking_options_check(&a)
	async_options_check(&a)
	files_options_check(&a)
	a._files_track.limit = a.options.max_file_uploads
	options_prepare(&a)
	a._mw_purges = make([dynamic]Purge_Hook, 0, 0, allocator)
	a._mw_destroys = make([dynamic]Destroy_Hook, 0, 0, allocator)
	return a
}

// app_destroy releases every route, group, compiled chain and router entry of the app. It waits for running
// post_files cleanup jobs. On a group view it only clears the view. A nil app does nothing.
// Memory: frees the app allocator memory it owns; the user State value is not freed by itself. Stop a server first.
// Use: defer ono.app_destroy(&app). See: app_init, stop, shutdown
app_destroy :: proc(a: ^App($State)) {
	if a == nil {
		return
	}
	if a._root != nil {
		a^ = {}
		return
	}
	alloc := a.allocator
	if alloc.procedure == nil {
		alloc = context.allocator
	}
	// Open stores get their cleanup job while the pool is still open; the pool
	// then runs them, and only the empty tracker may go with the app.
	ono_upload.tracker_handoff_cleanup_all(&a._files_track)
	blocking_app_destroy(a)
	ono_upload.tracker_wait(&a._files_track)
	routes_destroy(&a.routes, alloc)
	for &group in a.groups {
		delete(group.mw_ids)
		if len(group.prefix) > 0 {
			delete(group.prefix, alloc)
		}
	}
	delete(a.groups)
	for &mount in a.static_mounts {
		if len(mount.prefix) > 0 {
			delete(mount.prefix, alloc)
		}
		if len(mount.root_dir) > 0 {
			delete(mount.root_dir, alloc)
		}
	}
	delete(a.static_mounts)
	delete(a.global_ids)
	chains_destroy(a, alloc)
	mw_items_destroy(a)
	mounts_destroy(a, alloc)
	hosts_destroy(a, alloc)
	openapi_destroy(a, alloc)
	ws_app_destroy(a)
	for &named in a.named {
		delete(named.name, alloc)
		delete(named.pattern, alloc)
	}
	delete(a.named)
	delete(a._loop_parts)
	delete(a._loop_tree)
	live_app_destroy(a)
	for ll in a._late_loops {
		late_loop_destroy(ll)
	}
	delete(a._late_loops)
	a._late_loops = nil
	url_rules_destroy(a, alloc)
	router_destroy(&a.router)
	a^ = {}
}

// use adds middleware to a root app (all routes) or a group view (its routes only, from now on).
// Each value is a procedure or a built-in settings struct, such as middleware.Cors{...}.
// Fails: a nil app, a wrong setting, or a call after start is noted for app_error; start
// then returns .Invalid. Settings are checked and copied at once, so they may be on the stack.
// Memory: prepared in the app until app_destroy. See: group, group_use, route, every, some
use :: proc(a: ^App($S), mws: ..Middleware(S)) {
	root := app_root(a)
	if root == nil {
		return
	}
	if !app_writable(root, "middleware", "use") {
		return
	}
	if a._root != nil && a._group_id >= 0 {
		if a._group_id < len(root.groups) {
			mw_register_all(root, &root.groups[a._group_id].mw_ids, mws)
			_ = blocking_ids_check(root, root.global_ids[:], root.groups[a._group_id].mw_ids[:])
			root.compiled = false
		}
		return
	}
	mw_register_all(root, &root.global_ids, mws)
	_ = blocking_ids_check(root, root.global_ids[:])
	root.compiled = false
}

// on_error installs the handler called when a handler returns an Http_Error. Its answer is
// final: on_answer hooks run after it. Without one, the error is sent as plain text.
// Fails: a nil app or a call after start is noted for app_error and installs nothing.
// See: on_not_found, err, Http_Error
on_error :: proc(a: ^App($S), fn: proc(c: ^Ctx(S), err: Http_Error) -> Res) {
	root := app_root(a)
	if root == nil {
		return
	}
	if !app_writable(root, "error handler", "on_error") {
		return
	}
	root.error_handler = fn
	if root.compiled {
		app_flags_compute(root)
	}
}

// on_not_found installs the handler called when no route matches the path (404). Group
// middleware of the longest matching prefix still runs around it.
// Fails: a nil app or a call after start is noted for app_error and installs nothing.
// See: on_error
on_not_found :: proc(a: ^App($S), fn: proc(c: ^Ctx(S)) -> Res) {
	root := app_root(a)
	if root == nil {
		return
	}
	if !app_writable(root, "not found handler", "on_not_found") {
		return
	}
	root.not_found_handler = fn
	root.compiled = false
}

// group creates a view whose routes get prefix in front, plus the given middleware. Odin has no generic type
// aliases, so the view is an App(State) whose _root points at the owning app. A group of a group joins prefixes.
// Fails: a nil app returns an empty view; after start a bad view whose routes are refused. Noted for app_error.
// Memory: prefix is copied into the app; the view owns nothing. Settings structs are copied at once.
// See: group_use, route, use
group :: proc(a: ^App($S), prefix: string, mws: ..Middleware(S)) -> App(S) {
	root := app_root(a)
	if root == nil {
		return {}
	}
	if !app_writable(root, "group", prefix) {
		bad: App(S)
		bad.allocator = root.allocator
		bad._root = root
		bad._bad = true
		return bad
	}
	parent_id := -1
	base_prefix := prefix
	prefix_builder: strings.Builder
	joined := false
	if a._root != nil && a._group_id >= 0 {
		parent_id = a._group_id
		if len(a.prefix) > 0 && a.prefix != "/" {
			prefix_builder = strings.builder_make(root.allocator)
			base_prefix, joined = join_group_pattern(a.prefix, prefix, &prefix_builder)
		}
	}
	prefix_copy, perr := strings.clone(base_prefix, root.allocator)
	if joined {
		strings.builder_destroy(&prefix_builder)
	}
	if perr != nil {
		prefix_copy = ""
		app_note(root, "group", prefix, "out of memory")
	}
	group_check_prefix(root, prefix_copy)
	parent_count := 0
	if parent_id >= 0 && parent_id < len(root.groups) {
		parent_count = len(root.groups[parent_id].mw_ids)
	}
	record := Group_Record(S){
		prefix = prefix_copy,
		mw_ids = make([dynamic]int, 0, max(parent_count + len(mws), 1), root.allocator),
		host = a._host,
	}
	if parent_id >= 0 && parent_id < len(root.groups) {
		// A group shares the registered middleware of its parent, so each is one instance.
		append(&record.mw_ids, ..root.groups[parent_id].mw_ids[:])
	}
	mw_register_all(root, &record.mw_ids, mws)
	id := len(root.groups)
	append(&root.groups, record)
	_ = blocking_ids_check(root, root.global_ids[:], root.groups[id].mw_ids[:])
	view: App(S)
	view.allocator = root.allocator
	view._root = root
	view.prefix = prefix_copy
	view._group_id = id
	view._host = a._host
	view._bad = a._bad
	return view
}

// group_use adds middleware to a group view. Routes registered after the call get it;
// earlier routes of the group do not. On a root app it is use.
// Fails: as use. See: use, group, route
group_use :: proc(g: ^App($S), mws: ..Middleware(S)) {
	use(g, ..mws)
}

// Internal: one form of route. Creates the group view and calls setup(r) once.
route_void :: proc(a: ^App($S), prefix: string, setup: proc(r: ^App(S))) {
	if a == nil || setup == nil {
		return
	}
	r := group(a, prefix)
	setup(&r)
}

// Internal: one form of route. Creates the group view and calls setup(r, data) once.
route_arg :: proc(a: ^App($S), prefix: string, setup: proc(r: ^App(S), data: $D), data: D) {
	if a == nil || setup == nil {
		return
	}
	r := group(a, prefix)
	setup(&r, data)
}

// Internal: one form of route. Creates the group view, calls setup(r) and returns its result.
route_ret :: proc(a: ^App($S), prefix: string, setup: proc(r: ^App(S)) -> $R) -> R {
	if a == nil || setup == nil {
		return {}
	}
	r := group(a, prefix)
	return setup(&r)
}

// Internal: one form of route. Creates the group view, calls setup(r, data), returns its result.
route_arg_ret :: proc(a: ^App($S), prefix: string, setup: proc(r: ^App(S), data: $D) -> $R, data: D) -> R {
	if a == nil || setup == nil {
		return {}
	}
	r := group(a, prefix)
	return setup(&r, data)
}

// route creates a group for prefix and calls setup with its view, so routes and scoped middleware live in their
// own procedure. setup may take one data value and may return a value, which route then returns.
// Fails: a nil app or setup does nothing (return forms give the zero value). After start: app_error via group.
// Memory: the group and its settings live in the app until app_destroy. See: group, use, get
// Use: ono.route(&app, "/api", user_routes)
route :: proc{
	route_void,
	route_arg,
	route_ret,
	route_arg_ret,
}

@(private)
join_group_pattern :: proc(prefix, pattern: string, builder: ^strings.Builder) -> (string, bool) {
	if len(prefix) == 0 || prefix == "/" {
		if prefix == "/" && (len(pattern) == 0 || pattern[0] != '/') {
			strings.write_byte(builder, '/')
			strings.write_string(builder, pattern)
			return strings.to_string(builder^), true
		}
		return pattern, false
	}
	strings.write_string(builder, prefix)
	if len(pattern) == 0 {
		return strings.to_string(builder^), true
	}
	if prefix[len(prefix) - 1] == '/' {
		if pattern[0] == '/' {
			strings.write_string(builder, pattern[1:])
		} else {
			strings.write_string(builder, pattern)
		}
	} else {
		if pattern[0] == '/' {
			strings.write_string(builder, pattern)
		} else {
			strings.write_byte(builder, '/')
			strings.write_string(builder, pattern)
		}
	}
	return strings.to_string(builder^), true
}
