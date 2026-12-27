#+build windows
package work_pool

import "base:runtime"
import win "core:sys/windows"

@(private = "file")
entry :: proc "system" (arg: rawptr) -> win.DWORD {
	context = runtime.default_context()
	worker_entry(cast(^Pool)arg)
	return 0
}

// thread_start starts one thread on the worker loop and lets go of its handle, so the system
// frees it when the thread ends. It returns false when the system refuses.
@(private = "package")
thread_start :: proc(p: ^Pool) -> bool {
	flags: win.DWORD
	if p.stack_size != 0 {
		flags = win.STACK_SIZE_PARAM_IS_A_RESERVATION
	}
	handle := win.CreateThread(nil, win.SIZE_T(p.stack_size), entry, p, flags, nil)
	if handle == nil {
		return false
	}
	// The thread runs on whether or not the handle closes.
	_ = win.CloseHandle(handle)
	return true
}
