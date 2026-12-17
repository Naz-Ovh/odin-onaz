#+build linux
package main

import "core:os"
import "core:strconv"
import "core:strings"

read_vmhwm_kib :: proc() -> int {
	data, err := os.read_entire_file("/proc/self/status", context.allocator)
	if err != nil {
		return 0
	}
	defer delete(data, context.allocator)
	rest := string(data)
	for line in strings.split_lines_iterator(&rest) {
		if strings.has_prefix(line, "VmHWM:") {
			fields := strings.fields(line[len("VmHWM:"):], context.allocator)
			defer delete(fields, context.allocator)
			if len(fields) > 0 {
				if v, ok := strconv.parse_int(fields[0]); ok {
					return v
				}
			}
		}
	}
	return 0
}
