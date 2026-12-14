#+build !freestanding
#+build !js
// File-based TOML unmarshaling. Excluded on js/wasm and freestanding targets,
// where core:os file reads are unavailable.
package toml

import "core:os"

@(private, require_results)
unmarshal_file_any :: proc(path: string, dst: any, opts := UNMARSHAL_DEFAULT, allocator := context.allocator) -> Unmarshal_Error {
	raw, rerr := os.read_entire_file_from_path(path, allocator)
	if rerr != nil {
		return Unmarshal_Error{kind = .Io_Error, message = "failed to read TOML file"}
	}
	defer delete(raw, allocator)
	return unmarshal_any(string(raw), dst, opts, allocator)
}

// unmarshal_file reads a TOML file at path and decodes it directly into ptr.
@(require_results)
unmarshal_file :: proc(
	path: string,
	ptr: ^$T,
	opts := UNMARSHAL_DEFAULT,
	allocator := context.allocator,
) -> Unmarshal_Error {
	return unmarshal_file_any(path, any{ptr, typeid_of(T)}, opts, allocator)
}
