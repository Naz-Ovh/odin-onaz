#+build !linux
package main

self_cpu_seconds :: proc() -> f64 {
	return 0
}

children_cpu_seconds :: proc() -> f64 {
	return 0
}
