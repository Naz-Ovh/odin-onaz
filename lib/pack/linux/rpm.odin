// Pure-Odin RPM v4 binary package writer (96-byte lead, immutable
// signature + main headers with sorted tags, gzipped SVR4 newc CPIO
// payload) — zero rpmbuild dependency, builds cleanly on any host OS.
package pack_linux

import "core:encoding/endian"
import "core:fmt"
import "core:os"
import "core:sort"
import "core:strings"
import pack "onaz:pack/core"

@(private = "file")
Rpm_Type :: enum u32 {
	INT16        = 3,
	INT32        = 4,
	STRING       = 6,
	BIN          = 7,
	STRING_ARRAY = 8,
	I18NSTRING   = 9,
}

@(private = "file")
Rpm_Tag_Entry :: struct {
	tag:   u32,
	kind:  Rpm_Type,
	count: u32,
	raw:   []u8,
	align: int,
}

@(private = "file")
Rpm_Header :: struct {
	entries: [dynamic]Rpm_Tag_Entry,
}

// build_rpm writes <out_dir>/<id>-<ver>.<build_id>-<rel>.<arch>.rpm
// and upserts the "rpm" entry into <manifest_file>.
@(require_results)
build_rpm :: proc(info: pack.App_Info, files: []pack.File_Entry, opts: pack.Linux_Options, out_dir: string, allocator := context.allocator) -> (pack.Build_Result, pack.Error) {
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
	rpm_ver := fmt.tprintf("%s.%s", info.version, build_id)
	rel_str := fmt.tprintf("%d", rel)
	full_ver := fmt.aprintf("%s-%s", rpm_ver, rel_str, allocator = allocator)
	if len(full_ver) == 0 {
		return {}, .Alloc_Failed
	}
	defer if !ok {
		delete(full_ver, allocator)
	}
	mtime := pack.effective_mtime(opts)

	tree, terr := pack.build_linux_tree(info, files, opts, context.temp_allocator)
	if terr != .None {
		return {}, terr
	}
	defer pack.tree_destroy(tree, context.temp_allocator)

	cpio_bytes, cerr := rpm_build_cpio(tree, mtime)
	if cerr != .None {
		return {}, cerr
	}
	defer delete(cpio_bytes, context.temp_allocator)

	payload_gz, gzerr := pack.gzip_compress(cpio_bytes, context.temp_allocator)
	if gzerr != .None {
		return {}, gzerr
	}
	defer delete(payload_gz, context.temp_allocator)

	main_hdr, mherr := rpm_build_main_header(info, opts, tree, rpm_ver, rel_str, arch, glibc, mtime)
	if mherr != .None {
		return {}, mherr
	}
	defer delete(main_hdr, context.temp_allocator)

	sig_hdr, sherr := rpm_build_sig_header(main_hdr, payload_gz, u32(len(cpio_bytes)))
	if sherr != .None {
		return {}, sherr
	}
	defer delete(sig_hdr, context.temp_allocator)

	nevra := fmt.tprintf("%s-%s.%s", info.id, full_ver, arch)
	lead := rpm_build_lead(nevra, arch)

	total_len := len(lead) + len(sig_hdr) + len(main_hdr) + len(payload_gz)
	pkg, perr := make([]u8, total_len, context.temp_allocator)
	if perr != nil || pkg == nil {
		return {}, .Alloc_Failed
	}
	off := 0
	copy(pkg[off:], lead[:]); off += len(lead)
	copy(pkg[off:], sig_hdr); off += len(sig_hdr)
	copy(pkg[off:], main_hdr); off += len(main_hdr)
	copy(pkg[off:], payload_gz)

	fname := fmt.aprintf("%s.rpm", nevra, allocator = allocator)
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
	final_bytes := pkg
	if opts.keep_existing && os.exists(path) {
		existing, rerr := os.read_entire_file(path, context.temp_allocator)
		if rerr != nil {
			return {}, .Io_Failed
		}
		final_bytes = existing
	} else {
		if werr := pack.write_file_atomic(path, pkg, false); werr != .None {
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
	merr := pack.manifest_upsert(out_clean, opts.manifest_file, display_ver, glibc, arch, "rpm", pack.Artifact_Meta{
		file = fname,
		version = full_ver,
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
		version = full_ver,
		build_id = build_id,
		sha256 = sha,
		size = u64(len(final_bytes)),
		written = written,
	}, .None
}

@(private = "file")
rpm_build_cpio :: proc(tree: []pack.Tree_Entry, mtime: u64) -> ([]u8, pack.Error) {
	entries, aerr := make([]pack.Cpio_Entry, len(tree), context.temp_allocator)
	if aerr != nil {
		return nil, .Alloc_Failed
	}
	for e, i in tree {
		entries[i] = pack.Cpio_Entry{
			path = fmt.tprintf("./%s", e.path),
			mode = e.mode,
			mtime = mtime,
			data = e.data,
			link_target = e.symlink,
			is_dir = e.is_dir,
		}
	}
	return pack.cpio_newc_write(entries, context.temp_allocator)
}

@(private = "file")
rpm_build_lead :: proc(name, arch: string) -> [96]u8 {
	lead: [96]u8
	lead[0] = 0xed
	lead[1] = 0xab
	lead[2] = 0xee
	lead[3] = 0xdb
	lead[4] = 3
	lead[5] = 0
	arch_num := u16(19) if (arch == "aarch64" || arch == "arm64") else u16(1)
	_ = endian.put_u16(lead[6:8], .Big, 0)
	_ = endian.put_u16(lead[8:10], .Big, arch_num)
	copy(lead[10:75], name)
	_ = endian.put_u16(lead[76:78], .Big, 1) // Linux
	_ = endian.put_u16(lead[78:80], .Big, 5) // RPMSIGTYPE_HEADERSIG
	return lead
}

@(private = "file")
rpm_build_sig_header :: proc(main_hdr, payload_gz: []u8, cpio_size: u32) -> ([]u8, pack.Error) {
	h: Rpm_Header
	h.entries = make([dynamic]Rpm_Tag_Entry, 0, 8, context.temp_allocator)

	main_sha, serr := pack.sha256_hex(main_hdr, context.temp_allocator)
	if serr != .None {
		return nil, serr
	}
	rpm_add_string(&h, 269, .STRING, main_sha) // RPMSIGTAG_SHA256
	rpm_add_u32_slice(&h, 1000, []u32{u32(len(main_hdr) + len(payload_gz))}) // RPMSIGTAG_SIZE

	combined := make([]u8, len(main_hdr) + len(payload_gz), context.temp_allocator)
	copy(combined, main_hdr)
	copy(combined[len(main_hdr):], payload_gz)
	md5_sum := pack.md5_bytes(combined)
	rpm_add_bin(&h, 1004, md5_sum[:]) // RPMSIGTAG_MD5
	rpm_add_u32_slice(&h, 1007, []u32{cpio_size}) // RPMSIGTAG_PAYLOADSIZE

	return rpm_encode_header(&h, 62, true)
}

@(private = "file")
rpm_build_main_header :: proc(
	info: pack.App_Info,
	opts: pack.Linux_Options,
	tree: []pack.Tree_Entry,
	ver, rel, arch, glibc: string,
	mtime: u64,
) -> ([]u8, pack.Error) {
	h: Rpm_Header
	h.entries = make([dynamic]Rpm_Tag_Entry, 0, 40, context.temp_allocator)

	total_size, err := rpm_add_file_tags(&h, tree, mtime)
	if err != .None {
		return nil, err
	}
	rpm_add_metadata_tags(&h, info, opts, ver, rel, arch, glibc, total_size, mtime)
	return rpm_encode_header(&h, 63, false)
}

@(private = "file")
rpm_add_file_tags :: proc(h: ^Rpm_Header, tree: []pack.Tree_Entry, mtime: u64) -> (u32, pack.Error) {
	total_size := u32(0)
	file_sizes := make([]u32, len(tree), context.temp_allocator)
	file_modes := make([]u16, len(tree), context.temp_allocator)
	file_rdevs := make([]u16, len(tree), context.temp_allocator)
	file_mtimes := make([]u32, len(tree), context.temp_allocator)
	file_flags := make([]u32, len(tree), context.temp_allocator)
	file_digests := make([]string, len(tree), context.temp_allocator)
	file_links := make([]string, len(tree), context.temp_allocator)
	file_users := make([]string, len(tree), context.temp_allocator)
	file_groups := make([]string, len(tree), context.temp_allocator)
	dir_indexes := make([]u32, len(tree), context.temp_allocator)
	basenames := make([]string, len(tree), context.temp_allocator)
	dirnames := make([dynamic]string, 0, 16, context.temp_allocator)
	dir_map := make(map[string]u32, 16, context.temp_allocator)

	for e, i in tree {
		file_mtimes[i] = u32(mtime & 0xFFFF_FFFF)
		file_users[i] = "root"
		file_groups[i] = "root"
		if len(e.symlink) > 0 {
			file_modes[i] = u16(pack.CPIO_IFLNK | (e.mode & 0o7777))
			file_links[i] = e.symlink
		} else if e.is_dir {
			file_modes[i] = u16(pack.CPIO_IFDIR | (e.mode & 0o7777))
		} else {
			file_modes[i] = u16(pack.CPIO_IFREG | (e.mode & 0o7777))
			file_sizes[i] = u32(len(e.data))
			total_size += u32(len(e.data))
			hex, herr := pack.sha256_hex(e.data, context.temp_allocator)
			if herr != .None {
				return 0, herr
			}
			file_digests[i] = hex
		}
		dir_str, base_str := rpm_split_abs(e.path)
		basenames[i] = base_str
		didx, seen := dir_map[dir_str]
		if !seen {
			didx = u32(len(dirnames))
			dir_map[dir_str] = didx
			append(&dirnames, dir_str)
		}
		dir_indexes[i] = didx
	}

	rpm_add_u32_slice(h, 1028, file_sizes)
	rpm_add_u16_slice(h, 1030, file_modes)
	rpm_add_u16_slice(h, 1033, file_rdevs)
	rpm_add_u32_slice(h, 1034, file_mtimes)
	rpm_add_string_array(h, 1035, file_digests)
	rpm_add_string_array(h, 1036, file_links)
	rpm_add_u32_slice(h, 1037, file_flags)
	rpm_add_string_array(h, 1039, file_users)
	rpm_add_string_array(h, 1040, file_groups)
	rpm_add_u32_slice(h, 1116, dir_indexes)
	rpm_add_string_array(h, 1117, basenames)
	rpm_add_string_array(h, 1118, dirnames[:])
	return total_size, .None
}

@(private = "file")
rpm_add_metadata_tags :: proc(
	h: ^Rpm_Header,
	info: pack.App_Info,
	opts: pack.Linux_Options,
	ver, rel, arch, glibc: string,
	total_size: u32,
	mtime: u64,
) {
	sum := info.summary if len(info.summary) > 0 else info.name
	desc := info.description if len(info.description) > 0 else sum
	lic := info.license if len(info.license) > 0 else "custom"
	grp := info.group if len(info.group) > 0 else "Applications/Internet"

	rpm_add_string(h, 1000, .STRING, info.id)
	rpm_add_string(h, 1001, .STRING, ver)
	rpm_add_string(h, 1002, .STRING, rel)
	rpm_add_string(h, 1004, .I18NSTRING, sum)
	rpm_add_string(h, 1005, .I18NSTRING, desc)
	rpm_add_u32_slice(h, 1006, []u32{u32(mtime & 0xFFFF_FFFF)})
	rpm_add_u32_slice(h, 1009, []u32{total_size})
	rpm_add_string(h, 1014, .STRING, lic)
	rpm_add_string(h, 1016, .I18NSTRING, grp)
	if len(info.homepage) > 0 {
		rpm_add_string(h, 1020, .STRING, info.homepage)
	}
	rpm_add_string(h, 1021, .STRING, "linux")
	rpm_add_string(h, 1022, .STRING, arch)

	prov_ver := fmt.tprintf("%s-%s", ver, rel)
	rpm_add_string_array(h, 1047, []string{info.id})
	rpm_add_u32_slice(h, 1112, []u32{8}) // RPMSENSE_EQUAL
	rpm_add_string_array(h, 1113, []string{prov_ver})

	req_names := make([dynamic]string, 0, len(opts.rpm_requires) + 1, context.temp_allocator)
	req_flags := make([dynamic]u32, 0, len(opts.rpm_requires) + 1, context.temp_allocator)
	req_vers := make([dynamic]string, 0, len(opts.rpm_requires) + 1, context.temp_allocator)
	if len(glibc) > 0 {
		append(&req_names, "glibc")
		append(&req_flags, u32(8 | 4))
		append(&req_vers, glibc)
	}
	for r in opts.rpm_requires {
		if len(r) > 0 {
			append(&req_names, r)
			append(&req_flags, u32(0))
			append(&req_vers, "")
		}
	}
	if len(req_names) > 0 {
		rpm_add_u32_slice(h, 1048, req_flags[:])
		rpm_add_string_array(h, 1049, req_names[:])
		rpm_add_string_array(h, 1050, req_vers[:])
	}
	rpm_add_string(h, 1124, .STRING, "cpio")
	rpm_add_string(h, 1125, .STRING, "gzip")
	rpm_add_string(h, 1126, .STRING, "9")
	rpm_add_u32_slice(h, 5011, []u32{8})
	rpm_add_string(h, 5062, .STRING, "utf-8")
}

@(private = "file")
rpm_split_abs :: proc(rel: string) -> (dir_str, base_str: string) {
	slash := strings.last_index_byte(rel, '/')
	if slash < 0 {
		return "/", rel
	}
	return fmt.tprintf("/%s/", rel[:slash]), rel[slash + 1:]
}

@(private = "file")
rpm_add_string :: proc(h: ^Rpm_Header, tag: u32, kind: Rpm_Type, val: string) {
	raw := make([]u8, len(val) + 1, context.temp_allocator)
	copy(raw, val)
	append(&h.entries, Rpm_Tag_Entry{tag = tag, kind = kind, count = 1, raw = raw, align = 1})
}

@(private = "file")
rpm_add_string_array :: proc(h: ^Rpm_Header, tag: u32, vals: []string) {
	total := 0
	for s in vals {
		total += len(s) + 1
	}
	raw := make([]u8, total, context.temp_allocator)
	off := 0
	for s in vals {
		copy(raw[off:], s)
		off += len(s) + 1
	}
	append(&h.entries, Rpm_Tag_Entry{tag = tag, kind = .STRING_ARRAY, count = u32(len(vals)), raw = raw, align = 1})
}

@(private = "file")
rpm_add_u32_slice :: proc(h: ^Rpm_Header, tag: u32, vals: []u32) {
	raw := make([]u8, len(vals) * 4, context.temp_allocator)
	for v, i in vals {
		_ = endian.put_u32(raw[i * 4:(i + 1) * 4], .Big, v)
	}
	append(&h.entries, Rpm_Tag_Entry{tag = tag, kind = .INT32, count = u32(len(vals)), raw = raw, align = 4})
}

@(private = "file")
rpm_add_u16_slice :: proc(h: ^Rpm_Header, tag: u32, vals: []u16) {
	raw := make([]u8, len(vals) * 2, context.temp_allocator)
	for v, i in vals {
		_ = endian.put_u16(raw[i * 2:(i + 1) * 2], .Big, v)
	}
	append(&h.entries, Rpm_Tag_Entry{tag = tag, kind = .INT16, count = u32(len(vals)), raw = raw, align = 2})
}

@(private = "file")
rpm_add_bin :: proc(h: ^Rpm_Header, tag: u32, data: []u8) {
	raw := make([]u8, len(data), context.temp_allocator)
	copy(raw, data)
	append(&h.entries, Rpm_Tag_Entry{tag = tag, kind = .BIN, count = u32(len(data)), raw = raw, align = 1})
}

@(private = "file")
rpm_encode_header :: proc(h: ^Rpm_Header, region_tag: u32, pad_to_8: bool) -> ([]u8, pack.Error) {
	// Add placeholder region tag first, sort, then fill store + region offset.
	nindex := u32(len(h.entries) + 1)
	region_val := make([]u8, 16, context.temp_allocator)
	_ = endian.put_u32(region_val[0:4], .Big, region_tag)
	_ = endian.put_u32(region_val[4:8], .Big, u32(Rpm_Type.BIN))
	neg_off := -i32(nindex * 16)
	_ = endian.put_u32(region_val[8:12], .Big, u32(neg_off))
	_ = endian.put_u32(region_val[12:16], .Big, 16)

	sort.quick_sort_proc(h.entries[:], proc(a, b: Rpm_Tag_Entry) -> int {
		if a.tag < b.tag { return -1 }
		if a.tag > b.tag { return 1 }
		return 0
	})

	store := make([dynamic]u8, 0, 2048, context.temp_allocator)
	idx_bytes := make([]u8, int(nindex) * 16, context.temp_allocator)
	// Write all regular entries first, placing region tag as entry 0 in index
	// with offset pointing to the end of store.
	for e, i in h.entries {
		for e.align > 1 && len(store) % e.align != 0 {
			append(&store, u8(0))
		}
		off := u32(len(store))
		append(&store, ..e.raw)
		row := idx_bytes[(i + 1) * 16:(i + 2) * 16]
		_ = endian.put_u32(row[0:4], .Big, e.tag)
		_ = endian.put_u32(row[4:8], .Big, u32(e.kind))
		_ = endian.put_u32(row[8:12], .Big, off)
		_ = endian.put_u32(row[12:16], .Big, e.count)
	}
	region_off := u32(len(store))
	append(&store, ..region_val)
	_ = endian.put_u32(idx_bytes[0:4], .Big, region_tag)
	_ = endian.put_u32(idx_bytes[4:8], .Big, u32(Rpm_Type.BIN))
	_ = endian.put_u32(idx_bytes[8:12], .Big, region_off)
	_ = endian.put_u32(idx_bytes[12:16], .Big, 16)

	hsize := u32(len(store))
	raw_len := 16 + len(idx_bytes) + len(store)
	padded_len := raw_len
	if pad_to_8 && (padded_len % 8) != 0 {
		padded_len += 8 - (padded_len % 8)
	}
	out, aerr := make([]u8, padded_len, context.temp_allocator)
	if aerr != nil || out == nil {
		return nil, .Alloc_Failed
	}
	out[0] = 0x8e
	out[1] = 0xad
	out[2] = 0xe8
	out[3] = 0x01
	_ = endian.put_u32(out[8:12], .Big, nindex)
	_ = endian.put_u32(out[12:16], .Big, hsize)
	copy(out[16:], idx_bytes)
	copy(out[16 + len(idx_bytes):], store[:])
	return out, .None
}
