#+build !linux
#+build !windows
#+build !darwin
package dns

// Unsupported OS fallback: no system DNS configuration is read.

@(require_results)
load_config :: proc(allocator := context.allocator) -> (Config, Error) {
	_ = allocator
	return {}, .Platform_Unsupported
}

@(require_results)
load_hosts :: proc(allocator := context.allocator) -> ([]Hosts_Entry, Error) {
	_ = allocator
	return nil, .Platform_Unsupported
}
