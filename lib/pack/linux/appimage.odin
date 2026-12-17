// AppImage builder: prepends a caller-supplied AppImage type-2 runtime
// onto a SquashFS v4 image of an AppDir containing the Linux tree,
// top-level AppRun launcher, .desktop file, icon, and .DirIcon symlink.
package pack_linux

import "core:fmt"
import "core:os"
import "core:sort"
import "core:strings"
import pack "onaz:pack/core"
import pack_squashfs "onaz:pack/squashfs"

// build_appimage writes <out_dir>/<prefix>-<ver>-<build_id>-<arch>.AppImage
// and upserts the "appimage" entry into <manifest_file>. Requires
// len(opts.appimage_runtime) > 0.
@(require_results)
build_appimage :: proc(
	info: pack.App_Info,
	files: []pack.File_Entry,
	opts: pack.Linux_Options,
	out_dir: string,
	allocator := context.allocator,
) -> (pack.Build_Result, pack.Error) {
	if !pack.validate_app_info(info) || len(out_dir) == 0 || len(opts.appimage_runtime) == 0 {
		return {}, .Bad_Input
	}
	arch := pack.effective_arch(opts)
	build_id, berr := pack.compute_build_id(info.version, files, [][]u8{info.icon_svg, info.icon_png}, allocator)
	if berr != .None {
		return {}, berr
	}
	ok := false
	defer if !ok {
		delete(build_id, allocator)
	}
	glibc, gerr := pack.glibc_floor_or_empty(files, context.temp_allocator)
	if gerr != .None {
		return {}, gerr
	}
	mtime := pack.effective_mtime(opts)
	display_ver := fmt.aprintf("%s-%s", info.version, build_id, allocator = allocator)
	if len(display_ver) == 0 {
		return {}, .Alloc_Failed
	}
	defer if !ok {
		delete(display_ver, allocator)
	}

	appdir, aerr := build_appdir_entries(info, opts, files)
	if aerr != .None {
		return {}, aerr
	}
	sqfs, serr := pack_squashfs.build(appdir, mtime, context.temp_allocator)
	if serr != .None {
		return {}, serr
	}
	defer delete(sqfs, context.temp_allocator)

	full, ferr := make([]u8, len(opts.appimage_runtime) + len(sqfs), context.temp_allocator)
	if ferr != nil || full == nil {
		return {}, .Alloc_Failed
	}
	copy(full, opts.appimage_runtime)
	copy(full[len(opts.appimage_runtime):], sqfs)

	prefix := opts.file_prefix if len(opts.file_prefix) > 0 else info.id
	fname := fmt.aprintf("%s-%s-%s.AppImage", prefix, display_ver, arch, allocator = allocator)
	if len(fname) == 0 {
		return {}, .Alloc_Failed
	}
	defer if !ok {
		delete(fname, allocator)
	}
	out_clean := strings.trim_right(out_dir, "/\\")
	path := fmt.aprintf("%s/%s", out_clean, fname, allocator = allocator)
	if len(path) == 0 {
		return {}, .Alloc_Failed
	}
	defer if !ok {
		delete(path, allocator)
	}

	written := false
	final_bytes := full
	if opts.keep_existing && os.exists(path) {
		existing, rerr := os.read_entire_file(path, context.temp_allocator)
		if rerr != nil {
			return {}, .Io_Failed
		}
		final_bytes = existing
	} else {
		if werr := pack.write_file_atomic(path, full, true); werr != .None {
			return {}, werr
		}
		written = true
	}

	sha, sherr := pack.sha256_hex(final_bytes, allocator)
	if sherr != .None {
		return {}, sherr
	}
	defer if !ok {
		delete(sha, allocator)
	}
	parts, perr := pack.collect_part_stats(files, context.temp_allocator)
	if perr != .None {
		return {}, perr
	}
	defer delete(parts)
	merr := pack.manifest_upsert(out_clean, opts.manifest_file, display_ver, glibc, arch, "appimage", pack.Artifact_Meta{
		file = fname,
		sha256 = sha,
		size = u64(len(final_bytes)),
	}, parts)
	if merr != .None {
		return {}, merr
	}

	ok = true
	return pack.Build_Result{
		path = path,
		file_name = fname,
		version = display_ver,
		build_id = build_id,
		sha256 = sha,
		size = u64(len(final_bytes)),
		written = written,
	}, .None
}

@(private = "file")
build_appdir_entries :: proc(info: pack.App_Info, opts: pack.Linux_Options, files: []pack.File_Entry) -> ([]pack.Tree_Entry, pack.Error) {
	base, terr := pack.build_linux_tree(info, files, opts, context.temp_allocator)
	if terr != .None {
		return nil, terr
	}
	list := make([dynamic]pack.Tree_Entry, 0, len(base) + 6, context.temp_allocator)
	if list == nil {
		return nil, .Alloc_Failed
	}
	for e in base {
		append(&list, e)
	}

	lib_dir, lerr := pack.effective_lib_dir(info, opts, context.temp_allocator)
	if lerr != .None {
		return nil, lerr
	}
	apprun := render_apprun(info, opts, lib_dir)
	append(&list, pack.Tree_Entry{path = "AppRun", mode = 0o755, data = transmute([]u8)apprun})

	desktop_opts := opts
	desktop_opts.desktop_entry_override = ""
	desktop_opts.desktop_exec = exec_basename_of(opts.desktop_exec, info.id)
	dtxt, derr := pack.render_desktop_entry(info, desktop_opts, context.temp_allocator)
	if derr != .None {
		return nil, derr
	}
	append(&list, pack.Tree_Entry{
		path = fmt.tprintf("%s.desktop", info.id),
		mode = 0o644,
		data = transmute([]u8)dtxt,
	})

	dir_icon := ""
	if len(info.icon_svg) > 0 {
		dir_icon = fmt.tprintf("%s.svg", info.id)
		append(&list, pack.Tree_Entry{path = dir_icon, mode = 0o644, data = info.icon_svg})
	}
	if len(info.icon_png) > 0 {
		png_name := fmt.tprintf("%s.png", info.id)
		append(&list, pack.Tree_Entry{path = png_name, mode = 0o644, data = info.icon_png})
		if len(dir_icon) == 0 {
			dir_icon = png_name
		}
	}
	if len(dir_icon) > 0 {
		append(&list, pack.Tree_Entry{path = ".DirIcon", mode = 0o777, symlink = dir_icon})
	}

	sort.quick_sort_proc(list[:], proc(a, b: pack.Tree_Entry) -> int {
		return strings.compare(a.path, b.path)
	})
	return list[:], .None
}

@(private = "file")
exec_basename_of :: proc(exec_path, fallback: string) -> string {
	s := strings.trim_space(exec_path)
	if len(s) == 0 {
		return fallback
	}
	if sp := strings.index_byte(s, ' '); sp >= 0 {
		s = s[:sp]
	}
	for i := len(s) - 1; i >= 0; i -= 1 {
		if s[i] == '/' {
			if i + 1 < len(s) {
				return s[i + 1:]
			}
			break
		}
	}
	return s
}

@(private = "file")
render_apprun :: proc(info: pack.App_Info, opts: pack.Linux_Options, lib_dir: string) -> string {
	default_bin := exec_basename_of(opts.desktop_exec, info.id)
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "#!/bin/sh\nset -eu\n")
	strings.write_string(&b, "HERE=$(dirname \"$(readlink -f \"$0\")\")\n")
	fmt.sbprintf(&b, "LIB=\"$HERE/%s\"\n", lib_dir)
	strings.write_string(&b, "CMD=\"$(basename \"${ARGV0:-$0}\")\"\n")
	for l in opts.bin_links {
		if len(l.name) > 0 && len(l.target_rel) > 0 {
			fmt.sbprintf(&b, "if [ \"$CMD\" = \"%s\" ] && [ -x \"$LIB/%s\" ]; then\n", l.name, l.target_rel)
			fmt.sbprintf(&b, "\texec \"$LIB/%s\" \"$@\"\nfi\n", l.target_rel)
		}
	}
	fmt.sbprintf(&b, "exec \"$LIB/%s\" \"$@\"\n", default_bin)
	return strings.to_string(b)
}
