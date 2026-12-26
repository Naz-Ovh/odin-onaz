// Single-pass flat-DOM JSON parser: WASM-safe pure Odin, RFC 8259 + optional extensions.
package njson

import "base:intrinsics"
import "base:runtime"

@(private)
TRUE_WORD :: u32('t') | (u32('r') << 8) | (u32('u') << 16) | (u32('e') << 24)

@(private)
ALSE_WORD :: u32('a') | (u32('l') << 8) | (u32('s') << 16) | (u32('e') << 24)

@(private)
NULL_WORD :: u32('n') | (u32('u') << 8) | (u32('l') << 16) | (u32('l') << 24)

@(private)
PENDING_ESC_FLAG :: u8(0x80)

@(private)
Container_Frame :: struct {
	node_id:   Node_Id,
	count:     u32,
	is_object: bool,
}

@(private)
Parse_State :: enum u8 {
	Value,
	Array_First,
	Array_After,
	Object_Key,
	Object_Colon,
	Object_After,
}

@(private)
Parse_Context :: struct {
	doc: ^Document,
	src: []u8,
}

@(private)
Parse_Run :: struct {
	ctx:    ^Parse_Context,
	frames: []Container_Frame,
	opts:   Parse_Opts,
	state:  Parse_State,
	pos:    int,
	depth:  u32,
	done:   bool,
}

// read_u32_le loads four LE bytes at src[pos]. Bounds: caller ensures pos+4 <= len(src); unaligned/immutable.
@(private, require_results)
read_u32_le :: #force_inline proc "contextless" (src: []u8, pos: int) -> u32 #no_bounds_check {
	return u32(intrinsics.unaligned_load((^u32le)(&src[pos])))
}

// fast_skip_ws returns pos if non-whitespace, else falls back to skip_ws_full. Bounds: 0 <= pos <= len(src).
@(private, require_results)
fast_skip_ws :: #force_inline proc "contextless" (src: []u8, pos: int) -> int #no_bounds_check {
	if pos < len(src) && src[pos] > ' ' {
		return pos
	}
	return skip_ws_full(src, pos)
}

@(private, require_results)
skip_input :: #force_inline proc "contextless" ($EXTS: bool, src: []u8, pos: int, allow_comments: bool) -> (int, bool) {
	when EXTS {
		return skip_ws_comments(src, pos, allow_comments)
	} else {
		return fast_skip_ws(src, pos), true
	}
}

@(private, require_results)
parse_string_node :: proc(ctx: ^Parse_Context, quote_pos: int) -> (node: Node, next_pos: int, code: Error_Code, err_pos: int) {
	src := ctx.src
	r := scan_string_fast(src, quote_pos)
	if r.err_code != .None { return Node{}, r.next_pos, r.err_code, r.err_pos }
	if !r.has_escape {
		length := r.end - r.start
		if u64(length) > u64(max(u32)) { return Node{}, r.next_pos, .Limit, quote_pos }
		return Node{tag = node_make_tag(.String, 0, u32(length)), payload = u64(r.start)}, r.next_pos, .None, 0
	}
	if ctx.doc.unescaped.allocator.procedure == nil { ctx.doc.unescaped.allocator = ctx.doc.allocator }
	out_start, out_end, next_after, ec, ep := decode_escaped_string(src, quote_pos, &ctx.doc.unescaped)
	if ec != .None { return Node{}, next_after, ec, ep }
	length := out_end - out_start
	if u64(length) > u64(max(u32)) { return Node{}, next_after, .Limit, quote_pos }
	return Node{tag = node_make_tag(.String, NODE_FLAG_ESCAPED, u32(length)), payload = u64(out_start)}, next_after, .None, 0
}
// parse_scalar_node parses one non-container JSON value at src[pos].
@(private, require_results)
parse_scalar_node :: proc(ctx: ^Parse_Context, pos: int) -> (node: Node, next_pos: int, code: Error_Code, err_pos: int) {
	src := ctx.src
	n := len(src)
	c := src[pos]
	if c == '"' { return parse_string_node(ctx, pos) }
	if c == '-' || is_digit(c) {
		pn := parse_number(src, pos)
		if pn.err_code != .None { return Node{}, pos, pn.err_code, pos }
		switch pn.kind {
		case .Int:   return Node{tag = node_make_tag(.Int), payload = u64(pn.i_val)}, pn.next_pos, .None, 0
		case .Uint:  return Node{tag = node_make_tag(.Uint), payload = pn.u_val}, pn.next_pos, .None, 0
		case .Float: return Node{tag = node_make_tag(.Float), payload = transmute(u64)pn.f_val}, pn.next_pos, .None, 0
		case .Null, .Bool, .String, .Array, .Object: return Node{}, pos, .Number, pos
		}
	}
	if c == 't' {
		if pos + 4 > n { return Node{}, n, .Eof, n }
		if read_u32_le(src, pos) != TRUE_WORD { return Node{}, pos, .Syntax, pos }
		return Node{tag = node_make_tag(.Bool), payload = 1}, pos + 4, .None, 0
	}
	if c == 'f' {
		if pos + 5 > n { return Node{}, n, .Eof, n }
		if read_u32_le(src, pos + 1) != ALSE_WORD { return Node{}, pos, .Syntax, pos }
		return Node{tag = node_make_tag(.Bool), payload = 0}, pos + 5, .None, 0
	}
	if c == 'n' {
		if pos + 4 > n { return Node{}, n, .Eof, n }
		if read_u32_le(src, pos) != NULL_WORD { return Node{}, pos, .Syntax, pos }
		return Node{tag = node_make_tag(.Null), payload = 0}, pos + 4, .None, 0
	}
	return Node{}, pos, .Syntax, pos
}
@(private, require_results)
pop_container :: proc(run: ^Parse_Run, src: []u8, at: int) -> Error {
	if run.depth == 0 { return make_error(src, at, .Syntax, "unexpected closing bracket") }
	d := run.depth - 1
	frame := run.frames[d]
	kind := Kind.Object if frame.is_object else Kind.Array
	nodes := &run.ctx.doc.nodes
	nodes[int(frame.node_id)] = Node{tag = node_make_tag(kind, 0, frame.count), payload = u64(Node_Id(len(nodes^)))}
	run.depth = d
	if d == 0 {
		run.done = true
		return Error{}
	}
	run.state = .Object_After if run.frames[d - 1].is_object else .Array_After
	return Error{}
}
// step_value handles an expected JSON value (root, array element, or object value).
@(private, require_results)
step_value :: proc(run: ^Parse_Run, c: u8) -> Error {
	src := run.ctx.src
	i := run.pos
	if c == '{' || c == '[' {
		if run.depth >= run.opts.max_depth || int(run.depth) >= len(run.frames) {
			return make_error(src, i, .Depth, "maximum nesting depth exceeded")
		}
		kind := Kind.Object if c == '{' else Kind.Array
		id := Node_Id(len(run.ctx.doc.nodes))
		if _, aerr := append(&run.ctx.doc.nodes, Node{tag = node_make_tag(kind)}); aerr != nil {
			return make_error(src, i, .No_Mem, "out of memory")
		}
		if run.depth > 0 && !run.frames[run.depth - 1].is_object { run.frames[run.depth - 1].count += 1 }
		run.frames[run.depth] = Container_Frame{node_id = id, count = 0, is_object = c == '{'}
		run.depth += 1
		run.pos = i + 1
		run.state = .Object_Key if c == '{' else .Array_First
		return Error{}
	}
	node, next_i, ec, ep := parse_scalar_node(run.ctx, i)
	if ec != .None {
		if ec == .No_Mem { return make_error(src, ep, ec, "out of memory") }
		return make_error(src, ep, ec, "invalid value")
	}
	if _, aerr := append(&run.ctx.doc.nodes, node); aerr != nil { return make_error(src, i, .No_Mem, "out of memory") }
	run.pos = next_i
	if run.depth == 0 {
		run.done = true
		return Error{}
	}
	top := &run.frames[run.depth - 1]
	if !top.is_object { top.count += 1 }
	run.state = .Object_After if top.is_object else .Array_After
	return Error{}
}
// step_array_first handles the first array position or a post-comma position.
@(private, require_results)
step_array_first :: proc($EXTS: bool, run: ^Parse_Run, c: u8) -> Error {
	if c != ']' { run.state = .Value; return Error{} }
	i := run.pos
	if run.frames[run.depth - 1].count != 0 && !(EXTS && run.opts.allow_trailing_comma) {
		return make_error(run.ctx.src, i, .Syntax, "trailing comma")
	}
	run.pos = i + 1
	return pop_container(run, run.ctx.src, i)
}
// step_array_after handles ',' or ']' after an array element.
@(private, require_results)
step_array_after :: proc($EXTS: bool, run: ^Parse_Run, c: u8) -> Error {
	src := run.ctx.src
	i := run.pos
	if c == ',' {
		run.pos = i + 1
		when EXTS { run.state = .Array_First } else { run.state = .Value }
		return Error{}
	}
	if c != ']' { return make_error(src, i, .Syntax, "expected ',' or ']'") }
	run.pos = i + 1
	return pop_container(run, src, i)
}
// step_object_key handles a quoted key or the closing brace of an object.
@(private, require_results)
step_object_key :: proc($EXTS: bool, run: ^Parse_Run, c: u8) -> Error {
	src := run.ctx.src
	i := run.pos
	if c == '"' {
		node, next_i, ec, ep := parse_string_node(run.ctx, i)
		if ec != .None {
			if ec == .No_Mem { return make_error(src, ep, ec, "out of memory") }
			return make_error(src, ep, ec, "invalid object key")
		}
		if _, aerr := append(&run.ctx.doc.nodes, node); aerr != nil { return make_error(src, i, .No_Mem, "out of memory") }
		run.frames[run.depth - 1].count += 1
		run.pos = next_i
		run.state = .Object_Colon
		return Error{}
	}
	if c == '}' {
		if run.frames[run.depth - 1].count != 0 && !(EXTS && run.opts.allow_trailing_comma) {
			return make_error(src, i, .Syntax, "trailing comma")
		}
		run.pos = i + 1
		return pop_container(run, src, i)
	}
	return make_error(src, i, .Syntax, "expected object key")
}
// step_object_colon handles the ':' between an object key and its value.
@(private, require_results)
step_object_colon :: proc(run: ^Parse_Run, c: u8) -> Error {
	if c != ':' { return make_error(run.ctx.src, run.pos, .Syntax, "expected ':' after object key") }
	run.pos += 1
	run.state = .Value
	return Error{}
}
// step_object_after handles ',' or '}' after an object value.
@(private, require_results)
step_object_after :: proc(run: ^Parse_Run, c: u8) -> Error {
	src := run.ctx.src
	i := run.pos
	if c == ',' {
		run.pos = i + 1
		run.state = .Object_Key
		return Error{}
	}
	if c != '}' { return make_error(src, i, .Syntax, "expected ',' or '}'") }
	run.pos = i + 1
	return pop_container(run, src, i)
}
// parse_body drives the iterative state machine until the root value ends.
@(private, require_results)
parse_body :: proc($EXTS: bool, run: ^Parse_Run) -> Error {
	when !EXTS {
		return parse_body_fast(run)
	} else {
		src := run.ctx.src
		n := len(src)
		for {
			ni, ok := skip_input(EXTS, src, run.pos, run.opts.allow_comments)
			if !ok { return make_error(src, run.pos, .Syntax, "unterminated comment") }
			run.pos = ni
			if ni >= n { return make_error(src, n, .Eof, "unexpected end of input") }
			c := src[ni]
			berr: Error
			switch run.state {
			case .Value:         berr = step_value(run, c)
			case .Array_First:   berr = step_array_first(EXTS, run, c)
			case .Array_After:   berr = step_array_after(EXTS, run, c)
			case .Object_Key:    berr = step_object_key(EXTS, run, c)
			case .Object_Colon:  berr = step_object_colon(run, c)
			case .Object_After:  berr = step_object_after(run, c)
			}
			if berr.code != .None { return berr }
			if run.done { return finish_root(EXTS, src, run.pos, run.opts) }
		}
	}
}
// finish_root skips trailing whitespace/comments and rejects trailing content.
@(private, require_results)
finish_root :: proc($EXTS: bool, src: []u8, pos: int, opts: Parse_Opts) -> Error {
	ni, ok := skip_input(EXTS, src, pos, opts.allow_comments)
	if !ok { return make_error(src, pos, .Syntax, "unterminated comment") }
	if ni < len(src) { return make_error(src, ni, .Trailing, "unexpected trailing content") }
	return Error{}
}
// fail_doc frees partial parser allocations and returns an empty document.
@(private, require_results)
fail_doc :: proc(doc: ^Document, err: Error) -> (Document, Error) {
	if doc.unescaped.allocator.procedure != nil { delete(doc.unescaped) }
	delete(doc.nodes)
	doc^ = {}
	return Document{}, err
}
// parse_impl validates options, reserves the flat tape once, and parses bytes.
@(private, require_results)
parse_impl :: proc($EXTS: bool, bytes: []u8, src: string, opts_in: Parse_Opts, allocator: runtime.Allocator) -> (Document, Error) {
	opts := opts_in
	if opts.max_depth == 0 { opts.max_depth = DEFAULT_MAX_DEPTH }
	n := len(bytes)
	if u64(n) > u64(max(u32)) { return Document{}, make_error(bytes, 0, .Limit, "input exceeds maximum supported size") }
	if opts.max_size > 0 && u64(n) > u64(opts.max_size) { return Document{}, make_error(bytes, 0, .Limit, "input exceeds max_size") }
	alloc := allocator
	if alloc.procedure == nil { alloc = context.allocator }
	when !EXTS {
		if n <= SMALL_PARSE_LIMIT {
			if doc, err, handled := parse_small_fast_impl(bytes, src, opts, alloc); handled {
				return doc, err
			}
		}
	}
	init_cap := 64
	if n >= 4096 { init_cap = min(n / 8 + 64, 16384) }
	doc: Document
	doc.allocator = alloc
	raw_nodes, aerr := alloc.procedure(alloc.data, .Alloc_Non_Zeroed, init_cap * size_of(Node), align_of(Node), nil, 0)
	if aerr != nil || len(raw_nodes) < init_cap * size_of(Node) {
		return Document{}, make_error(bytes, 0, .No_Mem, "out of memory")
	}
	(^runtime.Raw_Dynamic_Array)(&doc.nodes)^ = runtime.Raw_Dynamic_Array{data = raw_data(raw_nodes), len = 1, cap = init_cap, allocator = alloc}
	raw_data(doc.nodes)[0] = Node{}
	doc.src = src
	doc.root = Node_Id(1)
	stack_frames: [DEFAULT_MAX_DEPTH]Container_Frame = ---
	frames := stack_frames[:]
	heap_frames: []Container_Frame
	defer if heap_frames != nil { delete(heap_frames, allocator) }
	if opts.max_depth > DEFAULT_MAX_DEPTH {
		lim := u64(opts.max_depth)
		if u64(n) < lim {
			lim = u64(n)
		}
		made, merr := make([]Container_Frame, int(lim), allocator)
		if merr != nil { return fail_doc(&doc, make_error(bytes, 0, .No_Mem, "out of memory")) }
		heap_frames = made
		frames = made
	}
	ctx := Parse_Context{doc = &doc, src = bytes}
	run := Parse_Run{ctx = &ctx, frames = frames, opts = opts, state = .Value}
	if berr := parse_body(EXTS, &run); berr.code != .None { return fail_doc(&doc, berr) }
	return doc, Error{}
}
// parse parses a RFC 8259 JSON string into a flat 16-byte DOM Document.
@(require_results)
parse :: proc(src: string, opts := OPTS_DEFAULT, allocator := context.allocator) -> (Document, Error) {
	// Document borrows src; caller keeps src alive. Parser only reads the converted view.
	bytes := transmute([]u8)src
	if opts.allow_comments || opts.allow_trailing_comma {
		return parse_impl(true, bytes, src, opts, allocator)
	}
	return parse_impl(false, bytes, src, opts, allocator)
}

// parse_bytes parses a mutable byte slice into a Document that borrows its bytes.
@(require_results)
parse_bytes :: proc(src: []u8, opts := OPTS_DEFAULT, allocator := context.allocator) -> (Document, Error) {
	view := transmute(string)src
	if opts.allow_comments || opts.allow_trailing_comma {
		return parse_impl(true, src, view, opts, allocator)
	}
	return parse_impl(false, src, view, opts, allocator)
}

// document_destroy frees the node tape and unescaped-string buffer of doc.
document_destroy :: #force_inline proc(doc: ^Document) {
	if doc == nil {
		return
	}
	if raw_data(doc.unescaped) != nil && doc.unescaped.allocator.procedure != nil {
		delete(doc.unescaped)
	}
	delete(doc.nodes)
	doc^ = {}
}
