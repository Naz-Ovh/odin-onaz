// Builds Debian/Ubuntu `.deb` packages (`ar` of `debian-binary`,
// `control.tar.gz`, `data.tar.gz`) using pure Odin stdlib gzip/tar/md5.
package pack_linux

import "core:fmt"
import "core:os"
import "core:strings"
import pack "onaz:pack/core"

// build_deb writes <out_dir>/<id>_<ver>.<build_id>-<rel>_<deb_arch>.deb
// and upserts the "deb" entry into <manifest_file>.
@(require_results)
build_deb :: proc(info: pack.App_Info, files: []pack.File_Entry, opts: pack.Linux_Options, out_dir: string, allocator := context.allocator) -> (pack.Build_Result, pack.Error) {
	if !pack.validate_app_info(info) || len(out_dir) == 0 {
		return {}, .Bad_Input
	}
	arch := pack.effective_arch(opts)
	d_arch, arch_ok := deb_arch(arch)
	if !arch_ok {
		return {}, .Bad_Input
	}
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
	rel := pack.effective_release(info)
	deb_ver := fmt.aprintf("%s.%s-%d", info.version, build_id, rel, allocator = allocator)
	if len(deb_ver) == 0 {
		return {}, .Alloc_Failed
	}
	defer if !ok {
		delete(deb_ver, allocator)
	}
	mtime := pack.effective_mtime(opts)

	tree, terr := pack.build_linux_tree(info, files, opts, context.temp_allocator)
	if terr != .None {
		return {}, terr
	}
	defer pack.tree_destroy(tree, context.temp_allocator)

	pkg_bytes, perr := deb_assemble(info, opts, tree, deb_ver, d_arch, glibc, mtime)
	if perr != .None {
		return {}, perr
	}
	res, werr := deb_write_and_record(info, opts, pkg_bytes, out_dir, deb_ver, d_arch, build_id, glibc, arch, allocator)
	if werr == .None {
		ok = true
	}
	return res, werr
}

@(private = "file")
deb_assemble :: proc(info: pack.App_Info, opts: pack.Linux_Options, tree: []pack.Tree_Entry, deb_ver, d_arch, glibc: string, mtime: u64) -> (pkg: []u8, err: pack.Error) {
	ctrl_text := deb_control_text(info, opts, deb_ver, d_arch, glibc, deb_installed_kb(tree), context.temp_allocator)
	md5_text := deb_md5sums(tree, context.temp_allocator)
	ctrl_tar := deb_control_tar(ctrl_text, md5_text, mtime) or_return
	defer delete(ctrl_tar, context.temp_allocator)
	data_tar := deb_data_tar(tree, mtime) or_return
	defer delete(data_tar, context.temp_allocator)
	ctrl_gz := pack.gzip_compress(ctrl_tar, context.temp_allocator) or_return
	defer delete(ctrl_gz, context.temp_allocator)
	data_gz := pack.gzip_compress(data_tar, context.temp_allocator) or_return
	defer delete(data_gz, context.temp_allocator)
	return pack.ar_write([]pack.Ar_Member{
		{name = "debian-binary", data = transmute([]u8)string("2.0\n")},
		{name = "control.tar.gz", data = ctrl_gz},
		{name = "data.tar.gz", data = data_gz},
	}, mtime, context.temp_allocator)
}

@(private = "file")
deb_write_and_record :: proc(
	info: pack.App_Info,
	opts: pack.Linux_Options,
	pkg_bytes: []u8,
	out_dir, deb_ver, d_arch, build_id, glibc, arch: string,
	allocator := context.allocator,
) -> (pack.Build_Result, pack.Error) {
	ok := false
	fname := fmt.aprintf("%s_%s_%s.deb", info.id, deb_ver, d_arch, allocator = allocator)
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
	final_bytes := pkg_bytes
	if opts.keep_existing && os.exists(path) {
		existing, rerr := os.read_entire_file(path, context.temp_allocator)
		if rerr != nil {
			return {}, .Io_Failed
		}
		final_bytes = existing
	} else {
		if werr := pack.write_file_atomic(path, pkg_bytes, false); werr != .None {
			return {}, werr
		}
		written = true
	}

	sha, serr := pack.sha256_hex(final_bytes, allocator)
	if serr != .None {
		return {}, serr
	}
	defer if !ok {
		delete(sha, allocator)
	}
	display_ver := fmt.tprintf("%s-%s", info.version, build_id)
	merr := pack.manifest_upsert(out_clean, opts.manifest_file, display_ver, glibc, arch, "deb", pack.Artifact_Meta{
		file = fname,
		version = deb_ver,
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
		version = deb_ver,
		build_id = build_id,
		sha256 = sha,
		size = u64(len(final_bytes)),
		written = written,
	}, .None
}

@(private = "file")
deb_arch :: proc(arch: string) -> (string, bool) {
	switch arch {
	case "x86_64", "amd64":
		return "amd64", true
	case "aarch64", "arm64":
		return "arm64", true
	}
	return "", false
}

@(private = "file")
deb_installed_kb :: proc(tree: []pack.Tree_Entry) -> u64 {
	total := u64(0)
	for e in tree {
		if e.is_dir || len(e.symlink) > 0 || len(e.data) == 0 {
			continue
		}
		total += ((u64(len(e.data)) + 4095) / 4096) * 4
	}
	return total
}

@(private = "file")
deb_md5sums :: proc(tree: []pack.Tree_Entry, allocator := context.temp_allocator) -> string {
	b := strings.builder_make(allocator)
	for e in tree {
		if e.is_dir || len(e.symlink) > 0 {
			continue
		}
		hex, err := pack.md5_hex(e.data, context.temp_allocator)
		if err != .None {
			continue
		}
		strings.write_string(&b, hex)
		strings.write_string(&b, "  ")
		strings.write_string(&b, e.path)
		strings.write_byte(&b, '\n')
	}
	return strings.to_string(b)
}

@(private = "file")
deb_control_text :: proc(info: pack.App_Info, opts: pack.Linux_Options, version, arch, glibc: string, installed_kb: u64, allocator := context.temp_allocator) -> string {
	b := strings.builder_make(allocator)
	fmt.sbprintf(&b, "Package: %s\nVersion: %s\nArchitecture: %s\n", info.id, version, arch)
	if len(info.maintainer) > 0 {
		fmt.sbprintf(&b, "Maintainer: %s\n", info.maintainer)
	} else if len(info.publisher) > 0 {
		fmt.sbprintf(&b, "Maintainer: %s\n", info.publisher)
	} else {
		strings.write_string(&b, "Maintainer: Unknown\n")
	}
	fmt.sbprintf(&b, "Installed-Size: %d\n", installed_kb)
	if len(glibc) > 0 || len(opts.deb_depends) > 0 {
		strings.write_string(&b, "Depends: ")
		wrote := false
		if len(glibc) > 0 {
			fmt.sbprintf(&b, "libc6 (>= %s)", glibc)
			wrote = true
		}
		for dep in opts.deb_depends {
			if len(dep) == 0 {
				continue
			}
			if wrote {
				strings.write_string(&b, ", ")
			}
			strings.write_string(&b, dep)
			wrote = true
		}
		strings.write_byte(&b, '\n')
	}
	sec := info.section if len(info.section) > 0 else "utils"
	fmt.sbprintf(&b, "Section: %s\nPriority: optional\n", sec)
	if len(info.homepage) > 0 {
		fmt.sbprintf(&b, "Homepage: %s\n", info.homepage)
	}
	sum := info.summary if len(info.summary) > 0 else info.name
	fmt.sbprintf(&b, "Description: %s\n", sum)
	desc := info.description if len(info.description) > 0 else sum
	lines := strings.split_lines(desc, context.temp_allocator)
	for line in lines {
		trimmed := strings.trim_right(line, "\r")
		if len(trimmed) == 0 {
			strings.write_string(&b, " .\n")
		} else {
			strings.write_byte(&b, ' ')
			strings.write_string(&b, trimmed)
			strings.write_byte(&b, '\n')
		}
	}
	return strings.to_string(b)
}

@(private = "file")
deb_control_tar :: proc(control_txt, md5_txt: string, mtime: u64) -> ([]u8, pack.Error) {
	entries := []pack.Tar_Entry{
		{path = "./", kind = .Dir, mode = 0o755, mtime = mtime},
		{path = "./control", kind = .File, mode = 0o644, mtime = mtime, data = transmute([]u8)control_txt},
		{path = "./md5sums", kind = .File, mode = 0o644, mtime = mtime, data = transmute([]u8)md5_txt},
	}
	return pack.tar_write(entries, context.temp_allocator)
}

@(private = "file")
deb_data_tar :: proc(tree: []pack.Tree_Entry, mtime: u64) -> ([]u8, pack.Error) {
	entries, aerr := make([]pack.Tar_Entry, len(tree) + 1, context.temp_allocator)
	if aerr != nil {
		return nil, .Alloc_Failed
	}
	entries[0] = pack.Tar_Entry{path = "./", kind = .Dir, mode = 0o755, mtime = mtime}
	for item, idx in tree {
		p := fmt.tprintf("./%s", item.path)
		kind := pack.Tar_Kind.File
		if len(item.symlink) > 0 {
			kind = .Symlink
		} else if item.is_dir {
			kind = .Dir
		}
		entries[idx + 1] = pack.Tar_Entry{
			path = p,
			kind = kind,
			mode = item.mode,
			mtime = mtime,
			data = item.data,
			link_target = item.symlink,
		}
	}
	return pack.tar_write(entries, context.temp_allocator)
}
