package task_stack

import win "core:sys/windows"

BACKEND_SUPPORTED :: true

// backend_page_size is the Windows page size; the guard page is one page.
backend_page_size :: proc() -> int {
	return 4096
}

// backend_map_slab reserves count stacks in one mapping. stack_acquire commits a stack when it is needed; guard pages stay uncommitted.
@(private, require_results)
backend_map_slab :: proc(page: int, size: int, count: int) -> (base: [^]u8, err: Error) {
	if page <= 0 || size <= 0 || count <= 0 || count > SLAB_STACKS {
		return nil, .Out_Of_Memory
	}
	total := size * count
	if total / count != size {
		return nil, .Out_Of_Memory
	}
	reserved := win.VirtualAlloc(nil, win.SIZE_T(total), win.MEM_RESERVE, win.PAGE_NOACCESS)
	if reserved == nil {
		return nil, .Out_Of_Memory
	}
	return rawptr_to_bytes(reserved), nil
}

// backend_unmap gives the whole reservation back.
@(private)
backend_unmap :: proc(base: [^]u8, size: int) {
	_ = win.VirtualFree(rawptr(base), 0, win.MEM_RELEASE)
}

// backend_drop decommits the pages in the range.
@(private, require_results)
backend_drop :: proc(addr: uintptr, size: int) -> bool {
	return win.VirtualFree(rawptr(addr), win.SIZE_T(size), win.MEM_DECOMMIT) != false
}

// backend_discard tells Windows that the content is not needed; the range stays committed and usable.
@(private, require_results)
backend_discard :: proc(addr: uintptr, size: int) -> bool {
	return win.VirtualAlloc(rawptr(addr), win.SIZE_T(size), win.MEM_RESET, win.PAGE_READWRITE) != nil
}

// backend_drop_many decommits every range with single calls; Windows has no vectored form.
@(private)
backend_drop_many :: proc(ranges: []Drop_Range) {
	for &r in ranges {
		if backend_drop(r.addr, r.size) {
			r.done = r.size
		} else {
			r.done = 0
		}
	}
}

// backend_commit commits the pages in the range again as readable and writable.
@(private, require_results)
backend_commit :: proc(addr: uintptr, size: int) -> bool {
	return win.VirtualAlloc(rawptr(addr), win.SIZE_T(size), win.MEM_COMMIT, win.PAGE_READWRITE) != nil
}

// rawptr_to_bytes views a Windows allocation pointer as bytes.
rawptr_to_bytes :: proc "contextless" (p: win.LPVOID) -> [^]u8 {
	return ([^]u8)(rawptr(p))
}
