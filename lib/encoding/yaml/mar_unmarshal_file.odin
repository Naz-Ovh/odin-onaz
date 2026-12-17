#+build !freestanding
#+build !js
// File-based YAML unmarshaling. Excluded on js/wasm and freestanding targets,
// where core:os file reads are unavailable.
package yaml

import "core:os"

@(private, require_results)
mar_unmarshal_file_any :: proc(
	path: string,
	dst: any,
	opts := UNMARSHAL_DEFAULT,
	allocator := context.allocator,
) -> Unmarshal_Error {
	raw, rerr := os.read_entire_file_from_path(path, allocator)
	if rerr != nil {
		return Unmarshal_Error{kind = .Io_Error, message = "failed to read YAML file"}
	}
	defer delete(raw, allocator)
	return mar_unmarshal_any(string(raw), dst, opts, allocator)
}

// unmarshal_file reads a YAML file at path and decodes it directly into ptr.
@(require_results)
unmarshal_file :: proc(
	path: string,
	ptr: ^$T,
	opts := UNMARSHAL_DEFAULT,
	allocator := context.allocator,
) -> Unmarshal_Error {
	return mar_unmarshal_file_any(path, any{ptr, typeid_of(T)}, opts, allocator)
}
