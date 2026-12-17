#+build !linux
#+build !windows
#+build !darwin
package portmap

// Gateway-discovery stub for operating systems without a backend
// (Linux, Windows and macOS have their own files). Adding an OS is
// a new gateway_<os>.odin plus removing it from the tags above.

@(require_results)
gateway_discover_impl :: proc(allocator := context.temp_allocator) -> (Gateway_Info, Portmap_Error) {
	_ = allocator
	return {}, invalid_error("gateway discovery is not implemented on this OS")
}
