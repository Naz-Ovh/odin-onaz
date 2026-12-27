#+build !linux
package upstream

// peak_kib is only measured on Linux.
peak_kib :: proc() -> int {
	return 0
}
