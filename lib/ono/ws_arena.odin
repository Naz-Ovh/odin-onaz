package ono

// WS_SWEEP_MAX_FREE bounds how many idle taken request arenas one sweep releases.
@(private)
WS_SWEEP_MAX_FREE :: 256

// ws_loop_sweep frees taken request arenas that stayed idle for a sweep.
@(private)
ws_loop_sweep :: proc(l: ^Ws_Loop) {
	if l == nil {
		return
	}
	l.sweeps += 1
	freed := 0
	prev: ^Arena_Box
	for box := l.arena_free; box != nil; {
		next_map := box.next_free
		if freed < WS_SWEEP_MAX_FREE && box.released != l.sweeps {
			req_arena_destroy(&box.arena)
			free(box, l.allocator)
			freed += 1
			if prev != nil {
				prev.next_free = next_map
			} else {
				l.arena_free = next_map
			}
		} else {
			prev = box
		}
		box = next_map
	}
	ws_rooms_sweep(l)
	ws_topics_sweep(l)
}

// ws_loop_arena_take returns an idle taken-request arena or makes one. Loop thread only.
@(private, require_results)
ws_loop_arena_take :: proc(l: ^Ws_Loop) -> (^Arena_Box, bool) {
	if l.arena_free != nil {
		box := l.arena_free
		l.arena_free = box.next_free
		box.next_free = nil
		return box, true
	}
	box, err := new(Arena_Box, l.allocator)
	if err != nil || box == nil {
		return nil, false
	}
	box^ = {}
	if !req_arena_init(&box.arena, l.allocator) {
		free(box, l.allocator)
		return nil, false
	}
	return box, true
}

// ws_loop_arena_put returns an arena the connection took. Loop thread only.
@(private)
ws_loop_arena_put :: proc(l: ^Ws_Loop, box: ^Arena_Box) {
	if l == nil || box == nil {
		return
	}
	req_arena_free_all(&box.arena)
	box.released = l.sweeps
	box.next_free = l.arena_free
	l.arena_free = box
}
