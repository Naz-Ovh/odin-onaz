#+build linux
package main

import "core:os"
import "core:sys/posix"

// self_cpu_seconds returns process CPU time in seconds.
self_cpu_seconds :: proc() -> f64 {
	ts: posix.timespec
	if posix.clock_gettime(.PROCESS_CPUTIME_ID, &ts) != .OK {
		return 0
	}
	return f64(ts.tv_sec) + f64(ts.tv_nsec) * 1.0e-9
}

// current_peak_rss_kb reads the VmHWM field from /proc/self/status.
current_peak_rss_kb :: proc() -> int {
	data, err := os.read_entire_file("/proc/self/status", context.allocator)
	if err != nil || len(data) == 0 {
		return 0
	}
	defer delete(data, context.allocator)
	needle := "VmHWM:"
	for i in 0 ..= len(data) - len(needle) {
		match := true
		for j in 0 ..< len(needle) {
			if data[i + j] != needle[j] {
				match = false
				break
			}
		}
		if !match {
			continue
		}
		k := i + len(needle)
		for k < len(data) && (data[k] == ' ' || data[k] == '\t') {
			k += 1
		}
		value := 0
		for k < len(data) && data[k] >= '0' && data[k] <= '9' {
			value = value * 10 + int(data[k] - '0')
			k += 1
		}
		return value
	}
	return 0
}

// reset_peak_rss resets VmHWM to the current resident set size.
reset_peak_rss :: proc() {
	_ = os.write_entire_file("/proc/self/clear_refs", []u8{'5', '\n'})
}
