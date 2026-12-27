package upload

import "base:runtime"
import win "core:sys/windows"

// rename_no_replace atomically renames old to new only when new does not exist.
// Without MOVEFILE_REPLACE_EXISTING, MoveFileExW fails when the target exists.
rename_no_replace :: proc(old_path, new_path: string, alloc: runtime.Allocator) -> Publish_Result {
	_ = alloc
	from := win.utf8_to_wstring_alloc(old_path, context.temp_allocator)
	if from == nil {
		return .Failed
	}
	to := win.utf8_to_wstring_alloc(new_path, context.temp_allocator)
	if to == nil {
		return .Failed
	}
	if win.MoveFileExW(from, to, 0) {
		return .Done
	}
	err := win.GetLastError()
	if err == win.ERROR_FILE_EXISTS || err == win.ERROR_ALREADY_EXISTS {
		return .Exist
	}
	return .Failed
}
