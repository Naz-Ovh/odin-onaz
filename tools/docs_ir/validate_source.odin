// Source existence validation for package API names and import paths.
package docs_ir

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"

@(private)
source_import_dir :: proc(import_path: string, allocator: runtime.Allocator) -> (string, bool) {
	if !strings.has_prefix(import_path, "onaz:") || len(import_path) == len("onaz:") {
		return "", false
	}
	relative := import_path[len("onaz:"):]
	if strings.contains(relative, "..") {
		return "", false
	}
	return fmt.aprintf("lib/%s", relative, allocator = allocator), true
}

@(private)
parse_source_declaration :: proc(line: string) -> (string, bool) {
	s := strings.trim_left_space(line)
	for len(s) > 0 && s[0] == '@' {
		close := strings.index_byte(s, ')')
		if close < 0 {
			return "", false
		}
		s = strings.trim_left_space(s[close + 1:])
	}
	if len(s) == 0 || strings.has_prefix(s, "//") {
		return "", false
	}
	i := 0
	for i < len(s) {
		c := s[i]
		alpha := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_'
		digit := c >= '0' && c <= '9'
		if alpha || (i > 0 && digit) {
			i += 1
		} else {
			break
		}
	}
	if i == 0 {
		return "", false
	}
	rest := strings.trim_left_space(s[i:])
	if !strings.has_prefix(rest, "::") {
		return "", false
	}
	return s[:i], true
}

@(private)
collect_source_declarations :: proc(content: string, out: ^[dynamic]string, allocator: runtime.Allocator) {
	rest := content
	for len(rest) > 0 {
		line := rest
		if newline := strings.index_byte(rest, '\n'); newline >= 0 {
			line = rest[:newline]
			rest = rest[newline + 1:]
		} else {
			rest = ""
		}
		if name, ok := parse_source_declaration(line); ok {
			append(out, strings.clone(name, allocator))
		}
	}
}

@(private)
source_declarations :: proc(dir: string, allocator: runtime.Allocator) -> ([]string, bool) {
	out: [dynamic]string
	out.allocator = allocator
	infos, derr := os.read_all_directory_by_path(dir, allocator)
	if derr != nil {
		return nil, false
	}
	defer os.file_info_slice_delete(infos, allocator)
	for info in infos {
		if info.type != .Regular || !strings.has_suffix(info.name, ".odin") || strings.has_suffix(info.name, "_test.odin") {
			continue
		}
		path, jerr := filepath.join({dir, info.name}, allocator)
		if jerr != nil {
			return nil, false
		}
		data, rerr := os.read_entire_file(path, allocator)
		delete(path, allocator)
		if rerr != nil {
			return nil, false
		}
		collect_source_declarations(string(data), &out, allocator)
		delete(data, allocator)
	}
	return out[:], true
}

@(private)
validate_api_source :: proc(pkg: ^Package_Spec, issues: ^[dynamic]string, allocator: runtime.Allocator) {
	decls, ok := source_declarations(pkg.path, allocator)
	if !ok {
		add_issuef(issues, allocator, "package %q source could not be read from %q", pkg.import_path, pkg.path)
		return
	}
	defer {
		for name in decls {
			delete(name, allocator)
		}
		delete(decls, allocator)
	}
	for item in pkg.api {
		api_name := item.name
		if dot := strings.last_index_byte(api_name, '.'); dot >= 0 {
			api_name = api_name[dot + 1:]
		}
		found := false
		for decl in decls {
			if decl == api_name {
				found = true
				break
			}
		}
		if !found {
			add_issuef(issues, allocator, "package %q api %q not found in source", pkg.import_path, item.name)
		}
	}
}

@(private)
validate_package_sources :: proc(cat: ^Catalog, issues: ^[dynamic]string, allocator: runtime.Allocator) {
	if !os.exists("lib") {
		fmt.eprintln("docs validate: source checks skipped: lib/ not found")
		return
	}
	for group in cat.package_groups {
		for pi in 0 ..< len(group.packages) {
			pkg := &group.packages[pi]
			if len(pkg.path) > 0 && !os.exists(pkg.path) {
				add_issuef(issues, allocator, "package %q path %q does not exist under lib/", pkg.import_path, pkg.path)
			}
			if len(pkg.import_path) > 0 {
				import_dir, valid := source_import_dir(pkg.import_path, allocator)
				if valid && !os.exists(import_dir) {
					add_issuef(issues, allocator, "package %q import path %q does not exist under lib/", pkg.import_path, pkg.import_path)
				}
				if valid {
					delete(import_dir, allocator)
				}
			}
			if len(pkg.path) > 0 && os.exists(pkg.path) && len(pkg.api) > 0 {
				validate_api_source(pkg, issues, allocator)
			}
			for dep in pkg.depends {
				dir, valid := source_import_dir(dep, allocator)
				if !valid || !os.exists(dir) {
					add_issuef(issues, allocator, "package %q depends on unknown import %q", pkg.import_path, dep)
				}
				if valid {
					delete(dir, allocator)
				}
			}
		}
	}
}
