package upload

import "base:runtime"
import "core:strings"
import "core:sys/linux"

// rename_no_replace atomically renames old to new only when new does not exist.
rename_no_replace :: proc(old_path, new_path: string, alloc: runtime.Allocator) -> Publish_Result {
	_ = alloc
	old_c, oerr := strings.clone_to_cstring(old_path, context.temp_allocator)
	if oerr != nil {
		return .Failed
	}
	new_c, nerr := strings.clone_to_cstring(new_path, context.temp_allocator)
	if nerr != nil {
		return .Failed
	}
	errno := linux.renameat2(linux.AT_FDCWD, old_c, linux.AT_FDCWD, new_c, {.NOREPLACE})
	#partial switch errno {
	case .NONE:
		return .Done
	case .EEXIST:
		return .Exist
	}
	return .Failed
}
