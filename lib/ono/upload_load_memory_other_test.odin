#+build !linux
package ono

// upload_load_memory_kib is unavailable on this platform.
@(private)
upload_load_memory_kib :: proc(field: string) -> int {
	_ = field
	return -1
}
