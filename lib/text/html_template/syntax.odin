// Template parser: turns source text into a small AST with source positions.
package html_template

import "base:runtime"

Node_Kind :: enum u8 {
	Text,
	Value,
	If,
	Each,
	Include,
	Block,
}

If_Branch :: struct {
	cond: string,
	pos:  int,
	body: []Node,
}

Node :: struct {
	kind:       Node_Kind,
	tmpl:       u32,
	pos:        int,
	text:       string,
	json:       bool,
	branches:   []If_Branch,
	else_body:  []Node,
	else_pos:   int,
	each_expr:  string,
	item_name:  string,
	index_name: string,
	body:       []Node,
}

Parsed_Template :: struct {
	nodes:        []Node,
	has_extends:  bool,
	extends_name: string,
	extends_pos:  int,
}

Term_Kind :: enum u8 {
	Eof,
	Else,
	Else_If,
	End_If,
	End_Each,
	End_Block,
}

Terminator :: struct {
	kind: Term_Kind,
	cond: string,
	pos:  int,
}

Parser :: struct {
	src:          string,
	tmpl_name:    string,
	tmpl_idx:     u32,
	alloc:        runtime.Allocator,
	pos:          int,
	depth:        int,
	has_extends:  bool,
	extends_name: string,
	extends_pos:  int,
	err:          Error,
	failed:       bool,
}

// parse_value_or_include parses a plain value or include tag.
@(private)
parse_value_or_include :: proc(p: ^Parser, inner: string, tag_pos: int, list: ^[dynamic]Node) -> bool {
	if inner[0] == '>' {
		name := trim_ascii(inner[1:])
		if len(name) == 0 {
			fail(p, .Syntax, tag_pos, "include expects a name")
			return false
		}
		n := Node{kind = .Include, tmpl = p.tmpl_idx, pos = tag_pos, text = name}
		return append_node(p, list, n)
	}
	json := false
	path_text := inner
	if len(inner) >= 4 && inner[:4] == "json" {
		if len(inner) == 4 {
			fail(p, .Syntax, tag_pos, "json expects a path")
			return false
		}
		if is_space(inner[4]) {
			json = true
			path_text = trim_ascii(inner[4:])
		}
	}
	if !is_valid_path(path_text) {
		fail(p, .Syntax, tag_pos, "invalid path")
		return false
	}
	n := Node{kind = .Value, tmpl = p.tmpl_idx, pos = tag_pos, text = path_text, json = json}
	return append_node(p, list, n)
}

// parse_sequence parses nodes until a closing directive or the source ends.
@(private)
parse_sequence :: proc(p: ^Parser, nested: bool) -> (nodes: []Node, term: Terminator) {
	list: [dynamic]Node
	list.allocator = p.alloc
	for !p.failed {
		if p.pos >= len(p.src) {
			return list[:], Terminator{kind = .Eof, pos = len(p.src)}
		}
		open := find_substr(p.src, "{{", p.pos)
		if open < 0 {
			if p.pos < len(p.src) {
				n := Node{kind = .Text, tmpl = p.tmpl_idx, pos = p.pos, text = p.src[p.pos:]}
				p.pos = len(p.src)
				if !append_node(p, &list, n) {
					return nil, Terminator{kind = .Eof, pos = len(p.src)}
				}
			}
			return list[:], Terminator{kind = .Eof, pos = len(p.src)}
		}
		if open > p.pos {
			n := Node{kind = .Text, tmpl = p.tmpl_idx, pos = p.pos, text = p.src[p.pos:open]}
			p.pos = open
			if !append_node(p, &list, n) {
				return nil, Terminator{kind = .Eof, pos = len(p.src)}
			}
		}
		tag_pos := open
		close := find_substr(p.src, "}}", open + 2)
		if close < 0 {
			fail(p, .Syntax, tag_pos, "unclosed template tag")
			return nil, Terminator{kind = .Eof, pos = len(p.src)}
		}
		p.pos = close + 2
		inner := trim_ascii(p.src[open + 2:close])
		if len(inner) == 0 {
			fail(p, .Syntax, tag_pos, "empty template tag")
			return nil, Terminator{kind = .Eof, pos = len(p.src)}
		}
		if inner[0] == '!' {
			continue
		}
		if inner[0] == '/' || (len(inner) >= 4 && inner[:4] == "else") {
			if ditem, matched := directive_terminator(p, inner, tag_pos); matched {
				return list[:], ditem
			}
			if !p.failed {
				fail(p, .Syntax, tag_pos, "unknown directive")
			}
			return nil, Terminator{kind = .Eof, pos = len(p.src)}
		}
		if inner[0] == '#' {
			if ditem, matched := directive_terminator(p, inner, tag_pos); matched {
				return list[:], ditem
			}
			if p.failed {
				return nil, Terminator{kind = .Eof, pos = len(p.src)}
			}
			if n, handled := parse_directive(p, inner, tag_pos, nested); handled {
				if p.failed {
					return nil, Terminator{kind = .Eof, pos = len(p.src)}
				}
				if n.kind != .Text || len(n.text) > 0 || n.pos != 0 {
					if !append_node(p, &list, n) {
						return nil, Terminator{kind = .Eof, pos = len(p.src)}
					}
				}
				continue
			}
			if p.failed {
				return nil, Terminator{kind = .Eof, pos = len(p.src)}
			}
			continue
		}
		if !parse_value_or_include(p, inner, tag_pos, &list) {
			return nil, Terminator{kind = .Eof, pos = len(p.src)}
		}
	}
	return nil, Terminator{kind = .Eof, pos = len(p.src)}
}

@(private)
directive_terminator :: proc(p: ^Parser, inner: string, tag_pos: int) -> (Terminator, bool) {
	if inner == "else" || inner == "#else" {
		return Terminator{kind = .Else, pos = tag_pos}, true
	}
	else_prefix := len(inner) >= 4 && inner[:4] == "else"
	hash_else := len(inner) >= 5 && inner[:5] == "#else"
	if else_prefix || hash_else {
		skip := 4 if else_prefix else 5
		rest := trim_ascii(inner[skip:])
		if len(rest) < 2 || rest[:2] != "if" || (len(rest) > 2 && !is_space(rest[2])) {
			fail(p, .Syntax, tag_pos, "expected else if")
			return {}, true
		}
		cond := trim_ascii(rest[2:])
		if !is_valid_condition(cond) {
			fail(p, .Syntax, tag_pos, "invalid condition")
			return {}, true
		}
		return Terminator{kind = .Else_If, cond = cond, pos = tag_pos}, true
	}
	if inner == "/if" || inner == "#/if" {
		return Terminator{kind = .End_If, pos = tag_pos}, true
	}
	if inner == "/each" || inner == "#/each" {
		return Terminator{kind = .End_Each, pos = tag_pos}, true
	}
	if inner == "/block" || inner == "#/block" {
		return Terminator{kind = .End_Block, pos = tag_pos}, true
	}
	if inner == "/raw" || inner == "#/raw" {
		fail(p, .Syntax, tag_pos, "unexpected raw end")
		return {}, true
	}
	return {}, false
}

// parse_directive parses a non-terminating # directive and returns its node.
// Raw returns an empty node; callers skip zero nodes.
@(private)
parse_directive :: proc(p: ^Parser, inner: string, tag_pos: int, nested: bool) -> (Node, bool) {
	if len(inner) >= 3 && inner[:3] == "#if" && (len(inner) == 3 || is_space(inner[3])) {
		cond := trim_ascii(inner[3:])
		if !is_valid_condition(cond) {
			fail(p, .Syntax, tag_pos, "invalid condition")
			return {}, false
		}
		n, ok := parse_if(p, cond, tag_pos)
		return n, ok
	}
	if len(inner) >= 5 && inner[:5] == "#each" && (len(inner) == 5 || is_space(inner[5])) {
		expr, item, index, ok := parse_each_header(inner[5:], tag_pos, p)
		if !ok {
			return {}, false
		}
		return parse_each(p, expr, item, index, tag_pos)
	}
	if len(inner) >= 6 && inner[:6] == "#block" && (len(inner) == 6 || is_space(inner[6])) {
		name := trim_ascii(inner[6:])
		if !is_valid_name(name) {
			fail(p, .Syntax, tag_pos, "invalid block name")
			return {}, false
		}
		return parse_block(p, name, tag_pos)
	}
	if len(inner) >= 8 && inner[:8] == "#extends" && (len(inner) == 8 || is_space(inner[8])) {
		if nested {
			fail(p, .Invalid_Extends, tag_pos, "extends must be at page root")
			return {}, false
		}
		name := trim_ascii(inner[8:])
		if len(name) == 0 {
			fail(p, .Syntax, tag_pos, "extends expects a layout name")
			return {}, false
		}
		if p.has_extends {
			fail(p, .Invalid_Extends, tag_pos, "multiple extends")
			return {}, false
		}
		p.has_extends = true
		p.extends_name = name
		p.extends_pos = tag_pos
		return {}, true
	}
	if inner == "#raw" {
		close := find_substr(p.src, "{{/raw}}", p.pos)
		if close < 0 {
			fail(p, .Syntax, tag_pos, "unclosed raw block")
			return {}, false
		}
		content := p.src[p.pos:close]
		p.pos = close + len("{{/raw}}")
		if len(content) > 0 {
			return Node{kind = .Text, tmpl = p.tmpl_idx, pos = tag_pos, text = content}, true
		}
		return {}, true
	}
	fail(p, .Syntax, tag_pos, "unknown directive")
	return {}, false
}

@(private)
parse_if :: proc(p: ^Parser, cond: string, tag_pos: int) -> (Node, bool) {
	branches: [dynamic]If_Branch
	branches.allocator = p.alloc
	branch_cond := cond
	branch_pos := tag_pos
	else_body: []Node
	else_pos := 0
	for {
		if p.depth + 1 > MAX_NESTING {
			fail(p, .Depth_Limit, branch_pos, "template nesting is too deep")
			return {}, false
		}
		p.depth += 1
		body, term := parse_sequence(p, true)
		p.depth -= 1
		if p.failed {
			return {}, false
		}
		if term.kind != .Else && term.kind != .Else_If && term.kind != .End_If {
			fail(p, .Syntax, branch_pos, "unclosed if")
			return {}, false
		}
		if !append_branch(p, &branches, If_Branch{cond = branch_cond, pos = branch_pos, body = body}) {
			return {}, false
		}
		if term.kind == .Else_If {
			branch_cond = term.cond
			branch_pos = term.pos
			continue
		}
		if term.kind == .Else {
			if p.depth + 1 > MAX_NESTING {
				fail(p, .Depth_Limit, term.pos, "template nesting is too deep")
				return {}, false
			}
			p.depth += 1
			eb, eterm := parse_sequence(p, true)
			p.depth -= 1
			if p.failed {
				return {}, false
			}
			if eterm.kind != .End_If {
				fail(p, .Syntax, term.pos, "unclosed if else")
				return {}, false
			}
			else_body = eb
			else_pos = term.pos
		}
		break
	}
	return Node{
		kind = .If,
		tmpl = p.tmpl_idx,
		pos = tag_pos,
		branches = branches[:],
		else_body = else_body,
		else_pos = else_pos,
	}, true
}

@(private)
parse_each :: proc(p: ^Parser, expr, item, index: string, tag_pos: int) -> (Node, bool) {
	if p.depth + 1 > MAX_NESTING {
		fail(p, .Depth_Limit, tag_pos, "template nesting is too deep")
		return {}, false
	}
	p.depth += 1
	body, term := parse_sequence(p, true)
	p.depth -= 1
	if p.failed {
		return {}, false
	}
	if term.kind != .Else && term.kind != .End_Each {
		fail(p, .Syntax, tag_pos, "unclosed each")
		return {}, false
	}
	else_body: []Node
	else_pos := 0
	if term.kind == .Else {
		if p.depth + 1 > MAX_NESTING {
			fail(p, .Depth_Limit, term.pos, "template nesting is too deep")
			return {}, false
		}
		p.depth += 1
		eb, eterm := parse_sequence(p, true)
		p.depth -= 1
		if p.failed {
			return {}, false
		}
		if eterm.kind != .End_Each {
			fail(p, .Syntax, term.pos, "unclosed each else")
			return {}, false
		}
		else_body = eb
		else_pos = term.pos
	}
	return Node{
		kind = .Each,
		tmpl = p.tmpl_idx,
		pos = tag_pos,
		each_expr = expr,
		item_name = item,
		index_name = index,
		body = body,
		else_body = else_body,
		else_pos = else_pos,
	}, true
}

@(private)
parse_block :: proc(p: ^Parser, name: string, tag_pos: int) -> (Node, bool) {
	if p.depth + 1 > MAX_NESTING {
		fail(p, .Depth_Limit, tag_pos, "template nesting is too deep")
		return {}, false
	}
	p.depth += 1
	body, term := parse_sequence(p, true)
	p.depth -= 1
	if p.failed {
		return {}, false
	}
	if term.kind != .End_Block {
		fail(p, .Syntax, tag_pos, "unclosed block")
		return {}, false
	}
	return Node{kind = .Block, tmpl = p.tmpl_idx, pos = tag_pos, text = name, body = body}, true
}

// parse_template parses one template source into an AST using alloc.
parse_template :: proc(
	src: string,
	name: string,
	tmpl_idx: u32,
	alloc: runtime.Allocator,
) -> (parsed: Parsed_Template, err: Error, ok: bool) {
	p := Parser{
		src = src,
		tmpl_name = name,
		tmpl_idx = tmpl_idx,
		alloc = alloc,
	}
	nodes, term := parse_sequence(&p, false)
	if p.failed {
		return {}, p.err, false
	}
	if term.kind != .Eof {
		fail(&p, .Syntax, term.pos, "unexpected closing directive")
		return {}, p.err, false
	}
	if p.has_extends {
		for n in nodes {
			if n.pos < p.extends_pos && (n.kind != .Text || len(trim_ascii(n.text)) != 0) {
				return {}, error_at(name, src, p.extends_pos, .Invalid_Extends, "extends must be the first thing in a page"), false
			}
		}
	}
	return Parsed_Template{
		nodes = nodes,
		has_extends = p.has_extends,
		extends_name = p.extends_name,
		extends_pos = p.extends_pos,
	}, {}, true
}
