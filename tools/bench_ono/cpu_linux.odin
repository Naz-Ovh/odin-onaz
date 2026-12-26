#+build linux
package main

import "core:os"
import "core:strconv"
import "core:strings"
import "core:sys/posix"

@(private)
clock_seconds :: proc(clock: posix.Clock) -> f64 {
	ts: posix.timespec
	if posix.clock_gettime(clock, &ts) != .OK {
		return 0
	}
	return f64(ts.tv_sec) + f64(ts.tv_nsec) * 1.0e-9
}

// self_cpu_seconds returns process CPU time in seconds.
self_cpu_seconds :: proc() -> f64 {
	return clock_seconds(.PROCESS_CPUTIME_ID)
}

// thread_cpu_seconds returns the calling thread's CPU time in seconds.
thread_cpu_seconds :: proc() -> f64 {
	return clock_seconds(.THREAD_CPUTIME_ID)
}

// process_stats returns this process's CPU time in ns and its VmHWM in KiB, -1 when unreadable.
process_stats :: proc() -> (cpu_ns: i64, peak_kib: int) {
	cpu_ns = i64(self_cpu_seconds() * 1.0e9)
	peak_kib = -1
	// /proc files report size 0, so read into a fixed buffer.
	f, err := os.open("/proc/self/status")
	if err != nil {
		return
	}
	buf: [8192]u8
	n, read_err := os.read(f, buf[:])
	close_err := os.close(f)
	if read_err != nil || close_err != nil {
		return
	}
	text := string(buf[:n])
	at := strings.index(text, "VmHWM:")
	if at < 0 {
		return
	}
	rest := strings.trim_left_space(text[at + len("VmHWM:"):])
	end := strings.index_byte(rest, ' ')
	if end < 0 {
		return
	}
	if value, ok := strconv.parse_int(rest[:end], 10); ok {
		peak_kib = value
	}
	return
}
