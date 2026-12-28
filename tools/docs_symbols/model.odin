// Symbol model read from Odin source files.
package docs_symbols

import "base:runtime"
import "core:strings"
import vmem "core:mem/virtual"

// Kind of a public top-level name read from source.
Symbol_Kind :: enum {
	Procedure,
	Procedure_Group,
	Struct,
	Enum,
	Union,
	Constant,
	Variable,
	Alias,
}

// Parsed label sections of a symbol comment.
Comment_Info :: struct {
	does:            string,
	fails:           string,
	memory:          string,
	thread:          string,
	use_text:        string,
	see:             string,
	has_comment:     bool,
	internal_marker: bool,
}

// One field of a struct type.
Field_Info :: struct {
	name:         string,
	type_text:    string,
	comment:      string,
	default_text: string,
}

// One value of an enum type.
Enum_Value_Info :: struct {
	name:    string,
	text:    string,
	comment: string,
}

// One import of a source file, with its path under the collection.
Import_Info :: struct {
	alias: string,
	path:  string,
}

// One public top-level name with its signature and comment.
Symbol :: struct {
	name:        string,
	kind:        Symbol_Kind,
	signature:   string,
	file:        string,
	line:        int,
	platforms:   []string,
	comment:     Comment_Info,
	members:     []string,
	fields:      []Field_Info,
	enum_values: []Enum_Value_Info,
	variants:    []string,
	target:      string,
	imports:     []Import_Info,
	member_sigs: []string,
	is_private:  bool,
	alias_pkg:   ^Package_Symbols,
	alias_sym:   ^Symbol,
	alias_note:  Comment_Info,
	has_alias:   bool,
	group:       string,
	trap_wrong:  string,
	trap_right:  string,
	trap_why:    string,
	has_trap:    bool,
}

// Visible group of symbols inside one package.
Symbol_Group :: struct {
	id:    string,
	title: string,
}

// Extra facts for one symbol from a reference.yaml file.
Ref_Extra :: struct {
	name:       string,
	use_text:   string,
	trap_wrong: string,
	trap_right: string,
	trap_why:   string,
	has_trap:   bool,
}

// One ordered group in a reference.yaml file.
Ref_Group :: struct {
	id:    string,
	title: string,
	names: []string,
}

// Parsed docs/content/<library>/reference.yaml facts.
Reference :: struct {
	package_path: string,
	groups:       []Ref_Group,
	advanced:     []string,
	internal:     []string,
	extras:       []Ref_Extra,
}

// All public symbols of one package directory.
Package_Symbols :: struct {
	path:     string,
	library:  string,
	name:     string,
	symbols:  []Symbol,
	groups:   []Symbol_Group,
	advanced: []string,
	internal: []string,
	arena:    vmem.Arena,
}

// All packages loaded from one lib/ tree.
Loaded :: struct {
	packages: []Package_Symbols,
	arena:    vmem.Arena,
}

// one_error builds a one-item error list with the given allocator.
one_error :: proc(text: string, allocator: runtime.Allocator) -> []string {
	out := make([]string, 1, allocator)
	out[0] = text
	return out
}

// kind_name returns the display name of a symbol kind.
kind_name :: proc(kind: Symbol_Kind) -> string {
	switch kind {
	case .Procedure:
		return "procedure"
	case .Procedure_Group:
		return "procedure group"
	case .Struct:
		return "struct"
	case .Enum:
		return "enum"
	case .Union:
		return "union"
	case .Constant:
		return "constant"
	case .Variable:
		return "variable"
	case .Alias:
		return "alias"
	}
	return "procedure"
}

// package_symbols_destroy frees the arena behind one package.
package_symbols_destroy :: proc(pkg: ^Package_Symbols) {
	if pkg == nil {
		return
	}
	vmem.arena_destroy(&pkg.arena)
	pkg^ = {}
}

// loaded_destroy frees every loaded package and the package list.
loaded_destroy :: proc(loaded: ^Loaded) {
	if loaded == nil {
		return
	}
	for i in 0 ..< len(loaded.packages) {
		package_symbols_destroy(&loaded.packages[i])
	}
	vmem.arena_destroy(&loaded.arena)
	loaded^ = {}
}

// arena_allocator returns the allocator of a loaded package.
package_allocator :: proc(pkg: ^Package_Symbols) -> runtime.Allocator {
	return vmem.arena_allocator(&pkg.arena)
}

// library_of returns the first path segment of a package path.
library_of :: proc(path: string) -> string {
	if cut := strings.index_byte(path, '/'); cut >= 0 {
		return path[:cut]
	}
	return path
}

// base_of returns the last path segment of a package path.
base_of :: proc(path: string) -> string {
	if cut := strings.last_index_byte(path, '/'); cut >= 0 {
		return path[cut + 1:]
	}
	return path
}

// clone_text copies text with the given allocator.
clone_text :: proc(text: string, allocator: runtime.Allocator) -> string {
	if len(text) == 0 {
		return ""
	}
	out, _ := strings.clone(text, allocator)
	return out
}

// source_text copies src[start:end] trimmed, when the range is inside src.
source_text :: proc(src: string, start, end: int, allocator: runtime.Allocator) -> string {
	if start < 0 || end < start || end > len(src) {
		return ""
	}
	return clone_text(strings.trim_space(src[start:end]), allocator)
}

// first_sentence returns the first sentence of text.
first_sentence :: proc(text: string) -> string {
	for i in 0 ..< len(text) - 1 {
		if text[i] == '.' && (text[i + 1] == ' ' || text[i + 1] == '\n') {
			return strings.trim_space(text[:i + 1])
		}
	}
	return strings.trim_space(text)
}

// capitalize_first uppercases the first letter of text when it is lowercase.
capitalize_first :: proc(text: string, allocator: runtime.Allocator) -> string {
	if len(text) == 0 {
		return ""
	}
	c := text[0]
	if c >= 'a' && c <= 'z' {
		b: strings.Builder
		strings.builder_init(&b, allocator)
		strings.write_byte(&b, c - 'a' + 'A')
		strings.write_string(&b, text[1:])
		return strings.to_string(b)
	}
	return clone_text(text, allocator)
}

// skip_group_tag drops a leading "[Group] " that stands before name, since the page shows groups itself.
skip_group_tag :: proc(name, text: string) -> string {
	end := strings.index(text, "] ")
	if len(name) == 0 || end < 0 || text[0] != '[' || !strings.has_prefix(text[end + 2:], name) {
		return text
	}
	return text[end + 2:]
}

// transform_returns drops a leading word equal to name and capitalizes the rest.
transform_returns :: proc(name, text: string, allocator: runtime.Allocator) -> string {
	trimmed := skip_group_tag(name, strings.trim_space(text))
	if len(name) == 0 || len(trimmed) <= len(name) {
		return clone_text(trimmed, allocator)
	}
	if trimmed[:len(name)] != name {
		return clone_text(trimmed, allocator)
	}
	rest := trimmed[len(name):]
	if len(rest) == 0 || (rest[0] != ' ' && rest[0] != '\t') {
		return clone_text(trimmed, allocator)
	}
	rest = strings.trim_space(rest)
	if strings.has_prefix(rest, "is ") || strings.has_prefix(rest, "is\t") {
		rest = strings.trim_space(rest[2:])
	}
	if len(rest) == 0 {
		return ""
	}
	return capitalize_first(rest, allocator)
}

@(private)
label_section :: proc(line: string) -> (section: string, rest: string, matched: bool) {
	trimmed := strings.trim_left_space(line)
	labels := [5]string{"Fails:", "Memory:", "Thread:", "Use:", "See:"}
	for label in labels {
		if strings.has_prefix(trimmed, label) {
			return label[:len(label) - 1], strings.trim_space(trimmed[len(label):]), true
		}
	}
	return "", line, false
}

@(private)
join_lines :: proc(lines: []string, allocator: runtime.Allocator) -> string {
	if len(lines) == 0 {
		return ""
	}
	b: strings.Builder
	strings.builder_init(&b, allocator)
	for line, idx in lines {
		fields, _ := strings.fields(line, allocator)
		defer delete(fields, allocator)
		for field, fidx in fields {
			if idx > 0 || fidx > 0 {
				strings.write_byte(&b, ' ')
			}
			strings.write_string(&b, field)
		}
	}
	return strings.to_string(b)
}

// one_line_text joins the words of text with single spaces.
one_line_text :: proc(text: string, allocator: runtime.Allocator) -> string {
	fields, _ := strings.fields(text, allocator)
	defer delete(fields, allocator)
	b: strings.Builder
	strings.builder_init(&b, allocator)
	for field, idx in fields {
		if idx > 0 {
			strings.write_byte(&b, ' ')
		}
		strings.write_string(&b, field)
	}
	return strings.to_string(b)
}

@(private)
period_label_at :: proc(text: string) -> int {
	labels := [5]string{". Fails:", ". Memory:", ". Thread:", ". Use:", ". See:"}
	best := -1
	for label in labels {
		if idx := strings.index(text, label); idx > 0 && (best < 0 || idx < best) {
			best = idx
		}
	}
	return best
}

// parse_comment_labels splits comment lines into Does, Fails, Memory, Thread, Use and See.
parse_comment_labels :: proc(name: string, lines: []string, allocator: runtime.Allocator) -> Comment_Info {
	buffers: [6][dynamic]string
	for i in 0 ..< 6 {
		buffers[i].allocator = allocator
	}
	defer for i in 0 ..< 6 {
		delete(buffers[i])
	}
	current := 0
	has := false
	internal_marker := false
	for raw in lines {
		line := strings.trim_space(raw)
		if len(line) == 0 {
			continue
		}
		if !has && strings.has_prefix(line, "Internal:") {
			internal_marker = true
		}
		has = true
		rest_line := line
		for len(rest_line) > 0 {
			section, rest, matched := label_section(rest_line)
			segment := rest_line
			if matched {
				switch section {
				case "Fails":
					current = 1
				case "Memory":
					current = 2
				case "Thread":
					current = 3
				case "Use":
					current = 4
				case "See":
					current = 5
				case:
					current = 0
				}
				segment = rest
			}
			cut := period_label_at(segment)
			if cut < 0 {
				if len(strings.trim_space(segment)) > 0 {
					append(&buffers[current], segment)
				}
				break
			}
			before := strings.trim_space(segment[:cut + 1])
			if len(before) > 0 {
				append(&buffers[current], before)
			}
			rest_line = segment[cut + 2:]
		}
	}
	info := Comment_Info{has_comment = has, internal_marker = internal_marker}
	if has {
		info.does = transform_returns(name, join_lines(buffers[0][:], allocator), allocator)
		info.fails = capitalize_first(join_lines(buffers[1][:], allocator), allocator)
		info.memory = capitalize_first(join_lines(buffers[2][:], allocator), allocator)
		info.thread = capitalize_first(join_lines(buffers[3][:], allocator), allocator)
		info.use_text = join_lines(buffers[4][:], allocator)
		info.see = join_lines(buffers[5][:], allocator)
	}
	return info
}

// comment_lines_from_texts turns raw comment token texts into plain lines.
comment_lines_from_texts :: proc(texts: []string, allocator: runtime.Allocator) -> []string {
	out: [dynamic]string
	out.allocator = allocator
	for text in texts {
		if strings.has_prefix(text, "//") {
			append(&out, clone_text(strings.trim_space(text[2:]), allocator))
		} else if strings.has_prefix(text, "/*") {
			body := text[2:]
			if strings.has_suffix(body, "*/") {
				body = body[:len(body) - 2]
			}
			for raw_line in strings.split_lines(body, allocator) {
				line := strings.trim_space(raw_line)
				if len(line) > 0 && line[0] == '*' {
					line = strings.trim_space(line[1:])
				}
				cleaned, _ := strings.replace_all(line, "/*", "", allocator)
				line2, _ := strings.replace_all(cleaned, "*/", "", allocator)
				append(&out, clone_text(strings.trim_space(line2), allocator))
			}
		}
	}
	return out[:]
}
