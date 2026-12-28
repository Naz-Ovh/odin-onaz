package task_stack

import win "core:sys/windows"

BACKEND_SUPPORTED :: true

// backend_page_size is the Windows page size; the guard page is one page.
backend_page_size :: proc() -> int {
	return 4096
}

// backend_map reserves size bytes and commits the usable part; the lowest page stays uncommitted as a guard.
@(private, require_results)
backend_map :: proc(page: int, size: int) -> (base: [^]u8, err: Error) {
	reserved := win.VirtualAlloc(nil, win.SIZE_T(size), win.MEM_RESERVE, win.PAGE_NOACCESS)
	if reserved == nil {
		return nil, .Out_Of_Memory
	}
	usable := win.VirtualAlloc(rawptr(uintptr(reserved) + uintptr(page)), win.SIZE_T(size - page), win.MEM_COMMIT, win.PAGE_READWRITE)
	if usable == nil {
		_ = win.VirtualFree(reserved, 0, win.MEM_RELEASE)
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

// backend_commit commits the pages in the range again as readable and writable.
@(private, require_results)
backend_commit :: proc(addr: uintptr, size: int) -> bool {
	return win.VirtualAlloc(rawptr(addr), win.SIZE_T(size), win.MEM_COMMIT, win.PAGE_READWRITE) != nil
}

// rawptr_to_bytes views a Windows allocation pointer as bytes.
rawptr_to_bytes :: proc "contextless" (p: win.LPVOID) -> [^]u8 {
	return ([^]u8)(rawptr(p))
}
