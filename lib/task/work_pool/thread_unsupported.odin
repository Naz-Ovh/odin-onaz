#+build !windows
#+build !linux
#+build !darwin
#+build !freebsd
#+build !openbsd
#+build !netbsd
package work_pool

// thread_start has no threads to start on this system, so every submit that needs one fails.
@(private = "package")
thread_start :: proc(p: ^Pool) -> bool {
	return false
}
