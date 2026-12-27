#+build !linux
#+build !windows
#+build !darwin
package upload

import "base:runtime"

// rename_no_replace has no portable form on this operating system.
rename_no_replace :: proc(old_path, new_path: string, alloc: runtime.Allocator) -> Publish_Result {
	_ = old_path
	_ = new_path
	_ = alloc
	return .Failed
}
