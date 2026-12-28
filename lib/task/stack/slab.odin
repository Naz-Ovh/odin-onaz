package task_stack

import "core:sync"

// Slab is one mapping holding SLAB_STACKS stacks, or one stack when a full slab could not be mapped.
Slab :: struct {
	base:    [^]u8,
	count:   i32, // Stacks in the slab; zero in an empty entry.
	in_pool: i32, // Stacks of this slab now in the pool warm or cold list. In an empty entry: the next free_slab. Guarded by the pool lock.
	keep:    bool, // Only used inside pool_trim: a stack that stays warm lies in this slab.
}

// Slab_Unmap is one trimmed slab waiting to be unmapped outside the pool lock.
Slab_Unmap :: struct {
	base: [^]u8,
	size: int,
}

// slab_in_pool_add adjusts one slab's pool-list count; the pool lock must be held.
slab_in_pool_add :: proc(p: ^Pool, slab: i32, delta: i32) {
	if slab >= 0 && int(slab) < len(p.slabs) {
		p.slabs[slab].in_pool += delta
	}
}

// slab_acquire_first maps a new slab outside the lock, registers it, and returns its first stack.
@(require_results)
slab_acquire_first :: proc(p: ^Pool) -> (Stack, Error) {
	base, err := backend_map_slab(p.page_size, p.stack_size, SLAB_STACKS)
	count := i32(SLAB_STACKS)
	if err != nil {
		count = 1
		base, err = backend_map_slab(p.page_size, p.stack_size, 1)
		if err != nil {
			return {}, err
		}
	}
	s, rerr := register_slab(p, base, count)
	if rerr == .None {
		return s, nil
	}
	if count == 1 {
		return {}, rerr
	}
	base1, err1 := backend_map_slab(p.page_size, p.stack_size, 1)
	if err1 != nil {
		return {}, err1
	}
	s1, rerr1 := register_slab(p, base1, 1)
	if rerr1 != nil {
		return {}, rerr1
	}
	return s1, nil
}

// cold_make_room_locked gives the cold list room for total stacks. The pool lock must be held.
cold_make_room_locked :: proc(p: ^Pool, total: int) -> bool {
	if cap(p.cold) >= total {
		return true
	}
	return reserve(&p.cold, max(total, 2 * cap(p.cold))) == nil
}

// register_slab appends a mapped slab to the pool and puts its spare stacks on the cold list.
register_slab :: proc(p: ^Pool, base: [^]u8, count: i32) -> (Stack, Error) {
	sync.lock(&p.lock)
	if p.dead {
		sync.unlock(&p.lock)
		backend_unmap(base, int(count) * p.stack_size)
		return {}, .Unsupported
	}
	if !cold_make_room_locked(p, p.stacks + int(count)) {
		sync.unlock(&p.lock)
		backend_unmap(base, int(count) * p.stack_size)
		return {}, .Out_Of_Memory
	}
	idx := p.free_slab - 1
	if idx >= 0 {
		p.free_slab = p.slabs[idx].in_pool
		p.slabs[idx] = {base = base, count = count}
	} else {
		_, aerr := append(&p.slabs, Slab{base = base, count = count})
		if aerr != nil {
			sync.unlock(&p.lock)
			backend_unmap(base, int(count) * p.stack_size)
			return {}, .Out_Of_Memory
		}
		idx = i32(len(p.slabs) - 1)
	}
	p.stacks += int(count)
	for i in 1 ..< int(count) {
		extra := Stack{
			base = ([^]u8)(uintptr(base) + uintptr(i * p.stack_size)),
			size = i32(p.stack_size),
			slab = idx,
		}
		append(&p.cold, extra)
		p.slabs[idx].in_pool += 1
	}
	sync.unlock(&p.lock)
	return Stack{base = base, size = i32(p.stack_size), slab = idx}, nil
}

// pool_trim gives idle memory of the pool lists back: the pages of all but keep_warm warm stacks, the deep pages of those, and each slab that nobody uses.
pool_trim :: proc(p: ^Pool, keep_warm: int) {
	if p == nil || p.page_size <= 0 {
		return
	}
	idle: [dynamic]Stack // The warm stacks of all slabs that stay, the ones to keep at the end.
	unmaps: [dynamic]Slab_Unmap
	idle.allocator = p.allocator
	unmaps.allocator = p.allocator
	defer delete(idle)
	defer delete(unmaps)
	sync.lock(&p.lock)
	if p.dead || reserve(&idle, len(p.warm)) != nil || reserve(&unmaps, len(p.slabs)) != nil {
		sync.unlock(&p.lock)
		return
	}
	keep := clamp(keep_warm, 0, len(p.warm))
	trim_take_locked(p, keep, &idle, &unmaps)
	sync.unlock(&p.lock)
	// Nobody else can see these stacks and slabs now, so the system calls need no lock.
	drop_to_cold(p, idle[:len(idle) - keep])
	kept := idle[len(idle) - keep:]
	for &s in kept {
		if r := deep_range(p, &s); r.size > 0 {
			// Best effort: if the call fails, the pages simply stay mapped.
			_ = backend_discard(r.addr, r.size)
		}
	}
	for slab in unmaps {
		backend_unmap(slab.base, slab.size)
	}
	full := 0
	sync.lock(&p.lock)
	for s in kept {
		// Another trim or a flush may have filled the list meanwhile.
		if len(p.warm) >= keep || !append_pool_warm_locked(p, s) {
			kept[full] = s
			full += 1
		}
	}
	sync.unlock(&p.lock)
	drop_to_cold(p, kept[:full])
}

// trim_take_locked moves all warm stacks to idle and all unused slabs to unmaps, both with enough room reserved. The pool lock must be held.
trim_take_locked :: proc(p: ^Pool, keep: int, idle: ^[dynamic]Stack, unmaps: ^[dynamic]Slab_Unmap) {
	for s in p.warm[len(p.warm) - keep:] {
		p.slabs[s.slab].keep = true
	}
	for &slab, i in p.slabs {
		if slab.count > 0 && slab.in_pool == slab.count && !slab.keep {
			append(unmaps, Slab_Unmap{base = slab.base, size = int(slab.count) * p.stack_size})
			p.stacks -= int(slab.count)
			slab = {in_pool = p.free_slab}
			p.free_slab = i32(i) + 1
		}
		slab.keep = false
	}
	for s in p.warm {
		if p.slabs[s.slab].count > 0 {
			slab_in_pool_add(p, s.slab, -1)
			append(idle, s)
		}
	}
	clear(&p.warm)
	left := 0
	for s in p.cold {
		if p.slabs[s.slab].count > 0 {
			p.cold[left] = s
			left += 1
		}
	}
	resize(&p.cold, left)
	if cap(p.cold) > 2 * p.stacks + SLAB_STACKS {
		// Best effort: a failure keeps the bigger list.
		_, _ = shrink(&p.cold, max(p.stacks, SLAB_STACKS))
	}
}
