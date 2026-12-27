package ono

import "core:mem"
import "core:sync"

// Loop_Part is the per-loop part of a built-in middleware. make runs on the loop thread when the
// middleware first asks for its state in a request; sweep runs at each timeout sweep; destroy runs
// after the last connection of the loop is gone.
Loop_Part :: struct {
	make:    proc(data: rawptr, allocator: mem.Allocator) -> rawptr,
	sweep:   proc(data, state: rawptr),
	destroy: proc(data, state: rawptr, allocator: mem.Allocator),
	// label runs at startup with all route patterns of the app that serves; Route_Pattern.series is an index into them.
	label:   proc(data: rawptr, patterns: []string, allocator: mem.Allocator) -> (problem: string),
}

// Loop_Part_Entry is one registered part. Its slot is unique in the process, because the middleware
// of a mounted app runs on the loops of the outer app.
@(private)
Loop_Part_Entry :: struct {
	slot: int,
	data: rawptr,
	part: Loop_Part,
}

@(private)
loop_slot_next: int

// Loop_Run is what one loop owns: one state pointer for each registered part.
@(private)
Loop_Run :: struct {
	states:    []rawptr,
	parts:     []Loop_Part_Entry,
	allocator: mem.Allocator,
	late_loop: ^Late_Loop,
	live_loop: ^Live_Loop,
}

// loop_part_add registers the per-loop part of one prepared middleware and returns its slot.
loop_part_add :: proc(env: ^Prepare_Env, data: rawptr, part: Loop_Part) -> (slot: int, ok: bool) {
	if env == nil || env.loop_parts == nil {
		return -1, false
	}
	slot = sync.atomic_add_explicit(&loop_slot_next, 1, .Relaxed) // Only the number must be unique; it orders nothing.
	if _, err := append(env.loop_parts, Loop_Part_Entry{slot = slot, data = data, part = part}); err != nil {
		return -1, false
	}
	return slot, true
}

// loop_state returns the state of slot on this request's loop, making it now when it is new.
loop_state :: proc(r: ^Request, slot: int) -> rawptr {
	if r == nil || r._loops == nil || slot < 0 || slot >= len(r._loops.states) {
		return nil
	}
	if state := r._loops.states[slot]; state != nil {
		return state
	}
	return loop_state_make(r._loops, slot)
}

@(private)
loop_state_make :: #force_no_inline proc(run: ^Loop_Run, slot: int) -> rawptr {
	for entry in run.parts {
		if entry.slot == slot && entry.part.make != nil {
			run.states[slot] = entry.part.make(entry.data, run.allocator)
			return run.states[slot]
		}
	}
	return nil
}

// mw_loop_run_init gives one loop its state slot table.
@(private)
mw_loop_run_init :: proc(run: ^Loop_Run, parts: []Loop_Part_Entry, allocator: mem.Allocator) -> bool {
	run.parts = parts
	run.allocator = allocator
	run.states = nil
	slots := 0
	for entry in parts {
		slots = max(slots, entry.slot + 1)
	}
	if slots == 0 {
		return true
	}
	states, err := make([]rawptr, slots, allocator)
	if err != nil {
		return false
	}
	run.states = states
	return true
}

// mw_loop_run_sweep flushes what waits on the states this loop has made.
@(private)
mw_loop_run_sweep :: proc(run: ^Loop_Run) {
	if run == nil {
		return
	}
	for entry in run.parts {
		state := run.states[entry.slot]
		if state != nil && entry.part.sweep != nil {
			entry.part.sweep(entry.data, state)
		}
	}
}

// mw_loop_run_destroy destroys every state of a loop and frees its slot table.
@(private)
mw_loop_run_destroy :: proc(run: ^Loop_Run) {
	if run == nil {
		return
	}
	alloc := run.allocator
	if run.states != nil {
		for entry in run.parts {
			state := run.states[entry.slot]
			if state != nil && entry.part.destroy != nil {
				entry.part.destroy(entry.data, state, alloc)
			}
		}
		delete(run.states, alloc)
	}
	run^ = {}
}

// loop_parts_compile collects the parts of the app and of all mounted apps, and gives the ones that
// ask for it the list of all route patterns. The mounted apps are compiled before.
@(private)
loop_parts_compile :: proc(root: ^App($S)) -> bool {
	clear(&root._loop_tree)
	_, err := append(&root._loop_tree, ..root._loop_parts[:])
	for &m in root.mounts {
		if m.loop_tree == nil {
			continue
		}
		next: for entry in m.loop_tree(m.sub) {
			for old in root._loop_tree {
				if old.slot == entry.slot {
					continue next // The same inner app is mounted twice.
				}
			}
			if _, aerr := append(&root._loop_tree, entry); aerr != nil {
				err = aerr
			}
		}
	}
	if err != nil {
		app_note(root, "middleware", "state per loop", "out of memory")
		return false
	}
	for entry in root._loop_tree {
		if entry.part.label == nil {
			continue
		}
		env, ok := prepare_env(root)
		if !ok {
			return false
		}
		patterns, problem := route_patterns_collect(root, env.allocator)
		if len(problem) == 0 {
			problem = loop_parts_label(root, patterns)
		}
		if len(problem) > 0 {
			app_note(root, "middleware", "route patterns", problem)
			return false
		}
		return true
	}
	return true
}

// loop_parts_label hands the route patterns to the middleware of the app and of its mounted apps.
@(private)
loop_parts_label :: proc(root: ^App($S), patterns: []string) -> (problem: string) {
	for entry in root._loop_parts {
		if entry.part.label == nil {
			continue
		}
		env, ok := prepare_env(root)
		if !ok {
			return "out of memory"
		}
		if problem = entry.part.label(entry.data, patterns, env.allocator); len(problem) > 0 {
			return problem
		}
	}
	for &m in root.mounts {
		if m.label_parts != nil {
			if problem = m.label_parts(m.sub, patterns); len(problem) > 0 {
				return problem
			}
		}
	}
	return ""
}

// route_patterns_collect lists every distinct route pattern of the app and its host views, in the order
// of registration, and gives each route its place in that list.
@(private)
route_patterns_collect :: proc(root: ^App($S), allocator: mem.Allocator) -> (patterns: []string, problem: string) {
	seen := make(map[string]int, len(root.routes) + 1, allocator)
	list := make([dynamic]string, 0, len(root.routes), allocator)
	if err := route_patterns_add(&root.routes, &seen, &list); err != nil {
		return nil, "out of memory"
	}
	for &host in root.hosts {
		if err := route_patterns_add(&host.routes, &seen, &list); err != nil {
			return nil, "out of memory"
		}
	}
	return list[:], ""
}

@(private)
route_patterns_add :: proc(routes: ^[dynamic]Route_Record($S), seen: ^map[string]int, list: ^[dynamic]string) -> mem.Allocator_Error {
	for &route in routes {
		if len(route.pattern) == 0 {
			continue
		}
		if index, found := seen[route.pattern]; found {
			route.series = index
			continue
		}
		route.series = len(list)
		append(list, route.pattern) or_return
		seen[route.pattern] = route.series
	}
	return nil
}
