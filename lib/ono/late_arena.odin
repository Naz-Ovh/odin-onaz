package ono

import "core:mem"

// REQ_ARENA_FIRST_CAP is the compact first block of a request arena. Ordinary request heads
// and small middleware data fit in it, so a waiting request does not need its own page.
@(private)
REQ_ARENA_FIRST_CAP :: 640

// REQ_ARENA_GROW_START is the first overflow block size.
@(private)
REQ_ARENA_GROW_START :: 4 * 1024

// Req_Block is one block of a request arena. base is its own allocation, so free_all can keep
// the largest block and move its bytes behind the stable first header.
@(private)
Req_Block :: struct {
	prev:      ^Req_Block,
	base:      [^]u8,
	used:      int,
	cap:       int,
	committed: int,
	reserved:  int,
}

// Req_Arena is the single-thread request arena of a loop or a waiting request. Memory is zeroed
// until used, so an allocation returns its slice without a zero pass.
@(private)
Req_Arena :: struct {
	curr_block: ^Req_Block,
	first:      Req_Block,
	allocator:  mem.Allocator,
	grow:       int,
}

// req_arena_init starts an arena with one compact heap block from allocator.
@(private, require_results)
req_arena_init :: proc(a: ^Req_Arena, allocator: mem.Allocator) -> bool {
	a^ = {}
	a.allocator = allocator
	a.grow = REQ_ARENA_GROW_START
	buf, err := mem.alloc_bytes(REQ_ARENA_FIRST_CAP, 16, allocator)
	if err != nil {
		return false
	}
	a.first = Req_Block{
		base      = ([^]u8)(raw_data(buf)),
		cap       = REQ_ARENA_FIRST_CAP,
		committed = REQ_ARENA_FIRST_CAP,
		reserved  = REQ_ARENA_FIRST_CAP,
	}
	a.curr_block = &a.first
	return true
}

// req_arena_allocator returns the allocator of a request arena.
@(private, require_results)
req_arena_allocator :: proc(a: ^Req_Arena) -> mem.Allocator {
	return mem.Allocator{procedure = req_arena_allocator_proc, data = a}
}

// req_arena_contains tells if p[0:n] lies in the used part of a block of a, so it stays valid
// while a lives and a copy into a would only duplicate it.
@(private)
req_arena_contains :: proc(a: ^Req_Arena, p: rawptr, n: int) -> bool {
	if a == nil || p == nil || n <= 0 {
		return false
	}
	ptr := uintptr(p)
	end := ptr + uintptr(n)
	if end < ptr {
		return false
	}
	for b := a.curr_block; b != nil; b = b.prev {
		if b.base == nil {
			continue
		}
		base := uintptr(b.base)
		if ptr >= base && end <= base + uintptr(b.used) {
			return true
		}
	}
	return false
}

// req_arena_block_free releases the base and, when it is not the embedded first header, the header.
@(private)
req_arena_block_free :: proc(a: ^Req_Arena, b: ^Req_Block, free_header: bool) {
	if b == nil {
		return
	}
	if b.base != nil {
		free(rawptr(b.base), a.allocator)
		b.base = nil
	}
	b.cap, b.committed, b.reserved, b.used = 0, 0, 0, 0
	if free_header {
		free(b, a.allocator)
	}
}

// req_arena_destroy frees every block and keeps the allocator, so an arena without a block
// takes a block again at its next checked allocation.
@(private)
req_arena_destroy :: proc(a: ^Req_Arena) {
	if a == nil {
		return
	}
	b := a.curr_block
	for b != nil {
		prev := b.prev
		req_arena_block_free(a, b, b != &a.first)
		b = prev
	}
	a.first = Req_Block{}
	a.curr_block = nil
	a.grow = REQ_ARENA_GROW_START
}

// req_arena_free_all frees all but the largest block and resets its used bytes to zero.
@(private)
req_arena_free_all :: proc(a: ^Req_Arena) {
	if a == nil || a.curr_block == nil {
		return
	}
	// The common case is the first block alone: zero its used bytes and rewind.
	if a.curr_block == &a.first && a.first.prev == nil {
		if a.first.used > 0 && a.first.base != nil {
			mem.zero(a.first.base, a.first.used)
		}
		a.first.used = 0
		a.grow = REQ_ARENA_GROW_START
		return
	}
	kept := a.curr_block
	for b := a.curr_block; b != nil; b = b.prev {
		if b.cap > kept.cap {
			kept = b
		}
	}
	if kept.used > 0 && kept.base != nil {
		mem.zero(kept.base, kept.used)
	}
	kept_base, kept_cap := kept.base, kept.cap
	kept_committed, kept_reserved := kept.committed, kept.reserved
	kept_is_first := kept == &a.first
	for b := a.curr_block; b != nil; {
		prev := b.prev
		if b == kept {
			if !kept_is_first {
				b.base = nil
				free(b, a.allocator)
			}
		} else {
			req_arena_block_free(a, b, b != &a.first)
		}
		b = prev
	}
	if !kept_is_first {
		a.first = Req_Block{
			base      = kept_base,
			cap       = kept_cap,
			committed = kept_committed,
			reserved  = kept_reserved,
		}
	} else {
		a.first.prev = nil
		a.first.used = 0
	}
	a.curr_block = &a.first
	a.grow = REQ_ARENA_GROW_START
}

// req_arena_committed sums the bytes of all blocks of an arena.
@(private, require_results)
req_arena_committed :: proc(a: ^Req_Arena) -> int {
	total := 0
	if a == nil {
		return 0
	}
	for b := a.curr_block; b != nil; b = b.prev {
		total += b.committed
	}
	return total
}

// req_arena_new_block adds a chained block big enough for need bytes.
@(private, require_results)
req_arena_new_block :: proc(a: ^Req_Arena, need, alignment: int) -> (^Req_Block, mem.Allocator_Error) {
	cap := max(need, a.grow)
	if cap < REQ_ARENA_FIRST_CAP {
		cap = REQ_ARENA_FIRST_CAP
	}
	align := max(16, alignment)
	block, berr := new(Req_Block, a.allocator)
	if berr != nil {
		return nil, berr
	}
	buf, merr := mem.alloc_bytes(cap, align, a.allocator)
	if merr != nil {
		free(block, a.allocator)
		return nil, merr
	}
	block^ = Req_Block{
		prev      = a.curr_block,
		base      = ([^]u8)(raw_data(buf)),
		cap       = cap,
		committed = cap,
		reserved  = cap,
	}
	a.curr_block = block
	if a.grow <= max(int) / 2 {
		a.grow *= 2
	}
	return block, nil
}

// req_arena_alloc returns aligned zeroed memory from a request arena.
@(private, require_results)
req_arena_alloc :: proc(a: ^Req_Arena, size, alignment: int) -> ([]u8, mem.Allocator_Error) {
	if a == nil || size < 0 {
		return nil, .Out_Of_Memory
	}
	if size == 0 {
		return nil, nil
	}
	align := max(alignment, 1)
	if align & (align - 1) != 0 {
		return nil, .Out_Of_Memory
	}
	need_total := size
	if align - 1 > max(int) - size {
		return nil, .Out_Of_Memory
	}
	b := a.curr_block
	if b != nil && b.base != nil {
		remaining := b.cap - b.used
		ptr := uintptr(b.base) + uintptr(b.used)
		pad := int((uintptr(align) - (ptr & uintptr(align - 1))) & uintptr(align - 1))
		if pad <= remaining && size <= remaining - pad {
			off := b.used + pad
			b.used = off + size
			return b.base[off:][:size], nil
		}
	}
	need_total += align - 1
	nb, berr := req_arena_new_block(a, need_total, align)
	if berr != nil {
		return nil, berr
	}
	ptr := uintptr(nb.base)
	pad := int((uintptr(align) - (ptr & uintptr(align - 1))) & uintptr(align - 1))
	off := pad
	nb.used = off + size
	return nb.base[off:][:size], nil
}

// req_arena_resize keeps the last allocation in place when it can and copies otherwise.
@(private)
req_arena_resize :: proc(
	a: ^Req_Arena,
	old_memory: rawptr,
	old_size, size, alignment: int,
) -> ([]u8, mem.Allocator_Error) {
	if old_memory == nil {
		return req_arena_alloc(a, size, alignment)
	}
	align := max(alignment, 1)
	aligned := uintptr(old_memory) & uintptr(align - 1) == 0
	if size == old_size && aligned {
		return ([^]u8)(old_memory)[:size], nil
	}
	if size == 0 {
		return nil, .Mode_Not_Implemented
	}
	b := a.curr_block
	if aligned && b != nil && b.base != nil {
		base := uintptr(b.base)
		ptr := uintptr(old_memory)
		if ptr >= base && ptr < base + uintptr(b.used) {
			start := int(ptr - base)
			old_end := start + old_size
			new_end := start + size
			if start < old_end && old_end == b.used && new_end <= b.cap {
				if size > old_size {
					b.used = new_end
					return b.base[start:][:size], nil
				}
				if old_end > new_end {
					mem.zero(rawptr(uintptr(b.base) + uintptr(new_end)), old_end - new_end)
				}
				b.used = new_end
				return b.base[start:][:size], nil
			}
		}
	}
	if aligned && size < old_size {
		return ([^]u8)(old_memory)[:size], nil
	}
	new_memory, err := req_arena_alloc(a, size, alignment)
	if err != nil {
		return nil, err
	}
	copy(new_memory, ([^]u8)(old_memory)[:min(old_size, size)])
	return new_memory, nil
}

// req_arena_allocator_proc is the Allocator procedure of a request arena.
@(private)
req_arena_allocator_proc :: proc(
	allocator_data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> (data: []u8, err: mem.Allocator_Error) {
	_ = location
	a := cast(^Req_Arena)allocator_data
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed:
		return req_arena_alloc(a, size, alignment)
	case .Free:
		err = .Mode_Not_Implemented
	case .Free_All:
		req_arena_free_all(a)
	case .Resize, .Resize_Non_Zeroed:
		return req_arena_resize(a, old_memory, old_size, size, alignment)
	case .Query_Features:
		set := (^mem.Allocator_Mode_Set)(old_memory)
		if set != nil {
			set^ = {.Alloc, .Alloc_Non_Zeroed, .Free_All, .Resize, .Query_Features}
		}
	case .Query_Info:
		err = .Mode_Not_Implemented
	}
	return
}
