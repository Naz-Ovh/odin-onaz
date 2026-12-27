package prepare

import "core:mem"
import "core:strings"
import "core:sync"
import "onaz:net/loop"

// Internal: the per-loop part of a built-in middleware. make runs on first use in a request, start at loop
// startup, drain at shutdown, sweep at each timeout sweep, destroy while the loop is still alive.
Loop_Part :: struct {
	make:    proc(data: rawptr, allocator: mem.Allocator) -> rawptr,
	start:   proc(data: rawptr, state: rawptr, lp: ^loop.Loop) -> loop.Error,
	drain:   proc(data, state: rawptr),
	sweep:   proc(data, state: rawptr),
	destroy: proc(data, state: rawptr, allocator: mem.Allocator),
	// label runs at startup with all route patterns of the app that serves; Route_Pattern.series is an index into them.
	label:   proc(data: rawptr, patterns: []string, allocator: mem.Allocator) -> (problem: string),
}

// Internal: one registered Loop_Part with its prepared data and slot number.
Loop_Part_Entry :: struct {
	slot: int,
	data: rawptr,
	part: Loop_Part,
}

// Internal: the next loop part slot number. Only uniqueness matters.
loop_slot_next: int

// Internal: what a prepare procedure gets: the prepare arena, the app allocator, the loop-part list, option pointers.
Prepare_Env :: struct {
	allocator:     mem.Allocator,
	app_allocator: mem.Allocator,
	loop_parts:    ^[dynamic]Loop_Part_Entry,
	cors_options:  rawptr,
	zstd_options:  rawptr,
}

// Internal: the result of a prepare procedure: data, or a problem text that becomes an app_error.
Prepared :: struct {
	data:    rawptr,
	problem: string,
	purge:   proc(data: rawptr, prefix: string),
	destroy: proc(data: rawptr),
}

// Internal: allocates a zero T in the prepare arena. On failure the Prepared carries the problem text.
prepared_new :: proc(env: ^Prepare_Env, $T: typeid) -> (^T, Prepared) {
	data, err := new(T, env.allocator)
	if err != nil {
		return nil, Prepared{problem = "out of memory"}
	}
	return data, Prepared{data = data}
}

// Internal: copies s into allocator. An empty s stays empty. False when the copy fails.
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

// Internal: copies every text of list into allocator. False when a copy fails.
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

// Internal: registers a loop part for data and returns its slot. False for no env or no memory.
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
