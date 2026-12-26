// Bounds the shared Odin build cache in the repository root.
package cache_limit

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:sort"
import "core:strings"
import "core:time"

DEFAULT_MAX_BYTES :: u64(1 << 30)
DEFAULT_TARGET_BYTES :: u64(512 << 20)

@(private)
Candidate :: struct {
	path:      string,
	size:      u64,
	last_used: i64,
}

// limit_cache trims cache_dir (direct child folders only) when it is larger
// than max_bytes, deleting least-recently-used folders until it is below
// target_bytes. A cache folder's last use is the newest access time of the
// files inside it; its own timestamps only show when it was created. Links
// are never followed, missing folders are silent, and folders that cannot be
// deleted are skipped with a message.
limit_cache :: proc(
	cache_dir := ".odin-cache",
	max_bytes := DEFAULT_MAX_BYTES,
	target_bytes := DEFAULT_TARGET_BYTES,
	allocator := context.allocator,
) {
	root_info, root_err := os.lstat(cache_dir, allocator)
	if root_err != nil {
		return
	}
	root_is_dir := root_info.type == .Directory
	os.file_info_delete(root_info, allocator)
	if !root_is_dir {
		return
	}
	entries, read_err := os.read_all_directory_by_path(cache_dir, allocator)
	if read_err != nil {
		fmt.eprintfln("cache limit: cannot read %s: %s", cache_dir, read_err)
		return
	}
	defer os.file_info_slice_delete(entries, allocator)

	candidates := make([dynamic]Candidate, allocator)
	defer {
		for candidate in candidates {
			delete(candidate.path, allocator)
		}
		delete(candidates)
	}
	total: u64
	for entry in entries {
		name := entry.name
		if name == "" || name == "." || name == ".." || strings.contains_any(name, "/\\") {
			continue
		}
		path, join_err := os.join_path({cache_dir, name}, allocator)
		if join_err != nil {
			continue
		}
		info, stat_err := os.lstat(path, allocator)
		if stat_err != nil {
			delete(path, allocator)
			continue
		}
		type := info.type
		size := info.size
		os.file_info_delete(info, allocator)
		if type == .Regular {
			if size > 0 {
				total += u64(size)
			}
			delete(path, allocator)
			continue
		}
		if type != .Directory {
			delete(path, allocator)
			continue
		}
		folder_size, last_used, measured_err := measure_folder(path, allocator)
		if measured_err != nil {
			if measured_err != .Not_Exist {
				fmt.eprintfln("cache limit: skip %s: %s", path, measured_err)
			}
			delete(path, allocator)
			continue
		}
		total += folder_size
		append(&candidates, Candidate{path = path, size = folder_size, last_used = last_used})
	}
	if total <= max_bytes {
		return
	}
	evict_oldest(candidates[:], total, target_bytes, allocator)
}

// evict_oldest deletes candidates in least-recently-used order until the
// remaining total is below target_bytes. A folder that fails to delete is
// skipped with a message.
@(private)
evict_oldest :: proc(candidates: []Candidate, total, target_bytes: u64, allocator: runtime.Allocator) {
	sort.quick_sort_proc(candidates, proc(a, b: Candidate) -> int {
		if a.last_used != b.last_used {
			return -1 if a.last_used < b.last_used else 1
		}
		return strings.compare(a.path, b.path)
	})
	remaining := total
	for &candidate in candidates {
		if remaining < target_bytes {
			break
		}
		info, stat_err := os.lstat(candidate.path, allocator)
		if stat_err == .Not_Exist {
			remaining -= min(candidate.size, remaining)
			continue
		}
		if stat_err != nil {
			fmt.eprintfln("cache limit: skip %s: %s", candidate.path, stat_err)
			continue
		}
		is_dir := info.type == .Directory
		os.file_info_delete(info, allocator)
		if !is_dir {
			fmt.eprintfln("cache limit: skip %s: no longer a directory", candidate.path)
			continue
		}
		if remove_err := os.remove_all(candidate.path); remove_err != nil {
			fmt.eprintfln("cache limit: skip %s: %s", candidate.path, remove_err)
			continue
		}
		remaining -= min(candidate.size, remaining)
	}
}

// measure_folder totals regular files below path and finds the newest file
// access time, without descending into links. The folder's own directory
// times are ignored because reading it updates the access time.
@(private)
measure_folder :: proc(path: string, allocator: runtime.Allocator) -> (size: u64, last_used: i64, err: os.Error) {
	entries, read_err := os.read_all_directory_by_path(path, allocator)
	if read_err != nil {
		return 0, 0, read_err
	}
	defer os.file_info_slice_delete(entries, allocator)
	for entry in entries {
		child, join_err := os.join_path({path, entry.name}, allocator)
		if join_err != nil {
			err = join_err
			continue
		}
		info, stat_err := os.lstat(child, allocator)
		if stat_err != nil {
			delete(child, allocator)
			if stat_err != .Not_Exist && err == nil {
				err = stat_err
			}
			continue
		}
		type := info.type
		child_size := info.size
		if type == .Regular {
			if child_size > 0 {
				size += u64(child_size)
			}
			used := max(
				time.time_to_unix_nano(info.access_time),
				time.time_to_unix_nano(info.modification_time),
			)
			if used > last_used {
				last_used = used
			}
		}
		os.file_info_delete(info, allocator)
		if type == .Directory {
			sub_size, sub_last, sub_err := measure_folder(child, allocator)
			size += sub_size
			if sub_last > last_used {
				last_used = sub_last
			}
			if sub_err != nil && sub_err != .Not_Exist && err == nil {
				err = sub_err
			}
		}
		delete(child, allocator)
	}
	return
}
