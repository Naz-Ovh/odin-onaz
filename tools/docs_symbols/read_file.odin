// Parse one Odin source file into public symbols.
package docs_symbols

import "base:runtime"
import "core:odin/ast"
import parser "core:odin/parser"
import "core:odin/tokenizer"
import "core:slice"
import "core:strings"

@(private)
PLATFORM_SUFFIXES := [?]string{
	"linux", "windows", "darwin", "freebsd", "openbsd", "netbsd",
	"dragonfly", "solaris", "android", "ios", "js", "wasm", "wasm32",
	"amd64", "arm64", "arm32", "i386", "riscv64",
}

// platform_from_suffix returns the platform encoded in a file name, if any.
platform_from_suffix :: proc(filename: string) -> string {
	stem := filename
	if strings.has_suffix(stem, ".odin") {
		stem = stem[:len(stem) - len(".odin")]
	}
	parts := strings.split(stem, "_")
	defer delete(parts, context.allocator)
	collected: [dynamic]string
	collected.allocator = context.allocator
	defer delete(collected)
	for i := len(parts) - 1; i >= 0; i -= 1 {
		part := parts[i]
		found := false
		for suffix in PLATFORM_SUFFIXES {
			if part == suffix {
				found = true
				break
			}
		}
		if !found {
			break
		}
		append(&collected, part)
	}
	if len(collected) == 0 {
		return ""
	}
	slice.reverse(collected[:])
	joined, _ := strings.join(collected[:], "_", context.allocator)
	return joined
}

@(private)
build_tag_text :: proc(file: ^ast.File) -> string {
	parts: [dynamic]string
	parts.allocator = context.allocator
	defer delete(parts)
	for tag in file.tags {
		if strings.has_prefix(tag.text, "#+build") {
			rest := strings.trim_space(tag.text[len("#+build"):])
			if len(rest) > 0 {
				append(&parts, rest)
			}
		}
	}
	if len(parts) == 0 {
		return ""
	}
	joined, _ := strings.join(parts[:], " ")
	return joined
}

// file_platform returns the platform limit of a file from tags or its name.
file_platform :: proc(file: ^ast.File) -> string {
	if text := build_tag_text(file); len(text) > 0 {
		return text
	}
	return platform_from_suffix(base_of(file.fullpath))
}

@(private)
expr_offset_end :: proc(expr: ^ast.Expr) -> int {
	if expr == nil {
		return 0
	}
	return expr.end.offset
}

@(private)
ident_name :: proc(expr: ^ast.Expr) -> string {
	if expr == nil {
		return ""
	}
	if ident, ok := expr.derived_expr.(^ast.Ident); ok {
		return ident.name
	}
	return ""
}

@(private)
comment_texts :: proc(group: ^ast.Comment_Group) -> []string {
	if group == nil {
		return nil
	}
	out := make([]string, len(group.list), context.allocator)
	for tok, idx in group.list {
		out[idx] = tok.text
	}
	return out
}

@(private)
symbol_comment_lines :: proc(decl: ^ast.Value_Decl, allocator: runtime.Allocator) -> []string {
	texts: [dynamic]string
	texts.allocator = allocator
	if decl.docs != nil {
		for tok in decl.docs.list {
			append(&texts, tok.text)
		}
	}
	if decl.comment != nil {
		for tok in decl.comment.list {
			append(&texts, tok.text)
		}
	}
	return comment_lines_from_texts(texts[:], allocator)
}

@(private)
has_flag_attribute :: proc(decl: ^ast.Value_Decl, wanted: string) -> bool {
	for attr in decl.attributes {
		for elem in attr.elems {
			name := ident_name(elem)
			if name == "" {
				if fv, ok := elem.derived_expr.(^ast.Field_Value); ok {
					name = ident_name(fv.field)
				}
			}
			if name == wanted {
				return true
			}
		}
	}
	return false
}

@(private)
unwrap_type :: proc(expr: ^ast.Expr) -> ^ast.Expr {
	if expr == nil {
		return nil
	}
	current := expr
	for _ in 0 ..< 8 {
		#partial switch value in current.derived_expr {
		case ^ast.Distinct_Type:
			current = value.type
		case ^ast.Helper_Type:
			current = value.type
		case ^ast.Paren_Expr:
			current = value.expr
		case:
			return current
		}
		if current == nil {
			return nil
		}
	}
	return current
}

@(private)
type_slice :: proc(src: string, expr: ^ast.Expr, allocator: runtime.Allocator) -> string {
	if expr == nil {
		return ""
	}
	return source_text(src, expr.pos.offset, expr.end.offset, allocator)
}

@(private)
proc_signature_end :: proc(src: string, value: ^ast.Expr) -> int {
	lit, ok := value.derived_expr.(^ast.Proc_Lit)
	if !ok {
		return expr_offset_end(value)
	}
	end := expr_offset_end(value)
	if lit.type != nil {
		end = lit.type.end.offset
	}
	if lit.body != nil {
		return lit.body.pos.offset
	}
	for clause in lit.where_clauses {
		if clause.end.offset > end {
			end = clause.end.offset
		}
	}
	return end
}

@(private)
struct_fields_of :: proc(src: string, value: ^ast.Expr, allocator: runtime.Allocator) -> []Field_Info {
	inner := unwrap_type(value)
	st, ok := inner.derived_expr.(^ast.Struct_Type)
	if !ok || st.fields == nil {
		return nil
	}
	out: [dynamic]Field_Info
	out.allocator = allocator
	for field in st.fields.list {
		type_text := type_slice(src, field.type, allocator)
		comment_text := ""
		{
			texts: [dynamic]string
			texts.allocator = allocator
			if field.docs != nil {
				for tok in field.docs.list {
					append(&texts, tok.text)
				}
			}
			if field.comment != nil {
				for tok in field.comment.list {
					append(&texts, tok.text)
				}
			}
			lines := comment_lines_from_texts(texts[:], allocator)
			comment_text = join_lines(lines, allocator)
		}
		default_text := type_slice(src, field.default_value, allocator)
		if len(field.names) == 0 {
			append(&out, Field_Info{name = type_text, type_text = type_text, comment = comment_text, default_text = default_text})
			continue
		}
		for name_expr in field.names {
			name := ident_name(name_expr)
			if len(name) == 0 {
				name = type_slice(src, name_expr, allocator)
			}
			append(&out, Field_Info{name = name, type_text = type_text, comment = comment_text, default_text = default_text})
		}
	}
	return out[:]
}

@(private)
enum_values_of :: proc(src: string, value: ^ast.Expr, allocator: runtime.Allocator) -> []Enum_Value_Info {
	inner := unwrap_type(value)
	en, ok := inner.derived_expr.(^ast.Enum_Type)
	if !ok {
		return nil
	}
	out: [dynamic]Enum_Value_Info
	out.allocator = allocator
	for field in en.fields {
		text := type_slice(src, field, allocator)
		end := 0
		for end < len(text) {
			c := text[end]
			if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_' || (end > 0 && c >= '0' && c <= '9') {
				end += 1
			} else {
				break
			}
		}
		name := text[:end] if end > 0 else text
		note := clone_text(line_comment_after(src, field), allocator)
		append(&out, Enum_Value_Info{name = clone_text(name, allocator), text = text, comment = note})
	}
	return out[:]
}

@(private)
union_variants_of :: proc(src: string, value: ^ast.Expr, allocator: runtime.Allocator) -> []string {
	inner := unwrap_type(value)
	un, ok := inner.derived_expr.(^ast.Union_Type)
	if !ok {
		return nil
	}
	out: [dynamic]string
	out.allocator = allocator
	for variant in un.variants {
		append(&out, type_slice(src, variant, allocator))
	}
	return out[:]
}

@(private)
group_members_of :: proc(src: string, value: ^ast.Expr, allocator: runtime.Allocator) -> []string {
	group, ok := value.derived_expr.(^ast.Proc_Group)
	if !ok {
		return nil
	}
	out: [dynamic]string
	out.allocator = allocator
	for arg in group.args {
		member := ident_name(arg)
		if len(member) == 0 {
			member = type_slice(src, arg, allocator)
		}
		append(&out, clone_text(member, allocator))
	}
	return out[:]
}

@(private)
classify_value :: proc(decl: ^ast.Value_Decl, value: ^ast.Expr) -> (kind: Symbol_Kind, target_expr: ^ast.Expr) {
	if value == nil {
		if decl.type != nil {
			inner := unwrap_type(decl.type)
			if inner != nil {
				if _, is_proc := inner.derived_expr.(^ast.Proc_Type); is_proc {
					return .Procedure, decl.type
				}
			}
		}
		return .Variable, decl.type
	}
	inner := unwrap_type(value)
	if inner == nil {
		return .Constant, value
	}
	#partial switch _ in inner.derived_expr {
	case ^ast.Proc_Lit:
		return .Procedure, value
	case ^ast.Proc_Group:
		return .Procedure_Group, value
	case ^ast.Struct_Type:
		return .Struct, value
	case ^ast.Enum_Type:
		return .Enum, value
	case ^ast.Union_Type:
		return .Union, value
	case ^ast.Ident, ^ast.Selector_Expr, ^ast.Implicit_Selector_Expr:
		return .Alias, value
	case ^ast.Proc_Type, ^ast.Pointer_Type, ^ast.Multi_Pointer_Type, ^ast.Array_Type,
	     ^ast.Dynamic_Array_Type, ^ast.Fixed_Capacity_Dynamic_Array_Type, ^ast.Map_Type,
	     ^ast.Bit_Set_Type, ^ast.Matrix_Type, ^ast.Distinct_Type, ^ast.Helper_Type,
	     ^ast.Typeid_Type, ^ast.Relative_Type:
		return .Alias, value
	}
	if decl.is_mutable {
		return .Variable, value
	}
	return .Constant, value
}

@(private)
add_value_decl :: proc(
	src: string,
	display_path: string,
	platform: string,
	decl: ^ast.Value_Decl,
	into: ^[dynamic]Symbol,
	allocator: runtime.Allocator,
	imports: []Import_Info,
) {
	is_private := has_flag_attribute(decl, "private") || has_flag_attribute(decl, "test")
	lines := symbol_comment_lines(decl, allocator)
	for name_expr, name_idx in decl.names {
		name := ident_name(name_expr)
		if len(name) == 0 || name == "_" {
			continue
		}
		value: ^ast.Expr
		if len(decl.values) > name_idx {
			value = decl.values[name_idx]
		} else if len(decl.values) == 1 {
			value = decl.values[0]
		}
		kind, target_expr := classify_value(decl, value)
		sig_end := expr_offset_end(decl.type)
		if value != nil {
			if kind == .Procedure && unwrap_type(value) != nil {
				if _, is_lit := unwrap_type(value).derived_expr.(^ast.Proc_Lit); is_lit {
					sig_end = proc_signature_end(src, unwrap_type(value))
				} else {
					sig_end = expr_offset_end(value)
				}
			} else {
				sig_end = expr_offset_end(value)
			}
		}
		signature := ""
		if sig_end >= name_expr.pos.offset {
			signature = source_text(src, name_expr.pos.offset, sig_end, allocator)
		}
		if kind == .Constant || kind == .Variable {
			signature = truncate_long_signature(signature, allocator)
		}
		sym := Symbol{
			name = clone_text(name, allocator),
			kind = kind,
			signature = signature,
			file = clone_text(display_path, allocator),
			line = name_expr.pos.line,
			comment = parse_comment_labels(name, lines, allocator),
			imports = imports,
			is_private = is_private,
		}
		if len(platform) > 0 {
			platforms := make([]string, 1, allocator)
			platforms[0] = clone_text(platform, allocator)
			sym.platforms = platforms
		}
		switch kind {
		case .Procedure_Group:
			if value != nil {
				sym.members = group_members_of(src, unwrap_type(value), allocator)
			}
		case .Struct:
			if value != nil {
				sym.fields = struct_fields_of(src, value, allocator)
			}
		case .Enum:
			if value != nil {
				sym.enum_values = enum_values_of(src, value, allocator)
			}
		case .Union:
			if value != nil {
				sym.variants = union_variants_of(src, value, allocator)
			}
		case .Alias:
			sym.target = type_slice(src, target_expr, allocator)
		case .Procedure, .Constant, .Variable:
		}
		append(into, sym)
	}
}

@(private)
collect_decl_stmt :: proc(
	src: string,
	display_path: string,
	platform: string,
	stmt: ^ast.Stmt,
	into: ^[dynamic]Symbol,
	allocator: runtime.Allocator,
	depth: int,
	imports: []Import_Info,
) {
	if stmt == nil || depth > 16 {
		return
	}
	#partial switch value in stmt.derived_stmt {
	case ^ast.Value_Decl:
		add_value_decl(src, display_path, platform, value, into, allocator, imports)
	case ^ast.Foreign_Block_Decl:
		if block, ok := value.body.derived_stmt.(^ast.Block_Stmt); ok && block != nil {
			for inner in block.stmts {
				collect_decl_stmt(src, display_path, platform, inner, into, allocator, depth + 1, imports)
			}
		}
	case ^ast.When_Stmt:
		collect_decl_stmt(src, display_path, platform, value.body, into, allocator, depth + 1, imports)
		collect_decl_stmt(src, display_path, platform, value.else_stmt, into, allocator, depth + 1, imports)
	case ^ast.Block_Stmt:
		for inner in value.stmts {
			collect_decl_stmt(src, display_path, platform, inner, into, allocator, depth + 1, imports)
		}
	case ^ast.Tag_Stmt:
		collect_decl_stmt(src, display_path, platform, value.stmt, into, allocator, depth + 1, imports)
	case:
	}
}

// parse_source_symbols parses one source text into public symbols.
parse_source_symbols :: proc(
	src: string,
	display_path: string,
	allocator: runtime.Allocator,
) -> (symbols: []Symbol, platform: string, pkg_name: string, skip_file: bool) {
	old_allocator := context.allocator
	context.allocator = allocator
	defer context.allocator = old_allocator
	file := ast.new(ast.File, tokenizer.Pos{}, tokenizer.Pos{})
	file.src = src
	file.fullpath = display_path
	p := parser.default_parser()
	p.err = nil
	p.warn = nil
	parser.parse_file(&p, file)
	tags := parser.parse_file_tags(file^, allocator)
	if tags.ignore || tags.private != .Public {
		return nil, "", file.pkg_name, true
	}
	platform_text := file_platform(file)
	imports := file_imports(file, allocator)
	out: [dynamic]Symbol
	out.allocator = allocator
	for stmt in file.decls {
		collect_decl_stmt(src, display_path, platform_text, stmt, &out, allocator, 0, imports)
	}
	return out[:], platform_text, file.pkg_name, false
}

// add_symbol appends sym, merging platforms when the name already exists.
add_symbol :: proc(list: ^[dynamic]Symbol, sym: Symbol, allocator: runtime.Allocator) {
	for i in 0 ..< len(list^) {
		if list^[i].name == sym.name {
			for p in sym.platforms {
				seen := false
				for existing in list^[i].platforms {
					if existing == p {
						seen = true
						break
					}
				}
				if !seen {
					grown := make([]string, len(list^[i].platforms) + 1, allocator)
					copy(grown, list^[i].platforms)
					grown[len(list^[i].platforms)] = p
					list^[i].platforms = grown
				}
			}
			slice.sort(list^[i].platforms)
			return
		}
	}
	append(list, sym)
}
