// Single-pass flat-DOM JSON parser: WASM-safe pure Odin, RFC 8259 + optional extensions.
package onaz_json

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
// Fast_Top holds the active container frame in registers; frames saves parents on push.
@(private)
Fast_Top :: struct {
	depth:  u32,
	node:   u32,
	count:  u32,
	is_obj: bool,
}

@(private, require_results)
fast_pop_top :: #force_inline proc "contextless" (nodes: [^]Node, frames: [^]Container_Frame, top: ^Fast_Top, node_len: int) -> bool #no_bounds_check {
	kind := Kind.Object if top.is_obj else Kind.Array
	nodes[int(top.node)] = Node{tag = node_make_tag(kind, 0, top.count), payload = u64(node_len)}
	top.depth -= 1
	if top.depth == 0 { return true }
	fr := frames[top.depth - 1]
	top.node, top.count, top.is_obj = u32(fr.node_id), fr.count, fr.is_object
	return false
}
@(private, require_results)
fast_grow_nodes :: #force_no_inline proc (doc: ^Document, need: int) -> (nodes: [^]Node, node_cap: int, ec: Error_Code) {
	old_cap := cap(doc.nodes)
	limit := len(doc.src) + 2
	new_cap := limit
	if old_cap <= limit / 2 { new_cap = old_cap * 2 }
	if new_cap <= need { new_cap = need + 1 }
	if err := non_zero_reserve(&doc.nodes, new_cap); err != nil { return nil, old_cap, .No_Mem }
	return raw_data(doc.nodes), cap(doc.nodes), .None
}
// parse_number_fallback keeps the number engine out of the parser hot loop.
@(private, require_results)
parse_number_fallback :: #force_no_inline proc (src: []u8, pos: int) -> Parsed_Number {
	return parse_number(src, pos)
}

// parse_string_slow_node resumes after a clean prefix; returns clean or pending node.
@(private, require_results)
parse_string_slow_node :: #force_inline proc (src: []u8, quote_pos: int, start: int) -> (node: Node, next_pos: int, ec: Error_Code, ep: int) {
	end, term, ec2, ep2 := scan_string_segment(src, start)
	if ec2 != .None { return {}, ep2, ec2, ep2 }
	if term == '"' {
		start_p := quote_pos + 1
		length := end - start_p
		return Node{tag = node_make_tag(.String, 0, u32(length)), payload = u64(start_p)}, end + 1, .None, 0
	}
	close_pos, fec, fep := find_escaped_end(src, end)
	if fec != .None { return {}, fep, fec, fep }
	return Node{tag = node_make_tag(.String, NODE_FLAG_ESCAPED | PENDING_ESC_FLAG, 0), payload = u64(quote_pos)}, close_pos + 1, .None, 0
}
@(private, require_results)
parse_string_fast_node :: #force_inline proc(
	src: []u8,
	quote_pos: int,
	nodes: [^]Node,
	node_len: int,
	pending_head: ^u32,
	pending_tail: ^u32,
) -> (out_len: int, next_pos: int, ec: Error_Code, ep: int) #no_bounds_check {
	end, state := scan_string_clean(src, quote_pos)
	if state == 0 {
		start := quote_pos + 1
		length := end - start
		nodes[node_len] = Node{tag = node_make_tag(.String, 0, u32(length)), payload = u64(start)}
		return node_len + 1, end + 1, .None, 0
	}
	node: Node
	next_after: int
	ec2: Error_Code
	ep2: int
	if state == 1 {
		close_pos, fec, fep := find_escaped_end(src, end)
		if fec != .None { return node_len, fep, fec, fep }
		node = Node{tag = node_make_tag(.String, NODE_FLAG_ESCAPED | PENDING_ESC_FLAG, 0), payload = u64(quote_pos)}
		next_after, ec2, ep2 = close_pos + 1, .None, 0
	} else {
		node, next_after, ec2, ep2 = parse_string_slow_node(src, quote_pos, end)
	}
	if ec2 != .None { return node_len, next_after, ec2, ep2 }
	if (node_tag_flags(node.tag) & PENDING_ESC_FLAG) != 0 {
		tail := pending_tail^
		if tail != 0 {
			nodes[int(tail)].payload |= u64(node_len) << 32
		} else {
			pending_head^ = u32(node_len)
		}
		pending_tail^ = u32(node_len)
	}
	nodes[node_len] = node
	return node_len + 1, next_after, .None, 0
}
@(private, rodata)
POW10_F64 := [16]f64{
	1.0, 10.0, 100.0, 1e3, 1e4, 1e5, 1e6, 1e7,
	1e8, 1e9, 1e10, 1e11, 1e12, 1e13, 1e14, 1e15,
}

// swar_digits_8 decodes eight ASCII digits as a big-endian u64 (caller ensures i+8 <= len).
// try_parse_number_fast handles <=19-digit ints and <=19-digit decimals without rescanning (pos < len).
@(private, require_results)
try_parse_number_fast :: #force_inline proc "contextless" (src: []u8, pos: int) -> (node: Node, next_pos: int, ok: bool) #no_bounds_check {
	n := len(src)
	i := pos
	neg := false
	if src[i] == '-' {
		neg = true
		i += 1
		if i >= n { return {}, 0, false }
	}
	c := src[i]
	if c < '0' || c > '9' { return {}, 0, false }
	mag := u64(0)
	digits := 0
	if c == '0' {
		i += 1
		if i < n && is_digit(src[i]) { return {}, 0, false }
	} else {
		mag = u64(c - '0')
		i += 1
		digits = 1
		for digits < 4 && i < n && is_digit(src[i]) {
			mag = mag*10 + u64(src[i] - '0')
			i += 1
			digits += 1
		}
		if digits == 4 {
			for i + 8 <= n && digits + 8 <= 19 && is_digit(src[i + 7]) {
				chunk, ok8 := swar_read_8(src, i)
				if !ok8 { break }
				mag = mag*100_000_000 + chunk
				i += 8
				digits += 8
			}
			start_i := i
			lim := min(n, i + 19 - digits)
			for i < lim && is_digit(src[i]) {
				mag = mag*10 + u64(src[i] - '0')
				i += 1
			}
			digits += i - start_i
			if i == lim && i < n && is_digit(src[i]) { return {}, 0, false }
		}
	}
	if i < n && src[i] == '.' {
		i += 1
		if i >= n || !is_digit(src[i]) { return {}, 0, false }
		frac_start := i
		for i + 8 <= n && digits + 8 <= 19 && is_digit(src[i + 7]) {
			chunk, ok8 := swar_read_8(src, i)
			if !ok8 { break }
			mag = mag*100_000_000 + chunk
			i += 8
			digits += 8
		}
		tail_start := i
		lim := min(n, i + 19 - digits)
		for i < lim && is_digit(src[i]) {
			mag = mag*10 + u64(src[i] - '0')
			i += 1
		}
		if i < n && is_digit(src[i]) { return {}, 0, false }
		if i < n && !is_value_delim(src[i]) { return {}, 0, false }
		digits += i - tail_start
		frac := i - frac_start
		if digits <= 15 && frac <= 15 {
			f := f64(mag) / POW10_F64[frac]
			if neg { f = -f }
			return Node{tag = node_make_tag(.Float), payload = transmute(u64)f}, i, true
		}
		bits_out := eisel_lemire(-frac, mag)
		if neg { bits_out |= u64(1) << 63 }
		return Node{tag = node_make_tag(.Float), payload = bits_out}, i, true
	}
	if i < n && !is_value_delim(src[i]) { return {}, 0, false }
	if neg {
		if mag > (u64(1) << 63) { return {}, 0, false }
		iv := min(i64) if mag == (u64(1) << 63) else -i64(mag)
		return Node{tag = node_make_tag(.Int), payload = u64(iv)}, i, true
	}
	if mag <= u64(max(i64)) { return Node{tag = node_make_tag(.Int), payload = mag}, i, true }
	return Node{tag = node_make_tag(.Uint), payload = mag}, i, true
}
// fast_parse_scalar parses one scalar into nodes[node_len]; bounds: node_len < node_cap, pos+n <= len.
@(private, require_results)
fast_parse_scalar :: #force_inline proc(
	src: []u8,
	pos: int,
	nodes: [^]Node,
	node_len: int,
	pending_head: ^u32,
	pending_tail: ^u32,
) -> (out_len: int, next_pos: int, ec: Error_Code, ep: int) #no_bounds_check {
	c := src[pos]
	n := len(src)
	if c == '"' { return parse_string_fast_node(src, pos, nodes, node_len, pending_head, pending_tail) }
	if c == '-' || is_digit(c) {
		fn, fnext, ok := try_parse_number_fast(src, pos)
		if ok {
			nodes[node_len] = fn
			return node_len + 1, fnext, .None, 0
		}
		pn := parse_number_fallback(src, pos)
		if pn.err_code != .None { return node_len, pos, pn.err_code, pos }
		node: Node
		switch pn.kind {
		case .Int:   node = Node{tag = node_make_tag(.Int), payload = u64(pn.i_val)}
		case .Uint:  node = Node{tag = node_make_tag(.Uint), payload = pn.u_val}
		case .Float: node = Node{tag = node_make_tag(.Float), payload = transmute(u64)pn.f_val}
		case .Null, .Bool, .String, .Array, .Object: return node_len, pos, .Number, pos
		}
		nodes[node_len] = node
		return node_len + 1, pn.next_pos, .None, 0
	}
	if c == 't' {
		if pos + 4 > n { return node_len, n, .Eof, n }
		if read_u32_le(src, pos) != TRUE_WORD { return node_len, pos, .Syntax, pos }
		nodes[node_len] = Node{tag = node_make_tag(.Bool), payload = 1}
		return node_len + 1, pos + 4, .None, 0
	}
	if c == 'f' {
		if pos + 5 > n { return node_len, n, .Eof, n }
		if read_u32_le(src, pos + 1) != ALSE_WORD { return node_len, pos, .Syntax, pos }
		nodes[node_len] = Node{tag = node_make_tag(.Bool), payload = 0}
		return node_len + 1, pos + 5, .None, 0
	}
	if c == 'n' {
		if pos + 4 > n { return node_len, n, .Eof, n }
		if read_u32_le(src, pos) != NULL_WORD { return node_len, pos, .Syntax, pos }
		nodes[node_len] = Node{tag = node_make_tag(.Null), payload = 0}
		return node_len + 1, pos + 4, .None, 0
	}
	return node_len, pos, .Syntax, pos
}
decode_pending :: #force_no_inline proc (src: []u8, doc: ^Document, pending_head: u32) -> Error {
	nodes := raw_data(doc.nodes)
	cur := pending_head
	for cur != 0 {
		idx := int(cur)
		payload := nodes[idx].payload
		quote_pos := int(u32(payload))
		next_idx := u32(payload >> 32)
		out_start, out_end, _, de, dep := decode_escaped_from(src, quote_pos, -1, &doc.unescaped)
		if de != .None { return make_error(src, dep, de, "invalid string escape") }
		length := out_end - out_start
		nodes[idx] = Node{tag = node_make_tag(.String, NODE_FLAG_ESCAPED, u32(length)), payload = u64(out_start)}
		cur = next_idx
	}
	return Error{}
}
@(private, require_results)
fast_finish_doc :: #force_inline proc (src: []u8, pos: int, doc: ^Document, node_len: int, pending_head: u32) -> Error {
	i := fast_skip_ws(src, pos)
	if i < len(src) { return make_error(src, i, .Trailing, "unexpected trailing content") }
	(^runtime.Raw_Dynamic_Array)(&doc.nodes).len = node_len
	if pending_head != 0 { return decode_pending(src, doc, pending_head) }
	return Error{}
}
parse_key_slow :: #force_no_inline proc(src: []u8, pos: int, nodes: [^]Node, node_len: int, pending_head: ^u32, pending_tail: ^u32) -> (out_len: int, next_pos: int, ec: Error_Code, ep: int) #no_bounds_check {
	return parse_string_fast_node(src, pos, nodes, node_len, pending_head, pending_tail)
}
@(private, require_results)
fast_parse_key_colon :: #force_inline proc(
	src: []u8,
	pos: int,
	nodes: [^]Node,
	node_len: int,
	pending_head: ^u32,
	pending_tail: ^u32,
) -> (out_len: int, next_pos: int, ec: Error_Code, ep: int) #no_bounds_check {
	n := len(src)
	if src[pos] != '"' { return node_len, pos, .Syntax, pos }
	len2 := node_len
	i := 0
	kend, kstate := scan_string_clean(src, pos)
	if kstate == 0 {
		kstart := pos + 1
		nodes[node_len] = Node{tag = node_make_tag(.String, 0, u32(kend - kstart)), payload = u64(kstart)}
		len2 = node_len + 1
		i = kend + 1
	} else {
		a2, p1: int
		ec1: Error_Code
		len2, a2, ec1, p1 = parse_key_slow(src, pos, nodes, node_len, pending_head, pending_tail)
		if ec1 != .None { return len2, p1, ec1, p1 }
		i = a2
	}
	if i + 1 < n && src[i] == ':' && src[i + 1] > ' ' { return len2, i + 1, .None, 0 }
	if i >= n { return len2, n, .Eof, n }
	if src[i] != ':' {
		if src[i] > ' ' { return len2, i, .Syntax, i }
		i = skip_ws_full(src, i)
		if i >= n { return len2, n, .Eof, n }
		if src[i] != ':' { return len2, i, .Syntax, i }
	}
	i += 1
	if i >= n { return len2, n, .Eof, n }
	if src[i] <= ' ' {
		i = skip_ws_full(src, i)
		if i >= n { return len2, n, .Eof, n }
	}
	return len2, i, .None, 0
}
@(private, require_results)
fast_after_value :: #force_inline proc(
	src: []u8,
	pos: int,
	nodes: [^]Node,
	frames: [^]Container_Frame,
	top: ^Fast_Top,
	node_len: int,
) -> (out_pos: int, action: u8, ec: Error_Code, ep: int) #no_bounds_check {
	n := len(src)
	p := pos
	for {
		if p >= n { return n, 3, .Eof, n }
		c := src[p]
		if c <= ' ' {
			p = skip_ws_full(src, p)
			if p >= n { return n, 3, .Eof, n }
			c = src[p]
		}
		if c == ',' {
			p += 1
			if p >= n { return n, 3, .Eof, n }
			if src[p] <= ' ' {
				p = skip_ws_full(src, p)
				if p >= n { return n, 3, .Eof, n }
			}
			act: u8 = 1 if top.is_obj else 0
			return p, act, .None, 0
		}
		if top.is_obj {
			if c == '}' {
				p += 1
				if fast_pop_top(nodes, frames, top, node_len) { return p, 2, .None, 0 }
				continue
			}
			return p, 3, .Syntax, p
		}
		if c == ']' {
			p += 1
			if fast_pop_top(nodes, frames, top, node_len) { return p, 2, .None, 0 }
			continue
		}
		return p, 3, .Syntax, p
	}
}
// parse_body_fast is the fused iterative RFC 8259 loop with direct node writes.
@(private, require_results)
parse_body_fast :: #force_no_inline proc (run: ^Parse_Run) -> Error #no_bounds_check {
	src := run.ctx.src
	n := len(src)
	doc := run.ctx.doc
	nodes := raw_data(doc.nodes)
	frames := raw_data(run.frames)
	max_depth := run.opts.max_depth
	if u64(max_depth) > u64(len(run.frames)) { max_depth = u32(len(run.frames)) }
	node_len := 1
	node_cap := cap(doc.nodes)
	top := Fast_Top{}
	pending_head: u32 = 0
	pending_tail: u32 = 0
	pos := fast_skip_ws(src, 0)
	if pos >= n { return make_error(src, n, .Eof, "unexpected end of input") }
	for {
		c := src[pos]
		next_pos, ep: int
		ec_code: Error_Code
		if c == '{' || c == '[' {
			if top.depth >= max_depth { return make_error(src, pos, .Depth, "maximum nesting depth exceeded") }
			if top.depth > 0 {
				if !top.is_obj { top.count += 1 }
				frames[top.depth - 1] = Container_Frame{node_id = Node_Id(top.node), count = top.count, is_object = top.is_obj}
			}
			if node_len >= node_cap {
				gn, gc, ge := fast_grow_nodes(doc, node_len)
				if ge != .None { return make_error(src, pos, .No_Mem, "out of memory") }
				nodes, node_cap = gn, gc
			}
			is_obj := c == '{'
			top = Fast_Top{depth = top.depth + 1, node = u32(node_len), is_obj = is_obj}
			node_len += 1
			pos += 1
			if pos >= n { return make_error(src, n, .Eof, "unexpected end of input") }
			if src[pos] <= ' ' {
				pos = skip_ws_full(src, pos)
				if pos >= n { return make_error(src, n, .Eof, "unexpected end of input") }
			}
			closer: u8 = '}' if is_obj else ']'
			if src[pos] != closer {
				if is_obj {
					if node_len >= node_cap {
						gn, gc, ge := fast_grow_nodes(doc, node_len)
						if ge != .None { return make_error(src, pos, .No_Mem, "out of memory") }
						nodes, node_cap = gn, gc
					}
					node_len, next_pos, ec_code, ep = fast_parse_key_colon(src, pos, nodes, node_len, &pending_head, &pending_tail)
					if ec_code != .None { return make_error(src, ep, ec_code, "invalid object key") }
					top.count += 1
					pos = next_pos
				}
				continue
			}
			pos += 1
			if fast_pop_top(nodes, frames, &top, node_len) {
				break
			}
		} else {
			if node_len >= node_cap {
				gn, gc, ge := fast_grow_nodes(doc, node_len)
				if ge != .None { return make_error(src, pos, .No_Mem, "out of memory") }
				nodes, node_cap = gn, gc
			}
			if !top.is_obj { top.count += 1 }
			node_len, next_pos, ec_code, ep = fast_parse_scalar(src, pos, nodes, node_len, &pending_head, &pending_tail)
			if ec_code != .None { return make_error(src, ep, ec_code, "invalid value") }
			pos = next_pos
			if top.depth == 0 { break }
		}
		action: u8
		pos, action, ec_code, ep = fast_after_value(src, pos, nodes, frames, &top, node_len)
		if action >= 2 {
			if action == 2 { break }
			return make_error(src, ep, ec_code, "invalid value")
		}
		if action == 1 {
			if node_len >= node_cap {
				gn, gc, ge := fast_grow_nodes(doc, node_len)
				if ge != .None { return make_error(src, pos, .No_Mem, "out of memory") }
				nodes, node_cap = gn, gc
			}
			node_len, next_pos, ec_code, ep = fast_parse_key_colon(src, pos, nodes, node_len, &pending_head, &pending_tail)
			if ec_code != .None { return make_error(src, ep, ec_code, "invalid object key") }
			top.count += 1
			pos = next_pos
		}
	}
	return fast_finish_doc(src, pos, doc, node_len, pending_head)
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
	delete(doc.nodes)
	delete(doc.unescaped)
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
	init_cap := 64
	if n >= 4096 { init_cap = min(n / 8 + 64, 16384) }
	doc: Document
	doc.allocator = allocator
	doc.unescaped.allocator = alloc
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
document_destroy :: proc(doc: ^Document) {
	if doc == nil {
		return
	}
	delete(doc.nodes)
	delete(doc.unescaped)
	doc^ = {}
}
