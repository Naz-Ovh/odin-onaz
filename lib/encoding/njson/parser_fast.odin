// Direct parse loop for strict RFC 8259 documents: no comments, no trailing commas.
package njson

import "base:runtime"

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
	end, state := scan_string_clean_full(src, quote_pos)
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
		if digits <= 15 && frac <= 22 {
			f := f64(mag) / F64_POW10_TABLE[frac]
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
	if doc.unescaped.allocator.procedure == nil { doc.unescaped.allocator = doc.allocator }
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
	kend, kstate := scan_string_clean_full(src, pos)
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
