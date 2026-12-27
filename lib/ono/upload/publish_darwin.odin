package upload

import "base:intrinsics"
import "base:runtime"
import "core:strings"
import "core:sys/darwin"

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
	// Darwin AT_FDCWD is -2 and RENAME_EXCL (fail when the target exists) is 4.
	ret := intrinsics.syscall(darwin.unix_offset_syscall(.renameatx_np), transmute(uintptr)i64(-2), transmute(uintptr)old_c, transmute(uintptr)i64(-2), transmute(uintptr)new_c, uintptr(4))
	if ret == 0 {
		return .Done
	}
	// EEXIST is 17 on Darwin.
	if darwin.errno() == 17 {
		return .Exist
	}
	return .Failed
}
