// Public build_msi entry point for onaz:pack/windows. Builds deterministic
// single-package dual-mode Windows Installer (.msi) packages without external tools.
package pack_windows

import "core:fmt"
import "core:os"
import "core:strings"
import pack "onaz:pack/core"

// build_msi writes <out_dir>/<prefix>-<ver>-<build_id>-x64.msi and returns Build_Result.
@(require_results)
build_msi :: proc(
	info: pack.App_Info,
	files: []pack.File_Entry,
	opts: Windows_Options,
	out_dir: string,
	allocator := context.allocator,
) -> (res: pack.Build_Result, err: pack.Error) {
	if !pack.validate_app_info(info) || len(opts.upgrade_code) == 0 || len(out_dir) == 0 || len(files) == 0 {
		return {}, .Bad_Input
	}

	extras_buf := [2][]u8{info.icon_ico, opts.embedded_ui_dll}
	extras := extras_buf[:2] if len(opts.embedded_ui_dll) > 0 else extras_buf[:1]
	build_id := pack.compute_build_id(info.version, files, extras, allocator) or_return
	ok := false
	defer if !ok {
		delete(build_id, allocator)
	}

	display_ver := fmt.aprintf("%s-%s", info.version, build_id, allocator = allocator)
	if len(display_ver) == 0 {
		return {}, .Alloc_Failed
	}
	defer if !ok {
		delete(display_ver, allocator)
	}

	prefix := opts.file_prefix if len(opts.file_prefix) > 0 else info.id
	fname := fmt.aprintf("%s-%s-x64.msi", prefix, display_ver, allocator = allocator)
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

	if opts.keep_existing && os.exists(path) {
		existing, rerr := os.read_entire_file(path, context.temp_allocator)
		if rerr != nil {
			return {}, .Io_Failed
		}
		sha := pack.sha256_hex(existing, allocator) or_return
		if len(opts.manifest_file) > 0 {
			parts := pack.collect_part_stats(files, context.temp_allocator) or_return
			defer delete(parts)
			pack.manifest_upsert(out_clean, opts.manifest_file, display_ver, "", "x64", "msi", pack.Artifact_Meta{
				file = fname,
				sha256 = sha,
				size = u64(len(existing)),
			}, parts) or_return
		}
		ok = true
		return pack.Build_Result{
			path = path,
			file_name = fname,
			version = display_ver,
			build_id = build_id,
			sha256 = sha,
			size = u64(len(existing)),
			written = false,
		}, .None
	}

	items := prepare_files(info, opts, files) or_return
	cab_bytes := build_cabinet(items, opts) or_return
	tables := build_schema()

	seed := fmt.tprintf("%s|%s", info.version, build_id)
	product_code := msi_guid(opts.upgrade_code, fmt.tprintf("product %s", seed))
	package_code := msi_guid(opts.upgrade_code, fmt.tprintf("package %s", seed))

	populate_properties(tables, info, opts, items, display_ver, product_code) or_return
	populate_folders_and_files(tables, info, opts, items) or_return
	populate_features(tables, opts) or_return
	populate_registry(tables, opts, items) or_return
	populate_path_env(tables, info, opts) or_return
	populate_shortcuts(tables, info, opts, items) or_return
	populate_binaries(tables, info, opts) or_return
	populate_upgrades(tables, info, opts) or_return
	populate_custom_actions(tables, opts, items) or_return
	populate_sequences(tables, opts) or_return
	populate_action_texts(tables) or_return
	populate_dialogs(tables, info, opts, items) or_return

	pub := info.publisher if len(info.publisher) > 0 else info.name
	mtime := opts.mtime if opts.mtime > 0 else pack.DEFAULT_MTIME
	cab_name := eff_cabinet_name(info, opts)
	extra_streams := [1]Msi_Extra_Stream{{name = cab_name, data = cab_bytes}}

	db := Msi_Database{
		tables = tables,
		summary = Msi_Summary{
			title = "Installation Database",
			subject = info.name,
			author = pub,
			keywords = "Installer",
			comments = fmt.tprintf("%s %s", info.name, display_ver),
			template = "x64;1033",
			revision = package_code,
			page_count = 500,
			word_count = 2,
			app = "onaz:pack/windows",
			time = unix_to_filetime(mtime),
		},
		streams = extra_streams[:],
	}
	msi_bytes := msi_database_write(db, context.temp_allocator) or_return
	pack.write_file_atomic(path, msi_bytes) or_return

	sha := pack.sha256_hex(msi_bytes, allocator) or_return
	if len(opts.manifest_file) > 0 {
		parts := pack.collect_part_stats(files, context.temp_allocator) or_return
		defer delete(parts)
		pack.manifest_upsert(out_clean, opts.manifest_file, display_ver, "", "x64", "msi", pack.Artifact_Meta{
			file = fname,
			sha256 = sha,
			size = u64(len(msi_bytes)),
		}, parts) or_return
	}
	ok = true
	return pack.Build_Result{
		path = path,
		file_name = fname,
		version = display_ver,
		build_id = build_id,
		sha256 = sha,
		size = u64(len(msi_bytes)),
		written = true,
	}, .None
}

@(private = "file", require_results)
prepare_files :: proc(info: pack.App_Info, opts: Windows_Options, files: []pack.File_Entry) -> ([]Prepared_File, pack.Error) {
	items := make([dynamic]Prepared_File, 0, len(files), context.temp_allocator)
	primary_feat := eff_primary_feature(opts)
	win_ver := fmt.tprintf("%s.0", info.version)
	for f, idx in files {
		if len(f.part) == 0 || len(f.symlink_target) > 0 {
			continue
		}
		rel := strings.trim(f.rel_path, "/\\")
		if len(rel) == 0 {
			return nil, .Bad_Input
		}
		rel_slash, _ := strings.replace_all(rel, "\\", "/", context.temp_allocator)
		feat := primary_feat
		for spec in opts.features {
			if strings.equal_fold(f.part, spec.id) {
				feat = spec.id
				break
			}
		}
		key := msi_identifier("F", idx, rel_slash)
		ver := win_ver if f.executable else ""
		append(&items, Prepared_File{
			rel = rel_slash,
			key = key,
			data = f.data,
			version = ver,
			feature = feat,
		})
	}
	if len(items) == 0 {
		return nil, .Bad_Input
	}
	return items[:], .None
}

@(private = "file", require_results)
build_cabinet :: proc(items: []Prepared_File, opts: Windows_Options) -> ([]u8, pack.Error) {
	cab_entries := make([]Cab_Entry, len(items), context.temp_allocator)
	for it, i in items {
		cab_entries[i] = Cab_Entry{name = it.key, data = it.data}
	}
	mtime := opts.mtime if opts.mtime > 0 else pack.DEFAULT_MTIME
	y, mo, d, h, mi := unix_to_civil(mtime)
	dos_date, dos_time := cab_dos_time(y, mo, d, h, mi)
	return cab_write(cab_entries, dos_date, dos_time, context.temp_allocator)
}
