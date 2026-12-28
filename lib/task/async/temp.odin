package async

import "base:runtime"
import "core:mem"

// Temp_Local is one task's temporary allocator state. It lives in the entry frame on the task's own stack.
Temp_Local :: struct {
	data:  runtime.Default_Temp_Allocator,
	alloc: mem.Allocator,
	ready: bool,
}

// temp_local_proc is the task temporary allocator. It starts its arena on first use, with 4 KB, behind the task allocator.
temp_local_proc :: proc(allocator_data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, location := #caller_location) -> ([]byte, mem.Allocator_Error) {
	local := cast(^Temp_Local)allocator_data
	if !local.ready {
		runtime.default_temp_allocator_init(&local.data, 4 * 1024, local.alloc)
		local.ready = true
	}
	return runtime.default_temp_allocator_proc(&local.data, mode, size, alignment, old_memory, old_size, location)
}

// temp_allocator_for makes the allocator value for a local arena. Set local.alloc before first use.
temp_allocator_for :: proc(local: ^Temp_Local) -> mem.Allocator {
	return mem.Allocator{procedure = temp_local_proc, data = rawptr(local)}
}

// destroy_temp_local gives a local temporary arena back.
destroy_temp_local :: proc(local: ^Temp_Local) {
	if local.ready {
		runtime.default_temp_allocator_destroy(&local.data)
		local.ready = false
	}
}
