package main

import "base:runtime"
import "core:archive"
import "core:archive/tar"
import "core:compress"
import "core:fmt"
import "core:os"
import "core:strings"
import "onaz:net/http"

Error :: union #shared_nil {
	Install_Error,
	http.Error,
	compress.Error,
	archive.Error,
	os.Error,
	runtime.Allocator_Error,
}

// extract_tar writes the archive, minus its top-level folder, to dest. It is
// all or nothing: files go to a sibling directory that is renamed to dest at
// the end. A sibling left by an interrupted run is removed first.
@(require_results)
extract_tar :: proc(data: []u8, dest: string, allocator := context.allocator) -> Error {
	parent, name := os.split_path(dest)
	if len(parent) == 0 {
		parent = "."
	}
	partial := fmt.aprintf("%s/.%s.partial", parent, name, allocator = allocator)
	defer delete(partial, allocator)

	if os.exists(partial) {
		os.remove_all(partial) or_return
	}
	ensure_directory(parent) or_return
	os.make_directory(partial) or_return

	installed := false
	// Best effort: a leftover is removed by the next run.
	defer if !installed {
		_ = os.remove_all(partial)
	}
	write_members(data, partial, allocator) or_return
	os.rename(partial, dest) or_return
	installed = true
	return nil
}

@(require_results)
write_members :: proc(data: []u8, root: string, allocator: runtime.Allocator) -> Error {
	reader: tar.Reader
	tar.open_from_bytes(&reader, data, allocator = allocator) or_return
	defer tar.close(&reader)
	it := tar.iterator_create(&reader)
	defer tar.iterator_destroy(&it)

	top: string
	defer delete(top, allocator)
	files := 0
	// The reader consumes pax headers, including the leading global one.
	for info in tar.iterate(&it) {
		switch tar.current_entry(&it).typeflag {
		case '0', 0, '5':
		case:
			return Install_Error.Unsupported_Entry
		}
		first, rest := split_member_path(info.path) or_return
		if len(top) == 0 {
			top = strings.clone(first, allocator) or_return
		} else if first != top {
			return Install_Error.Unsafe_Entry
		}
		is_directory := info.type == .Directory
		if len(rest) == 0 {
			if !is_directory {
				return Install_Error.Unsafe_Entry
			}
			continue
		}
		path := fmt.aprintf("%s/%s", root, rest, allocator = allocator)
		defer delete(path, allocator)
		if is_directory {
			ensure_directory(path) or_return
		} else {
			dir, _ := os.split_path(path)
			ensure_directory(dir) or_return
			write_member(&it, path) or_return
			files += 1
		}
	}
	_, iterate_err := tar.iterator_error(&it)
	if iterate_err != nil {
		return iterate_err
	}
	if files == 0 {
		return Install_Error.Empty_Archive
	}
	return nil
}

// split_member_path validates an entry path and splits off its first folder.
// Absolute paths, "..", ".", empty parts, backslashes and drive letters are
// rejected on every platform.
@(require_results)
split_member_path :: proc(path: string) -> (first, rest: string, err: Error) {
	clean := strings.trim_suffix(path, "/")
	if len(clean) == 0 || strings.contains_rune(clean, '\\') || archive.check_member_path(clean, true) != nil {
		return "", "", Install_Error.Unsafe_Entry
	}
	remaining := clean
	for part in strings.split_iterator(&remaining, "/") {
		if len(part) == 0 || part == "." {
			return "", "", Install_Error.Unsafe_Entry
		}
	}
	slash := strings.index_byte(clean, '/')
	if slash < 0 {
		return clean, "", nil
	}
	return clean[:slash], clean[slash + 1:], nil
}

@(require_results)
ensure_directory :: proc(path: string) -> Error {
	if os.is_directory(path) {
		return nil
	}
	os.make_directory_all(path) or_return
	return nil
}

// write_member creates a new file and flushes it, so the final rename never
// publishes unwritten data.
@(require_results)
write_member :: proc(it: ^tar.Iterator, path: string) -> (err: Error) {
	file := os.open(path, {.Write, .Create, .Excl}, os.Permissions_Default_File) or_return
	defer {
		close_err := os.close(file)
		if err == nil && close_err != nil {
			err = close_err
		}
	}
	tar.extract_current(it, os.to_stream(file)) or_return
	os.sync(file) or_return
	return nil
}
