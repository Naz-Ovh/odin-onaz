package main

import "core:fmt"
import "core:os"
import "core:strings"

PROC_SOURCE_DIR :: "lib/crypto/nsecp256k1"

Proc_Class :: enum {
	Constant_Time,
	Variable_Time,
	Public,
}

Proc_Info :: struct {
	name:          string,
	file:          string,
	line:          int,
	force_inline:  bool,
	is_var:        bool,
	is_public:     bool,
	public_reason: string,
}

proc_class :: proc(p: Proc_Info) -> Proc_Class {
	if p.is_var {
		return .Variable_Time
	}
	if p.is_public {
		return .Public
	}
	return .Constant_Time
}

// Mark procedures whose names appear in PUBLIC_PROCEDURES; unknown source
// procedures stay constant-time checked.
classify_public_procs :: proc(procs: ^[dynamic]Proc_Info) {
	for &p in procs {
		for entry in PUBLIC_PROCEDURES {
			if entry.name == p.name {
				p.is_public = true
				p.public_reason = entry.reason
				break
			}
		}
	}
}

Proc_List :: struct {
	items: []Proc_Info,
}

join_path :: proc(a, b: string) -> (string, bool) {
	path, err := strings.concatenate({a, "/", b}, context.allocator)
	if err != nil {
		fmt.eprintfln("nsecp256k1_ct: path allocation failed")
		return "", false
	}
	return path, true
}

is_identifier :: proc(s: string) -> bool {
	if len(s) == 0 {
		return false
	}
	for i in 0 ..< len(s) {
		c := s[i]
		is_alpha := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_'
		is_digit := c >= '0' && c <= '9'
		if !(is_alpha || (i > 0 && is_digit)) {
			return false
		}
	}
	return true
}

parse_proc_lines :: proc(text, file_name: string, out: ^[dynamic]Proc_Info) {
	rest := text
	line_no := 0
	for raw_line in strings.split_lines_iterator(&rest) {
		line_no += 1
		line := strings.trim_space(raw_line)
		if len(line) == 0 || strings.has_prefix(line, "//") || strings.has_prefix(line, "@") {
			continue
		}
		sep := strings.index(line, "::")
		if sep <= 0 {
			continue
		}
		left := strings.trim_space(line[:sep])
		right := strings.trim_space(line[sep + 2:])
		if !is_identifier(left) {
			continue
		}
		is_proc := strings.has_prefix(right, "proc") || strings.has_prefix(right, "#force_inline proc")
		if !is_proc {
			continue
		}
		name_copy, name_err := strings.clone(left, context.allocator)
		if name_err != nil {
			continue
		}
		file_copy, file_err := strings.clone(file_name, context.allocator)
		if file_err != nil {
			continue
		}
		append(out, Proc_Info{
			name = name_copy,
			file = file_copy,
			line = line_no,
			force_inline = strings.has_prefix(right, "#force_inline"),
			is_var = strings.has_suffix(name_copy, "_var"),
		})
	}
}

write_probe_file :: proc(pkg_dir: string, procs: []Proc_Info) -> bool {
	builder := strings.builder_make(context.allocator)
	fmt.sbprintf(&builder, "package nsecp256k1\n\n")
	fmt.sbprintf(&builder, "@(private=\"file\")\n")
	fmt.sbprintf(&builder, "ct_probe_refs: []rawptr = {{\n")
	for p in procs {
		fmt.sbprintf(&builder, "\trawptr(%s),\n", p.name)
	}
	fmt.sbprintf(&builder, "}}\n\n")
	fmt.sbprintf(&builder, "@(export)\n")
	fmt.sbprintf(&builder, "ct_probe_keep :: proc \"contextless\" () -> rawptr {{\n")
	fmt.sbprintf(&builder, "\treturn ct_probe_refs[0]\n")
	fmt.sbprintf(&builder, "}}\n")
	probe_path, ok := join_path(pkg_dir, "zz_ct_probe.odin")
	if !ok {
		return false
	}
	if err := os.write_entire_file(probe_path, strings.to_string(builder)); err != nil {
		fmt.eprintfln("nsecp256k1_ct: cannot write probe: %v", err)
		return false
	}
	return true
}

prepare_probe_package :: proc(work_dir: string) -> (list: Proc_List, pkg_dir: string, ok: bool) {
	pkg_sub := "pkg"
	pkg_path, path_ok := join_path(work_dir, pkg_sub)
	if !path_ok {
		return list, "", false
	}
	if err := os.make_directory(pkg_path); err != nil {
		fmt.eprintfln("nsecp256k1_ct: cannot create probe package dir: %v", err)
		return list, "", false
	}
	entries, dir_err := os.read_all_directory_by_path(PROC_SOURCE_DIR, context.allocator)
	if dir_err != nil {
		fmt.eprintfln("nsecp256k1_ct: cannot read %s: %v", PROC_SOURCE_DIR, dir_err)
		return list, "", false
	}
	procs := make([dynamic]Proc_Info, context.allocator)
	for entry in entries {
		if entry.type == .Directory {
			continue
		}
		name := entry.name
		if !strings.has_suffix(name, ".odin") || strings.has_suffix(name, "_test.odin") {
			continue
		}
		src_path, src_ok := join_path(PROC_SOURCE_DIR, name)
		if !src_ok {
			return list, "", false
		}
		data, read_err := os.read_entire_file(src_path, context.allocator)
		if read_err != nil {
			fmt.eprintfln("nsecp256k1_ct: cannot read %s: %v", src_path, read_err)
			return list, "", false
		}
		dst_path, dst_ok := join_path(pkg_path, name)
		if !dst_ok {
			delete(data)
			return list, "", false
		}
		write_err := os.write_entire_file(dst_path, data)
		if write_err != nil {
			fmt.eprintfln("nsecp256k1_ct: cannot copy %s: %v", name, write_err)
			delete(data)
			return list, "", false
		}
		parse_proc_lines(string(data), name, &procs)
		delete(data)
	}
	if len(procs) == 0 {
		fmt.eprintfln("nsecp256k1_ct: no procedures found in %s", PROC_SOURCE_DIR)
		return list, "", false
	}
	classify_public_procs(&procs)
	if !write_probe_file(pkg_path, procs[:]) {
		return list, "", false
	}
	list.items = procs[:]
	return list, pkg_path, true
}
