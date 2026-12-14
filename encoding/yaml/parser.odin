// YAML 1.2 event parser state machine [9] for onaz:encoding/yaml,
// ported from cyaml's cyaml_parser.c.
package yaml

import "base:runtime"

@(private)
Parse_State :: enum u8 {
	Stream_Start = 0,
	Implicit_Doc_Start,
	Doc_Start,
	Doc_Content,
	Doc_End,
	Block_Node,
	Block_Node_Or_Indentless_Seq,
	Flow_Node,
	Block_Seq_First_Entry,
	Block_Seq_Entry,
	Indentless_Seq_Entry,
	Block_Map_First_Key,
	Block_Map_Key,
	Block_Map_Value,
	Flow_Seq_First_Entry,
	Flow_Seq_Entry,
	Flow_Seq_Entry_Map_Key,
	Flow_Seq_Entry_Map_Value,
	Flow_Seq_Entry_Map_End,
	Flow_Map_First_Key,
	Flow_Map_Key,
	Flow_Map_Value,
	Flow_Map_Empty_Value,
	End,
}

@(private)
Event_Kind :: enum u8 {
	None = 0,
	Stream_Start,
	Stream_End,
	Doc_Start,
	Doc_End,
	Alias,
	Scalar,
	Seq_Start,
	Seq_End,
	Map_Start,
	Map_End,
}

@(private)
Event :: struct {
	kind:            Event_Kind,
	anchor:          Span,
	tag:             Span,
	value:           Span,
	style:           Scalar_Style,
	chomp:           Chomp,
	indent:          u8,
	leading_breaks:  u8,
	trailing_breaks: u8,
	scalar_flags:    Scalar_Flags,
	implicit:        bool,
	block:           bool,
	tab_sep:         bool,
}

@(private)
Yaml_Parser :: struct {
	scanner: ^Scanner,
	state:   Parse_State,
	states:  [dynamic]Parse_State,
}

@(private, require_results)
yaml_parser_init :: proc(scanner: ^Scanner, alloc: runtime.Allocator) -> Yaml_Parser {
	return Yaml_Parser{
		scanner = scanner,
		state   = .Stream_Start,
		states  = make([dynamic]Parse_State, 0, 16, alloc),
	}
}

@(private)
yaml_parser_destroy :: proc(p: ^Yaml_Parser) {
	delete(p.states)
}

@(private, require_results)
empty_span_from :: proc(tok: ^Scan_Token) -> Span {
	if tok == nil {
		return {}
	}
	return Span{
		off        = tok.span.off,
		start_line = tok.span.start_line,
		start_col  = tok.span.start_col,
		end_line   = tok.span.start_line,
		end_col    = tok.span.start_col,
	}
}

@(private)
push_state :: proc(p: ^Yaml_Parser, st: Parse_State) {
	append(&p.states, st)
}

@(private, require_results)
pop_state :: proc(p: ^Yaml_Parser) -> Parse_State {
	if len(p.states) > 0 {
		return pop(&p.states)
	}
	return .End
}

@(private, require_results)
parse_stream_start :: proc(p: ^Yaml_Parser) -> (Event, bool) {
	tok := peek_token(p.scanner)
	if tok == nil || tok.kind != .Stream_Start {
		set_synerr(p.scanner, .Expected_Stream_Start)
		return {}, false
	}
	skip_token(p.scanner)
	p.state = .Implicit_Doc_Start
	return Event{kind = .Stream_Start}, true
}

@(private, require_results)
parse_doc_start :: proc(p: ^Yaml_Parser, implicit: bool) -> (Event, bool) {
	tok := peek_token(p.scanner)
	if tok == nil {
		return {}, false
	}
	saw_doc_end := false
	for tok.kind == .Doc_End {
		saw_doc_end = true
		skip_token(p.scanner)
		tok = peek_token(p.scanner)
		if tok == nil {
			return {}, false
		}
	}
	if (implicit || saw_doc_end) && tok.kind != .Doc_Start && tok.kind != .Stream_End {
		p.scanner.flags -= {.Directive_Seen}
		push_state(p, .Doc_End)
		p.state = .Block_Node
		return Event{kind = .Doc_Start, implicit = true}, true
	}
	if tok.kind == .Stream_End {
		if .Directive_Seen in p.scanner.flags {
			set_synerr(p.scanner, .Directive_Without_Doc)
			return {}, false
		}
		p.state = .End
		skip_token(p.scanner)
		return Event{kind = .Stream_End}, true
	}
	if tok.kind == .Doc_Start {
		tab_sep := tok.tab_sep
		skip_token(p.scanner)
		p.scanner.flags -= {.Directive_Seen}
		push_state(p, .Doc_End)
		p.state = .Doc_Content
		return Event{kind = .Doc_Start, implicit = false, tab_sep = tab_sep}, true
	}
	set_synerr(p.scanner, .Expected_Doc_Start)
	return {}, false
}

@(private, require_results)
parse_doc_content :: proc(p: ^Yaml_Parser) -> (Event, bool) {
	tok := peek_token(p.scanner)
	if tok == nil {
		return {}, false
	}
	if tok.kind == .Doc_Start || tok.kind == .Doc_End || tok.kind == .Stream_End {
		p.state = pop_state(p)
		return Event{kind = .Scalar, style = .Plain, value = empty_span_from(tok)}, true
	}
	return parse_node(p, true, false)
}

@(private, require_results)
parse_doc_end :: proc(p: ^Yaml_Parser) -> (Event, bool) {
	tok := peek_token(p.scanner)
	if tok == nil {
		return {}, false
	}
	implicit := true
	if tok.kind == .Doc_End {
		skip_token(p.scanner)
		implicit = false
		p.state = .Implicit_Doc_Start
	} else {
		p.state = .Doc_Start
	}
	return Event{kind = .Doc_End, implicit = implicit}, true
}

@(private, require_results)
validate_tag_handle :: proc(p: ^Yaml_Parser, tag: Span) -> bool {
	src := p.scanner.src
	t := src[tag.off : tag.off + tag.len]
	if len(t) <= 1 || t[0] != '!' || t[len(t) - 1] == '>' || t[1] == '<' {
		return true
	}
	handle_len := 1
	if t[1] == '!' {
		handle_len = 2
	} else {
		for i in 1 ..< len(t) {
			if t[i] == '!' {
				handle_len = i + 1
				break
			}
		}
	}
	if handle_len <= 2 || t[handle_len - 1] != '!' {
		return true
	}
	doc := p.scanner.doc
	if doc != nil {
		for i in 0 ..< int(doc.tag_count) {
			hs := span_slice(doc, doc.tags[i].handle)
			if hs == t[:handle_len] {
				return true
			}
		}
	}
	set_synerr(p.scanner, .Undefined_Tag_Handle)
	return false
}

@(private, require_results)
parse_node_properties :: proc(p: ^Yaml_Parser) -> (anchor, tag: Span, tok: ^Scan_Token, ok: bool) {
	tok = peek_token(p.scanner)
	if tok == nil {
		return {}, {}, nil, false
	}
	for tok != nil && (tok.kind == .Anchor || tok.kind == .Tag) {
		if tok.kind == .Anchor {
			if anchor.len > 0 {
				set_synerr(p.scanner, .Multiple_Anchors)
				return {}, {}, nil, false
			}
			anchor = tok.span
		} else {
			if tag.len > 0 {
				set_synerr(p.scanner, .Multiple_Tags)
				return {}, {}, nil, false
			}
			tag = tok.span
			if !validate_tag_handle(p, tag) {
				return {}, {}, nil, false
			}
		}
		skip_token(p.scanner)
		tok = peek_token(p.scanner)
	}
	if tok == nil {
		return {}, {}, nil, false
	}
	return anchor, tag, tok, true
}

@(private, require_results)
parse_node :: proc(p: ^Yaml_Parser, block, indentless_seq: bool) -> (Event, bool) {
	tok := peek_token(p.scanner)
	if tok == nil {
		return {}, false
	}
	if tok.kind == .Alias {
		p.state = pop_state(p)
		ev := Event{kind = .Alias, anchor = tok.span}
		skip_token(p.scanner)
		return ev, true
	}

	anchor, tag, ntok, pok := parse_node_properties(p)
	if !pok {
		return {}, false
	}
	if indentless_seq && ntok.kind == .Block_Entry {
		p.state = .Indentless_Seq_Entry
		return Event{kind = .Seq_Start, anchor = anchor, tag = tag, value = empty_span_from(ntok), block = true}, true
	}
	if block && ntok.kind == .Block_Seq_Start {
		push_state(p, pop_state(p))
		p.state = .Block_Seq_First_Entry
		sp := empty_span_from(ntok)
		skip_token(p.scanner)
		return Event{kind = .Seq_Start, anchor = anchor, tag = tag, value = sp, block = true}, true
	}
	if block && ntok.kind == .Block_Map_Start {
		push_state(p, pop_state(p))
		p.state = .Block_Map_First_Key
		sp := empty_span_from(ntok)
		skip_token(p.scanner)
		return Event{kind = .Map_Start, anchor = anchor, tag = tag, value = sp, block = true}, true
	}
	if ntok.kind == .Flow_Seq_Start {
		push_state(p, pop_state(p))
		p.state = .Flow_Seq_First_Entry
		ev := Event{
			kind   = .Seq_Start,
			anchor = anchor,
			tag    = tag,
			value  = Span{start_line = ntok.span.start_line, start_col = ntok.span.start_col},
			block  = false,
		}
		skip_token(p.scanner)
		return ev, true
	}
	if ntok.kind == .Flow_Map_Start {
		push_state(p, pop_state(p))
		p.state = .Flow_Map_First_Key
		ev := Event{
			kind   = .Map_Start,
			anchor = anchor,
			tag    = tag,
			value  = Span{start_line = ntok.span.start_line, start_col = ntok.span.start_col},
			block  = false,
		}
		skip_token(p.scanner)
		return ev, true
	}
	if ntok.kind == .Scalar {
		p.state = pop_state(p)
		ev := Event{
			kind            = .Scalar,
			anchor          = anchor,
			tag             = tag,
			value           = ntok.span,
			style           = ntok.style,
			chomp           = ntok.chomp,
			indent          = ntok.indent,
			leading_breaks  = ntok.leading_breaks,
			trailing_breaks = ntok.trailing_breaks,
		}
		skip_token(p.scanner)
		return ev, true
	}
	#partial switch ntok.kind {
	case .Block_End, .Block_Entry, .Flow_Seq_End, .Flow_Map_End, .Flow_Entry, .Doc_End, .Doc_Start, .Stream_End, .Key, .Value:
		p.state = pop_state(p)
		return Event{kind = .Scalar, anchor = anchor, tag = tag, value = empty_span_from(ntok), style = .Plain}, true
	}
	set_synerr(p.scanner, .Expected_Node)
	return {}, false
}

@(private, require_results)
parse_block_seq_entry :: proc(p: ^Yaml_Parser) -> (Event, bool) {
	tok := peek_token(p.scanner)
	if tok == nil {
		return {}, false
	}
	if tok.kind == .Block_Entry {
		skip_token(p.scanner)
		tok = peek_token(p.scanner)
		if tok == nil {
			return {}, false
		}
		if tok.kind != .Block_Entry && tok.kind != .Block_End {
			push_state(p, .Block_Seq_Entry)
			return parse_node(p, true, false)
		}
		p.state = .Block_Seq_Entry
		return Event{kind = .Scalar, style = .Plain, value = empty_span_from(tok)}, true
	}
	if tok.kind == .Block_End {
		p.state = pop_state(p)
		skip_token(p.scanner)
		return Event{kind = .Seq_End}, true
	}
	set_synerr(p.scanner, .Expected_Block_Entry)
	return {}, false
}

@(private, require_results)
parse_indentless_seq_entry :: proc(p: ^Yaml_Parser) -> (Event, bool) {
	tok := peek_token(p.scanner)
	if tok == nil {
		return {}, false
	}
	if tok.kind == .Block_Entry {
		skip_token(p.scanner)
		tok = peek_token(p.scanner)
		if tok == nil {
			return {}, false
		}
		if tok.kind != .Block_Entry && tok.kind != .Key && tok.kind != .Value && tok.kind != .Block_End {
			push_state(p, .Indentless_Seq_Entry)
			return parse_node(p, true, false)
		}
		p.state = .Indentless_Seq_Entry
		return Event{kind = .Scalar, style = .Plain, value = empty_span_from(tok)}, true
	}
	p.state = pop_state(p)
	return Event{kind = .Seq_End}, true
}

@(private, require_results)
parse_block_map_key :: proc(p: ^Yaml_Parser) -> (Event, bool) {
	tok := peek_token(p.scanner)
	if tok == nil {
		return {}, false
	}
	if tok.kind == .Key {
		skip_token(p.scanner)
		tok = peek_token(p.scanner)
		if tok == nil {
			return {}, false
		}
		if tok.kind != .Key && tok.kind != .Value && tok.kind != .Block_End {
			push_state(p, .Block_Map_Value)
			return parse_node(p, true, true)
		}
		p.state = .Block_Map_Value
		return Event{kind = .Scalar, style = .Plain, value = empty_span_from(tok)}, true
	}
	if tok.kind == .Value {
		p.state = .Block_Map_Value
		return Event{kind = .Scalar, style = .Plain, value = empty_span_from(tok)}, true
	}
	if tok.kind == .Block_End {
		p.state = pop_state(p)
		skip_token(p.scanner)
		return Event{kind = .Map_End}, true
	}
	set_synerr(p.scanner, .Expected_Map_Key)
	return {}, false
}

@(private, require_results)
parse_block_map_value :: proc(p: ^Yaml_Parser) -> (Event, bool) {
	tok := peek_token(p.scanner)
	if tok == nil {
		return {}, false
	}
	if tok.kind == .Value {
		skip_token(p.scanner)
		tok = peek_token(p.scanner)
		if tok == nil {
			return {}, false
		}
		if tok.kind != .Key && tok.kind != .Value && tok.kind != .Block_End {
			push_state(p, .Block_Map_Key)
			return parse_node(p, true, true)
		}
	}
	p.state = .Block_Map_Key
	return Event{kind = .Scalar, style = .Plain, value = empty_span_from(tok)}, true
}

@(private, require_results)
parse_flow_seq_entry :: proc(p: ^Yaml_Parser, first: bool) -> (Event, bool) {
	tok := peek_token(p.scanner)
	if tok == nil {
		return {}, false
	}
	if first && tok.kind == .Flow_Entry {
		set_synerr(p.scanner, .Leading_Comma)
		return {}, false
	}
	if !first {
		if tok.kind == .Flow_Entry {
			skip_token(p.scanner)
			tok = peek_token(p.scanner)
			if tok == nil {
				return {}, false
			}
			if tok.kind == .Flow_Entry {
				set_synerr(p.scanner, .Empty_Flow_Entry)
				return {}, false
			}
		} else if tok.kind != .Flow_Seq_End {
			set_synerr(p.scanner, .Expected_Flow_Seq_Sep)
			return {}, false
		}
	}
	if tok.kind == .Key {
		p.state = .Flow_Seq_Entry_Map_Key
		skip_token(p.scanner)
		return Event{kind = .Map_Start, block = false}, true
	}
	if tok.kind != .Flow_Seq_End {
		push_state(p, .Flow_Seq_Entry)
		return parse_node(p, false, false)
	}
	p.state = pop_state(p)
	ev := Event{
		kind  = .Seq_End,
		value = Span{end_line = tok.span.end_line, end_col = tok.span.end_col},
	}
	skip_token(p.scanner)
	return ev, true
}

@(private, require_results)
parse_flow_seq_entry_map_key :: proc(p: ^Yaml_Parser) -> (Event, bool) {
	tok := peek_token(p.scanner)
	if tok == nil {
		return {}, false
	}
	if tok.kind != .Value && tok.kind != .Flow_Entry && tok.kind != .Flow_Seq_End {
		push_state(p, .Flow_Seq_Entry_Map_Value)
		return parse_node(p, false, false)
	}
	p.state = .Flow_Seq_Entry_Map_Value
	return Event{kind = .Scalar, style = .Plain, value = empty_span_from(tok)}, true
}

@(private, require_results)
parse_flow_seq_entry_map_value :: proc(p: ^Yaml_Parser) -> (Event, bool) {
	tok := peek_token(p.scanner)
	if tok == nil {
		return {}, false
	}
	if tok.kind == .Value {
		skip_token(p.scanner)
		tok = peek_token(p.scanner)
		if tok == nil {
			return {}, false
		}
		if tok.kind != .Flow_Entry && tok.kind != .Flow_Seq_End {
			push_state(p, .Flow_Seq_Entry_Map_End)
			return parse_node(p, false, false)
		}
	}
	p.state = .Flow_Seq_Entry_Map_End
	return Event{kind = .Scalar, style = .Plain, value = empty_span_from(tok)}, true
}

@(private, require_results)
parse_flow_map_key :: proc(p: ^Yaml_Parser, first: bool) -> (Event, bool) {
	tok := peek_token(p.scanner)
	if tok == nil {
		return {}, false
	}
	if first && tok.kind == .Flow_Entry {
		set_synerr(p.scanner, .Leading_Comma)
		return {}, false
	}
	if !first {
		if tok.kind == .Flow_Entry {
			skip_token(p.scanner)
			tok = peek_token(p.scanner)
			if tok == nil {
				return {}, false
			}
			if tok.kind == .Flow_Entry {
				set_synerr(p.scanner, .Empty_Flow_Entry)
				return {}, false
			}
		} else if tok.kind != .Flow_Map_End {
			set_synerr(p.scanner, .Expected_Flow_Map_Sep)
			return {}, false
		}
	}
	if tok.kind == .Key {
		skip_token(p.scanner)
		tok = peek_token(p.scanner)
		if tok == nil {
			return {}, false
		}
		if tok.kind != .Value && tok.kind != .Flow_Entry && tok.kind != .Flow_Map_End {
			push_state(p, .Flow_Map_Value)
			return parse_node(p, false, false)
		}
		p.state = .Flow_Map_Value
		return Event{kind = .Scalar, style = .Plain, value = empty_span_from(tok)}, true
	}
	if tok.kind != .Flow_Map_End {
		push_state(p, .Flow_Map_Empty_Value)
		return parse_node(p, false, false)
	}
	p.state = pop_state(p)
	ev := Event{
		kind  = .Map_End,
		value = Span{end_line = tok.span.end_line, end_col = tok.span.end_col},
	}
	skip_token(p.scanner)
	return ev, true
}

@(private, require_results)
parse_flow_map_value :: proc(p: ^Yaml_Parser) -> (Event, bool) {
	tok := peek_token(p.scanner)
	if tok == nil {
		return {}, false
	}
	if tok.kind == .Value {
		skip_token(p.scanner)
		tok = peek_token(p.scanner)
		if tok == nil {
			return {}, false
		}
		if tok.kind != .Flow_Entry && tok.kind != .Flow_Map_End {
			push_state(p, .Flow_Map_Key)
			return parse_node(p, false, false)
		}
	}
	p.state = .Flow_Map_Key
	ev := Event{kind = .Scalar, style = .Plain, value = empty_span_from(tok)}
	return ev, true
}

@(private, require_results)
parse_event :: proc(p: ^Yaml_Parser) -> (Event, bool) {
	switch p.state {
	case .Stream_Start:
		return parse_stream_start(p)
	case .Implicit_Doc_Start:
		return parse_doc_start(p, true)
	case .Doc_Start:
		return parse_doc_start(p, false)
	case .Doc_Content:
		return parse_doc_content(p)
	case .Doc_End:
		return parse_doc_end(p)
	case .Block_Node:
		return parse_node(p, true, false)
	case .Block_Node_Or_Indentless_Seq:
		return parse_node(p, true, true)
	case .Flow_Node:
		return parse_node(p, false, false)
	case .Block_Seq_First_Entry, .Block_Seq_Entry:
		return parse_block_seq_entry(p)
	case .Indentless_Seq_Entry:
		return parse_indentless_seq_entry(p)
	case .Block_Map_First_Key, .Block_Map_Key:
		return parse_block_map_key(p)
	case .Block_Map_Value:
		return parse_block_map_value(p)
	case .Flow_Seq_First_Entry:
		return parse_flow_seq_entry(p, true)
	case .Flow_Seq_Entry:
		return parse_flow_seq_entry(p, false)
	case .Flow_Seq_Entry_Map_Key:
		return parse_flow_seq_entry_map_key(p)
	case .Flow_Seq_Entry_Map_Value:
		return parse_flow_seq_entry_map_value(p)
	case .Flow_Seq_Entry_Map_End:
		p.state = .Flow_Seq_Entry
		return Event{kind = .Map_End}, true
	case .Flow_Map_First_Key:
		return parse_flow_map_key(p, true)
	case .Flow_Map_Key:
		return parse_flow_map_key(p, false)
	case .Flow_Map_Value, .Flow_Map_Empty_Value:
		return parse_flow_map_value(p)
	case .End:
		return Event{kind = .None}, true
	}
	return {}, false
}
