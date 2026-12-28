package task_stack

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:strings"
import "core:sync"
import "core:testing"

@(private = "file")
Pair :: struct {
	main, task: rawptr,
	steps:      int,
	sum:        f64,
	ptr:        ^int,
}

@(test)
test_pool_rejects_invalid_sizes :: proc(t: ^testing.T) {
	pool: Pool
	testing.expect_value(t, pool_init(&pool, -1), .Out_Of_Memory)
	testing.expect_value(t, pool_init(&pool, int(~uint(0) >> 1)), .Out_Of_Memory)
}

// The test runner runs tests on several threads, so each test keeps its Pair here.
@(private = "file", thread_local)
tls_pair: ^Pair

@(private = "file")
count_steps :: proc "c" () {
	p := tls_pair
	local := 0
	for {
		local += 1
		p.steps = local
		switch_to(&p.task, p.main)
	}
}

@(private = "file")
dummy_entry :: proc "c" () {
}

@(test)
test_stack_keeps_its_locals_between_switches :: proc(t: ^testing.T) {
	pair: Pair
	tls_pair = &pair
	defer tls_pair = nil
	pool: Pool
	testing.expect_value(t, pool_init(&pool), nil)
	defer pool_destroy(&pool)
	s, err := stack_acquire(&pool, count_steps)
	testing.expect_value(t, err, nil)
	pair.task = s.sp
	for i in 1 ..= 1000 {
		switch_to(&pair.main, pair.task)
		testing.expect_value(t, pair.steps, i)
	}
	stack_release(&pool, &s)
	testing.expect_value(t, tls_warm_n, 1)
}

@(private = "file")
float_entry :: proc "c" () {
	p := tls_pair
	vals: [8]f64
	n := 0
	mine := 0
	for {
		n += 1
		mine = n
		acc: f64 = 0
		for i in 0 ..< len(vals) {
			vals[i] = f64(n + i) * 1.5
			acc += vals[i]
		}
		p.steps = n
		p.sum = acc
		p.ptr = &mine
		switch_to(&p.task, p.main)
		if mine != n || vals[3] != f64(n + 3) * 1.5 {
			p.steps = -1
			p.ptr = nil
		}
	}
}

@(test)
test_stack_keeps_floats_and_a_pointer_to_its_own_stack :: proc(t: ^testing.T) {
	pair: Pair
	tls_pair = &pair
	defer tls_pair = nil
	pool: Pool
	testing.expect_value(t, pool_init(&pool), nil)
	defer pool_destroy(&pool)
	s, err := stack_acquire(&pool, float_entry)
	testing.expect_value(t, err, nil)
	pair.task = s.sp
	for i in 1 ..= 500 {
		switch_to(&pair.main, pair.task)
		testing.expect_value(t, pair.steps, i)
		want: f64 = 0
		for j in 0 ..< 8 {
			want += f64(i + j) * 1.5
		}
		testing.expect_value(t, pair.sum, want)
		testing.expect(t, pair.ptr != nil && pair.ptr^ == i)
	}
	stack_release(&pool, &s)
}

@(private = "file")
pattern_entry :: proc "c" () {
	p := tls_pair
	buf: [2048]u8
	n := 0
	for {
		n += 1
		for i in 0 ..< len(buf) {
			buf[i] = u8(i * 31 + n)
		}
		p.steps = n
		switch_to(&p.task, p.main)
		ok := true
		for i in 0 ..< len(buf) {
			if buf[i] != u8(i * 31 + n) {
				ok = false
			}
		}
		p.sum = ok ? 1 : 0
	}
}

@(test)
test_shrink_restore_keeps_every_byte :: proc(t: ^testing.T) {
	pair: Pair
	tls_pair = &pair
	defer tls_pair = nil
	pool: Pool
	testing.expect_value(t, pool_init(&pool), nil)
	defer pool_destroy(&pool)
	s, err := stack_acquire(&pool, pattern_entry)
	testing.expect_value(t, err, nil)
	pair.task = s.sp
	switch_to(&pair.main, pair.task)
	testing.expect_value(t, pair.steps, 1)
	s.sp = pair.task
	used := int(stack_top(&s) - uintptr(s.sp))
	testing.expect_value(t, stack_shrink(&pool, &s), nil)
	testing.expect_value(t, len(s.saved), used)
	testing.expect_value(t, stack_shrink(&pool, &s), .Not_Shrunk)
	// Other stacks and the heap use memory while this stack is shrunk.
	for _ in 0 ..< 4 {
		other, oerr := stack_acquire(&pool, dummy_entry)
		testing.expect_value(t, oerr, nil)
		for addr := uintptr(other.base) + uintptr(pool.page_size); addr < stack_top(&other); addr += uintptr(pool.page_size) {
			(^u8)(addr)^ = 0x5A
		}
		stack_release(&pool, &other)
	}
	heap, herr := make([]u8, 256 * 1024)
	testing.expect(t, herr == nil)
	for &b in heap {
		b = 0xA5
	}
	delete(heap)
	testing.expect_value(t, stack_restore(&pool, &s), nil)
	testing.expect(t, s.saved == nil)
	pair.task = s.sp
	switch_to(&pair.main, pair.task)
	testing.expect_value(t, pair.sum, f64(1))
	stack_release(&pool, &s)
}

@(test)
test_shrink_of_a_full_stack_saves_nothing :: proc(t: ^testing.T) {
	pool: Pool
	testing.expect_value(t, pool_init(&pool), nil)
	defer pool_destroy(&pool)
	s, err := stack_acquire(&pool, dummy_entry)
	testing.expect_value(t, err, nil)
	s.sp = rawptr(uintptr(s.base) + uintptr(pool.page_size) + 8)
	testing.expect_value(t, stack_shrink(&pool, &s), .Not_Shrunk)
	testing.expect(t, s.saved == nil)
	testing.expect_value(t, stack_restore(&pool, &s), nil)
	stack_release(&pool, &s)
}

@(test)
test_release_shrunk_stack_then_reuse :: proc(t: ^testing.T) {
	pool: Pool
	testing.expect_value(t, pool_init(&pool), nil)
	defer pool_destroy(&pool)
	s, err := stack_acquire(&pool, dummy_entry)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, stack_shrink(&pool, &s), nil)
	stack_release(&pool, &s)
	s, err = stack_acquire(&pool, dummy_entry)
	testing.expect_value(t, err, nil)
	stack_release(&pool, &s)
}

@(test)
test_released_stack_is_reused :: proc(t: ^testing.T) {
	pool: Pool
	testing.expect_value(t, pool_init(&pool), nil)
	defer pool_destroy(&pool)
	a, err := stack_acquire(&pool, dummy_entry)
	testing.expect_value(t, err, nil)
	base_a := a.base
	stack_release(&pool, &a)
	testing.expect_value(t, tls_warm_n, 1)
	b, err2 := stack_acquire(&pool, dummy_entry)
	testing.expect_value(t, err2, nil)
	testing.expect_value(t, b.base, base_a)
	testing.expect_value(t, tls_warm_n, 0)
	stack_release(&pool, &b)
}

@(test)
test_batch_stays_warm :: proc(t: ^testing.T) {
	pool: Pool
	testing.expect_value(t, pool_init(&pool), nil)
	defer pool_destroy(&pool)
	stacks: [1000]Stack
	for _ in 0 ..< 2 {
		for &s in stacks {
			value, err := stack_acquire(&pool, dummy_entry)
			testing.expect_value(t, err, nil)
			s = value
		}
		for &s in stacks {
			stack_release(&pool, &s)
		}
		sync.lock(&pool.lock)
		pool_warm := len(pool.warm)
		sync.unlock(&pool.lock)
		testing.expect_value(t, pool_warm + tls_warm_n, len(stacks))
	}
}

@(test)
test_warm_stacks_have_a_maximum :: proc(t: ^testing.T) {
	pool: Pool
	testing.expect_value(t, pool_init(&pool), nil)
	defer pool_destroy(&pool)
	n := MAX_WARM_STACKS + 16
	stacks := make([]Stack, n)
	defer delete(stacks)
	for i in 0 ..< n {
		s, err := stack_acquire(&pool, dummy_entry)
		testing.expect_value(t, err, nil)
		stacks[i] = s
	}
	for i in 0 ..< n {
		stack_release(&pool, &stacks[i])
	}
	pool_flush()
	sync.lock(&pool.lock)
	pool_warm := len(pool.warm)
	sync.unlock(&pool.lock)
	testing.expect_value(t, pool_warm, MAX_WARM_STACKS)
}

@(test)
test_pool_under_the_tracking_allocator :: proc(t: ^testing.T) {
	pair: Pair
	tls_pair = &pair
	defer tls_pair = nil
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	pool: Pool
	testing.expect_value(t, pool_init(&pool, DEFAULT_STACK_SIZE, mem.tracking_allocator(&track)), nil)
	s, err := stack_acquire(&pool, count_steps)
	testing.expect_value(t, err, nil)
	pair.task = s.sp
	for i in 1 ..= 3 {
		switch_to(&pair.main, pair.task)
		testing.expect_value(t, pair.steps, i)
	}
	s.sp = pair.task
	testing.expect_value(t, stack_shrink(&pool, &s), nil)
	testing.expect_value(t, stack_restore(&pool, &s), nil)
	pair.task = s.sp
	switch_to(&pair.main, pair.task)
	testing.expect_value(t, pair.steps, 4)
	stack_release(&pool, &s)
	pool_destroy(&pool)
	testing.expect_value(t, len(track.allocation_map), 0)
}

@(private = "file")
align_entry :: proc "c" () {
	p := tls_pair
	context = runtime.default_context()
	buf: [64]u8
	b := strings.builder_from_bytes(buf[:])
	fmt.sbprintf(&b, "%f %f", 1.25, 2.5)
	text := strings.to_string(b)
	p.steps = (strings.contains(text, "1.25") && strings.contains(text, "2.5")) ? 42 : -42
	for {
		switch_to(&p.task, p.main)
	}
}

@(test)
test_entry_stack_is_aligned_for_float_formatting :: proc(t: ^testing.T) {
	when ODIN_OS == .Linux || ODIN_OS == .Darwin || ODIN_OS == .Windows {
		pair: Pair
		tls_pair = &pair
		defer tls_pair = nil
		pool: Pool
		testing.expect_value(t, pool_init(&pool), nil)
		defer pool_destroy(&pool)
		s, err := stack_acquire(&pool, align_entry)
		testing.expect_value(t, err, nil)
		pair.task = s.sp
		switch_to(&pair.main, pair.task)
		testing.expect_value(t, pair.steps, 42)
		stack_release(&pool, &s)
	} else {
		testing.expect(t, true)
	}
}

@(private = "file")
deep_sink: int

@(private = "file")
deep_rec :: proc "c" (n: int) {
	frame: [512]u8
	for i in 0 ..< len(frame) {
		frame[i] = u8(n + i)
	}
	deep_sink += int(frame[300])
	if n > 0 {
		deep_rec(n - 1)
	}
	deep_sink += int(frame[7])
}

@(private = "file")
deep_entry :: proc "c" () {
	p := tls_pair
	deep_rec(800)
	p.steps = 7
	for {
		switch_to(&p.task, p.main)
	}
}

@(test)
test_deep_stack_is_reused_after_release :: proc(t: ^testing.T) {
	pair: Pair
	tls_pair = &pair
	defer tls_pair = nil
	pool: Pool
	testing.expect_value(t, pool_init(&pool, 1024 * 1024), nil)
	defer pool_destroy(&pool)
	s, err := stack_acquire(&pool, deep_entry)
	testing.expect_value(t, err, nil)
	base := s.base
	pair.task = s.sp
	switch_to(&pair.main, pair.task)
	testing.expect_value(t, pair.steps, 7)
	stack_release(&pool, &s)
	next, err2 := stack_acquire(&pool, count_steps)
	testing.expect_value(t, err2, nil)
	testing.expect_value(t, next.base, base)
	pair.task = next.sp
	for i in 1 ..= 10 {
		switch_to(&pair.main, pair.task)
		testing.expect_value(t, pair.steps, i)
	}
	stack_release(&pool, &next)
}
