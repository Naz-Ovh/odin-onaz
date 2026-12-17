// Materializes a Linux `/usr` installation tree from App_Info,
// File_Entry payload, and Linux_Options, plus shared file-writing
// and desktop-entry helpers.
package pack_core

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:sort"
import "core:strings"

// effective_lib_dir resolves the relative `/usr/lib/<id>` install dir.
@(require_results)
effective_lib_dir :: proc(info: App_Info, opts: Linux_Options, allocator := context.allocator) -> (string, Error) {
	if len(opts.lib_dir) > 0 {
		clean := strings.trim(opts.lib_dir, "/")
		s, err := strings.clone(clean, allocator)
		if err != nil {
			return "", .Alloc_Failed
		}
		return s, .None
	}
	s := fmt.aprintf("usr/lib/%s", info.id, allocator = allocator)
	if len(s) == 0 {
		return "", .Alloc_Failed
	}
	return s, .None
}

// effective_bin_dir resolves the relative `/usr/bin` symlink dir.
@(require_results)
effective_bin_dir :: proc(opts: Linux_Options) -> string {
	if len(opts.bin_dir) > 0 {
		return strings.trim(opts.bin_dir, "/")
	}
	return "usr/bin"
}

// render_desktop_entry produces a FreeDesktop `.desktop` file from info/opts.
@(require_results)
render_desktop_entry :: proc(info: App_Info, opts: Linux_Options, allocator := context.allocator) -> (string, Error) {
	if len(opts.desktop_entry_override) > 0 {
		s, err := strings.clone(opts.desktop_entry_override, allocator)
		if err != nil {
			return "", .Alloc_Failed
		}
		return s, .None
	}
	b := strings.builder_make(allocator)
	ok := false
	defer if !ok {
		strings.builder_destroy(&b)
	}
	wm := info.wm_class if len(info.wm_class) > 0 else info.id
	gen := info.generic_name if len(info.generic_name) > 0 else info.name
	comment := info.summary if len(info.summary) > 0 else info.name
	strings.write_string(&b, "[Desktop Entry]\nType=Application\nVersion=1.0\n")
	fmt.sbprintf(&b, "Name=%s\nGenericName=%s\nComment=%s\n", info.name, gen, comment)
	fmt.sbprintf(&b, "Exec=%s\nIcon=%s\nTerminal=false\n", opts.desktop_exec, info.id)
	if len(info.categories) > 0 {
		strings.write_string(&b, "Categories=")
		for cat in info.categories {
			strings.write_string(&b, cat)
			strings.write_byte(&b, ';')
		}
		strings.write_byte(&b, '\n')
	}
	if len(info.keywords) > 0 {
		strings.write_string(&b, "Keywords=")
		for kw in info.keywords {
			strings.write_string(&b, kw)
			strings.write_byte(&b, ';')
		}
		strings.write_byte(&b, '\n')
	}
	fmt.sbprintf(&b, "StartupNotify=true\nStartupWMClass=%s\n", wm)
	ok = true
	return strings.to_string(b), .None
}

// build_linux_tree expands payload files, icons, `.desktop` entry,
// bin symlinks, and sorted ancestor directories relative to `/`.
@(require_results)
build_linux_tree :: proc(info: App_Info, files: []File_Entry, opts: Linux_Options, allocator := context.allocator) -> ([]Tree_Entry, Error) {
	if !validate_app_info(info) {
		return nil, .Bad_Input
	}
	lib_dir, lerr := effective_lib_dir(info, opts, context.temp_allocator)
	if lerr != .None {
		return nil, lerr
	}
	bin_dir := effective_bin_dir(opts)

	list, aerr := make([dynamic]Tree_Entry, 0, len(files) + 24, allocator)
	if aerr != nil {
		return nil, .Alloc_Failed
	}
	ok := false
	defer if !ok {
		tree_destroy(list[:], allocator)
	}

	if err := append_payload_entries(&list, lib_dir, files, allocator); err != .None {
		return nil, err
	}
	if err := append_icon_and_desktop(&list, info, opts, allocator); err != .None {
		return nil, err
	}
	if err := append_bin_links(&list, lib_dir, bin_dir, opts.bin_links, allocator); err != .None {
		return nil, err
	}
	if err := append_ancestor_dirs(&list, allocator); err != .None {
		return nil, err
	}
	sort.quick_sort_proc(list[:], proc(a, b: Tree_Entry) -> int {
		return strings.compare(a.path, b.path)
	})
	ok = true
	return list[:], .None
}

@(private = "file")
append_payload_entries :: proc(list: ^[dynamic]Tree_Entry, lib_dir: string, files: []File_Entry, allocator: runtime.Allocator) -> Error {
	for f in files {
		if len(f.part) == 0 {
			continue
		}
		rel := strings.trim(f.rel_path, "/")
		if len(rel) == 0 {
			return .Bad_Input
		}
		path := fmt.aprintf("%s/%s", lib_dir, rel, allocator = allocator)
		if len(path) == 0 {
			return .Alloc_Failed
		}
		if len(f.symlink_target) > 0 {
			sym, serr := strings.clone(f.symlink_target, allocator)
			if serr != nil {
				delete(path, allocator)
				return .Alloc_Failed
			}
			append(list, Tree_Entry{path = path, mode = 0o777, symlink = sym})
		} else {
			mode := u32(0o755) if f.executable else u32(0o644)
			append(list, Tree_Entry{path = path, mode = mode, data = f.data, owns_data = false})
		}
	}
	return .None
}

@(private = "file")
append_icon_and_desktop :: proc(list: ^[dynamic]Tree_Entry, info: App_Info, opts: Linux_Options, allocator: runtime.Allocator) -> Error {
	if len(info.icon_svg) > 0 {
		path := fmt.aprintf("usr/share/icons/hicolor/scalable/apps/%s.svg", info.id, allocator = allocator)
		if len(path) == 0 {
			return .Alloc_Failed
		}
		append(list, Tree_Entry{path = path, mode = 0o644, data = info.icon_svg, owns_data = false})
	}
	if len(info.icon_png) > 0 {
		path := fmt.aprintf("usr/share/icons/hicolor/128x128/apps/%s.png", info.id, allocator = allocator)
		if len(path) == 0 {
			return .Alloc_Failed
		}
		append(list, Tree_Entry{path = path, mode = 0o644, data = info.icon_png, owns_data = false})
	}
	if len(opts.desktop_entry_override) > 0 || len(opts.desktop_exec) > 0 {
		text, derr := render_desktop_entry(info, opts, allocator)
		if derr != .None {
			return derr
		}
		path := fmt.aprintf("usr/share/applications/%s.desktop", info.id, allocator = allocator)
		if len(path) == 0 {
			delete(text, allocator)
			return .Alloc_Failed
		}
		append(list, Tree_Entry{path = path, mode = 0o644, data = transmute([]u8)text, owns_data = true})
	}
	return .None
}

@(private = "file")
append_bin_links :: proc(list: ^[dynamic]Tree_Entry, lib_dir, bin_dir: string, links: []Bin_Link, allocator: runtime.Allocator) -> Error {
	rel_to_lib := relative_symlink_prefix(bin_dir, lib_dir, context.temp_allocator)
	for l in links {
		if len(l.name) == 0 || len(l.target_rel) == 0 {
			continue
		}
		path := fmt.aprintf("%s/%s", bin_dir, strings.trim(l.name, "/"), allocator = allocator)
		if len(path) == 0 {
			return .Alloc_Failed
		}
		target := fmt.aprintf("%s/%s", rel_to_lib, strings.trim_left(l.target_rel, "/"), allocator = allocator)
		if len(target) == 0 {
			delete(path, allocator)
			return .Alloc_Failed
		}
		append(list, Tree_Entry{path = path, mode = 0o777, symlink = target})
	}
	return .None
}

// relative_symlink_prefix computes e.g. "../lib/my-app" for bin="usr/bin", lib="usr/lib/my-app".
@(private = "file")
relative_symlink_prefix :: proc(from_dir, to_dir: string, allocator: runtime.Allocator) -> string {
	from_parts := strings.split(from_dir, "/", allocator)
	to_parts := strings.split(to_dir, "/", allocator)
	defer delete(from_parts, allocator)
	defer delete(to_parts, allocator)
	common := 0
	limit := min(len(from_parts), len(to_parts))
	for common < limit && from_parts[common] == to_parts[common] {
		common += 1
	}
	b := strings.builder_make(allocator)
	for _ in common ..< len(from_parts) {
		strings.write_string(&b, "../")
	}
	for i in common ..< len(to_parts) {
		if i > common {
			strings.write_byte(&b, '/')
		}
		strings.write_string(&b, to_parts[i])
	}
	out := strings.to_string(b)
	return strings.trim_right(out, "/")
}

@(private = "file")
append_ancestor_dirs :: proc(list: ^[dynamic]Tree_Entry, allocator: runtime.Allocator) -> Error {
	seen := make(map[string]bool, 32, context.temp_allocator)
	for e in list^ {
		if e.is_dir {
			seen[e.path] = true
		}
	}
	base_n := len(list^)
	for idx in 0 ..< base_n {
		p := list[idx].path
		for i in 0 ..< len(p) {
			if p[i] == '/' && i > 0 {
				sub := p[:i]
				if sub not_in seen {
					seen[sub] = true
					owned, cerr := strings.clone(sub, allocator)
					if cerr != nil {
						return .Alloc_Failed
					}
					append(list, Tree_Entry{path = owned, mode = 0o755, is_dir = true})
				}
			}
		}
	}
	return .None
}

// parent_dir_of returns the directory portion of a file path, or ".".
@(require_results)
parent_dir_of :: proc(path: string) -> string {
	for i := len(path) - 1; i >= 0; i -= 1 {
		if path[i] == '/' || path[i] == '\\' {
			if i == 0 {
				return path[:1]
			}
			return path[:i]
		}
	}
	return "."
}

// write_file_atomic writes data via temp file + rename inside path's directory.
@(require_results)
write_file_atomic :: proc(path: string, data: []u8, executable := false) -> Error {
	if len(path) == 0 {
		return .Bad_Input
	}
	dir := parent_dir_of(path)
	if dir != "." && dir != "/" {
		if merr := os.make_directory_all(dir); merr != nil && merr != .Exist {
			return .Io_Failed
		}
	}
	tmp, terr := os.create_temp_file(dir, ".onaz-pack-*")
	if terr != nil {
		return .Io_Failed
	}
	tmp_name, cerr := strings.clone(os.name(tmp), context.temp_allocator)
	if cerr != nil {
		_ = os.close(tmp)
		_ = os.remove(os.name(tmp))
		return .Alloc_Failed
	}
	closed := false
	ok := false
	defer {
		if !closed {
			_ = os.close(tmp)
		}
		if !ok {
			_ = os.remove(tmp_name)
		}
	}
	sent := 0
	for sent < len(data) {
		n, werr := os.write(tmp, data[sent:])
		if werr != nil || n == 0 {
			return .Io_Failed
		}
		sent += n
	}
	if err := os.close(tmp); err != nil {
		return .Io_Failed
	}
	closed = true
	if executable {
		_ = os.chmod(tmp_name, {.Read_User, .Write_User, .Execute_User, .Read_Group, .Execute_Group, .Read_Other, .Execute_Other})
	} else {
		_ = os.chmod(tmp_name, {.Read_User, .Write_User, .Read_Group, .Read_Other})
	}
	if rerr := os.rename(tmp_name, path); rerr != nil {
		return .Io_Failed
	}
	ok = true
	return .None
}
