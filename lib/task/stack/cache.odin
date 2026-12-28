package task_stack

import "core:sync"

@(private, thread_local)
tls_owner: ^Pool
@(private, thread_local)
tls_warm: [LOCAL_WARM_STACKS]Stack
@(private, thread_local)
tls_warm_n: int
@(private, thread_local)
tls_cold: [CACHE_REFILL_STACKS]Stack
@(private, thread_local)
tls_cold_n: int
@(private, thread_local)
tls_drop: [DROP_BATCH_STACKS]Stack
@(private, thread_local)
tls_drop_n: int
@(private, thread_local)
tls_warm_missed: bool // True when the last refill found the pool warm list empty; this thread's releases clear it.

// cache_take pops one warm or cold stack for p, from this thread cache or by refilling it under the lock.
cache_take :: proc(p: ^Pool) -> (s: Stack, is_cold: bool, ok: bool) {
	if tls_owner == p {
		if tls_warm_n > 0 {
			tls_warm_n -= 1
			s = tls_warm[tls_warm_n]
			tls_warm[tls_warm_n] = {}
			return s, false, true
		}
		if tls_cold_n > 0 && tls_warm_missed {
			tls_cold_n -= 1
			s = tls_cold[tls_cold_n]
			tls_cold[tls_cold_n] = {}
			return s, true, true
		}
	} else if tls_owner != nil {
		local_flush()
	}
	tls_owner = p
	cache_refill(p)
	if tls_warm_n > 0 {
		tls_warm_n -= 1
		s = tls_warm[tls_warm_n]
		tls_warm[tls_warm_n] = {}
		return s, false, true
	}
	if tls_cold_n > 0 {
		tls_cold_n -= 1
		s = tls_cold[tls_cold_n]
		tls_cold[tls_cold_n] = {}
		return s, true, true
	}
	return {}, false, false
}

// cache_refill takes up to CACHE_REFILL_STACKS stacks from the pool lists; warm stacks come before cold ones.
cache_refill :: proc(p: ^Pool) {
	sync.lock(&p.lock)
	if p.dead {
		sync.unlock(&p.lock)
		return
	}
	for tls_warm_n < CACHE_REFILL_STACKS && len(p.warm) > 0 {
		s := pop(&p.warm)
		slab_in_pool_add(p, s.slab, -1)
		tls_warm[tls_warm_n] = s
		tls_warm_n += 1
	}
	if tls_warm_n > 0 {
		tls_warm_missed = false
	} else {
		tls_warm_missed = true
	}
	if tls_warm_n == 0 && tls_cold_n == 0 {
		for tls_cold_n < CACHE_REFILL_STACKS && len(p.cold) > 0 {
			s := pop(&p.cold)
			slab_in_pool_add(p, s.slab, -1)
			tls_cold[tls_cold_n] = s
			tls_cold_n += 1
		}
	}
	sync.unlock(&p.lock)
}

// warm_put keeps s in this thread cache, moving half of a full cache to the pool list under the lock.
warm_put :: proc(p: ^Pool, s: Stack) {
	if tls_owner != p {
		if tls_owner != nil {
			local_flush()
		}
		tls_owner = p
	}
	if tls_warm_n < LOCAL_WARM_STACKS {
		tls_warm[tls_warm_n] = s
		tls_warm_n += 1
		return
	}
	excess: [CACHE_REFILL_STACKS]Stack
	excess_n := 0
	sync.lock(&p.lock)
	if p.dead {
		for i in 0 ..< tls_warm_n {
			tls_warm[i] = {}
		}
		tls_warm_n = 0
		sync.unlock(&p.lock)
		return
	}
	for _ in 0 ..< LOCAL_WARM_STACKS / 2 {
		v := tls_warm[tls_warm_n - 1]
		tls_warm[tls_warm_n - 1] = {}
		tls_warm_n -= 1
		if !append_pool_warm_locked(p, v) {
			excess[excess_n] = v
			excess_n += 1
		}
	}
	sync.unlock(&p.lock)
	tls_warm[tls_warm_n] = s
	tls_warm_n += 1
	tls_warm_missed = false // The pool warm list may hold stacks again.
	if excess_n > 0 {
		drop_put_many(p, excess[:excess_n])
	}
}

// cold_put keeps an already dropped stack in this thread's cold cache, flushing the cache to the pool when full.
cold_put :: proc(p: ^Pool, s: Stack) {
	if tls_owner != p {
		if tls_owner != nil {
			local_flush()
		}
		tls_owner = p
	}
	if tls_cold_n >= CACHE_REFILL_STACKS {
		flush_cold_cache(p)
	}
	tls_cold[tls_cold_n] = s
	tls_cold_n += 1
}

// flush_cold_cache moves this thread's cold cache into the pool cold list.
flush_cold_cache :: proc(p: ^Pool) {
	n := tls_cold_n
	if n == 0 {
		return
	}
	batch: [CACHE_REFILL_STACKS]Stack
	for i in 0 ..< n {
		batch[i] = tls_cold[i]
		tls_cold[i] = {}
	}
	tls_cold_n = 0
	append_pool_cold(p, batch[:n])
}

// drop_put_many queues stacks in this thread's drop batch and drops a full batch with one vectored call.
drop_put_many :: proc(p: ^Pool, stacks: []Stack) {
	if tls_owner != p {
		if tls_owner != nil {
			local_flush()
		}
		tls_owner = p
	}
	for s in stacks {
		tls_drop[tls_drop_n] = s
		tls_drop_n += 1
		if tls_drop_n >= DROP_BATCH_STACKS {
			flush_drop_batch(p)
		}
	}
}

// flush_drop_batch drops this thread's pending batch and joins it to the pool cold list.
flush_drop_batch :: proc(p: ^Pool) {
	n := tls_drop_n
	if n == 0 {
		return
	}
	batch: [DROP_BATCH_STACKS]Stack
	for i in 0 ..< n {
		batch[i] = tls_drop[i]
		tls_drop[i] = {}
	}
	tls_drop_n = 0
	drop_to_cold(p, batch[:n])
}

// drop_to_cold gives the pages of stacks back in batches of 32, then appends them to the pool cold list.
drop_to_cold :: proc(p: ^Pool, stacks: []Stack) {
	sync.lock(&p.lock)
	dead := p.dead
	sync.unlock(&p.lock)
	if dead {
		return // The slabs are already unmapped; never drop through stale ranges.
	}
	for base := 0; base < len(stacks); base += DROP_BATCH_STACKS {
		end := min(base + DROP_BATCH_STACKS, len(stacks))
		ranges: [DROP_BATCH_STACKS]Drop_Range
		for s, i in stacks[base:end] {
			ranges[i] = {addr = uintptr(s.base) + uintptr(p.page_size), size = int(s.size) - p.page_size}
		}
		backend_drop_many(ranges[:end - base])
	}
	append_pool_cold(p, stacks)
}

// append_pool_warm_locked appends s to the pool warm list while it is below the warm limit; the pool lock must be held.
append_pool_warm_locked :: proc(p: ^Pool, s: Stack) -> bool {
	if len(p.warm) >= MAX_WARM_STACKS {
		return false
	}
	_, aerr := append(&p.warm, s)
	if aerr != nil {
		return false
	}
	slab_in_pool_add(p, s.slab, 1)
	return true
}

// append_pool_cold appends stacks to the pool cold list, counting each in its slab.
append_pool_cold :: proc(p: ^Pool, stacks: []Stack) {
	if len(stacks) == 0 {
		return
	}
	sync.lock(&p.lock)
	if !p.dead {
		for s in stacks {
			append(&p.cold, s) // Never allocates: register_slab made room.
			slab_in_pool_add(p, s.slab, 1)
		}
	}
	sync.unlock(&p.lock)
}

// local_flush moves this thread's cached stacks to the pool lists of their owner, dropping what is above the warm limit.
local_flush :: proc() {
	owner := tls_owner
	if owner == nil {
		return
	}
	warm_n := tls_warm_n
	cold_n := tls_cold_n
	drop_n := tls_drop_n
	warm_copy: [LOCAL_WARM_STACKS]Stack
	cold_copy: [CACHE_REFILL_STACKS]Stack
	drop_copy: [DROP_BATCH_STACKS]Stack
	for i in 0 ..< warm_n {
		warm_copy[i] = tls_warm[i]
		tls_warm[i] = {}
	}
	for i in 0 ..< cold_n {
		cold_copy[i] = tls_cold[i]
		tls_cold[i] = {}
	}
	for i in 0 ..< drop_n {
		drop_copy[i] = tls_drop[i]
		tls_drop[i] = {}
	}
	tls_owner = nil
	tls_warm_n = 0
	tls_cold_n = 0
	tls_drop_n = 0
	tls_warm_missed = false
	if drop_n > 0 {
		drop_to_cold(owner, drop_copy[:drop_n])
	}
	if cold_n > 0 {
		append_pool_cold(owner, cold_copy[:cold_n])
	}
	if warm_n == 0 {
		return
	}
	excess: [LOCAL_WARM_STACKS]Stack
	excess_n := 0
	sync.lock(&owner.lock)
	if !owner.dead {
		for s in warm_copy[:warm_n] {
			if !append_pool_warm_locked(owner, s) {
				excess[excess_n] = s
				excess_n += 1
			}
		}
	}
	sync.unlock(&owner.lock)
	if excess_n > 0 {
		drop_to_cold(owner, excess[:excess_n])
	}
}
