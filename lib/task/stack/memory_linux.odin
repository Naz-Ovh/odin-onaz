package task_stack

import "core:sys/linux"
import "core:sys/posix"
import "core:sync"

BACKEND_SUPPORTED :: true

@(private)
guard_install_unsupported: i32

// backend_page_size is the system page size; the guard page is one page.
backend_page_size :: proc() -> int {
	v := int(posix.sysconf(._PAGESIZE))
	if v <= 0 {
		return 4096
	}
	return v
}

// backend_map reserves size bytes; real memory is only used for touched pages. The lowest page is a guard.
@(private, require_results)
backend_map :: proc(page: int, size: int) -> (base: [^]u8, err: Error) {
	p, e := linux.mmap(0, uint(size), {.READ, .WRITE}, {.PRIVATE, .ANONYMOUS, .NORESERVE}, -1, 0)
	if e != nil {
		return nil, .Out_Of_Memory
	}
	if !install_guard(p, page, false) {
		_ = linux.munmap(p, uint(size))
		return nil, .Out_Of_Memory
	}
	return ([^]u8)(p), nil
}

// install_guard protects the first page, using mprotect when guard installation is unavailable.
@(private)
install_guard :: proc(p: rawptr, page: int, force_fallback: bool) -> bool {
	// Seq-cst makes the unsupported result visible to every mapping thread.
	if !force_fallback && sync.atomic_load(&guard_install_unsupported) == 0 {
		err := linux.madvise(p, uint(page), linux.MAdvice(102))
		if err == nil {
			return true
		}
		if err != .EINVAL {
			return false
		}
		sync.atomic_store(&guard_install_unsupported, 1)
	}
	return linux.mprotect(p, uint(page), {}) == nil
}

// backend_unmap gives the whole range back.
@(private)
backend_unmap :: proc(base: [^]u8, size: int) {
	_ = linux.munmap(base, uint(size))
}

// backend_drop gives the pages in the range back; touching them later faults in zero pages.
@(private, require_results)
backend_drop :: proc(addr: uintptr, size: int) -> bool {
	return linux.madvise(rawptr(addr), uint(size), .DONTNEED) == nil
}

// backend_commit has nothing to do on Linux: dropped pages fault back on the first touch.
@(private, require_results)
backend_commit :: proc(addr: uintptr, size: int) -> bool {
	return true
}
