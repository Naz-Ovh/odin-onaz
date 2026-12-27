#+build linux
package ono

import "core:os"
import "core:strconv"
import "core:strings"

// upload_load_memory_kib reads a named memory value when the host provides it.
@(private)
upload_load_memory_kib :: proc(field: string) -> int {
	file, err := os.open("/proc/self/status")
	if err != nil {
		return -1
	}
	buf: [8192]u8
	n, read_err := os.read(file, buf[:])
	close_err := os.close(file)
	if read_err != nil || close_err != nil {
		return -1
	}
	text := string(buf[:n])
	at := strings.index(text, field)
	if at < 0 {
		return -1
	}
	value := strings.trim_left_space(text[at + len(field):])
	end := strings.index_byte(value, ' ')
	if end < 0 {
		return -1
	}
	peak, ok := strconv.parse_int(value[:end], 10)
	if ok {
		return peak
	}
	return -1
}

