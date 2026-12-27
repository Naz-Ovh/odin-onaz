// Render symbol entries for the CLI and text exports.
package docs_symbols

import "base:runtime"
import "core:fmt"
import "core:strings"

@(private)
write_joined :: proc(b: ^strings.Builder, items: []string, sep: string) {
	for item, idx in items {
		if idx > 0 {
			strings.write_string(b, sep)
		}
		strings.write_string(b, item)
	}
}

@(private)
write_label_line :: proc(b: ^strings.Builder, label, value: string) {
	if len(value) == 0 {
		return
	}
	strings.write_string(b, label)
	pad := 10 - len(label)
	for _ in 0 ..< pad {
		strings.write_byte(b, ' ')
	}
	strings.write_string(b, value)
	strings.write_byte(b, '\n')
}

@(private)
write_separator :: proc(b: ^strings.Builder) {
	for _ in 0 ..< 70 {
		strings.write_string(b, "─")
	}
	strings.write_byte(b, '\n')
}

@(private)
write_commented_fields :: proc(b: ^strings.Builder, eff: ^Symbol) {
	if eff == nil || eff.kind != .Struct {
		return
	}
	commented := false
	for field in eff.fields {
		if len(field.comment) > 0 && !is_internal_field_name(field.name) {
			commented = true
			break
		}
	}
	if !commented {
		return
	}
	strings.write_string(b, "Fields:\n")
	for field in eff.fields {
		if len(field.comment) > 0 && !is_internal_field_name(field.name) {
			fmt.sbprintf(b, "  %s   %s\n", field.name, field.comment)
		}
	}
}

@(private)
write_plain_label :: proc(b: ^strings.Builder, label, value: string) {
	if len(value) == 0 {
		return
	}
	strings.write_string(b, label)
	strings.write_string(b, ": ")
	strings.write_string(b, value)
	strings.write_byte(b, '\n')
}

// signature_display returns the signature to show, with internal struct fields cut.
@(private)
signature_display :: proc(sym: ^Symbol, eff: ^Symbol, alloc: runtime.Allocator) -> string {
	if eff != nil && len(eff.signature) > 0 {
		if eff.kind == .Struct {
			return display_signature(eff.signature, eff.fields, alloc)
		}
		return eff.signature
	}
	if sym != nil && len(sym.signature) > 0 {
		if sym.kind == .Struct {
			return display_signature(sym.signature, sym.fields, alloc)
		}
		return sym.signature
	}
	return ""
}

@(private)
write_commented_values :: proc(b: ^strings.Builder, eff: ^Symbol) {
	if eff == nil || eff.kind != .Enum {
		return
	}
	commented := false
	for value in eff.enum_values {
		if len(value.comment) > 0 {
			commented = true
			break
		}
	}
	if !commented {
		return
	}
	strings.write_string(b, "Values:\n")
	for value in eff.enum_values {
		if len(value.comment) > 0 {
			fmt.sbprintf(b, "  %s   %s\n", value.name, value.comment)
		}
	}
}

// render_symbol renders one symbol entry in the plan shape.
render_symbol :: proc(pkg: ^Package_Symbols, sym: ^Symbol, alloc: runtime.Allocator) -> string {
	b: strings.Builder
	strings.builder_init(&b, alloc)
	qualified := qualified_name(pkg, sym, alloc)
	fmt.sbprintf(&b, "%s", qualified)
	location := fmt.aprintf("%s:%d", sym.file, sym.line, allocator = alloc)
	name_width := 44
	if len(qualified) < name_width {
		for _ in len(qualified) ..< name_width {
			strings.write_byte(&b, ' ')
		}
	} else {
		strings.write_byte(&b, ' ')
	}
	strings.write_string(&b, location)
	if len(sym.platforms) > 0 {
		strings.write_string(&b, " [")
		write_joined(&b, sym.platforms, ", ")
		strings.write_byte(&b, ']')
	}
	strings.write_byte(&b, '\n')
	write_separator(&b)
	eff := effective_symbol(sym)
	if eff != nil && eff.kind == .Procedure_Group {
		if len(eff.member_sigs) > 0 {
			for sig in eff.member_sigs {
				strings.write_string(&b, sig)
				strings.write_byte(&b, '\n')
			}
		} else if len(eff.signature) > 0 {
			strings.write_string(&b, eff.signature)
			strings.write_byte(&b, '\n')
		}
		strings.write_byte(&b, '\n')
	} else {
		sig := signature_display(sym, eff, alloc)
		if len(sig) > 0 {
			strings.write_string(&b, sig)
			strings.write_string(&b, "\n\n")
		}
	}
	if sym.has_alias && sym.alias_pkg != nil && sym.alias_sym != nil {
		fmt.sbprintf(
			&b,
			"Alias of onaz:%s.%s   %s:%d\n",
			sym.alias_pkg.path,
			sym.alias_sym.name,
			sym.alias_sym.file,
			sym.alias_sym.line,
		)
	}
	c := effective_comment(sym)
	if !c.has_comment {
		write_label_line(&b, "Does", "(no comment yet)")
	} else {
		write_label_line(&b, "Does", c.does)
		write_label_line(&b, "Fails", c.fails)
		write_label_line(&b, "Memory", c.memory)
		write_label_line(&b, "Thread", c.thread)
		write_label_line(&b, "Use", c.use_text)
		write_label_line(&b, "See", c.see)
	}
	if sym.has_trap {
		strings.write_string(&b, "Trap\n")
		if len(sym.trap_wrong) > 0 {
			fmt.sbprintf(&b, "  Wrong: %s\n", sym.trap_wrong)
		}
		if len(sym.trap_right) > 0 {
			fmt.sbprintf(&b, "  Right: %s\n", sym.trap_right)
		}
		if len(sym.trap_why) > 0 {
			fmt.sbprintf(&b, "  Why: %s\n", sym.trap_why)
		}
	}
	write_commented_fields(&b, eff)
	write_commented_values(&b, eff)
	if sym.kind == .Alias && !sym.has_alias && len(sym.target) > 0 {
		fmt.sbprintf(&b, "Alias: %s\n", sym.target)
	}
	strings.write_byte(&b, '\n')
	return strings.to_string(b)
}

// render_symbol_text renders one compact entry for symbols.txt files.
render_symbol_text :: proc(pkg: ^Package_Symbols, sym: ^Symbol, alloc: runtime.Allocator) -> string {
	b: strings.Builder
	strings.builder_init(&b, alloc)
	qualified := qualified_name(pkg, sym, alloc)
	fmt.sbprintf(&b, "### %s  %s:%d", qualified, sym.file, sym.line)
	if len(sym.platforms) > 0 {
		strings.write_string(&b, " [")
		write_joined(&b, sym.platforms, ", ")
		strings.write_byte(&b, ']')
	}
	strings.write_byte(&b, '\n')
	eff := effective_symbol(sym)
	if eff != nil && eff.kind == .Procedure_Group {
		if len(eff.member_sigs) > 0 {
			for sig in eff.member_sigs {
				strings.write_string(&b, sig)
				strings.write_byte(&b, '\n')
			}
		} else if len(eff.signature) > 0 {
			strings.write_string(&b, eff.signature)
			strings.write_byte(&b, '\n')
		}
	} else {
		sig := signature_display(sym, eff, alloc)
		if len(sig) > 0 {
			strings.write_string(&b, sig)
			strings.write_byte(&b, '\n')
		}
	}
	c := effective_comment(sym)
	if c.has_comment {
		if len(c.does) > 0 {
			strings.write_string(&b, c.does)
			strings.write_byte(&b, '\n')
		}
		write_plain_label(&b, "Fails", c.fails)
		write_plain_label(&b, "Memory", c.memory)
		write_plain_label(&b, "Thread", c.thread)
		write_plain_label(&b, "Use", c.use_text)
		write_plain_label(&b, "See", c.see)
	}
	if sym.has_trap {
		strings.write_string(&b, "Trap\n")
		if len(sym.trap_wrong) > 0 {
			fmt.sbprintf(&b, "  Wrong: %s\n", sym.trap_wrong)
		}
		if len(sym.trap_right) > 0 {
			fmt.sbprintf(&b, "  Right: %s\n", sym.trap_right)
		}
		if len(sym.trap_why) > 0 {
			fmt.sbprintf(&b, "  Why: %s\n", sym.trap_why)
		}
	}
	write_commented_fields(&b, eff)
	write_commented_values(&b, eff)
	strings.write_byte(&b, '\n')
	return strings.to_string(b)
}

// ordered_symbols returns package symbols in group order.
ordered_symbols :: proc(pkg: ^Package_Symbols, alloc: runtime.Allocator) -> []^Symbol {
	out: [dynamic]^Symbol
	out.allocator = alloc
	try_append :: proc(out: ^[dynamic]^Symbol, sym: ^Symbol) {
		for existing in out^ {
			if existing == sym {
				return
			}
		}
		append(out, sym)
	}
	for group in pkg.groups {
		for i in 0 ..< len(pkg.symbols) {
			sym := &pkg.symbols[i]
			group_id := sym.group
			if len(group_id) == 0 {
				group_id = "main"
			}
			if group_id == group.id {
				try_append(&out, sym)
			}
		}
	}
	for i in 0 ..< len(pkg.symbols) {
		try_append(&out, &pkg.symbols[i])
	}
	return out[:]
}

// missing_lines returns "path:line name" lines for symbols without a comment.
missing_lines :: proc(pkg: ^Package_Symbols, alloc: runtime.Allocator) -> []string {
	out: [dynamic]string
	out.allocator = alloc
	for i in 0 ..< len(pkg.symbols) {
		sym := &pkg.symbols[i]
		if !effective_comment(sym).has_comment {
			append(&out, fmt.aprintf("%s:%d %s", sym.file, sym.line, sym.name, allocator = alloc))
		}
	}
	return out[:]
}

// render_symbols_list renders all names with their first sentence.
render_symbols_list :: proc(pkg: ^Package_Symbols, alloc: runtime.Allocator) -> string {
	b: strings.Builder
	strings.builder_init(&b, alloc)
	for sym in ordered_symbols(pkg, alloc) {
		sentence := first_sentence(effective_comment(sym).does)
		if len(sentence) > 0 {
			fmt.sbprintf(&b, "%s: %s\n", sym.name, sentence)
		} else {
			fmt.sbprintf(&b, "%s\n", sym.name)
		}
	}
	return strings.to_string(b)
}

// render_missing_list renders only the names without a comment.
render_missing_list :: proc(pkg: ^Package_Symbols, alloc: runtime.Allocator) -> string {
	b: strings.Builder
	strings.builder_init(&b, alloc)
	for line in missing_lines(pkg, alloc) {
		strings.write_string(&b, line)
		strings.write_byte(&b, '\n')
	}
	return strings.to_string(b)
}

// count_commented returns how many symbols have a comment.
count_commented :: proc(pkg: ^Package_Symbols) -> int {
	count := 0
	for i in 0 ..< len(pkg.symbols) {
		if effective_comment(&pkg.symbols[i]).has_comment {
			count += 1
		}
	}
	return count
}
