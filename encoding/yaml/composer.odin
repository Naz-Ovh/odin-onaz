// YAML 1.2 composer [3.2] and public parse / parse_stream entry points
// for onaz:encoding/yaml, ported from cyaml's cyaml_parser.c.
package yaml

import "base:runtime"

@(private)
Composer :: struct {
	parser:    ^Yaml_Parser,
	doc:       ^Document,
	anchors:   map[string]^Node,
	opts:      Parse_Opts,
	has_alias: bool,
}

@(private)
DUP_HASH_THRESHOLD :: 16

@(private)
Frame_State :: enum u8 {
	Seq,
	Map_Key,
	Map_Val,
}

@(private)
Compose_Frame :: struct {
	node:          ^Node,
	pending_key:   ^Node,
	state:         Frame_State,
	small_hashes:  [DUP_HASH_THRESHOLD]u64,
	small_scalar:  [DUP_HASH_THRESHOLD]bool,
	dup_heads:     map[u64]int,
	dup_next:      [dynamic]int,
	dup_hashes:    [dynamic]u64,
	dup_active:    bool,
}

@(private)
destroy_compose_frame :: proc(f: ^Compose_Frame) {
	if f.dup_active {
		delete(f.dup_heads)
		delete(f.dup_next)
		delete(f.dup_hashes)
		f.dup_active = false
	}
}

@(private)
register_anchor :: proc(c: ^Composer, name: Span, node: ^Node) {
	if name.len == 0 {
		return
	}
	c.anchors[span_slice(c.doc, name)] = node
}

@(private, require_results)
compose_scalar :: proc(c: ^Composer, evt: ^Event) -> (^Node, bool) {
	node, ok := pool_alloc(c.doc)
	if !ok {
		return nil, false
	}
	node.kind = .Scalar
	node.style = evt.style
	node.span = evt.value
	node.anchor = evt.anchor
	node.tag = evt.tag
	node.chomp = evt.chomp
	node.indent = evt.indent & 0x3F
	node.leading_breaks = evt.leading_breaks
	node.trailing_breaks = evt.trailing_breaks
	node.scalar_flags = evt.scalar_flags

	ct := resolve_tag(c.doc, evt.tag)
	if evt.style == .Plain && evt.value.len == 0 && (ct == .Map || ct == .Seq) {
		node.kind = .Map if ct == .Map else .Seq
		node.coll = .Flow
		register_anchor(c, evt.anchor, node)
		return node, true
	}
	if ct == .Map || ct == .Seq {
		set_err(c.parser.scanner, .Tag, evt.value if evt.value.len > 0 else evt.tag, "Collection tag cannot be applied to non-empty scalar")
		return nil, false
	}
	if ct == .Null || ct == .Bool || ct == .Int || ct == .Float {
		if !validate_core_tagged_scalar(c.doc, node, ct, doc_alloc(c.doc)) {
			err_sp := evt.value if evt.value.len > 0 else evt.tag
			set_err(c.parser.scanner, .Tag, err_sp, "Scalar does not match explicit Core Schema tag")
			return nil, false
		}
	} else if ct == .None && evt.style == .Plain && .Explicit_Empty not_in evt.scalar_flags {
		s := span_slice(c.doc, evt.value)
		if is_core_null(s) {
			node.kind = .Null
		}
	}
	register_anchor(c, evt.anchor, node)
	return node, true
}

@(private, require_results)
compose_alias :: proc(c: ^Composer, evt: ^Event) -> (^Node, bool) {
	target, found := c.anchors[span_slice(c.doc, evt.anchor)]
	if !found || target == nil {
		set_err(c.parser.scanner, .Alias, evt.anchor, "Undefined alias")
		return nil, false
	}
	node, ok := pool_alloc(c.doc)
	if !ok {
		return nil, false
	}
	node.kind = .Alias
	node.span = evt.anchor
	node.anchor = evt.anchor
	node.alias_target = target
	c.has_alias = true
	return node, true
}

@(private, require_results)
compose_container_start :: proc(c: ^Composer, evt: ^Event, is_seq: bool) -> (^Node, bool) {
	node, ok := pool_alloc(c.doc)
	if !ok {
		return nil, false
	}
	node.kind = .Seq if is_seq else .Map
	node.coll = .Block if evt.block else .Flow
	node.anchor = evt.anchor
	node.tag = evt.tag
	node.span.start_line = evt.value.start_line
	node.span.start_col = evt.value.start_col
	register_anchor(c, evt.anchor, node)
	return node, true
}

@(private, require_results)
init_frame_dup_index :: proc(c: ^Composer, frame: ^Compose_Frame) -> bool {
	alloc := doc_alloc(c.doc)
	n := len(frame.node.map_pairs)
	heads, herr := make(map[u64]int, max(n * 2, 32), alloc)
	next, nerr := make([dynamic]int, n, max(n * 2, 32), alloc)
	hashes, haerr := make([dynamic]u64, n, max(n * 2, 32), alloc)
	if herr != nil || nerr != nil || haerr != nil {
		delete(heads)
		delete(next)
		delete(hashes)
		set_synerr(c.parser.scanner, .No_Mem)
		return false
	}
	for i in 0 ..< n {
		next[i] = -1
		h := frame.small_hashes[i]
		is_sc := frame.small_scalar[i]
		hashes[i] = h
		if !is_sc {
			continue
		}
		if prev_head, ok := heads[h]; ok {
			next[i] = prev_head
		}
		heads[h] = i
	}
	frame.dup_heads = heads
	frame.dup_next = next
	frame.dup_hashes = hashes
	frame.dup_active = true
	return true
}

@(private, require_results)
check_and_index_map_key :: proc(c: ^Composer, frame: ^Compose_Frame, key: ^Node) -> bool {
	if c.opts.dup_keys {
		return true
	}
	alloc := doc_alloc(c.doc)
	n := len(frame.node.map_pairs)
	h, is_sc := hash_scalar_key(c.doc, key, alloc)
	if !is_sc {
		if n < DUP_HASH_THRESHOLD {
			frame.small_scalar[n] = false
		} else if frame.dup_active {
			append(&frame.dup_next, -1)
			append(&frame.dup_hashes, 0)
		}
		return true
	}
	if !frame.dup_active {
		for i in 0 ..< n {
			if frame.small_scalar[i] && frame.small_hashes[i] == h {
				if scalar_keys_equal(c.doc, frame.node.map_pairs[i].key, key, alloc) {
					set_err(c.parser.scanner, .Dup_Key, key.span, "Duplicate mapping key")
					return false
				}
			}
		}
		if n < DUP_HASH_THRESHOLD {
			frame.small_hashes[n] = h
			frame.small_scalar[n] = true
			return true
		}
		if !init_frame_dup_index(c, frame) {
			return false
		}
	}
	if idx, has := frame.dup_heads[h]; has {
		for cur := idx; cur >= 0; cur = frame.dup_next[cur] {
			if frame.dup_hashes[cur] == h && scalar_keys_equal(c.doc, frame.node.map_pairs[cur].key, key, alloc) {
				set_err(c.parser.scanner, .Dup_Key, key.span, "Duplicate mapping key")
				return false
			}
		}
	}
	prev := frame.dup_heads[h] or_else -1
	append(&frame.dup_next, prev)
	append(&frame.dup_hashes, h)
	frame.dup_heads[h] = n
	return true
}

@(private, require_results)
attach_child :: proc(c: ^Composer, frame: ^Compose_Frame, child: ^Node) -> bool {
	switch frame.state {
	case .Seq:
		if !seq_push(c.doc, frame.node, child) {
			set_synerr(c.parser.scanner, .No_Mem)
			return false
		}
		return true
	case .Map_Key:
		if !check_and_index_map_key(c, frame, child) {
			return false
		}
		frame.pending_key = child
		frame.state = .Map_Val
		return true
	case .Map_Val:
		ok := map_append_pair(c.doc, frame.node, frame.pending_key, child)
		frame.pending_key = nil
		frame.state = .Map_Key
		if !ok {
			set_synerr(c.parser.scanner, .No_Mem)
		}
		return ok
	}
	return false
}

@(private, require_results)
compose_node :: proc(c: ^Composer, alloc: runtime.Allocator) -> (^Node, bool) {
	evt, eok := parse_event(c.parser)
	if !eok {
		return nil, false
	}
	#partial switch evt.kind {
	case .Scalar:
		return compose_scalar(c, &evt)
	case .Alias:
		return compose_alias(c, &evt)
	case .Seq_Start, .Map_Start:
	case:
		return nil, false
	}

	root, rok := compose_container_start(c, &evt, evt.kind == .Seq_Start)
	if !rok {
		return nil, false
	}
	stack := make([dynamic]Compose_Frame, 0, 32, alloc)
	defer {
		for &f in stack {
			destroy_compose_frame(&f)
		}
		delete(stack)
	}
	append(&stack, Compose_Frame{
		node  = root,
		state = .Seq if evt.kind == .Seq_Start else .Map_Key,
	})

	for len(stack) > 0 {
		frame := &stack[len(stack) - 1]
		nev, nok := parse_event(c.parser)
		if !nok {
			return nil, false
		}
		if nev.kind == .Seq_End || nev.kind == .Map_End {
			frame.node.span.end_line = nev.value.end_line
			frame.node.span.end_col = nev.value.end_col
			destroy_compose_frame(frame)
			completed := pop(&stack).node
			if len(stack) == 0 {
				return completed, true
			}
			parent := &stack[len(stack) - 1]
			if !attach_child(c, parent, completed) {
				return nil, false
			}
			continue
		}

		node: ^Node
		ok := false
		is_container := false
		#partial switch nev.kind {
		case .Scalar:
			node, ok = compose_scalar(c, &nev)
		case .Alias:
			node, ok = compose_alias(c, &nev)
		case .Seq_Start, .Map_Start:
			node, ok = compose_container_start(c, &nev, nev.kind == .Seq_Start)
			is_container = true
		}
		if !ok {
			return nil, false
		}
		if is_container {
			if c.opts.max_depth > 0 && len(stack) >= int(c.opts.max_depth) {
				set_synerr(c.parser.scanner, .Max_Depth)
				return nil, false
			}
			append(&stack, Compose_Frame{
				node  = node,
				state = .Seq if nev.kind == .Seq_Start else .Map_Key,
			})
		} else if !attach_child(c, frame, node) {
			return nil, false
		}
	}
	return nil, false
}

@(private, require_results)
parse_document_internal :: proc(
	scanner: ^Scanner,
	parser: ^Yaml_Parser,
	opts: Parse_Opts,
	alloc: runtime.Allocator,
) -> (doc: Document, has_doc: bool) {
	doc = Document{
		mode            = .Parsing,
		borrowed_src    = scanner.src,
		version         = Version_Tag{major = 1, minor = 2},
		max_alias_nodes = opts.max_alias_nodes,
		allocator       = alloc,
	}
	#partial switch opts.spec {
	case .V1_1:
		doc.version.minor = 1
	case .V1_3:
		doc.version.minor = 3
	}
	if opts.preserve_comments {
		doc.comments = make([dynamic]Span, 0, 8, alloc)
	}
	scanner.doc = &doc

	for {
		evt, ok := parse_event(parser)
		if !ok {
			document_destroy(&doc)
			scanner.doc = nil
			return {}, false
		}
		if evt.kind == .Stream_Start {
			continue
		}
		if evt.kind == .Doc_Start {
			if !evt.implicit {
				doc.flags += {.Doc_Start}
			}
			if evt.tab_sep {
				doc.flags += {.Doc_Tab_Sep}
			}
			break
		}
		if evt.kind == .Stream_End {
			document_destroy(&doc)
			scanner.doc = nil
			return {}, false
		}
	}

	comp := Composer{
		parser  = parser,
		doc     = &doc,
		anchors = make(map[string]^Node, 16, alloc),
		opts    = opts,
	}
	defer delete(comp.anchors)

	root, rok := compose_node(&comp, alloc)
	if !rok || scanner.err.code != .None {
		document_destroy(&doc)
		scanner.doc = nil
		return {}, false
	}
	doc.root = root
	if comp.has_alias && opts.max_alias_nodes > 0 {
		bok, bad_span := check_doc_alias_budget(&doc, opts.max_alias_nodes, alloc)
		if !bok {
			set_err(scanner, .Limit, bad_span, "Alias expansion node limit exceeded")
			document_destroy(&doc)
			scanner.doc = nil
			return {}, false
		}
	}

	end_evt, end_ok := parse_event(parser)
	if end_ok && end_evt.kind == .Doc_End && !end_evt.implicit {
		doc.flags += {.Doc_End}
	}
	scanner.doc = nil
	return doc, true
}

@(private)
ALIAS_CYCLE_SENTINEL :: max(u64)

@(private, require_results)
budget_add :: proc(a, b: u64) -> u64 {
	if a >= max(u64) - 1 || b >= max(u64) - 1 {
		return max(u64) - 1
	}
	if a > max(u64) - 1 - b {
		return max(u64) - 1
	}
	return a + b
}

@(private, require_results)
measure_expanded_nodes :: proc(
	n: ^Node,
	limit: u32,
	memo: ^map[^Node]u64,
	bad_span: ^Span,
) -> (sz: u64, ok: bool) {
	if n == nil {
		return 0, true
	}
	if n.kind == .Alias {
		target := n.alias_target
		if target == nil {
			bad_span^ = n.span
			return 0, false
		}
		tsz, tok := measure_expanded_nodes(target, limit, memo, bad_span)
		if !tok {
			if bad_span.start_line == 0 {
				bad_span^ = n.span
			}
			return 0, false
		}
		if limit > 0 && tsz > u64(limit) {
			bad_span^ = n.span
			return 0, false
		}
		return tsz, true
	}
	if cached, has := memo[n]; has {
		if cached == ALIAS_CYCLE_SENTINEL {
			bad_span^ = n.span
			return 0, false
		}
		return cached, true
	}
	memo[n] = ALIAS_CYCLE_SENTINEL
	total := u64(1)
	#partial switch n.kind {
	case .Seq:
		for ch in n.seq {
			csz, cok := measure_expanded_nodes(ch, limit, memo, bad_span)
			if !cok {
				return 0, false
			}
			total = budget_add(total, csz)
		}
	case .Map:
		for p in n.map_pairs {
			ksz, kok := measure_expanded_nodes(p.key, limit, memo, bad_span)
			if !kok {
				return 0, false
			}
			vsz, vok := measure_expanded_nodes(p.val, limit, memo, bad_span)
			if !vok {
				return 0, false
			}
			total = budget_add(total, budget_add(ksz, vsz))
		}
	}
	memo[n] = total
	return total, true
}

@(private, require_results)
sum_ast_alias_cost :: proc(
	n: ^Node,
	limit: u32,
	memo: ^map[^Node]u64,
	used: ^u64,
	bad_span: ^Span,
) -> bool {
	if n == nil {
		return true
	}
	#partial switch n.kind {
	case .Alias:
		tsz, tok := measure_expanded_nodes(n.alias_target, limit, memo, bad_span)
		if !tok {
			if bad_span.start_line == 0 {
				bad_span^ = n.span
			}
			return false
		}
		used^ = budget_add(used^, tsz)
		if limit > 0 && used^ > u64(limit) {
			bad_span^ = n.span
			return false
		}
		return true
	case .Seq:
		for ch in n.seq {
			if !sum_ast_alias_cost(ch, limit, memo, used, bad_span) {
				return false
			}
		}
	case .Map:
		for p in n.map_pairs {
			if !sum_ast_alias_cost(p.key, limit, memo, used, bad_span) {
				return false
			}
			if !sum_ast_alias_cost(p.val, limit, memo, used, bad_span) {
				return false
			}
		}
	}
	return true
}

// check_doc_alias_budget checks for alias cycles and enforces max_alias_nodes in O(V+E).
@(private, require_results)
check_doc_alias_budget :: proc(doc: ^Document, limit: u32, alloc: runtime.Allocator) -> (ok: bool, bad_span: Span) {
	if doc == nil || doc.root == nil {
		return true, {}
	}
	memo, merr := make(map[^Node]u64, max(int(doc.pool.count), 16), alloc)
	if merr != nil {
		return false, {}
	}
	defer delete(memo)
	used := u64(0)
	if !sum_ast_alias_cost(doc.root, limit, &memo, &used, &bad_span) {
		return false, bad_span
	}
	return true, {}
}

@(private, require_results)
check_input_size :: proc(src_len: u64, max_size: u32) -> Error {
	if src_len > u64(max(u32)) {
		return Error{code = .Limit, msg = "Source exceeds maximum span length"}
	}
	if max_size > 0 && src_len > u64(max_size) {
		return Error{code = .Limit, msg = "Source exceeds max_size"}
	}
	return {}
}

// parse parses the first YAML 1.2 document from src. Caller frees with document_destroy.
@(require_results)
parse :: proc(
	src: string,
	opts := OPTS_DEFAULT,
	allocator := context.allocator,
) -> (doc: Document, err: Error) {
	if serr := check_input_size(u64(len(src)), opts.max_size); serr.code != .None {
		return {}, serr
	}
	scanner := scanner_init(src, opts, allocator)
	defer scanner_destroy(&scanner)
	parser := yaml_parser_init(&scanner, allocator)
	defer yaml_parser_destroy(&parser)

	d, has_doc := parse_document_internal(&scanner, &parser, opts, allocator)
	if scanner.err.code != .None {
		document_destroy(&d)
		return {}, scanner.err
	}
	if !has_doc {
		return Document{
			mode            = .Parsing,
			borrowed_src    = src,
			version         = Version_Tag{major = 1, minor = 2},
			max_alias_nodes = opts.max_alias_nodes,
			allocator       = allocator,
		}, {}
	}
	return d, {}
}

// parse_stream parses all YAML 1.2 documents from src. Caller frees with stream_destroy.
@(require_results)
parse_stream :: proc(
	src: string,
	opts := OPTS_DEFAULT,
	allocator := context.allocator,
) -> (stream: Stream, err: Error) {
	if serr := check_input_size(u64(len(src)), opts.max_size); serr.code != .None {
		return {}, serr
	}
	stream = Stream{
		src       = src,
		docs      = make([dynamic]Document, 0, 4, allocator),
		allocator = allocator,
	}
	scanner := scanner_init(src, opts, allocator)
	defer scanner_destroy(&scanner)
	parser := yaml_parser_init(&scanner, allocator)
	defer yaml_parser_destroy(&parser)

	for {
		d, has_doc := parse_document_internal(&scanner, &parser, opts, allocator)
		if !has_doc {
			if scanner.err.code != .None {
				stream_destroy(&stream)
				return {}, scanner.err
			}
			break
		}
		append(&stream.docs, d)
		if parser.state == .End || .Stream_End_Produced in scanner.flags {
			break
		}
	}
	return stream, {}
}
