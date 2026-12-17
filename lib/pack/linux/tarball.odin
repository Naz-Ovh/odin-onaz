// Portable Linux `.tar.zst` and `.tar.gz` archive builders with a clean
// top-level `<id>-<version>-<arch>/` directory containing payload files.
package pack_linux

import "core:fmt"
import "core:os"
import "core:sort"
import "core:strings"
import pack "onaz:pack/core"

Tarball_Compression :: enum u8 {
	Zstd,
	Gzip,
}

// build_tarball writes <out_dir>/<id>-<ver>-<build_id>-<arch>.tar.{zst,gz}
// and upserts "tar_zst" or "tar_gz" into <manifest_file>.
@(require_results)
build_tarball :: proc(
	info: pack.App_Info,
	files: []pack.File_Entry,
	opts: pack.Linux_Options,
	comp: Tarball_Compression,
	out_dir: string,
	allocator := context.allocator,
) -> (pack.Build_Result, pack.Error) {
	if !pack.validate_app_info(info) || len(out_dir) == 0 {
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

	root_dir := fmt.tprintf("%s-%s-%s", info.id, info.version, arch)
	tar_entries, terr := tarball_entries(info, files, root_dir, mtime)
	if terr != .None {
		return {}, terr
	}
	tar_bytes, werr := pack.tar_write(tar_entries, context.temp_allocator)
	if werr != .None {
		return {}, werr
	}
	defer delete(tar_bytes, context.temp_allocator)

	ext := "tar.zst" if comp == .Zstd else "tar.gz"
	art_key := "tar_zst" if comp == .Zstd else "tar_gz"
	prefix := opts.file_prefix if len(opts.file_prefix) > 0 else info.id
	fname := fmt.aprintf("%s-%s-%s.%s", prefix, display_ver, arch, ext, allocator = allocator)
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
	final_bytes: []u8
	if opts.keep_existing && os.exists(path) {
		existing, rerr := os.read_entire_file(path, context.temp_allocator)
		if rerr != nil {
			return {}, .Io_Failed
		}
		final_bytes = existing
	} else {
		comp_bytes: []u8
		cerr: pack.Error
		if comp == .Zstd {
			comp_bytes, cerr = pack.zstd_compress(tar_bytes, context.temp_allocator)
		} else {
			comp_bytes, cerr = pack.gzip_compress(tar_bytes, context.temp_allocator)
		}
		if cerr != .None {
			return {}, cerr
		}
		if awerr := pack.write_file_atomic(path, comp_bytes, false); awerr != .None {
			return {}, awerr
		}
		final_bytes = comp_bytes
		written = true
	}

	sha, serr := pack.sha256_hex(final_bytes, allocator)
	if serr != .None {
		return {}, serr
	}
	defer if !ok {
		delete(sha, allocator)
	}
	merr := pack.manifest_upsert(out_clean, opts.manifest_file, display_ver, glibc, arch, art_key, pack.Artifact_Meta{
		file = fname,
		sha256 = sha,
		size = u64(len(final_bytes)),
	})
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
tarball_entries :: proc(info: pack.App_Info, files: []pack.File_Entry, root_dir: string, mtime: u64) -> ([]pack.Tar_Entry, pack.Error) {
	list, aerr := make([dynamic]pack.Tar_Entry, 0, len(files) + 8, context.temp_allocator)
	if aerr != nil {
		return nil, .Alloc_Failed
	}
	seen_dirs := make(map[string]bool, 16, context.temp_allocator)
	add_dir := proc(list: ^[dynamic]pack.Tar_Entry, seen: ^map[string]bool, dir: string, mtime: u64) {
		if dir not_in seen^ {
			seen[dir] = true
			append(list, pack.Tar_Entry{path = dir, kind = .Dir, mode = 0o755, mtime = mtime})
		}
	}
	add_dir(&list, &seen_dirs, root_dir, mtime)
	for f in files {
		if len(f.part) == 0 {
			continue
		}
		rel := strings.trim(f.rel_path, "/")
		full := fmt.tprintf("%s/%s", root_dir, rel)
		for i in 0 ..< len(full) {
			if full[i] == '/' && i > 0 {
				add_dir(&list, &seen_dirs, full[:i], mtime)
			}
		}
		if len(f.symlink_target) > 0 {
			append(&list, pack.Tar_Entry{path = full, kind = .Symlink, mode = 0o777, mtime = mtime, link_target = f.symlink_target})
		} else {
			mode := u32(0o755) if f.executable else u32(0o644)
			append(&list, pack.Tar_Entry{path = full, kind = .File, mode = mode, mtime = mtime, data = f.data})
		}
	}
	if len(info.icon_svg) > 0 {
		icon_path := fmt.tprintf("%s/%s.svg", root_dir, info.id)
		append(&list, pack.Tar_Entry{path = icon_path, kind = .File, mode = 0o644, mtime = mtime, data = info.icon_svg})
	}
	sort.quick_sort_proc(list[:], proc(a, b: pack.Tar_Entry) -> int {
		return strings.compare(a.path, b.path)
	})
	return list[:], .None
}
