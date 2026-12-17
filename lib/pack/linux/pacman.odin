// Builds Arch/CachyOS `.pkg.tar.zst` packages (`.PKGINFO`, `.MTREE`,
// `/usr` tree -> tar -> zstd) using onaz:pack.
package pack_linux

import "core:fmt"
import "core:os"
import "core:strings"
import pack "onaz:pack/core"

// build_pacman writes <out_dir>/<id>-<ver>.<build_id>-<rel>-<arch>.pkg.tar.zst
// and upserts the "pacman" entry into <manifest_file>.
@(require_results)
build_pacman :: proc(info: pack.App_Info, files: []pack.File_Entry, opts: pack.Linux_Options, out_dir: string, allocator := context.allocator) -> (pack.Build_Result, pack.Error) {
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
	rel := pack.effective_release(info)
	pkg_ver := fmt.aprintf("%s.%s-%d", info.version, build_id, rel, allocator = allocator)
	if len(pkg_ver) == 0 {
		return {}, .Alloc_Failed
	}
	defer if !ok {
		delete(pkg_ver, allocator)
	}
	mtime := pack.effective_mtime(opts)

	tree, terr := pack.build_linux_tree(info, files, opts, context.temp_allocator)
	if terr != .None {
		return {}, terr
	}
	defer pack.tree_destroy(tree, context.temp_allocator)

	tar_bytes, aerr := pacman_build_tar(info, opts, tree, pkg_ver, arch, mtime)
	if aerr != .None {
		return {}, aerr
	}
	defer delete(tar_bytes, context.temp_allocator)

	fname := fmt.aprintf("%s-%s-%s.pkg.tar.zst", info.id, pkg_ver, arch, allocator = allocator)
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
		zst_bytes, zerr := pack.zstd_compress(tar_bytes, context.temp_allocator)
		if zerr != .None {
			return {}, zerr
		}
		if err := pack.write_file_atomic(path, zst_bytes, false); err != .None {
			return {}, err
		}
		final_bytes = zst_bytes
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
	merr := pack.manifest_upsert(out_clean, opts.manifest_file, display_ver, glibc, arch, "pacman", pack.Artifact_Meta{
		file = fname,
		version = pkg_ver,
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
		version = pkg_ver,
		build_id = build_id,
		sha256 = sha,
		size = u64(len(final_bytes)),
		written = written,
	}, .None
}

@(private = "file")
pacman_build_tar :: proc(info: pack.App_Info, opts: pack.Linux_Options, tree: []pack.Tree_Entry, pkg_ver, arch: string, mtime: u64) -> ([]u8, pack.Error) {
	installed := u64(0)
	for e in tree {
		if !e.is_dir && len(e.symlink) == 0 {
			installed += u64(len(e.data))
		}
	}
	pkginfo := pacman_pkginfo(info, opts, pkg_ver, arch, mtime, installed, context.temp_allocator)
	items, iaerr := make([dynamic]pack.Tree_Entry, 0, len(tree) + 2, context.temp_allocator)
	if iaerr != nil {
		return nil, .Alloc_Failed
	}
	append(&items, pack.Tree_Entry{path = ".PKGINFO", mode = 0o644, data = transmute([]u8)pkginfo})
	for e in tree {
		append(&items, e)
	}
	mtree_txt := pacman_mtree(items[:], mtime, context.temp_allocator)
	mtree_zst, mzerr := pack.zstd_compress(transmute([]u8)mtree_txt, context.temp_allocator)
	if mzerr != .None {
		return nil, mzerr
	}
	defer delete(mtree_zst, context.temp_allocator)

	entries, eaerr := make([]pack.Tar_Entry, len(items) + 1, context.temp_allocator)
	if eaerr != nil {
		return nil, .Alloc_Failed
	}
	entries[0] = pack.Tar_Entry{path = ".PKGINFO", kind = .File, mode = 0o644, mtime = mtime, data = transmute([]u8)pkginfo}
	entries[1] = pack.Tar_Entry{path = ".MTREE", kind = .File, mode = 0o644, mtime = mtime, data = mtree_zst}
	for e, idx in tree {
		kind := pack.Tar_Kind.File
		if len(e.symlink) > 0 {
			kind = .Symlink
		} else if e.is_dir {
			kind = .Dir
		}
		entries[idx + 2] = pack.Tar_Entry{
			path = e.path,
			kind = kind,
			mode = e.mode,
			mtime = mtime,
			data = e.data,
			link_target = e.symlink,
		}
	}
	return pack.tar_write(entries, context.temp_allocator)
}

@(private = "file")
pacman_pkginfo :: proc(info: pack.App_Info, opts: pack.Linux_Options, version, arch: string, mtime, size: u64, allocator := context.temp_allocator) -> string {
	b := strings.builder_make(allocator)
	desc := info.summary if len(info.summary) > 0 else info.name
	lic := info.license if len(info.license) > 0 else "custom"
	url := info.homepage if len(info.homepage) > 0 else ""
	packager := info.maintainer if len(info.maintainer) > 0 else "onaz-pack"

	fmt.sbprintf(&b, "# Generated by onaz:pack\npkgname = %s\npkgbase = %s\nxdata = pkgtype=pkg\npkgver = %s\n", info.id, info.id, version)
	fmt.sbprintf(&b, "pkgdesc = %s\nurl = %s\nbuilddate = %d\npackager = %s\nsize = %d\narch = %s\nlicense = %s\n", desc, url, mtime, packager, size, arch, lic)
	for dep in opts.pacman_depends {
		if len(dep) > 0 {
			fmt.sbprintf(&b, "depend = %s\n", dep)
		}
	}
	return strings.to_string(b)
}

@(private = "file")
pacman_mtree :: proc(items: []pack.Tree_Entry, mtime: u64, allocator := context.temp_allocator) -> string {
	b := strings.builder_make(allocator)
	strings.write_string(&b, "#mtree\n/set type=file uid=0 gid=0\n")
	for item in items {
		if item.is_dir {
			fmt.sbprintf(&b, "./%s time=%d.0 mode=755 type=dir\n", item.path, mtime)
		} else if len(item.symlink) > 0 {
			fmt.sbprintf(&b, "./%s time=%d.0 mode=777 type=link link=%s\n", item.path, mtime, item.symlink)
		} else {
			hex, _ := pack.sha256_hex(item.data, context.temp_allocator)
			fmt.sbprintf(&b, "./%s time=%d.0 mode=%o size=%d sha256digest=%s\n", item.path, mtime, item.mode, len(item.data), hex)
		}
	}
	return strings.to_string(b)
}
