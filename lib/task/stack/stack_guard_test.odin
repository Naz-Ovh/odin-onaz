#+build linux

package task_stack

import "core:sys/linux"
import "core:testing"

@(private = "file")
guard_entry :: proc "c" () {
}

// A pipe write must fail when the kernel reads a guard page.
@(test)
test_guard_page_has_no_access_rights :: proc(t: ^testing.T) {
	pool: Pool
	testing.expect_value(t, pool_init(&pool), nil)
	defer pool_destroy(&pool)
	s, err := stack_acquire(&pool, guard_entry)
	testing.expect_value(t, err, nil)
	check_guard(t, s.base)
	testing.expect_value(t, stack_shrink(&pool, &s), nil)
	check_guard(t, s.base)
	testing.expect_value(t, stack_restore(&pool, &s), nil)
	stack_release(&pool, &s)
	s, err = stack_acquire(&pool, guard_entry)
	testing.expect_value(t, err, nil)
	check_guard(t, s.base)
	stack_release(&pool, &s)
}

// check_guard verifies the kernel refuses to read the page into a pipe.
check_guard :: proc(t: ^testing.T, base: [^]u8) {
	fds: [2]linux.Fd
	err := linux.pipe2(&fds, {})
	testing.expect_value(t, err, nil)
	if err != nil {
		return
	}
	_, write_err := linux.write(fds[1], base[:1])
	testing.expect_value(t, write_err, .EFAULT)
	testing.expect_value(t, linux.close(fds[0]), nil)
	testing.expect_value(t, linux.close(fds[1]), nil)
}

@(test)
test_guard_fallback :: proc(t: ^testing.T) {
	page := backend_page_size()
	p, err := linux.mmap(0, uint(page * 2), {.READ, .WRITE}, {.PRIVATE, .ANONYMOUS}, -1, 0)
	testing.expect_value(t, err, nil)
	if err != nil {
		return
	}
	testing.expect(t, install_guard(p, page, true))
	check_guard(t, ([^]u8)(p))
	testing.expect_value(t, linux.munmap(p, uint(page * 2)), nil)
}

@(test)
test_guard_fallback_rejects_unaligned_address :: proc(t: ^testing.T) {
	testing.expect(t, !install_guard(rawptr(uintptr(1)), backend_page_size(), true))
}

@(test)
test_deep_release_drops_used_pages :: proc(t: ^testing.T) {
	pool: Pool
	testing.expect_value(t, pool_init(&pool), nil)
	defer pool_destroy(&pool)
	s, err := stack_acquire(&pool, guard_entry)
	testing.expect_value(t, err, nil)
	base := uintptr(s.base)
	top := stack_top(&s)
	for addr := base + uintptr(pool.page_size); addr < top; addr += uintptr(pool.page_size) {
		(^u8)(addr)^ = 1
	}
	s.sp = rawptr(base + uintptr(pool.page_size * 2))
	stack_release(&pool, &s)
	resident: [1]b8
	merr := linux.mincore(rawptr(base + uintptr(pool.page_size * 2)), uint(pool.page_size), resident[:])
	testing.expect_value(t, merr, nil)
	testing.expect(t, !resident[0])
	merr = linux.mincore(rawptr(top - uintptr(pool.page_size)), uint(pool.page_size), resident[:])
	testing.expect_value(t, merr, nil)
	testing.expect(t, bool(resident[0]))
}
