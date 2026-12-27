#+build linux, darwin, freebsd, openbsd, netbsd
package work_pool

import "base:runtime"
import "core:sys/posix"

@(private = "file")
entry :: proc "c" (arg: rawptr) -> rawptr {
	context = runtime.default_context()
	worker_entry(cast(^Pool)arg)
	return nil
}

// thread_start starts one detached thread on the worker loop. It returns false when the
// system refuses. core:thread is not used because it cannot set the stack size.
@(private = "package")
thread_start :: proc(p: ^Pool) -> bool {
	attr: posix.pthread_attr_t
	if posix.pthread_attr_init(&attr) != nil {
		return false
	}
	defer posix.pthread_attr_destroy(&attr)
	if posix.pthread_attr_setdetachstate(&attr, .CREATE_DETACHED) != nil {
		return false
	}
	if p.stack_size != 0 && posix.pthread_attr_setstacksize(&attr, uint(p.stack_size)) != nil {
		return false
	}
	id: posix.pthread_t
	return posix.pthread_create(&id, &attr, entry, p) == nil
}
