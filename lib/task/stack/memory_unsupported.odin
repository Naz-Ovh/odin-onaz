package task_stack

when !(ODIN_OS == .Linux || ODIN_OS == .Darwin || ODIN_OS == .Windows) {
	BACKEND_SUPPORTED :: false

	// backend_page_size is unused without a backend.
	backend_page_size :: proc() -> int {
		return 4096
	}

	// backend_map has no backend on this system.
	@(private, require_results)
	backend_map :: proc(page: int, size: int) -> (base: [^]u8, err: Error) {
		return nil, .Unsupported
	}

	// backend_unmap has no backend on this system.
	@(private)
	backend_unmap :: proc(base: [^]u8, size: int) {
	}

	// backend_drop has no backend on this system.
	@(private, require_results)
	backend_drop :: proc(addr: uintptr, size: int) -> bool {
		return false
	}

	// backend_commit has no backend on this system.
	@(private, require_results)
	backend_commit :: proc(addr: uintptr, size: int) -> bool {
		return false
	}
}
