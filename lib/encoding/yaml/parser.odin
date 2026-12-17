// Parser core: cursor, flat tree growth, filtered-scalar storage, anchors,
// directives, and the stream/document loop. No token queue: every scan goes
// directly from source bytes into the final node tree.
package yaml

import "base:runtime"

Anchor_Entry :: struct {
	name: string,
	node: Node_Id,
}

ANCHOR_SMALL :: 64

Anchor_Set :: struct {
	small:    [ANCHOR_SMALL]Anchor_Entry,
	n:        int,
	overflow: [dynamic]Anchor_Entry,
	alloc:    runtime.Allocator,
}

@(private)
anchor_set_reset :: proc(a: ^Anchor_Set) {
	a.n = 0
	if a.overflow.allocator.procedure != nil {
		clear(&a.overflow)
	}
}

@(private)
anchor_set_destroy :: proc(a: ^Anchor_Set) {
	if a.overflow.allocator.procedure != nil {
		delete(a.overflow)
	}
	a.overflow = {}
}

@(private, require_results)
anchor_set_lookup :: proc(a: ^Anchor_Set, name: string) -> (Node_Id, bool) {
	for i := a.n - 1; i >= 0; i -= 1 {
		if a.small[i].name == name {
			return a.small[i].node, true
		}
	}
	for i := len(a.overflow) - 1; i >= 0; i -= 1 {
		if a.overflow[i].name == name {
			return a.overflow[i].node, true
		}
	}
	return NO_NODE, false
}

@(private, require_results)
anchor_set_put :: proc(a: ^Anchor_Set, name: string, node: Node_Id) -> bool {
	for i := a.n - 1; i >= 0; i -= 1 {
		if a.small[i].name == name {
			a.small[i].node = node
			return true
		}
	}
	for i := len(a.overflow) - 1; i >= 0; i -= 1 {
		if a.overflow[i].name == name {
			a.overflow[i].node = node
			return true
		}
	}
	if a.n < ANCHOR_SMALL {
		a.small[a.n] = Anchor_Entry{name = name, node = node}
		a.n += 1
		return true
	}
	if a.overflow.allocator.procedure == nil {
		arr, err := make([dynamic]Anchor_Entry, 0, 16, a.alloc)
		if err != nil {
			return false
		}
		a.overflow = arr
	}
	_, aerr := append(&a.overflow, Anchor_Entry{name = name, node = node})
	return aerr == nil
}

@(private)
Parser :: struct {
	src:           string,
	off:           int,
	line:          u32,
	line_start:    int,
	opts:          Parse_Opts,
	tree:          ^Tree,
	err:           Error,
	depth:         u32,
	doc_index:     int,
	anchors:       Anchor_Set,
	doc_tags_off:  u32,
	doc_tag_count: u32,
	filter_used:   int,
	content_seen:  bool,
	doc_has_alias: bool,
	doc_yaml_seen: bool,
}

@(private)
FILTER_CHUNK_MIN :: 4096

@(private, require_results)
p_char :: proc(p: ^Parser) -> u8 {
	return p.src[p.off] if p.off < len(p.src) else 0
}

@(private, require_results)
p_peek :: #force_inline proc(p: ^Parser, ahead: int) -> u8 {
	idx := p.off + ahead
	return p.src[idx] if idx >= 0 && idx < len(p.src) else 0
}

@(private, require_results)
p_eof :: #force_inline proc(p: ^Parser) -> bool {
	return p.off >= len(p.src)
}

@(private, require_results)
p_col :: #force_inline proc(p: ^Parser) -> u32 {
	return u32(p.off - p.line_start) + 1
}

@(private)
p_set_error :: proc(p: ^Parser, code: Error_Code, line, col: u32, offset: int, msg: string) {
	if p.err.code == .None {
		p.err = Error{code = code, line = line, col = col, offset = u32(offset), msg = msg}
	}
}

@(private)
p_fail :: proc(p: ^Parser, code: Error_Code, msg: string) {
	p_set_error(p, code, p.line, p_col(p), p.off, msg)
}

@(private)
p_fail_at :: proc(p: ^Parser, code: Error_Code, off: int, msg: string) {
	line := p.line
	col := u32(off - p.line_start) + 1
	if off < p.line_start || off > len(p.src) {
		col = p_col(p)
	}
	p_set_error(p, code, line, col, off, msg)
}

@(private)
p_consume_break :: #force_inline proc(p: ^Parser) {
	if p.off >= len(p.src) {
		return
	}
	c := p.src[p.off]
	if c == '\r' {
		p.off += 1
		if p.off < len(p.src) && p.src[p.off] == '\n' {
			p.off += 1
		}
	} else if c == '\n' {
		p.off += 1
	} else {
		return
	}
	p.line += 1
	p.line_start = p.off
}

@(private)
p_skip_inline_ws :: #force_inline proc(p: ^Parser) {
	for p.off < len(p.src) {
		c := p.src[p.off]
		if c != ' ' && c != '\t' {
			break
		}
		p.off += 1
	}
}

@(private, require_results)
p_skip_inline_ws_tab :: #force_inline proc(p: ^Parser) -> (saw_tab: bool) {
	for p.off < len(p.src) {
		c := p.src[p.off]
		if c == ' ' {
			p.off += 1
		} else if c == '\t' {
			saw_tab = true
			p.off += 1
		} else {
			break
		}
	}
	return saw_tab
}

@(private, require_results)
validate_char_step :: proc(src: string, idx: int) -> (next: int, code: Error_Code) {
	if idx >= len(src) {
		return idx, .None
	}
	c := src[idx]
	if c < 0x80 {
		if c == '\t' || c == '\n' || c == '\r' {
			return idx + 1, .None
		}
		if c < 0x20 || c == 0x7F {
			return idx, .Syntax
		}
		return idx + 1, .None
	}
	cp, n := utf8_decode(src[idx:])
	if n <= 0 || cp == CP_INVALID {
		return idx, .Syntax
	}
	if !is_printable(cp) {
		return idx, .Syntax
	}
	return idx + n, .None
}

@(private, require_results)
p_scan_char_validate :: proc(p: ^Parser, off: int) -> (next: int, ok: bool) {
	adv, code := validate_char_step(p.src, off)
	if code != .None {
		p_fail_at(p, code, off, "Invalid character")
		return off, false
	}
	return adv, true
}

// filter_reserve returns a writable buffer of max_len bytes in stable
// tree-owned chunked storage. Views into returned buffers stay valid until
// tree_destroy because chunks are never reallocated.
@(private, require_results)
filter_reserve :: proc(p: ^Parser, max_len: int) -> ([]u8, bool) {
	t := p.tree
	if max_len < 0 || p.filter_used > max(int) - max_len {
		p_fail(p, .Limit, "Scalar filter size overflow")
		return nil, false
	}
	if len(t.filter_chunks) > 0 {
		last := &t.filter_chunks[len(t.filter_chunks) - 1]
		if p.filter_used + max_len <= len(last^) {
			dst := last^[p.filter_used : p.filter_used + max_len]
			p.filter_used += max_len
			return dst, true
		}
	}
	cap_n := max(FILTER_CHUNK_MIN, max_len)
	chunk, cerr := make([]u8, cap_n, t.allocator)
	if cerr != nil {
		p_fail(p, .No_Mem, "Out of memory")
		return nil, false
	}
	if t.filter_chunks.allocator.procedure == nil {
		arr, ferr := make([dynamic][]u8, 0, 4, t.allocator)
		if ferr != nil {
			delete(chunk, t.allocator)
			p_fail(p, .No_Mem, "Out of memory")
			return nil, false
		}
		t.filter_chunks = arr
	}
	_, aerr := append(&t.filter_chunks, chunk)
	if aerr != nil {
		delete(chunk, t.allocator)
		p_fail(p, .No_Mem, "Out of memory")
		return nil, false
	}
	p.filter_used = max_len
	return chunk[:max_len], true
}

@(private, require_results)
tree_new_node :: proc(p: ^Parser, kind: Node_Kind, val_style: Scalar_Style, line, col: u32) -> Node_Id {
	t := p.tree
	n := Node{
		kind      = kind,
		doc_index = u16(p.doc_index),
		line      = line,
		col       = col,
	}
	node_set_val_style(&n, val_style)
	_, aerr := append(&t.nodes, n)
	if aerr != nil {
		p_fail(p, .No_Mem, "Out of memory")
		return NO_NODE
	}
	return Node_Id(len(t.nodes) - 1)
}

@(private)
attach_child :: proc(p: ^Parser, parent, child: Node_Id) {
	if parent == NO_NODE || child == NO_NODE {
		return
	}
	t := p.tree
	cn := &t.nodes[int(child)]
	cn.parent = parent
	pn := &t.nodes[int(parent)]
	if pn.last_child == NO_NODE {
		pn.first_child = child
	} else {
		t.nodes[int(pn.last_child)].next_sibling = child
	}
	pn.last_child = child
}

@(private, require_results)
check_size_limit :: proc(src_len: u64, max_size: u32) -> Error {
	if src_len > u64(max(u32)) {
		return Error{code = .Limit, msg = "Source exceeds maximum span length"}
	}
	if max_size > 0 && src_len > u64(max_size) {
		return Error{code = .Limit, msg = "Source exceeds max_size"}
	}
	return {}
}

@(private, require_results)
estimate_node_cap :: proc(src_len: int) -> int {
	if src_len >= 16 * 65536 {
		return 65536
	}
	est := src_len / 16 + 32
	if est < 64 {
		est = 64
	}
	return est
}

@(private)
init_parser :: proc(p: ^Parser, src: string, opts: Parse_Opts, t: ^Tree) {
	p^ = Parser{
		src           = src,
		off           = 0,
		line          = 1,
		line_start    = 0,
		opts          = opts,
		tree          = t,
		depth         = 0,
		doc_index     = -1,
		doc_tags_off  = 0,
		doc_tag_count = 0,
		filter_used   = 0,
	}
	p.anchors.alloc = t.allocator
}

@(private, require_results)
init_tree :: proc(src: string, opts: Parse_Opts, alloc: runtime.Allocator) -> (Tree, Error) {
	t := Tree{
		allocator       = alloc,
		max_alias_nodes = opts.max_alias_nodes,
		src             = src,
	}
	cap_n := estimate_node_cap(len(src))
	nodes, nerr := make([dynamic]Node, 0, cap_n, alloc)
	if nerr != nil {
		return Tree{}, Error{code = .No_Mem, msg = "Out of memory"}
	}
	t.nodes = nodes
	_, aerr := append(&t.nodes, Node{})
	if aerr != nil {
		delete(t.nodes)
		return Tree{}, Error{code = .No_Mem, msg = "Out of memory"}
	}
	docs, derr := make([dynamic]Doc_Info, 0, 4, alloc)
	if derr != nil {
		delete(t.nodes)
		return Tree{}, Error{code = .No_Mem, msg = "Out of memory"}
	}
	t.docs = docs
	return t, {}
}

@(private)
start_doc :: proc(p: ^Parser, explicit_start: bool) -> (int, bool) {
	t := p.tree
	if len(t.docs) >= 65535 {
		p_fail(p, .Limit, "Too many documents")
		return -1, false
	}
	di := Doc_Info{
		root          = NO_NODE,
		tags_off      = p.doc_tags_off,
		tag_count     = p.doc_tag_count,
		version_major = 1,
		version_minor = 2,
	}
	if explicit_start {
		di.flags += {.Explicit_Start}
	}
	if p.doc_yaml_seen {
		di.flags += {.Has_Yaml_Directive}
	}
	if p.doc_tag_count > 0 || p.doc_yaml_seen {
		di.flags += {.Has_Directive}
	}
	_, aerr := append(&t.docs, di)
	if aerr != nil {
		p_fail(p, .No_Mem, "Out of memory")
		return -1, false
	}
	p.doc_index = len(t.docs) - 1
	p.doc_has_alias = false
	anchor_set_reset(&p.anchors)
	return p.doc_index, true
}

@(private)
finish_doc_root :: proc(p: ^Parser, root: Node_Id) {
	if p.doc_index >= 0 && p.doc_index < len(p.tree.docs) {
		p.tree.docs[p.doc_index].root = root
	}
}

@(private, require_results)
parse_stream_prolog :: proc(p: ^Parser) -> (explicit_start, has_content, at_eof, ok: bool) {
	for {
		ind, _, nok := next_top_content(p)
		if !nok {
			return false, false, false, false
		}
		if p.off >= len(p.src) {
			break
		}
		if ind == 0 && p.src[p.off] == '%' {
			if !parse_directive_line(p) {
				return false, false, false, false
			}
			continue
		}
		if ind == 0 && is_doc_end_at(p.src, p.off) {
			if p.doc_tag_count > 0 || p.doc_yaml_seen {
				p_fail(p, .Syntax, "Directive without document")
				return false, false, false, false
			}
			p.off += 3
			if !check_line_tail(p) {
				p_fail(p, .Syntax, "Invalid content after '...'")
				return false, false, false, false
			}
			if p.off < len(p.src) {
				p_consume_break(p)
			}
			p.content_seen = false
			p.doc_yaml_seen = false
			continue
		}
		if ind == 0 && is_doc_start_at(p.src, p.off) {
			explicit_start = true
			has_content = true
			break
		}
		has_content = true
		break
	}
	if p.off >= len(p.src) {
		if p.doc_tag_count > 0 || p.doc_yaml_seen {
			p_fail(p, .Syntax, "Directive without document")
			return false, false, false, false
		}
		return false, false, true, true
	}
	if (p.doc_tag_count > 0 || p.doc_yaml_seen) && !explicit_start {
		p_fail(p, .Syntax, "Expected document start after directive")
		return false, false, false, false
	}
	return explicit_start, has_content, false, true
}

@(private, require_results)
parse_explicit_root_start :: proc(p: ^Parser) -> (root_indent: int, root_inline_line: u32, skip_doc: bool, ok: bool) {
	p.content_seen = true
	marker_line := p.line
	p.off += 3
	p_skip_inline_ws(p)
	if p.off < len(p.src) && p.src[p.off] == '#' {
		if !scan_comment(p) {
			return 0, 0, false, false
		}
	}
	if p.off >= len(p.src) || is_break(p.src[p.off]) {
		if p.off < len(p.src) {
			p_consume_break(p)
		}
		ind2, _, ok2 := next_top_content(p)
		if !ok2 {
			return 0, 0, false, false
		}
		if p.off >= len(p.src) {
			root := tree_new_node(p, .Null, .Plain, p.line, p_col(p))
			if root == NO_NODE {
				return 0, 0, false, false
			}
			finish_doc_root(p, root)
			return 0, 0, true, true
		}
		root_indent = p.off - p.line_start
		if ind2 == 0 && (is_doc_start_at(p.src, p.off) || is_doc_end_at(p.src, p.off) || p.src[p.off] == '%') {
			root := tree_new_node(p, .Null, .Plain, p.line, p_col(p))
			if root == NO_NODE {
				return 0, 0, false, false
			}
			finish_doc_root(p, root)
			if is_doc_end_at(p.src, p.off) {
				p.off += 3
				if !check_line_tail(p) {
					p_fail(p, .Syntax, "Invalid content after '...'")
					return 0, 0, false, false
				}
				if p.doc_index >= 0 {
					p.tree.docs[p.doc_index].flags += {.Explicit_End}
				}
				if p.off < len(p.src) {
					p_consume_break(p)
				}
				p.content_seen = false
			}
			return 0, 0, true, true
		}
		return root_indent, 0, false, true
	}
	return p.off - p.line_start, marker_line, false, true
}

@(private, require_results)
finish_doc_boundary :: proc(p: ^Parser) -> bool {
	for {
		ind2, _, ok2 := next_top_content(p)
		if !ok2 {
			return false
		}
		if p.off >= len(p.src) {
			return true
		}
		if ind2 == 0 && is_doc_end_at(p.src, p.off) {
			p.off += 3
			if !check_line_tail(p) {
				p_fail(p, .Syntax, "Invalid content after '...'")
				return false
			}
			if p.doc_index >= 0 {
				p.tree.docs[p.doc_index].flags += {.Explicit_End}
			}
			if p.off < len(p.src) {
				p_consume_break(p)
			}
			p.content_seen = false
			return true
		}
		if ind2 == 0 && (is_doc_start_at(p.src, p.off) || p.src[p.off] == '%') {
			return true
		}
		p_fail(p, .Syntax, "Unexpected content after document root")
		return false
	}
}

@(private, require_results)
parse_tree_internal :: proc(p: ^Parser) -> bool {
	for {
		p.doc_tags_off = u32(len(p.tree.tags))
		p.doc_tag_count = 0
		p.doc_yaml_seen = false
		explicit_start, has_content, at_eof, pok := parse_stream_prolog(p)
		if !pok {
			return false
		}
		if at_eof {
			break
		}
		if !has_content {
			break
		}
		if _, dok := start_doc(p, explicit_start); !dok {
			return false
		}
		root_indent := 0
		root_inline_line: u32 = 0
		if explicit_start {
			skip_doc: bool
			sok: bool
			root_indent, root_inline_line, skip_doc, sok = parse_explicit_root_start(p)
			if !sok {
				return false
			}
			if skip_doc {
				continue
			}
		} else {
			root_indent = p.off - p.line_start
		}
		ctx := Node_Ctx{
			flow          = false,
			parent_indent = -1,
			line_indent   = root_indent,
			indentless_ok = false,
			root          = true,
			inline_line   = root_inline_line,
		}
		root, consumes, rok := parse_block_into(p, ctx, NO_NODE)
		if !rok {
			return false
		}
		finish_doc_root(p, root)
		p.content_seen = true
		if p.doc_has_alias && p.opts.max_alias_nodes > 0 {
			if !check_doc_alias_budget(p.tree, p.doc_index, p.opts.max_alias_nodes) {
				if p.err.code == .None {
					p_fail(p, .Limit, "Alias expansion node limit exceeded")
				}
				return false
			}
		}
		if !consumes {
			if !check_line_tail(p) {
				p_fail(p, .Syntax, "Unexpected content after document root")
				return false
			}
			if p.off < len(p.src) {
				p_consume_break(p)
			}
		}
		if !finish_doc_boundary(p) {
			return false
		}
	}
	return true
}

// parse parses a whole YAML 1.2 stream into a flat Tree.
@(require_results)
parse :: proc(src: string, opts := OPTS_DEFAULT, allocator := context.allocator) -> (Tree, Error) {
	if serr := check_size_limit(u64(len(src)), opts.max_size); serr.code != .None {
		return {}, serr
	}
	t, terr := init_tree(src, opts, allocator)
	if terr.code != .None {
		return {}, terr
	}
	p: Parser
	init_parser(&p, src, opts, &t)
	defer anchor_set_destroy(&p.anchors)
	ok := parse_tree_internal(&p)
	if !ok {
		tree_destroy(&t)
		err := p.err
		if err.code == .None {
			err.code = .Syntax
			err.msg = "Syntax error"
		}
		return {}, err
	}
	return t, {}
}
