package task_stack

import "base:intrinsics"
import darwin "core:sys/darwin"
import "core:sys/posix"

BACKEND_SUPPORTED :: true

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
	r := intrinsics.syscall(darwin.unix_offset_syscall(.mmap), uintptr(0), uintptr(size), uintptr(0x03), uintptr(0x1002), ~uintptr(0), uintptr(0))
	if i64(r) < 0 {
		return nil, .Out_Of_Memory
	}
	if intrinsics.syscall(darwin.unix_offset_syscall(.mprotect), r, uintptr(page), uintptr(0)) != 0 {
		_ = intrinsics.syscall(darwin.unix_offset_syscall(.munmap), r, uintptr(size))
		return nil, .Out_Of_Memory
	}
	return ([^]u8)(rawptr(r)), nil
}

// backend_unmap gives the whole range back.
@(private)
backend_unmap :: proc(base: [^]u8, size: int) {
	_ = intrinsics.syscall(darwin.unix_offset_syscall(.munmap), uintptr(base), uintptr(size))
}

// backend_drop gives the pages in the range back; touching them later faults in zero pages.
@(private, require_results)
backend_drop :: proc(addr: uintptr, size: int) -> bool {
	return intrinsics.syscall(darwin.unix_offset_syscall(.madvise), addr, uintptr(size), uintptr(4)) == 0
}

// backend_commit has nothing to do on macOS: dropped pages fault back on the first touch.
@(private, require_results)
backend_commit :: proc(addr: uintptr, size: int) -> bool {
	return true
}
