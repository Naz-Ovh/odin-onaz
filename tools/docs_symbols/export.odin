// Export per-package JSON and per-library text symbol files.
package docs_symbols

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"

@(private)
json_write_text :: proc(b: ^strings.Builder, text: string) {
	strings.write_byte(b, '"')
	for i in 0 ..< len(text) {
		c := text[i]
		switch c {
		case '"':
			strings.write_string(b, "\\\"")
		case '\\':
			strings.write_string(b, "\\\\")
		case '\b':
			strings.write_string(b, "\\b")
		case '\f':
			strings.write_string(b, "\\f")
		case '\n':
			strings.write_string(b, "\\n")
		case '\r':
			strings.write_string(b, "\\r")
		case '\t':
			strings.write_string(b, "\\t")
		case:
			if c < 0x20 || c == 0x7f {
				fmt.sbprintf(b, "\\u%04x", int(c))
			} else {
				strings.write_byte(b, c)
			}
		}
	}
	strings.write_byte(b, '"')
}

@(private)
json_write_text_array :: proc(b: ^strings.Builder, items: []string) {
	strings.write_byte(b, '[')
	for item, idx in items {
		if idx > 0 {
			strings.write_byte(b, ',')
		}
		json_write_text(b, item)
	}
	strings.write_byte(b, ']')
}

@(private)
json_field :: proc(b: ^strings.Builder, key, value: string, first: ^bool) {
	if !first^ {
		strings.write_byte(b, ',')
	}
	first^ = false
	strings.write_byte(b, '"')
	strings.write_string(b, key)
	strings.write_string(b, "\":")
	json_write_text(b, value)
}

@(private)
json_write_symbol :: proc(b: ^strings.Builder, pkg: ^Package_Symbols, sym: ^Symbol, alloc: runtime.Allocator) {
	_ = pkg
	eff := effective_symbol(sym)
	eff_kind := sym.kind
	eff_signature := sym.signature
	if eff != nil && sym.has_alias {
		eff_kind = eff.kind
		eff_signature = eff.signature
	}
	if eff != nil && eff.kind == .Struct && len(eff_signature) > 0 {
		eff_signature = display_signature(eff_signature, eff.fields, alloc)
	} else if sym.kind == .Struct && len(eff_signature) > 0 {
		eff_signature = display_signature(eff_signature, sym.fields, alloc)
	}
	note := effective_comment(sym)
	strings.write_byte(b, '{')
	first := true
	json_field(b, "name", sym.name, &first)
	json_field(b, "kind", kind_name(eff_kind), &first)
	json_field(b, "signature", eff_signature, &first)
	json_field(b, "file", sym.file, &first)
	if !first {
		strings.write_byte(b, ',')
	}
	first = false
	strings.write_string(b, "\"line\":")
	fmt.sbprintf(b, "%d", sym.line)
	{
		pb: strings.Builder
		strings.builder_init(&pb, context.allocator)
		for p, idx in sym.platforms {
			if idx > 0 {
				strings.write_string(&pb, ", ")
			}
			strings.write_string(&pb, p)
		}
		joined := strings.to_string(pb)
		json_field(b, "platform", joined, &first)
		delete(joined, context.allocator)
	}
	// A name without a comment gets no text on the website. check-symbols and the terminal name it.
	json_field(b, "does", note.has_comment ? note.does : "", &first)
	if !first {
		strings.write_byte(b, ',')
	}
	first = false
	if note.has_comment {
		strings.write_string(b, "\"has_comment\":true")
	} else {
		strings.write_string(b, "\"has_comment\":false")
	}
	json_field(b, "fails", note.fails, &first)
	json_field(b, "memory", note.memory, &first)
	json_field(b, "thread", note.thread, &first)
	json_field(b, "use", note.use_text, &first)
	json_field(b, "see", note.see, &first)
	group_id := sym.group
	if len(group_id) == 0 {
		group_id = "main"
	}
	json_field(b, "group", group_id, &first)
	if eff != nil && eff.kind == .Procedure_Group {
		sigs := eff.member_sigs
		if len(sigs) == 0 {
			sigs = eff.members
		}
		if len(sigs) > 0 {
			strings.write_string(b, ",\"member_signatures\":")
			json_write_text_array(b, sigs)
		}
	}
	if eff != nil && eff.kind == .Struct {
		commented_fields: [dynamic]Field_Info
		commented_fields.allocator = context.allocator
		defer delete(commented_fields)
		for field in eff.fields {
			if len(field.comment) > 0 && !is_internal_field_name(field.name) {
				append(&commented_fields, field)
			}
		}
		if len(commented_fields) > 0 {
			strings.write_string(b, ",\"fields\":[")
			for field, idx in commented_fields {
				if idx > 0 {
					strings.write_byte(b, ',')
				}
				strings.write_string(b, "{\"name\":")
				json_write_text(b, field.name)
				strings.write_string(b, ",\"type\":")
				json_write_text(b, field.type_text)
				strings.write_string(b, ",\"comment\":")
				json_write_text(b, field.comment)
				strings.write_string(b, ",\"default\":")
				json_write_text(b, field.default_text)
				strings.write_byte(b, '}')
			}
			strings.write_byte(b, ']')
		}
	}
	if eff != nil && eff.kind == .Enum {
		commented_values: [dynamic]Enum_Value_Info
		commented_values.allocator = context.allocator
		defer delete(commented_values)
		for value in eff.enum_values {
			if len(value.comment) > 0 {
				append(&commented_values, value)
			}
		}
		if len(commented_values) > 0 {
			strings.write_string(b, ",\"enum_values\":[")
			for value, idx in commented_values {
				if idx > 0 {
					strings.write_byte(b, ',')
				}
				strings.write_string(b, "{\"name\":")
				json_write_text(b, value.name)
				strings.write_string(b, ",\"text\":")
				json_write_text(b, value.text)
				strings.write_string(b, ",\"comment\":")
				json_write_text(b, value.comment)
				strings.write_byte(b, '}')
			}
			strings.write_byte(b, ']')
		}
	}
	if eff != nil && len(eff.variants) > 0 {
		strings.write_string(b, ",\"variants\":")
		json_write_text_array(b, eff.variants)
	}
	if sym.has_alias && sym.alias_pkg != nil && sym.alias_sym != nil {
		alias_of := fmt.aprintf("onaz:%s.%s", sym.alias_pkg.path, sym.alias_sym.name, allocator = context.allocator)
		defer delete(alias_of, context.allocator)
		json_field(b, "alias_of", alias_of, &first)
		json_field(b, "alias_file", sym.alias_sym.file, &first)
		strings.write_string(b, ",\"alias_line\":")
		fmt.sbprintf(b, "%d", sym.alias_sym.line)
	} else if len(sym.target) > 0 {
		json_field(b, "target", sym.target, &first)
	}
	if sym.has_trap {
		strings.write_string(b, ",\"trap\":{\"wrong\":")
		json_write_text(b, sym.trap_wrong)
		strings.write_string(b, ",\"right\":")
		json_write_text(b, sym.trap_right)
		strings.write_string(b, ",\"why\":")
		json_write_text(b, sym.trap_why)
		strings.write_byte(b, '}')
	}
	strings.write_byte(b, '}')
}

@(private)
json_write_package_groups :: proc(b: ^strings.Builder, pkg: ^Package_Symbols, alloc: runtime.Allocator) {
	strings.write_byte(b, '[')
	ordered := ordered_symbols(pkg, alloc)
	wrote_group := false
	for group in pkg.groups {
		visible := 0
		for sym in ordered {
			group_id := sym.group
			if len(group_id) == 0 {
				group_id = "main"
			}
			if group_id == group.id && !is_internal_symbol(pkg, sym) {
				visible += 1
			}
		}
		if visible == 0 {
			continue
		}
		if wrote_group {
			strings.write_byte(b, ',')
		}
		wrote_group = true
		strings.write_string(b, "{\"id\":")
		json_write_text(b, group.id)
		strings.write_string(b, ",\"title\":")
		json_write_text(b, group.title)
		strings.write_string(b, ",\"symbols\":[")
		first := true
		for sym in ordered {
			group_id := sym.group
			if len(group_id) == 0 {
				group_id = "main"
			}
			if group_id != group.id || is_internal_symbol(pkg, sym) {
				continue
			}
			if !first {
				strings.write_byte(b, ',')
			}
			first = false
			json_write_symbol(b, pkg, sym, alloc)
		}
		strings.write_string(b, "]}")
	}
	strings.write_string(b, "]")
}

// render_package_groups_json renders only the groups array of one package.
render_package_groups_json :: proc(pkg: ^Package_Symbols, alloc: runtime.Allocator) -> string {
	b: strings.Builder
	strings.builder_init(&b, alloc)
	json_write_package_groups(&b, pkg, alloc)
	strings.write_string(&b, "\n")
	return strings.to_string(b)
}

// render_package_json renders one package symbols JSON document.
render_package_json :: proc(pkg: ^Package_Symbols, alloc: runtime.Allocator) -> string {
	b: strings.Builder
	strings.builder_init(&b, alloc)
	strings.write_string(&b, "{\"package\":")
	json_write_text(&b, fmt.aprintf("onaz:%s", pkg.path, allocator = alloc))
	strings.write_string(&b, ",\"path\":")
	json_write_text(&b, pkg.path)
	strings.write_string(&b, ",\"name\":")
	json_write_text(&b, pkg.name)
	strings.write_string(&b, ",\"library\":")
	json_write_text(&b, pkg.library)
	strings.write_string(&b, ",\"groups\":")
	json_write_package_groups(&b, pkg, alloc)
	strings.write_string(&b, "}\n")
	return strings.to_string(b)
}

@(private)
render_library_file_text :: proc(library: string, pkgs: []^Package_Symbols, alloc: runtime.Allocator, internal_only: bool) -> string {
	b: strings.Builder
	strings.builder_init(&b, alloc)
	if internal_only {
		fmt.sbprintf(&b, "# %s internal symbols\n", library)
	} else {
		fmt.sbprintf(&b, "# %s symbols\n", library)
	}
	for pkg in pkgs {
		visible: [dynamic]^Symbol
		visible.allocator = alloc
		for sym in ordered_symbols(pkg, alloc) {
			if is_internal_symbol(pkg, sym) != internal_only {
				continue
			}
			append(&visible, sym)
		}
		if len(visible) == 0 {
			continue
		}
		fmt.sbprintf(&b, "\n## onaz:%s\n", pkg.path)
		for sym in visible {
			strings.write_string(&b, render_symbol_text(pkg, sym, alloc))
		}
	}
	if !internal_only {
		strings.write_string(&b, "Internal names are in symbols-internal.txt.\n")
	}
	return strings.to_string(b)
}

// render_library_text renders symbols.txt content for one library.
render_library_text :: proc(library: string, pkgs: []^Package_Symbols, alloc: runtime.Allocator) -> string {
	return render_library_file_text(library, pkgs, alloc, false)
}

// render_library_internal_text renders symbols-internal.txt content for one library.
render_library_internal_text :: proc(library: string, pkgs: []^Package_Symbols, alloc: runtime.Allocator) -> string {
	return render_library_file_text(library, pkgs, alloc, true)
}

@(private)
write_atomic :: proc(path: string, content: string, alloc: runtime.Allocator) -> bool {
	if os.exists(path) {
		existing, rerr := os.read_entire_file_from_path(path, alloc)
		if rerr == nil {
			same := string(existing) == content
			delete(existing, alloc)
			if same {
				return true
			}
		}
	}
	dir := os.dir(path)
	if len(dir) > 0 && dir != "." && !os.exists(dir) {
		if os.make_directory_all(dir) != nil {
			return false
		}
	}
	tmp_path := fmt.aprintf("%s.tmp", path, allocator = alloc)
	defer delete(tmp_path, alloc)
	if os.write_entire_file(tmp_path, content) != nil {
		_ = os.remove(tmp_path)
		return false
	}
	if os.rename(tmp_path, path) != nil {
		_ = os.remove(tmp_path)
		return false
	}
	return true
}

// export_symbols writes per-library text files, public and internal.
export_symbols :: proc(packages: []Package_Symbols, static_dir: string, alloc: runtime.Allocator) -> []string {
	err_list: [dynamic]string
	err_list.allocator = alloc
	if len(static_dir) == 0 {
		append(&err_list, "static directory is empty")
		return err_list[:]
	}
	libraries: [dynamic]string
	libraries.allocator = alloc
	for i in 0 ..< len(packages) {
		pkg := &packages[i]
		seen := false
		for lib in libraries {
			if lib == pkg.library {
				seen = true
				break
			}
		}
		if !seen {
			append(&libraries, pkg.library)
		}
	}
	slice.sort(libraries[:])
	for library in libraries {
		pkgs: [dynamic]^Package_Symbols
		pkgs.allocator = alloc
		for i in 0 ..< len(packages) {
			if packages[i].library == library {
				append(&pkgs, &packages[i])
			}
		}
		txt_rel := fmt.aprintf("%s/symbols.txt", library, allocator = alloc)
		txt_path, jerr := filepath.join({static_dir, txt_rel}, alloc)
		if jerr != nil {
			append(&err_list, fmt.aprintf("%s: cannot build symbols text path", library, allocator = alloc))
			continue
		}
		if !write_atomic(txt_path, render_library_text(library, pkgs[:], alloc), alloc) {
			append(&err_list, fmt.aprintf("%s: cannot write symbols text", txt_path, allocator = alloc))
		}
		internal_text := render_library_internal_text(library, pkgs[:], alloc)
		if len(internal_text) > 0 {
			internal_rel := fmt.aprintf("%s/symbols-internal.txt", library, allocator = alloc)
			internal_path, ierr := filepath.join({static_dir, internal_rel}, alloc)
			if ierr != nil {
				append(&err_list, fmt.aprintf("%s: cannot build internal symbols text path", library, allocator = alloc))
				continue
			}
			if !write_atomic(internal_path, internal_text, alloc) {
				append(&err_list, fmt.aprintf("%s: cannot write internal symbols text", internal_path, allocator = alloc))
			}
		}
	}
	return err_list[:]
}
