// Atomic text writers for the site export.
package docs_ir

import "base:runtime"
import "core:fmt"
import "core:os"

// write_text_if_changed writes content only when the file content differs.
@(private)
write_text_if_changed :: proc(path: string, content: string, allocator: runtime.Allocator) -> (bool, Load_Error) {
	if os.exists(path) {
		existing, rerr := os.read_entire_file_from_path(path, allocator)
		if rerr == nil {
			same := string(existing) == content
			delete(existing, allocator)
			if same {
				return false, {}
			}
		}
	}
	err := write_text_atomic(path, content, allocator)
	if len(err.message) > 0 {
		return false, err
	}
	return true, {}
}

@(private)
write_text_atomic :: proc(path: string, content: string, allocator: runtime.Allocator) -> Load_Error {
	if len(path) == 0 {
		return make_load_error("", 0, 0, "output path is empty", allocator)
	}
	dir := os.dir(path)
	if len(dir) > 0 && dir != "." && !os.exists(dir) {
		if derr := os.make_directory_all(dir); derr != nil {
			return make_load_error(path, 0, 0, "cannot create parent directory", allocator)
		}
	}
	tmp_path := fmt.aprintf("%s.tmp", path, allocator = allocator)
	defer delete(tmp_path, allocator)
	if werr := os.write_entire_file(tmp_path, content); werr != nil {
		_ = os.remove(tmp_path)
		return make_load_error(path, 0, 0, "cannot write output file", allocator)
	}
	if rerr := os.rename(tmp_path, path); rerr != nil {
		_ = os.remove(tmp_path)
		return make_load_error(path, 0, 0, "cannot replace output file", allocator)
	}
	return {}
}

