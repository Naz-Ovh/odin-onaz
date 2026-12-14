// Automatic file/directory/icon/version collection for onaz:pack.Config.
package pack

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:sort"
import "core:strings"
import core "onaz:pack/core"

@(private)
Blob_Pool :: struct {
	bufs:      [dynamic][]u8,
	strs:      [dynamic]string,
	allocator: runtime.Allocator,
}

@(private)
blob_pool_init :: proc(p: ^Blob_Pool, allocator: runtime.Allocator) {
	p.allocator = allocator
	p.bufs = make([dynamic][]u8, 0, 64, allocator)
	p.strs = make([dynamic]string, 0, 64, allocator)
}

@(private)
blob_pool_destroy :: proc(p: ^Blob_Pool) {
	for b in p.bufs {
		delete(b, p.allocator)
	}
	for s in p.strs {
		delete(s, p.allocator)
	}
	delete(p.bufs)
	delete(p.strs)
}

@(private, require_results)
resolve_version :: proc(cfg: ^Config, pool: ^Blob_Pool) -> (string, Error) {
	if len(cfg.version) > 0 {
		return cfg.version, .None
	}
	if len(cfg.version_file) == 0 {
		return "", .Bad_Input
	}
	raw, err := os.read_entire_file(cfg.version_file, pool.allocator)
	if err != nil {
		if cfg.verbose {
			fmt.eprintfln("pack: reading version_file %s: %v", cfg.version_file, err)
		}
		return "", .Io_Failed
	}
	append(&pool.bufs, raw)
	v := strings.trim_space(string(raw))
	if len(v) == 0 {
		return "", .Bad_Input
	}
	return v, .None
}

@(private, require_results)
load_binary_asset :: proc(inline: []u8, path: string, pool: ^Blob_Pool, max_mtime: ^u64, verbose: bool) -> ([]u8, Error) {
	if len(inline) > 0 {
		return inline, .None
	}
	if len(path) == 0 {
		return nil, .None
	}
	data, err := os.read_entire_file(path, pool.allocator)
	if err != nil {
		if verbose {
			fmt.eprintfln("pack: reading %s: %v", path, err)
		}
		return nil, .Io_Failed
	}
	append(&pool.bufs, data)
	update_file_mtime(path, max_mtime)
	return data, .None
}

@(private, require_results)
collect_all_files :: proc(
	bin_dir: string,
	binaries, target_files: []Source_File,
	target_dirs: []Source_Dir,
	shared_files: []Source_File,
	shared_dirs: []Source_Dir,
	default_part: string,
	pool: ^Blob_Pool,
	max_mtime: ^u64,
	verbose: bool,
) -> ([]core.File_Entry, Error) {
	out := make([dynamic]core.File_Entry, 0, 64, context.temp_allocator)
	if out == nil {
		return nil, .Alloc_Failed
	}
	if err := append_source_files(&out, bin_dir, binaries, default_part, true, pool, max_mtime, verbose); err != .None {
		return nil, err
	}
	if err := append_source_files(&out, "", target_files, default_part, false, pool, max_mtime, verbose); err != .None {
		return nil, err
	}
	if err := append_source_files(&out, "", shared_files, default_part, false, pool, max_mtime, verbose); err != .None {
		return nil, err
	}
	if err := append_source_dirs(&out, target_dirs, default_part, pool, max_mtime, verbose); err != .None {
		return nil, err
	}
	if err := append_source_dirs(&out, shared_dirs, default_part, pool, max_mtime, verbose); err != .None {
		return nil, err
	}
	if len(out) == 0 {
		return nil, .Bad_Input
	}
	return out[:], .None
}

@(private, require_results)
append_source_files :: proc(
	out: ^[dynamic]core.File_Entry,
	bin_dir: string,
	list: []Source_File,
	default_part: string,
	force_exec: bool,
	pool: ^Blob_Pool,
	max_mtime: ^u64,
	verbose: bool,
) -> Error {
	clean_bin := strings.trim_right(bin_dir, "/\\")
	for f in list {
		part := f.part if len(f.part) > 0 else default_part
		exec := f.executable || force_exec
		if len(f.symlink_target) > 0 {
			append(out, core.File_Entry{rel_path = f.rel_path, part = part, symlink_target = f.symlink_target})
			continue
		}
		if len(f.data) > 0 {
			append(out, core.File_Entry{rel_path = f.rel_path, data = f.data, part = part, executable = exec})
			continue
		}
		disk_path := f.src_path if len(f.src_path) > 0 else f.rel_path
		if len(clean_bin) > 0 && !is_rooted_path(disk_path) && !os.exists(disk_path) {
			cand := fmt.tprintf("%s/%s", clean_bin, disk_path)
			if os.exists(cand) || !os.exists(disk_path) {
				disk_path = cand
			}
		}
		data, rerr := os.read_entire_file(disk_path, pool.allocator)
		if rerr != nil {
			if verbose {
				fmt.eprintfln("pack: reading %s: %v", disk_path, rerr)
			}
			return .Io_Failed
		}
		append(&pool.bufs, data)
		update_file_mtime(disk_path, max_mtime)
		append(out, core.File_Entry{rel_path = f.rel_path, data = data, part = part, executable = exec})
	}
	return .None
}

@(private, require_results)
append_source_dirs :: proc(
	out: ^[dynamic]core.File_Entry,
	dirs: []Source_Dir,
	default_part: string,
	pool: ^Blob_Pool,
	max_mtime: ^u64,
	verbose: bool,
) -> Error {
	for d in dirs {
		if len(d.src_dir) == 0 {
			continue
		}
		base := strings.trim_right(d.src_dir, "/\\")
		if len(d.required_marker) > 0 {
			marker := fmt.tprintf("%s/%s", base, d.required_marker)
			if !os.exists(marker) {
				if verbose {
					fmt.eprintfln("pack: missing required marker %s", marker)
				}
				return .Bad_Input
			}
		}
		part := d.part if len(d.part) > 0 else default_part
		prefix := strings.trim(d.dest_prefix, "/\\")
		if err := walk_dir_tree(out, base, prefix, part, pool, max_mtime, verbose); err != .None {
			return err
		}
	}
	return .None
}

@(private, require_results)
walk_dir_tree :: proc(
	out: ^[dynamic]core.File_Entry,
	dir, rel_prefix, part: string,
	pool: ^Blob_Pool,
	max_mtime: ^u64,
	verbose: bool,
) -> Error {
	entries, rerr := os.read_all_directory_by_path(dir, context.temp_allocator)
	if rerr != nil {
		if verbose {
			fmt.eprintfln("pack: reading directory %s: %v", dir, rerr)
		}
		return .Io_Failed
	}
	sort.quick_sort_proc(entries, proc(a, b: os.File_Info) -> int {
		return strings.compare(a.name, b.name)
	})
	for e in entries {
		full := fmt.tprintf("%s/%s", dir, e.name)
		rel_raw := e.name if len(rel_prefix) == 0 else fmt.tprintf("%s/%s", rel_prefix, e.name)
		if e.type == .Directory {
			if err := walk_dir_tree(out, full, rel_raw, part, pool, max_mtime, verbose); err != .None {
				return err
			}
		} else if e.type == .Regular {
			data, ferr := os.read_entire_file(full, pool.allocator)
			if ferr != nil {
				if verbose {
					fmt.eprintfln("pack: reading %s: %v", full, ferr)
				}
				return .Io_Failed
			}
			rel_owned, cerr := strings.clone(rel_raw, pool.allocator)
			if cerr != nil {
				delete(data, pool.allocator)
				return .Alloc_Failed
			}
			append(&pool.bufs, data)
			append(&pool.strs, rel_owned)
			update_file_mtime(full, max_mtime)
			append(out, core.File_Entry{rel_path = rel_owned, data = data, part = part})
		}
	}
	return .None
}

@(private)
is_rooted_path :: proc(p: string) -> bool {
	if len(p) == 0 {
		return false
	}
	if p[0] == '/' || p[0] == '\\' {
		return true
	}
	return len(p) >= 2 && p[1] == ':'
}

@(private)
update_file_mtime :: proc(path: string, max_mtime: ^u64) {
	if st, err := os.stat(path, context.temp_allocator); err == nil {
		secs := st.modification_time._nsec / 1_000_000_000
		if secs > 0 && u64(secs) > max_mtime^ {
			max_mtime^ = u64(secs)
		}
	}
}
