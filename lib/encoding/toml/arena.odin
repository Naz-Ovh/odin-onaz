// Geometric 64 KiB bump arena with tail in-place growth for teptris-ported DOM
// and string allocations, backed by an explicit runtime.Allocator.
package toml

import "base:runtime"
import "core:mem"

ARENA_BLOCK_SIZE :: 64 * 1024
ARENA_ALIGN      :: 16

@(private)
Arena_Block :: struct {
	next: ^Arena_Block,
	data: []u8,
	used: int,
}

@(private)
Arena :: struct {
	head:  ^Arena_Block,
	alloc: runtime.Allocator,
}

@(private, require_results)
round_up_align :: proc(n, align: int) -> int {
	return (n + align - 1) & ~(align - 1)
}

@(private)
arena_init :: proc(a: ^Arena, allocator := context.allocator) {
	a.head = nil
	a.alloc = allocator
}

@(private, require_results)
arena_backing :: proc(a: ^Arena) -> runtime.Allocator {
	if a != nil && a.alloc.procedure != nil {
		return a.alloc
	}
	return context.allocator
}

@(private, require_results)
arena_new_block :: proc(a: ^Arena, cap: int) -> (^Arena_Block, bool) {
	backing := arena_backing(a)
	b, berr := new(Arena_Block, backing)
	if berr != nil || b == nil {
		return nil, false
	}
	buf, derr := make([]u8, cap, backing)
	if derr != nil {
		free(b, backing)
		return nil, false
	}
	b.next = a.head
	b.data = buf
	b.used = 0
	a.head = b
	return b, true
}

// arena_alloc_bytes carves a 16-byte aligned zeroed byte slice from a.
@(private, require_results)
arena_alloc_bytes :: proc(a: ^Arena, size: int) -> ([]u8, bool) {
	if size <= 0 {
		return nil, true
	}
	need := round_up_align(size, ARENA_ALIGN)
	b := a.head
	if b != nil && b.used + need <= len(b.data) {
		out := b.data[b.used : b.used + size]
		b.used += need
		return out, true
	}
	cap := ARENA_BLOCK_SIZE
	if need > cap {
		cap = need
	}
	if b != nil && len(b.data) * 2 > cap {
		cap = len(b.data) * 2
	}
	nb, ok := arena_new_block(a, cap)
	if !ok {
		return nil, false
	}
	out := nb.data[0:size]
	nb.used = need
	return out, true
}

// arena_alloc_node allocates one zero-initialized Node inside a.
@(private, require_results)
arena_alloc_node :: proc(a: ^Arena) -> (^Node, bool) {
	raw, ok := arena_alloc_bytes(a, size_of(Node))
	if !ok || len(raw) < size_of(Node) {
		return nil, false
	}
	// arena_alloc_bytes aligns to 16 >= align_of(Node) and zeroes the block.
	n := (^Node)(raw_data(raw))
	n^ = {}
	return n, true
}

@(private, require_results)
arena_alloc_slice :: proc(a: ^Arena, $T: typeid, count: int) -> ([]T, bool) {
	if count <= 0 {
		return nil, true
	}
	bytes, ok := arena_alloc_bytes(a, count * size_of(T))
	if !ok {
		return nil, false
	}
	// Backing buffer is 16-byte aligned and zeroed by make([]u8).
	return ([^]T)(raw_data(bytes))[:count], true
}

// arena_grow_slice grows slice old to new_count elements (in place if at block tail).
@(private, require_results)
arena_grow_slice :: proc(a: ^Arena, $T: typeid, old: []T, used, new_count: int) -> ([]T, bool) {
	if new_count <= len(old) {
		return old, true
	}
	b := a.head
	if b != nil && len(old) > 0 {
		old_need := round_up_align(len(old) * size_of(T), ARENA_ALIGN)
		new_need := round_up_align(new_count * size_of(T), ARENA_ALIGN)
		old_ptr := uintptr(raw_data(old))
		tail_ptr := uintptr(raw_data(b.data)) + uintptr(b.used - old_need)
		if old_ptr == tail_ptr && b.used - old_need + new_need <= len(b.data) {
			b.used = b.used - old_need + new_need
			grown := ([^]T)(raw_data(old))[:new_count]
			for i in len(old) ..< new_count {
				grown[i] = {}
			}
			return grown, true
		}
	}
	fresh, ok := arena_alloc_slice(a, T, new_count)
	if !ok {
		return nil, false
	}
	if used > 0 {
		copy(fresh[:used], old[:used])
	}
	return fresh, true
}

@(private, require_results)
arena_copy_str :: proc(a: ^Arena, s: string) -> (string, bool) {
	if len(s) == 0 {
		return "", true
	}
	buf, ok := arena_alloc_bytes(a, len(s))
	if !ok {
		return "", false
	}
	mem.copy(raw_data(buf), raw_data(s), len(s))
	return string(buf), true
}

@(private)
arena_destroy :: proc(a: ^Arena) {
	backing := arena_backing(a)
	b := a.head
	for b != nil {
		next := b.next
		delete(b.data, backing)
		free(b, backing)
		b = next
	}
	a.head = nil
}
