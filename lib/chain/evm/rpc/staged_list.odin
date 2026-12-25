package evm_rpc

import "base:runtime"

// Staged_List keeps up to N valid elements on the stack, then moves once to a
// heap slice sized from the decoded reply bytes. It owns the element storage;
// callers destroy element contents through staged_list_view before release.
// max_end is where the list can end at the latest; a list nested in many elements
// passes its own start instead, so it never reserves for the rest of the reply.
Staged_List :: struct($T: typeid, $N: int) {
	stack:     [N]T,
	heap:      []T,
	count:     int,
	allocator: runtime.Allocator,
	start_pos: int,
	max_end:   int,
}

@(private)
staged_list_init :: #force_inline proc(
	l: ^Staged_List($T, $N),
	allocator: runtime.Allocator,
	start_pos, max_end: int,
) {
	l.heap = nil
	l.count = 0
	l.allocator = allocator
	l.start_pos = start_pos
	l.max_end = max_end
}

// staged_list_view exposes the valid elements so callers can destroy them.
@(private, require_results)
staged_list_view :: #force_inline proc(l: ^Staged_List($T, $N)) -> []T {
	if l.heap != nil {
		return l.heap[:l.count]
	}
	return l.stack[:l.count]
}

// staged_list_capacity grows by half, or straight to the number of elements the
// rest of the reply holds at the average size seen so far. Only decoded elements
// count, so a hostile reply cannot inflate it.
@(private, require_results)
staged_list_capacity :: proc(l: ^Staged_List($T, $N), new_count, cursor_pos: int) -> int {
	capacity := new_count + new_count / 2
	used := cursor_pos - l.start_pos
	remaining := l.max_end - cursor_pos
	if used > 0 && remaining > 0 {
		estimate := u64(new_count) + u64(remaining) * u64(new_count) / u64(used)
		capacity = max(capacity, int(min(estimate, u64(max(int)))))
	}
	return capacity
}

// staged_list_push appends value. On false the list is unchanged and still owns
// only the previous elements; the caller still owns value.
@(private, require_results)
staged_list_push :: #force_inline proc(
	l: ^Staged_List($T, $N),
	value: T,
	cursor_pos: int,
) -> bool {
	if l.heap == nil && l.count < len(l.stack) {
		l.stack[l.count] = value
		l.count += 1
		return true
	}
	return staged_list_push_heap(l, value, cursor_pos)
}

@(private, require_results)
staged_list_push_heap :: proc(
	l: ^Staged_List($T, $N),
	value: T,
	cursor_pos: int,
) -> bool {
	new_count := l.count + 1
	if l.heap == nil {
		capacity := staged_list_capacity(l, new_count, cursor_pos)
		mem, aerr := non_zero_make([]T, capacity, l.allocator)
		if aerr != nil {
			return false
		}
		copy(mem[:l.count], l.stack[:l.count])
		mem[l.count] = value
		l.heap = mem
		l.count = new_count
		return true
	}
	if l.count < len(l.heap) {
		l.heap[l.count] = value
		l.count = new_count
		return true
	}
	capacity := staged_list_capacity(l, new_count, cursor_pos)
	data, rerr := runtime.non_zero_mem_resize(
		rawptr(raw_data(l.heap)),
		len(l.heap) * size_of(T),
		capacity * size_of(T),
		align_of(T),
		l.allocator,
	)
	if rerr != nil {
		return false
	}
	l.heap = ([^]T)(raw_data(data))[:capacity]
	l.heap[l.count] = value
	l.count = new_count
	return true
}

// staged_list_finish returns an exact-size slice owned by the caller. On false
// the list still owns all elements for cleanup.
@(private, require_results)
staged_list_finish :: proc(l: ^Staged_List($T, $N)) -> ([]T, bool) {
	if l.count == 0 {
		return nil, true
	}
	if l.heap == nil {
		out, aerr := non_zero_make([]T, l.count, l.allocator)
		if aerr != nil {
			return nil, false
		}
		copy(out, l.stack[:l.count])
		l.count = 0
		return out, true
	}
	count := l.count
	capacity := len(l.heap)
	if capacity == count {
		out := l.heap[:count]
		l.heap = nil
		l.count = 0
		return out, true
	}
	data, rerr := runtime.non_zero_mem_resize(
		rawptr(raw_data(l.heap)),
		capacity * size_of(T),
		count * size_of(T),
		align_of(T),
		l.allocator,
	)
	if rerr != nil {
		return nil, false
	}
	out := ([^]T)(raw_data(data))[:count]
	l.heap = nil
	l.count = 0
	return out, true
}

// staged_list_release frees only the backing storage, not element contents.
@(private)
staged_list_release :: proc(l: ^Staged_List($T, $N)) {
	if l.heap != nil {
		delete(l.heap, l.allocator)
		l.heap = nil
	}
	l.count = 0
}
