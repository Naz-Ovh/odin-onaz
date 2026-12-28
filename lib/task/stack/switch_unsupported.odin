package task_stack

when !(((ODIN_OS == .Linux || ODIN_OS == .Darwin) && (ODIN_ARCH == .amd64 || ODIN_ARCH == .arm64)) || (ODIN_OS == .Windows && ODIN_ARCH == .amd64)) {
	// switch_to has no implementation on this system; stack_acquire answers Unsupported before any switch.
	switch_to :: proc "contextless" (save: ^rawptr, to: rawptr) {
	}

	// first_frame has no implementation on this system.
	@(private)
	first_frame :: proc "contextless" (top: uintptr, entry: proc "c" (), base: [^]u8, page: int) -> rawptr {
		return rawptr(top)
	}
}
