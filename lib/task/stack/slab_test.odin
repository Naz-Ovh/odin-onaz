package task_stack

import "base:runtime"
import "core:sync"
import "core:testing"
import "core:thread"

@(private = "file")
slab_dummy_entry :: proc "c" () {
}

@(private = "file")
SLAB_TEST_PAIR :: struct {
	main, task: rawptr,
	steps:      int,
}

@(private = "file", thread_local)
tls_slab_pair: ^SLAB_TEST_PAIR

@(private = "file")
slab_task_entry :: proc "c" () {
	p := tls_slab_pair
	local := 0
	for {
		local += 1
		p.steps = local
		switch_to(&p.task, p.main)
	}
}

@(private = "file")
pattern_byte :: proc "contextless" (seed: int, j: int) -> u8 {
	return u8(seed * 17 + j * 31)
}

// fill_top_pattern writes used bytes at the top of a stopped stack and points sp at them.
fill_top_pattern :: proc(s: ^Stack, seed: int, used: int) {
	top := stack_top(s)
	start := top - uintptr(used)
	for j in 0 ..< used {
		(^u8)(start + uintptr(j))^ = pattern_byte(seed, j)
	}
	s.sp = rawptr(start)
}

// check_top_pattern verifies every byte of the pattern at the top of a stopped stack.
check_top_pattern :: proc(t: ^testing.T, s: ^Stack, seed: int, used: int) {
	top := stack_top(s)
	start := top - uintptr(used)
	for j in 0 ..< used {
		testing.expect_value(t, (^u8)(start + uintptr(j))^, pattern_byte(seed, j))
	}
}

// live_slabs counts slabs that are still mapped.
live_slabs :: proc(p: ^Pool) -> int {
	n := 0
	for slab in p.slabs {
		if slab.base != nil {
			n += 1
		}
	}
	return n
}

@(test)
test_slab_reuse_after_10000_held :: proc(t: ^testing.T) {
	pool: Pool
	testing.expect_value(t, pool_init(&pool), nil)
	defer pool_destroy(&pool)
	stacks := make([]Stack, 10000)
	defer delete(stacks)
	for i in 0 ..< 10000 {
		s, err := stack_acquire(&pool, slab_dummy_entry)
		testing.expect_value(t, err, nil)
		stacks[i] = s
	}
	testing.expect_value(t, len(pool.slabs), 157)
	seen := make([]bool, len(pool.slabs))
	defer delete(seen)
	n_distinct := 0
	for s in stacks {
		testing.expect(t, s.slab >= 0 && int(s.slab) < len(seen))
		if s.slab >= 0 && int(s.slab) < len(seen) && !seen[s.slab] {
			seen[s.slab] = true
			n_distinct += 1
		}
	}
	testing.expect_value(t, n_distinct, 157)
	for &s in stacks {
		stack_release(&pool, &s)
	}
	for i in 0 ..< 10000 {
		s, err := stack_acquire(&pool, slab_dummy_entry)
		testing.expect_value(t, err, nil)
		stacks[i] = s
	}
	testing.expect_value(t, len(pool.slabs), 157)
	for &s in stacks {
		stack_release(&pool, &s)
	}
}

@(test)
test_shrink_many_200_stacks :: proc(t: ^testing.T) {
	pool: Pool
	testing.expect_value(t, pool_init(&pool), nil)
	defer pool_destroy(&pool)
	used := 8192
	stacks := make([]Stack, 200)
	defer delete(stacks)
	ptrs := make([]^Stack, 200)
	defer delete(ptrs)
	for i in 0 ..< 200 {
		s, err := stack_acquire(&pool, slab_dummy_entry)
		testing.expect_value(t, err, nil)
		stacks[i] = s
		fill_top_pattern(&stacks[i], i, used)
		ptrs[i] = &stacks[i]
	}
	testing.expect_value(t, stack_shrink(&pool, &stacks[10]), nil)
	testing.expect_value(t, stack_shrink(&pool, &stacks[11]), nil)
	for i in 20 ..< 22 {
		stacks[i].sp = rawptr(uintptr(stacks[i].base) + uintptr(pool.page_size) + 8)
	}
	stack_shrink_many(&pool, ptrs)
	for i in 0 ..< 200 {
		if i == 20 || i == 21 {
			testing.expect(t, stacks[i].saved == nil)
			continue
		}
		testing.expect(t, stacks[i].saved != nil)
		testing.expect_value(t, len(stacks[i].saved), used)
	}
	for i in 0 ..< 200 {
		if i != 20 && i != 21 {
			testing.expect_value(t, stack_restore(&pool, &stacks[i]), nil)
			testing.expect(t, stacks[i].saved == nil)
		}
		check_top_pattern(t, &stacks[i], i, used)
	}
	for &s in stacks {
		stack_release(&pool, &s)
	}
}

@(test)
test_shrink_many_single_call_fallback :: proc(t: ^testing.T) {
	pool: Pool
	testing.expect_value(t, pool_init(&pool), nil)
	defer pool_destroy(&pool)
	used := 4096
	stacks := make([]Stack, 70)
	defer delete(stacks)
	ptrs := make([]^Stack, 70)
	defer delete(ptrs)
	for i in 0 ..< 70 {
		s, err := stack_acquire(&pool, slab_dummy_entry)
		testing.expect_value(t, err, nil)
		stacks[i] = s
		fill_top_pattern(&stacks[i], i + 3, used)
		ptrs[i] = &stacks[i]
	}
	// Seq-Cst store pairs with the Seq-Cst loads in the Linux drop and guard paths.
	sync.atomic_store(&force_single_drop, 1)
	defer sync.atomic_store(&force_single_drop, 0)
	stack_shrink_many(&pool, ptrs)
	for i in 0 ..< 70 {
		testing.expect(t, stacks[i].saved != nil)
		testing.expect_value(t, stack_restore(&pool, &stacks[i]), nil)
		check_top_pattern(t, &stacks[i], i + 3, used)
	}
	for &s in stacks {
		stack_release(&pool, &s)
	}
}

@(test)
test_pool_trim_frees_slabs_and_pool_works :: proc(t: ^testing.T) {
	pool: Pool
	testing.expect_value(t, pool_init(&pool), nil)
	defer pool_destroy(&pool)
	stacks := make([]Stack, 1000)
	defer delete(stacks)
	for i in 0 ..< 1000 {
		s, err := stack_acquire(&pool, slab_dummy_entry)
		testing.expect_value(t, err, nil)
		stacks[i] = s
	}
	for &s in stacks {
		stack_release(&pool, &s)
	}
	pool_flush()
	testing.expect_value(t, live_slabs(&pool), 16)
	pool_trim(&pool, 0)
	testing.expect_value(t, live_slabs(&pool), 0)
	sync.lock(&pool.lock)
	warm_n := len(pool.warm)
	cold_n := len(pool.cold)
	sync.unlock(&pool.lock)
	testing.expect_value(t, warm_n, 0)
	testing.expect_value(t, cold_n, 0)
	pair: SLAB_TEST_PAIR
	tls_slab_pair = &pair
	defer tls_slab_pair = nil
	s, err := stack_acquire(&pool, slab_task_entry)
	testing.expect_value(t, err, nil)
	pair.task = s.sp
	for i in 1 ..= 3 {
		switch_to(&pair.main, pair.task)
		testing.expect_value(t, pair.steps, i)
	}
	stack_release(&pool, &s)
	for i in 0 ..< 200 {
		v, aerr := stack_acquire(&pool, slab_dummy_entry)
		testing.expect_value(t, aerr, nil)
		stacks[i] = v
	}
	for i in 0 ..< 200 {
		stack_release(&pool, &stacks[i])
	}
	pool_flush()
	pool_trim(&pool, 10)
	sync.lock(&pool.lock)
	warm_n = len(pool.warm)
	sync.unlock(&pool.lock)
	testing.expect_value(t, warm_n, 10)
	testing.expect(t, live_slabs(&pool) > 0)
	next, nerr := stack_acquire(&pool, slab_dummy_entry)
	testing.expect_value(t, nerr, nil)
	stack_release(&pool, &next)
}

@(private = "file")
Cross_Thread_Ctx :: struct {
	pool: ^Pool,
	ptrs: []^Stack,
	mode: int,
	bad:  int,
}

@(private = "file")
cross_thread_worker :: proc(th: ^thread.Thread) {
	ctx := (^Cross_Thread_Ctx)(th.data)
	switch ctx.mode {
	case 0:
		stack_shrink_many(ctx.pool, ctx.ptrs)
	case 1:
		for ptr in ctx.ptrs {
			if err := stack_restore(ctx.pool, ptr); err != nil {
				ctx.bad += 1
			}
		}
	case:
		for ptr in ctx.ptrs {
			stack_release(ctx.pool, ptr)
		}
	}
	pool_flush()
}

@(private = "file")
run_cross_phase :: proc(t: ^testing.T, pool: ^Pool, groups: [8][]^Stack, mode: int) {
	ctxs: [8]Cross_Thread_Ctx
	threads: [8]^thread.Thread
	for i in 0 ..< 8 {
		ctxs[i] = {pool = pool, ptrs = groups[i], mode = mode}
		threads[i] = thread.create(cross_thread_worker)
		threads[i].data = &ctxs[i]
		thread.start(threads[i])
	}
	for th in threads {
		thread.join(th)
		thread.destroy(th)
	}
	for ctx in ctxs {
		testing.expect_value(t, ctx.bad, 0)
	}
}

@(test)
test_8_threads_shrink_restore_release_on_other_threads :: proc(t: ^testing.T) {
	pool: Pool
	testing.expect_value(t, pool_init(&pool), nil)
	defer pool_destroy(&pool)
	n := 256
	used := 4096
	stacks := make([]Stack, n)
	defer delete(stacks)
	groups: [8][]^Stack
	for g in 0 ..< 8 {
		groups[g] = make([]^Stack, n / 8)
	}
	for i in 0 ..< n {
		s, err := stack_acquire(&pool, slab_dummy_entry)
		testing.expect_value(t, err, nil)
		stacks[i] = s
		fill_top_pattern(&stacks[i], i + 5, used)
		groups[i % 8][i / 8] = &stacks[i]
	}
	run_cross_phase(t, &pool, groups, 0)
	for i in 0 ..< n {
		testing.expect(t, stacks[i].saved != nil)
	}
	run_cross_phase(t, &pool, groups, 1)
	for i in 0 ..< n {
		testing.expect(t, stacks[i].saved == nil)
		check_top_pattern(t, &stacks[i], i + 5, used)
	}
	run_cross_phase(t, &pool, groups, 2)
	for g in 0 ..< 8 {
		delete(groups[g])
	}
	next, err := stack_acquire(&pool, slab_dummy_entry)
	testing.expect_value(t, err, nil)
	stack_release(&pool, &next)
}

@(test)
test_trim_reuses_slab_entries :: proc(t: ^testing.T) {
	pool: Pool
	testing.expect_value(t, pool_init(&pool), nil)
	defer pool_destroy(&pool)
	stacks: [300]Stack
	for round in 0 ..< 20 {
		for &s in stacks {
			err: Error
			s, err = stack_acquire(&pool, slab_dummy_entry)
			testing.expect_value(t, err, nil)
			(^int)(stack_top(&s) - 4096)^ = round
		}
		for &s in stacks {
			testing.expect_value(t, (^int)(stack_top(&s) - 4096)^, round)
			stack_release(&pool, &s)
		}
		pool_flush()
		pool_trim(&pool, round % 3)
		for slab in pool.slabs {
			testing.expect(t, slab.in_pool == slab.count || slab.count == 0)
		}
	}
	testing.expect(t, len(pool.slabs) <= 8)
}

// Limited_Memory is an allocator that refuses every request while closed is set.
@(private = "file")
Limited_Memory :: struct {
	backing: runtime.Allocator,
	closed:  bool,
}

@(private = "file")
limited_proc :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]u8, runtime.Allocator_Error) {
	m := (^Limited_Memory)(data)
	if m.closed && (mode == .Alloc || mode == .Alloc_Non_Zeroed || mode == .Resize || mode == .Resize_Non_Zeroed) {
		return nil, .Out_Of_Memory
	}
	return m.backing.procedure(m.backing.data, mode, size, alignment, old, old_size, loc)
}

@(test)
test_no_stack_is_lost_when_memory_is_full :: proc(t: ^testing.T) {
	memory := Limited_Memory{backing = context.allocator}
	pool: Pool
	testing.expect_value(t, pool_init(&pool, DEFAULT_STACK_SIZE, {procedure = limited_proc, data = &memory}), nil)
	defer pool_destroy(&pool)
	stacks := make([dynamic]Stack, 0, 4096)
	defer delete(stacks)
	for len(stacks) < 4096 {
		// After 640 stacks no list can grow any more, so a later slab is refused.
		memory.closed = len(stacks) >= 640
		s, err := stack_acquire(&pool, slab_dummy_entry)
		if err != nil {
			testing.expect_value(t, err, Error.Out_Of_Memory)
			break
		}
		append(&stacks, s)
	}
	testing.expect(t, len(stacks) >= 640 && len(stacks) < 4096)
	for &s in stacks {
		stack_release(&pool, &s)
	}
	pool_flush()
	testing.expect_value(t, len(pool.warm) + len(pool.cold), len(stacks))
	memory.closed = false
	pool_trim(&pool, 0)
	testing.expect_value(t, live_slabs(&pool), 0)
	testing.expect_value(t, pool.stacks, 0)
}
