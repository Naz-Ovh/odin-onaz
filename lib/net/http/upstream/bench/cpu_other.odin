#+build windows
package main

// thread_cpu_ns is not measured on Windows; CPU columns read 0 there.
thread_cpu_ns :: proc() -> i64 {
	return 0
}
