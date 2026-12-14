// YAML 1.2 composer [3.2] and public parse / parse_stream entry points
// for onaz:encoding/yaml, ported from cyaml's cyaml_parser.c.
package yaml

import "base:runtime"

@(private)
Composer :: struct {
	parser:  ^Yaml_Parser,
	doc:     ^Document,
	anchors: map[string]^Node,
	opts:    Parse_Opts,
}

@(private)
Frame_State :: enum u8 {
	Seq,
	Map_Key,
	Map_Val,
}

@(private)
Compose_Frame :: struct {
	node:        ^Node,
	pending_key: ^Node,
	state:       Frame_State,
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

	if evt.style == .Plain && .Explicit_Empty not_in evt.scalar_flags {
		s := span_slice(c.doc, evt.value)
		if len(s) == 0 || s == "~" || ascii_ieq(s, "null") {
			node.kind = .Null
		}
	}
	register_anchor(c, evt.anchor, node)
	return node, true
}

@(private, require_results)
compose_alias :: proc(c: ^Composer, evt: ^Event) -> (^Node, bool) {
	node, ok := pool_alloc(c.doc)
	if !ok {
		return nil, false
	}
	node.kind = .Alias
	node.anchor = evt.anchor
	node.alias_target = c.anchors[span_slice(c.doc, evt.anchor)] or_else nil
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
attach_child :: proc(doc: ^Document, frame: ^Compose_Frame, child: ^Node) -> bool {
	switch frame.state {
	case .Seq:
		return seq_push(doc, frame.node, child)
	case .Map_Key:
		frame.pending_key = child
		frame.state = .Map_Val
		return true
	case .Map_Val:
		ok := map_append_pair(doc, frame.node, frame.pending_key, child)
		frame.pending_key = nil
		frame.state = .Map_Key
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
	defer delete(stack)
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
			completed := pop(&stack).node
			if len(stack) == 0 {
				return completed, true
			}
			parent := &stack[len(stack) - 1]
			if !attach_child(c.doc, parent, completed) {
				set_synerr(c.parser.scanner, .No_Mem)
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
		} else if !attach_child(c.doc, frame, node) {
			set_synerr(c.parser.scanner, .No_Mem)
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
		mode         = .Parsing,
		borrowed_src = scanner.src,
		version      = Version_Tag{major = 1, minor = 2},
		allocator    = alloc,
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

	end_evt, end_ok := parse_event(parser)
	if end_ok && end_evt.kind == .Doc_End && !end_evt.implicit {
		doc.flags += {.Doc_End}
	}
	scanner.doc = nil
	return doc, true
}

// parse parses the first YAML 1.2 document from src. Caller frees with document_destroy.
@(require_results)
parse :: proc(
	src: string,
	opts := OPTS_DEFAULT,
	allocator := context.allocator,
) -> (doc: Document, err: Error) {
	if opts.max_size > 0 && len(src) > int(opts.max_size) {
		return {}, Error{code = .Syntax, msg = "Source exceeds max_size"}
	}
	scanner := scanner_init(src, opts.spec, allocator)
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
			mode         = .Parsing,
			borrowed_src = src,
			version      = Version_Tag{major = 1, minor = 2},
			allocator    = allocator,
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
	if opts.max_size > 0 && len(src) > int(opts.max_size) {
		return {}, Error{code = .Syntax, msg = "Source exceeds max_size"}
	}
	stream = Stream{
		src       = src,
		docs      = make([dynamic]Document, 0, 4, allocator),
		allocator = allocator,
	}
	scanner := scanner_init(src, opts.spec, allocator)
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
