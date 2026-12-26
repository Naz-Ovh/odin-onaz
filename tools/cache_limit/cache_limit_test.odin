package cache_limit

import "core:os"
import "core:strings"
import "core:testing"
import "core:time"

@(private)
join :: proc(parts: ..string) -> string {
	path, err := os.join_path(parts, context.allocator)
	if err != nil {
		return ""
	}
	return path
}

@(private)
exists_in :: proc(parts: ..string) -> bool {
	path := join(..parts)
	defer delete(path, context.allocator)
	return path != "" && os.exists(path)
}

@(private)
put :: proc(t: ^testing.T, path: string, size: int) -> bool {
	parent := path
	for i := len(path) - 1; i >= 0; i -= 1 {
		if path[i] == '/' || path[i] == '\\' {
			parent = path[:i]
			break
		}
	}
	testing.expect_value(t, os.make_directory_all(parent), nil)
	b: strings.Builder
	strings.builder_init(&b)
	defer strings.builder_destroy(&b)
	for _ in 0 ..< size {
		strings.write_byte(&b, 'x')
	}
	return testing.expect_value(t, os.write_entire_file(path, strings.to_string(b)), nil)
}

@(private)
age :: proc(t: ^testing.T, path: string, second: int) {
	stamp := time.unix(i64(second), 0)
	testing.expect_value(t, os.change_times(path, stamp, stamp), nil)
}

@(private)
temp_cache :: proc(t: ^testing.T) -> (root, cache: string, ok: bool) {
	dir, err := os.make_directory_temp("", "onaz-cache-limit-*", context.allocator)
	if !testing.expect_value(t, err, nil) {
		return "", "", false
	}
	cache = join(dir, ".odin-cache")
	if !testing.expect_value(t, os.make_directory_all(cache), nil) {
		_ = os.remove_all(dir)
		delete(dir, context.allocator)
		return "", "", false
	}
	return dir, cache, true
}

@(test)
test_limit_cache_evicts_oldest :: proc(t: ^testing.T) {
	root, cache, ok := temp_cache(t)
	if !ok {
		return
	}
	defer delete(root, context.allocator)
	defer os.remove_all(root)
	defer delete(cache, context.allocator)
	names := [?]string{"a", "b", "c", "d"}
	paths: [len(names)]string
	for name, i in names {
		paths[i] = join(cache, name, "output")
		defer delete(paths[i], context.allocator)
		if !put(t, paths[i], 100) {
			return
		}
		age(t, paths[i], 1000 + i * 10)
	}
	limit_cache(cache, 500, 150)
	for name, i in names {
		testing.expectf(t, exists_in(cache, name), "under limit keeps %s (%d)", name, i)
	}
	limit_cache(cache, 300, 150)
	testing.expect(t, !exists_in(cache, "a"))
	testing.expect(t, !exists_in(cache, "b"))
	testing.expect(t, !exists_in(cache, "c"))
	testing.expect(t, exists_in(cache, "d"))
}

@(test)
test_limit_cache_skips_links_and_missing :: proc(t: ^testing.T) {
	root, cache, ok := temp_cache(t)
	if !ok {
		return
	}
	defer delete(root, context.allocator)
	defer os.remove_all(root)
	defer delete(cache, context.allocator)
	target := join(root, "outside")
	link := join(cache, "link")
	keep := join(cache, "keep", "output")
	big := join(target, "big")
	absent := join(cache, "does-not-exist")
	defer delete(target, context.allocator)
	defer delete(link, context.allocator)
	defer delete(keep, context.allocator)
	defer delete(big, context.allocator)
	defer delete(absent, context.allocator)
	if !put(t, big, 1000) || !put(t, keep, 100) {
		return
	}
	age(t, keep, 1000)
	testing.expect_value(t, os.symlink(target, link), nil)
	limit_cache(cache, 150, 50)
	testing.expect(t, exists_in(cache, "keep"))
	testing.expect(t, exists_in(target, "big"))
	info, err := os.lstat(link, context.allocator)
	if testing.expect_value(t, err, nil) {
		testing.expect_value(t, info.type, os.File_Type.Symlink)
		os.file_info_delete(info, context.allocator)
	}
	limit_cache(absent, 0, 0)
}

@(test)
test_limit_cache_skips_undeletable :: proc(t: ^testing.T) {
	when ODIN_OS == .Windows {
		_ = t
		return
	}
	root, cache, ok := temp_cache(t)
	if !ok {
		return
	}
	defer delete(root, context.allocator)
	defer os.remove_all(root)
	defer delete(cache, context.allocator)
	blocked := join(cache, "blocked")
	blocked_file := join(blocked, "output")
	next_file := join(cache, "next", "output")
	young_file := join(cache, "young", "output")
	defer delete(blocked, context.allocator)
	defer delete(blocked_file, context.allocator)
	defer delete(next_file, context.allocator)
	defer delete(young_file, context.allocator)
	if !put(t, blocked_file, 100) || !put(t, next_file, 100) || !put(t, young_file, 100) {
		return
	}
	age(t, blocked_file, 1000)
	age(t, next_file, 2000)
	age(t, young_file, 3000)
	testing.expect_value(t, os.change_mode(blocked, os.perm_number(0o500)), nil)
	defer os.change_mode(blocked, os.perm_number(0o755))
	limit_cache(cache, 150, 50)
	testing.expect(t, os.exists(blocked_file))
	testing.expect(t, !os.exists(next_file))
	testing.expect(t, !os.exists(young_file))
}
