// Sans-I/O storage boundary for the SQLite reader: caller memory or a
// portable core:os file.
package sqlite

import "base:runtime"
import "core:os"

// Memory_VFS reads pages from a caller-owned byte slice, or owns a growable
// byte buffer when opened writable.
Memory_VFS :: struct {
	data:      []u8,
	owned:     [dynamic]u8,
	writable:  bool,
	allocator: runtime.Allocator,
}

// memory_vfs_init binds vfs to read-only caller data. The slice must outlive
// every user.
memory_vfs_init :: proc(vfs: ^Memory_VFS, data: []u8) -> Error {
	if vfs == nil {
		return .Invalid_Argument
	}
	vfs^ = {}
	vfs.data = data
	return .None
}

// File_VFS reads or writes one portable core:os file.
File_VFS :: struct {
	file:      ^os.File,
	size:      i64,
	path:      string,
	allocator: runtime.Allocator,
	writable:  bool,
}

// file_vfs_open opens path read-only and records its size.
@(require_results)
file_vfs_open :: proc(vfs: ^File_VFS, path: string) -> Error {
	if vfs == nil || len(path) == 0 {
		return .Invalid_Argument
	}
	vfs^ = {}
	f, oerr := os.open(path, {.Read})
	if oerr != nil {
		return .IO_Error
	}
	sz, serr := os.file_size(f)
	if serr != nil || sz < 0 {
		_ = os.close(f)
		return .IO_Error
	}
	vfs.file = f
	vfs.size = sz
	return .None
}

// file_vfs_close closes the file if open and clears the handle.
@(require_results)
file_vfs_close :: proc(vfs: ^File_VFS) -> Error {
	if vfs == nil {
		return .Invalid_Argument
	}
	if len(vfs.path) > 0 && raw_data(vfs.path) != nil {
		delete(vfs.path, vfs.allocator)
	}
	if vfs.file == nil {
		vfs^ = {}
		return .None
	}
	cerr := os.close(vfs.file)
	vfs^ = {}
	if cerr != nil {
		return .IO_Error
	}
	return .None
}

// VFS selects the storage backend at run time through a tagged union.
VFS :: union {
	^Memory_VFS,
	^File_VFS,
}

// vfs_size returns the byte length of the backing store.
@(require_results)
vfs_size :: proc(vfs: VFS) -> (i64, Error) {
	switch v in vfs {
	case nil:
		return 0, .Invalid_Argument
	case ^Memory_VFS:
		if v == nil {
			return 0, .Invalid_Argument
		}
		return i64(len(v.data)), .None
	case ^File_VFS:
		if v == nil || v.file == nil {
			return 0, .Invalid_Argument
		}
		return v.size, .None
	}
	return 0, .Invalid_Argument
}

// vfs_read_exact copies len(dst) bytes starting at offset, guarded against
// negative offsets and offset overflow.
@(require_results)
vfs_read_exact :: proc(vfs: VFS, offset: i64, dst: []u8) -> Error {
	if offset < 0 || len(dst) < 0 {
		return .Invalid_Argument
	}
	end := offset + i64(len(dst))
	if end < offset {
		return .Invalid_Argument
	}
	switch v in vfs {
	case nil:
		return .Invalid_Argument
	case ^Memory_VFS:
		if v == nil {
			return .Invalid_Argument
		}
		if end > i64(len(v.data)) {
			return .Page_Out_Of_Range
		}
		copy(dst, v.data[int(offset):int(end)])
		return .None
	case ^File_VFS:
		if v == nil || v.file == nil {
			return .Invalid_Argument
		}
		if end > v.size {
			return .Page_Out_Of_Range
		}
		total := 0
		for total < len(dst) {
			n, rerr := os.read_at(v.file, dst[total:], offset + i64(total))
			if n > 0 {
				total += n
			}
			if total == len(dst) {
				break
			}
			if rerr != nil || n <= 0 {
				return .IO_Error
			}
		}
		return .None
	}
	return .Invalid_Argument
}
