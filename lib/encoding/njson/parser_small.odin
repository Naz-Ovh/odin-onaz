// Fast path for small minified JSON documents: one non-zeroed node allocation
// sized from input length, iterative-free recursive parse, full fallback.
package njson

import "base:runtime"

@(private) SMALL_PARSE_LIMIT :: 112
@(private) SMALL_MAX_DEPTH :: 64

@(private)
Small_Ctx :: struct {
	src:       []u8,
	nodes:     [^]Node,
	cap:       int,
	unescaped: ^[dynamic]u8,
	alloc:     runtime.Allocator,
}

@(private, require_results)
// Bounds: caller proves src[quote_pos]=='"'; appends decoded bytes to ctx.unescaped.
small_unescape :: proc(ctx: ^Small_Ctx, quote_pos: int) -> (out_start: int, out_end: int, next: int, ok: bool) #no_bounds_check {
	src := ctx.src
	n := len(src)
	dst := ctx.unescaped
	if dst.allocator.procedure == nil { dst.allocator = ctx.alloc }
	out_start = len(dst^)
	pos := quote_pos + 1
	for {
		end, term, ec, _ := scan_string_segment(src, pos)
		if ec != .None || (term != '"' && term != '\\') { return out_start, out_start, 0, false }
		if end > pos {
			if _, aerr := append(dst, ..src[pos:end]); aerr != nil { return out_start, out_start, 0, false }
		}
		if term == '"' { return out_start, len(dst^), end + 1, true }
		if end + 1 < n {
			simple := SIMPLE_ESCAPE[src[end + 1]]
			if simple != 0 {
				if _, aerr := append(dst, simple); aerr != nil { return out_start, out_start, 0, false }
				pos = end + 2
				continue
			}
		}
		cp: u32
		nxt, ec2, _ := parse_escape(src, end, &cp)
		if ec2 != .None { return out_start, out_start, 0, false }
		if !append_utf8(dst, cp) { return out_start, out_start, 0, false }
		pos = nxt
	}
}

@(private, require_results)
// Bounds: caller proves 0<=pos<n and nl<cap; writes one string node at nodes[nl].
small_string_node :: #force_inline proc(ctx: ^Small_Ctx, pos, nl: int) -> (next: int, out_len: int, ok: bool) #no_bounds_check {
	src := ctx.src
	end, state := scan_string_clean(src, pos)
	if state == 0 {
		ctx.nodes[nl] = Node{tag = node_make_tag(.String, 0, u32(end - pos - 1)), payload = u64(pos + 1)}
		return end + 1, nl + 1, true
	}
	if state == 1 {
		out_start, out_end, next_pos, uok := small_unescape(ctx, pos)
		if !uok { return 0, nl, false }
		ctx.nodes[nl] = Node{tag = node_make_tag(.String, NODE_FLAG_ESCAPED, u32(out_end - out_start)), payload = u64(out_start)}
		return next_pos, nl + 1, true
	}
	e2, term, ec2, _ := scan_string_segment(src, end)
	if ec2 != .None { return 0, nl, false }
	if term == '"' {
		ctx.nodes[nl] = Node{tag = node_make_tag(.String, 0, u32(e2 - pos - 1)), payload = u64(pos + 1)}
		return e2 + 1, nl + 1, true
	}
	if term == '\\' {
		out_start, out_end, next_pos, uok := small_unescape(ctx, pos)
		if !uok { return 0, nl, false }
		ctx.nodes[nl] = Node{tag = node_make_tag(.String, NODE_FLAG_ESCAPED, u32(out_end - out_start)), payload = u64(out_start)}
		return next_pos, nl + 1, true
	}
	return 0, nl, false
}

@(private, require_results)
// Bounds: 0<=pos<n and nl<cap; parses one plain integer, short decimal, literal or string.
small_scalar :: #force_inline proc(ctx: ^Small_Ctx, pos, nl: int) -> (out_len: int, next: int, ok: bool) #no_bounds_check {
	src := ctx.src
	n := len(src)
	c := src[pos]
	if c == '"' {
		nx, ln2, sok := small_string_node(ctx, pos, nl)
		return ln2, nx, sok
	}
	if c == '-' || (c >= '0' && c <= '9') {
		i := pos
		neg := false
		if c == '-' {
			neg = true
			i += 1
			if i >= n { return nl, 0, false }
		}
		d0 := src[i]
		if d0 < '0' || d0 > '9' { return nl, 0, false }
		mag := u64(0)
		digits := 0
		if d0 == '0' {
			i += 1
			if i < n && src[i] >= '0' && src[i] <= '9' { return nl, 0, false }
		} else {
			for i < n {
				d := src[i]
				if d < '0' || d > '9' { break }
				digits += 1
				if digits > 19 { return nl, 0, false }
				mag = mag*10 + u64(d - '0')
				i += 1
			}
		}
		if i < n && src[i] == '.' {
			i += 1
			if i >= n || src[i] < '0' || src[i] > '9' { return nl, 0, false }
			frac_start := i
			for i < n {
				d := src[i]
				if d < '0' || d > '9' { break }
				digits += 1
				if digits > 15 { return nl, 0, false }
				mag = mag*10 + u64(d - '0')
				i += 1
			}
			frac := i - frac_start
			f := f64(mag) / F64_POW10_TABLE[frac]
			if neg { f = -f }
			ctx.nodes[nl] = Node{tag = node_make_tag(.Float), payload = transmute(u64)f}
			return nl + 1, i, true
		}
		if neg {
			if mag > (u64(1) << 63) { return nl, 0, false }
			iv := min(i64) if mag == (u64(1) << 63) else -i64(mag)
			ctx.nodes[nl] = Node{tag = node_make_tag(.Int), payload = u64(iv)}
			return nl + 1, i, true
		}
		if mag <= u64(max(i64)) {
			ctx.nodes[nl] = Node{tag = node_make_tag(.Int), payload = mag}
		} else {
			ctx.nodes[nl] = Node{tag = node_make_tag(.Uint), payload = mag}
		}
		return nl + 1, i, true
	}
	kind: Kind
	next_i := pos
	payload: u64
	if c == 't' {
		if pos + 4 > n || read_u32_le(src, pos) != TRUE_WORD { return nl, 0, false }
		kind, payload, next_i = .Bool, 1, pos + 4
	} else if c == 'f' {
		if pos + 5 > n || read_u32_le(src, pos + 1) != ALSE_WORD { return nl, 0, false }
		kind, payload, next_i = .Bool, 0, pos + 5
	} else if c == 'n' {
		if pos + 4 > n || read_u32_le(src, pos) != NULL_WORD { return nl, 0, false }
		kind, payload, next_i = .Null, 0, pos + 4
	} else {
		return nl, 0, false
	}
	ctx.nodes[nl] = Node{tag = node_make_tag(kind), payload = payload}
	return nl + 1, next_i, true
}

@(private, require_results)
// Bounds: []byte reads guard p<n; nodes writes check cap; minified input only.
small_array :: proc(ctx: ^Small_Ctx, pos, nl, rem_depth: int) -> (out_len: int, next: int, ok: bool) #no_bounds_check {
	if rem_depth <= 0 || nl >= ctx.cap { return nl, 0, false }
	src := ctx.src
	n := len(src)
	idx := nl
	ln := nl + 1
	p := pos + 1
	if p >= n { return ln, 0, false }
	if src[p] == ']' {
		ctx.nodes[idx] = Node{tag = node_make_tag(.Array), payload = u64(ln)}
		return ln, p + 1, true
	}
	count: u32 = 0
	for {
		if p >= n || ln >= ctx.cap { return ln, 0, false }
		vc := src[p]
		vo, vn: int
		vok: bool
		if vc == '{' || vc == '[' {
			vo, vn, vok = small_value(ctx, p, ln, rem_depth - 1)
		} else {
			vo, vn, vok = small_scalar(ctx, p, ln)
		}
		if !vok { return vo, 0, false }
		ln = vo
		p = vn
		count += 1
		if p >= n { return ln, 0, false }
		ch := src[p]
		if ch == ',' {
			p += 1
			if p >= n { return ln, 0, false }
			continue
		}
		if ch == ']' { p += 1; break }
		return ln, 0, false
	}
	ctx.nodes[idx] = Node{tag = node_make_tag(.Array, 0, count), payload = u64(ln)}
	return ln, p, true
}

@(private, require_results)
// Bounds: []byte reads guard p<n; nodes writes check cap; minified input only.
small_object :: proc(ctx: ^Small_Ctx, pos, nl, rem_depth: int) -> (out_len: int, next: int, ok: bool) #no_bounds_check {
	if rem_depth <= 0 || nl >= ctx.cap { return nl, 0, false }
	src := ctx.src
	n := len(src)
	idx := nl
	ln := nl + 1
	p := pos + 1
	if p >= n { return ln, 0, false }
	if src[p] == '}' {
		ctx.nodes[idx] = Node{tag = node_make_tag(.Object), payload = u64(ln)}
		return ln, p + 1, true
	}
	count: u32 = 0
	for {
		if p >= n || src[p] != '"' || ln >= ctx.cap { return ln, 0, false }
		kn, kn_len, kok := small_string_node(ctx, p, ln)
		if !kok { return kn_len, 0, false }
		ln = kn_len
		p = kn
		if p >= n || src[p] != ':' { return ln, 0, false }
		p += 1
		if p >= n || ln >= ctx.cap { return ln, 0, false }
		vc := src[p]
		vo, vn: int
		vok: bool
		if vc == '{' || vc == '[' {
			vo, vn, vok = small_value(ctx, p, ln, rem_depth - 1)
		} else {
			vo, vn, vok = small_scalar(ctx, p, ln)
		}
		if !vok { return vo, 0, false }
		ln = vo
		p = vn
		count += 1
		if p >= n { return ln, 0, false }
		ch := src[p]
		if ch == ',' {
			p += 1
			if p >= n { return ln, 0, false }
			continue
		}
		if ch == '}' { p += 1; break }
		return ln, 0, false
	}
	ctx.nodes[idx] = Node{tag = node_make_tag(.Object, 0, count), payload = u64(ln)}
	return ln, p, true
}

@(private, require_results)
// Bounds: pos<n and nl<cap; dispatches one JSON value at pos into nodes[nl..].
small_value :: #force_inline proc(ctx: ^Small_Ctx, pos, nl, rem_depth: int) -> (out_len: int, next: int, ok: bool) #no_bounds_check {
	if pos >= len(ctx.src) || nl >= ctx.cap { return nl, 0, false }
	c := ctx.src[pos]
	if c == '{' { return small_object(ctx, pos, nl, rem_depth) }
	if c == '[' { return small_array(ctx, pos, nl, rem_depth) }
	return small_scalar(ctx, pos, nl)
}

// parse_small_fast_impl returns handled=false whenever the input needs the full
// parser; handled=true returns a finished Document or the allocation error.
@(private, require_results)
parse_small_fast_impl :: #force_no_inline proc(bytes: []u8, src: string, opts: Parse_Opts, alloc: runtime.Allocator) -> (doc: Document, err: Error, handled: bool) {
	n := len(bytes)
	if n == 0 { return {}, {}, false }
	cap_nodes := n / 2 + 3
	raw, aerr := alloc.procedure(alloc.data, .Alloc_Non_Zeroed, cap_nodes * size_of(Node), align_of(Node), nil, 0)
	if aerr != nil || len(raw) < cap_nodes * size_of(Node) {
		return {}, make_error(bytes, 0, .No_Mem, "out of memory"), true
	}
	nodes := ([^]Node)(raw_data(raw))
	nodes[0] = Node{}
	doc.allocator = alloc
	doc.src = src
	ctx := Small_Ctx{src = bytes, nodes = nodes, cap = cap_nodes, unescaped = &doc.unescaped, alloc = alloc}
	depth := min(int(opts.max_depth), SMALL_MAX_DEPTH)
	node_len, next_pos, ok := small_value(&ctx, 0, 1, depth)
	if !ok || next_pos != n {
		if doc.unescaped.allocator.procedure != nil { delete(doc.unescaped) }
		delete(raw, alloc)
		return {}, {}, false
	}
	(^runtime.Raw_Dynamic_Array)(&doc.nodes)^ = runtime.Raw_Dynamic_Array{
		data = raw_data(raw), len = node_len, cap = cap_nodes, allocator = alloc,
	}
	doc.root = Node_Id(1)
	return doc, Error{}, true
}
