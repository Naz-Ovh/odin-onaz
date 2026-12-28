// Splits documentation code blocks into imports and top-level segments, then assembles checkable sources.
package main

import "base:runtime"
import "core:strings"

@(private)
Seg_Kind :: enum {
	Decl,
	Stmts,
}

// Block_Segment is one top-level declaration or one run of statements from a block.
@(private)
Block_Segment :: struct {
	kind:  Seg_Kind,
	name:  string,
	lines: []string,
}

// Parsed_Block is a code block split into import lines and segments.
@(private)
Parsed_Block :: struct {
	imports:     []string,
	segments:    []Block_Segment,
	header:      string,
	header_name: string,
	has_package: bool,
}

// Page_Context holds the imports and declarations of a page's first complete program.
@(private)
Page_Context :: struct {
	imports: []string,
	decls:   []Block_Segment,
}

@(private)
Scan_State :: struct {
	brace:    int,
	paren:    int,
	bracket:  int,
	block_in: int,
	raw:      bool,
}

@(private)
scan_at_zero :: proc(s: ^Scan_State) -> bool {
	return s.brace == 0 && s.paren == 0 && s.bracket == 0 && s.block_in == 0 && !s.raw
}

// scan_line_depths updates bracket depths from one line, skipping strings and comments.
@(private)
scan_line_depths :: proc(s: ^Scan_State, line: string) {
	i := 0
	for i < len(line) {
		c := line[i]
		if s.raw {
			if c == '`' {
				s.raw = false
			}
			i += 1
			continue
		}
		if s.block_in > 0 {
			if c == '/' && i + 1 < len(line) && line[i + 1] == '*' {
				s.block_in += 1
				i += 2
				continue
			}
			if c == '*' && i + 1 < len(line) && line[i + 1] == '/' {
				s.block_in -= 1
				i += 2
				continue
			}
			i += 1
			continue
		}
		if c == '/' && i + 1 < len(line) && line[i + 1] == '/' {
			break
		}
		if c == '/' && i + 1 < len(line) && line[i + 1] == '*' {
			s.block_in = 1
			i += 2
			continue
		}
		if c == '`' {
			s.raw = true
			i += 1
			continue
		}
		if c == '"' || c == '\'' {
			quote := c
			i += 1
			for i < len(line) && line[i] != quote {
				if line[i] == '\\' {
					i += 1
				}
				i += 1
			}
			i += 1
			continue
		}
		switch c {
		case '{':
			s.brace += 1
		case '}':
			s.brace -= 1
		case '(':
			s.paren += 1
		case ')':
			s.paren -= 1
		case '[':
			s.bracket += 1
		case ']':
			s.bracket -= 1
		}
		i += 1
	}
}

// strip_line_prefix removes leading #directives and @(attribute) groups from a line.
@(private)
strip_line_prefix :: proc(line: string) -> string {
	t := strings.trim_left_space(line)
	for {
		if len(t) > 1 && t[0] == '#' && t[1] != '+' {
			i := 1
			for i < len(t) {
				c := t[i]
				if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_' || (c >= '0' && c <= '9') {
					i += 1
				} else {
					break
				}
			}
			t = strings.trim_left_space(t[i:])
			continue
		}
		if len(t) > 0 && t[0] == '@' {
			close := strings.index_byte(t, ')')
			if close < 0 {
				return t
			}
			t = strings.trim_left_space(t[close + 1:])
			continue
		}
		return t
	}
}

// scan_ident_end returns the end of the identifier at the start of t, or 0.
@(private)
scan_ident_end :: proc(t: string) -> int {
	i := 0
	for i < len(t) {
		c := t[i]
		if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_' || (i > 0 && c >= '0' && c <= '9') {
			i += 1
		} else {
			break
		}
	}
	return i
}

// decl_name_of returns the declared name of a line, or "" when the line declares nothing.
@(private)
decl_name_of :: proc(line: string) -> string {
	t := strip_line_prefix(line)
	i := scan_ident_end(t)
	if i == 0 {
		return ""
	}
	first := t[:i]
	rest := strings.trim_left_space(t[i:])
	if strings.has_prefix(rest, "::") {
		return first
	}
	// A package-level variable is `name: Type` (or `a, b: Type`) with a single colon and no initializer.
	for len(rest) > 0 && rest[0] == ',' {
		rest = strings.trim_left_space(rest[1:])
		next := scan_ident_end(rest)
		if next == 0 {
			return ""
		}
		rest = strings.trim_left_space(rest[next:])
	}
	if len(rest) > 1 && rest[0] == ':' && rest[1] != ':' && rest[1] != '=' && !strings.contains(rest, "=") {
		return first
	}
	return ""
}

// segment_name_of finds the declared name of a segment, if any.
@(private)
segment_name_of :: proc(lines: []string) -> string {
	for line in lines {
		if name := decl_name_of(line); len(name) > 0 {
			return name
		}
	}
	return ""
}

// segment_is_decl_start reports whether a line starts a top-level declaration segment.
@(private)
segment_is_decl_start :: proc(line: string) -> bool {
	if strings.has_prefix(strings.trim_left_space(line), "@(static)") {
		return false
	}
	t := strip_line_prefix(line)
	if len(t) == 0 {
		return true
	}
	if strings.has_prefix(t, "foreign") {
		return true
	}
	return len(decl_name_of(line)) > 0
}

// segment_is_complete reports whether collected decl lines already hold a named declaration.
@(private)
segment_is_complete :: proc(lines: []string) -> bool {
	for line in lines {
		t := strip_line_prefix(line)
		if strings.has_prefix(t, "foreign") || len(decl_name_of(line)) > 0 {
			return true
		}
	}
	return false
}

// join_lines joins segment lines back into source text.
@(private)
join_lines :: proc(lines: []string, allocator: runtime.Allocator) -> string {
	b: strings.Builder
	strings.builder_init(&b, allocator)
	for line, idx in lines {
		if idx > 0 {
			strings.write_byte(&b, '\n')
		}
		strings.write_string(&b, line)
	}
	return strings.to_string(b)
}

// flush_block_segment finishes the current segment and starts a fresh one.
@(private)
flush_block_segment :: proc(
	segments: ^[dynamic]Block_Segment,
	cur: ^[dynamic]string,
	pending: ^[dynamic]string,
	kind: Seg_Kind,
	allocator: runtime.Allocator,
) {
	for line in pending {
		append(cur, line)
	}
	clear(pending)
	if len(cur) == 0 {
		return
	}
	lines := make([]string, len(cur), allocator)
	copy(lines, cur[:])
	append(segments, Block_Segment{kind = kind, name = segment_name_of(lines), lines = lines})
	clear(cur)
}

// parse_block_source splits one block into imports and top-level segments.
@(private)
parse_block_source :: proc(source: string, allocator: runtime.Allocator) -> Parsed_Block {
	out: Parsed_Block
	all_lines := strings.split(source, "\n", allocator)
	imports: [dynamic]string
	imports.allocator = allocator
	body: [dynamic]string
	body.allocator = allocator
	state: Scan_State
	for line in all_lines {
		at_zero := scan_at_zero(&state)
		scan_line_depths(&state, line)
		t := strings.trim_left_space(line)
		if at_zero && strings.has_prefix(t, "#+") {
			continue
		}
		if at_zero && strings.has_prefix(t, "package ") {
			out.has_package = true
			continue
		}
		if at_zero && strings.has_prefix(t, "import ") {
			append(&imports, strings.trim_space(line))
			continue
		}
		append(&body, line)
	}
	out.imports = imports[:]
	segments: [dynamic]Block_Segment
	segments.allocator = allocator
	pending: [dynamic]string
	pending.allocator = allocator
	cur: [dynamic]string
	cur.allocator = allocator
	cur_kind: Seg_Kind
	cur_set := false
	seg_state: Scan_State
	for line in body {
		at_zero := scan_at_zero(&seg_state)
		scan_line_depths(&seg_state, line)
		t := strings.trim_left_space(line)
		blank_comment := len(t) == 0 || strings.has_prefix(t, "//")
		if at_zero && blank_comment {
			append(&pending, line)
			continue
		}
		decl_start := at_zero && segment_is_decl_start(line)
		if cur_set && at_zero {
			if cur_kind == .Decl && segment_is_complete(cur[:]) {
				flush_block_segment(&segments, &cur, &pending, cur_kind, allocator)
				cur_kind = .Decl if decl_start else .Stmts
			} else if cur_kind == .Stmts && decl_start {
				flush_block_segment(&segments, &cur, &pending, cur_kind, allocator)
				cur_kind = .Decl
			}
		}
		if !cur_set {
			cur_set = true
			cur_kind = .Decl if decl_start else .Stmts
		}
		for held in pending {
			append(&cur, held)
		}
		clear(&pending)
		append(&cur, line)
	}
	if cur_set {
		flush_block_segment(&segments, &cur, &pending, cur_kind, allocator)
	} else if len(pending) > 0 {
		flush_block_segment(&segments, &cur, &pending, .Stmts, allocator)
	}
	out.segments = segments[:]
	return out
}

// split_setup_header moves an unclosed trailing proc header of a setup into the header fields.
@(private)
split_setup_header :: proc(parsed: ^Parsed_Block, allocator: runtime.Allocator) {
	if len(parsed.segments) == 0 {
		return
	}
	last := parsed.segments[len(parsed.segments) - 1]
	if last.kind != .Decl {
		return
	}
	text := join_lines(last.lines, allocator)
	// A header is an open proc declaration; completeness is rechecked by brace balance here.
	depth := 0
	state: Scan_State
	for line in last.lines {
		scan_line_depths(&state, line)
	}
	depth = state.brace + state.paren + state.bracket
	if depth <= 0 || !strings.contains(text, ":: proc") {
		return
	}
	parsed.header = text
	parsed.header_name = last.name
	parsed.segments = parsed.segments[:len(parsed.segments) - 1]
}

// import_key_of returns the effective package name of an import line, for deduplication.
@(private)
import_key_of :: proc(line: string, allocator: runtime.Allocator) -> string {
	open := strings.index_byte(line, '"')
	if open < 0 {
		return line
	}
	rest := line[open + 1:]
	close := strings.index_byte(rest, '"')
	if close < 0 {
		return line
	}
	path := rest[:close]
	alias := strings.trim_space(strings.trim_prefix(strings.trim_space(line[:open]), "import"))
	if len(alias) > 0 {
		return alias
	}
	segment := path
	if cut := max(strings.last_index_byte(path, '/'), strings.last_index_byte(path, ':')); cut >= 0 {
		segment = path[cut + 1:]
	}
	return strings.clone(segment, allocator)
}

// is_complete_program reports whether a block is a whole program: package line plus a main procedure.
@(private)
is_complete_program :: proc(code: string) -> bool {
	if !strings.has_prefix(strings.trim_left_space(code), "package ") {
		return false
	}
	rest := code
	for len(rest) > 0 {
		line := rest
		if cut := strings.index_byte(rest, '\n'); cut >= 0 {
			line = rest[:cut]
			rest = rest[cut + 1:]
		} else {
			rest = ""
		}
		if decl_name_of(line) == "main" && strings.contains(line, ":: proc") {
			return true
		}
	}
	return false
}

// context_of_program builds the page context from a complete program (main excluded).
@(private)
context_of_program :: proc(code: string, allocator: runtime.Allocator) -> Page_Context {
	parsed := parse_block_source(code, allocator)
	ctx := Page_Context{imports = parsed.imports}
	decls: [dynamic]Block_Segment
	decls.allocator = allocator
	for seg in parsed.segments {
		if seg.kind == .Decl && seg.name != "main" {
			append(&decls, seg)
		}
	}
	ctx.decls = decls[:]
	return ctx
}

// build_fragment_source assembles one checkable source for a fragment block.
@(private)
build_fragment_source :: proc(
	block: Parsed_Block,
	page_setup: Parsed_Block,
	block_setup: Parsed_Block,
	ctx: ^Page_Context,
	allocator: runtime.Allocator,
) -> (source: string, has_stmts: bool) {
	b: strings.Builder
	strings.builder_init(&b, allocator)
	strings.write_string(&b, "package main\n\n")
	seen_imports: [dynamic]string
	seen_imports.allocator = allocator
	write_unique_imports(&b, &seen_imports, block.imports)
	write_unique_imports(&b, &seen_imports, block_setup.imports)
	write_unique_imports(&b, &seen_imports, page_setup.imports)
	if ctx != nil {
		write_unique_imports(&b, &seen_imports, ctx.imports)
	}
	strings.write_byte(&b, '\n')
	emitted: [dynamic]string
	emitted.allocator = allocator
	for seg in block.segments {
		if seg.kind == .Decl {
			if len(seg.name) > 0 {
				append(&emitted, seg.name)
			}
			strings.write_string(&b, join_lines(seg.lines, allocator))
			strings.write_string(&b, "\n\n")
		} else {
			has_stmts = true
		}
	}
	header := block_setup.header
	header_name := block_setup.header_name
	if len(header) == 0 {
		header = page_setup.header
		header_name = page_setup.header_name
	}
	if len(header_name) > 0 && !emitted_name_seen(emitted[:], header_name) {
		append(&emitted, header_name)
	}
	write_extra_decls(&b, &emitted, block_setup.segments, allocator)
	write_extra_decls(&b, &emitted, page_setup.segments, allocator)
	if ctx != nil {
		seeds: [dynamic]string
		seeds.allocator = allocator
		defer delete(seeds)
		for seg in block.segments {
			append(&seeds, join_lines(seg.lines, allocator))
		}
		for seg in block_setup.segments {
			append(&seeds, join_lines(seg.lines, allocator))
		}
		for seg in page_setup.segments {
			append(&seeds, join_lines(seg.lines, allocator))
		}
		if len(header) > 0 {
			append(&seeds, header)
		}
		ctx_decls := needed_context_decls(ctx.decls, seeds[:], allocator)
		write_extra_decls(&b, &emitted, ctx_decls, allocator)
	}
	if has_stmts {
		if len(header) == 0 {
			header = "docs_fragment :: proc() {"
			header_name = "docs_fragment"
		}
		strings.write_string(&b, header)
		strings.write_byte(&b, '\n')
		for seg in block.segments {
			if seg.kind == .Stmts {
				strings.write_string(&b, join_lines(seg.lines, allocator))
				strings.write_byte(&b, '\n')
			}
		}
		fallback := wrapper_fallback(header, block.segments, allocator)
		if len(fallback) > 0 {
			strings.write_string(&b, fallback)
		}
		strings.write_string(&b, "}\n\n")
	}
	if !emitted_name_seen(emitted[:], "main") {
		strings.write_string(&b, "main :: proc() {\n}\n")
	}
	return strings.to_string(b), has_stmts
}
