// Recursive-descent YAML 1.2 DOM builder (consumes lexer.odin tokens,
// resolves &anchor / *alias with cycle detection, resolves `<<` merges,
// and supports multi-document streams).
package yaml

import "base:runtime"
import "core:strings"

MAX_NESTING :: 128

@(private = "file")
Parser :: struct {
	tokens:    []Token,
	idx:       int,
	alloc:     runtime.Allocator,
	anchors:   map[string]^Node,
	resolving: map[string]bool,
	depth:     int,
}

// parse parses the first YAML document from src. Caller frees with document_destroy.
@(require_results)
parse :: proc(src: string, allocator := context.allocator) -> (Document, Error) {
	s, serr := parse_stream(src, allocator)
	if serr.kind != .None {
		return {}, serr
	}
	if len(s.docs) == 0 {
		stream_destroy(&s)
		n, merr := alloc_null_node({}, allocator)
		if merr.kind != .None {
			return {}, merr
		}
		return Document{root = n, allocator = allocator}, {}
	}
	doc := s.docs[0]
	for i in 1 ..< len(s.docs) {
		document_destroy(&s.docs[i])
	}
	delete(s.docs, allocator)
	return doc, {}
}

// parse_stream parses all YAML documents (`---` / `...`) from src.
@(require_results)
parse_stream :: proc(src: string, allocator := context.allocator) -> (Stream, Error) {
	tokens, lerr := lex_tokens(src, allocator)
	if lerr.kind != .None {
		return {}, lerr
	}
	defer free_tokens(tokens, allocator)

	p := Parser{tokens = tokens, idx = 0, alloc = allocator}
	if p_peek(&p).kind == .Stream_Start {
		p.idx += 1
	}

	docs := make([dynamic]Document, 0, 2, allocator)
	ok := false
	defer if !ok {
		for i in 0 ..< len(docs) {
			document_destroy(&docs[i])
		}
		delete(docs)
	}

	for p_peek(&p).kind != .Stream_End {
		if p_peek(&p).kind == .Doc_End {
			p.idx += 1
			continue
		}
		explicit := false
		if p_peek(&p).kind == .Doc_Start {
			explicit = true
			p.idx += 1
		}
		if !explicit && p_peek(&p).kind == .Stream_End {
			break
		}
		p.anchors = make(map[string]^Node, 16, context.temp_allocator)
		p.resolving = make(map[string]bool, 8, context.temp_allocator)

		root: ^Node
		rerr: Error
		if p_peek(&p).kind == .Doc_End || p_peek(&p).kind == .Doc_Start || p_peek(&p).kind == .Stream_End {
			root, rerr = alloc_null_node(p_peek(&p).mark, allocator)
		} else {
			root, rerr = parse_node(&p)
		}
		if rerr.kind != .None {
			return {}, rerr
		}
		append(&docs, Document{root = root, allocator = allocator})
		if p_peek(&p).kind == .Doc_End {
			p.idx += 1
		}
	}

	ok = true
	return Stream{docs = docs[:], allocator = allocator}, {}
}

@(private = "file")
p_peek :: proc(p: ^Parser) -> Token {
	if p.idx >= len(p.tokens) {
		return Token{kind = .Stream_End}
	}
	return p.tokens[p.idx]
}

@(private = "file", require_results)
alloc_node :: proc(kind: Node_Kind, m: Mark, alloc: runtime.Allocator) -> (^Node, Error) {
	n, aerr := new(Node, alloc)
	if aerr != nil || n == nil {
		return nil, Error{kind = .Alloc_Failed, mark = m, message = "out of memory"}
	}
	n.kind = kind
	n.mark = m
	return n, {}
}

@(private = "file", require_results)
alloc_null_node :: proc(m: Mark, alloc: runtime.Allocator) -> (^Node, Error) {
	return alloc_node(.Null, m, alloc)
}

@(private = "file", require_results)
parse_node :: proc(p: ^Parser) -> (^Node, Error) {
	p.depth += 1
	defer p.depth -= 1
	if p.depth > MAX_NESTING {
		return nil, Error{kind = .Nesting_Limit, mark = p_peek(p).mark, message = "YAML nesting depth limit exceeded"}
	}

	tag := ""
	anchor := ""
	start_mark := p_peek(p).mark
	for {
		tok := p_peek(p)
		if tok.kind == .Anchor && len(anchor) == 0 {
			anchor = tok.text
			p.idx += 1
		} else if tok.kind == .Tag && len(tag) == 0 {
			tag = tok.text
			p.idx += 1
		} else {
			break
		}
	}

	tok := p_peek(p)
	if tok.kind == .Alias {
		if len(anchor) > 0 || len(tag) > 0 {
			return nil, Error{kind = .Unexpected_Token, mark = tok.mark, message = "alias cannot have anchor or tag"}
		}
		p.idx += 1
		target, found := p.anchors[tok.text]
		if !found {
			return nil, Error{kind = .Unknown_Alias, mark = tok.mark, message = "unknown YAML alias"}
		}
		if tok.text in p.resolving {
			return nil, Error{kind = .Cyclic_Alias, mark = tok.mark, message = "cyclic YAML alias"}
		}
		p.resolving[tok.text] = true
		defer delete_key(&p.resolving, tok.text)
		return clone_node(target, p.alloc)
	}

	n: ^Node
	nerr: Error
	#partial switch tok.kind {
	case .Block_Seq_Start:
		n, nerr = parse_block_seq(p, start_mark)
	case .Block_Map_Start:
		n, nerr = parse_block_map(p, start_mark)
	case .Flow_Seq_Start:
		n, nerr = parse_flow_seq(p, start_mark)
	case .Flow_Map_Start:
		n, nerr = parse_flow_map(p, start_mark)
	case .Scalar:
		p.idx += 1
		n, nerr = alloc_node(.Null, tok.mark, p.alloc)
		if nerr.kind == .None {
			if rerr := resolve_scalar(tok.text, tok.style, tag, n, p.alloc); rerr.kind != .None {
				node_destroy(n, p.alloc)
				return nil, rerr
			}
		}
	case .Block_End, .Block_Entry, .Flow_Seq_End, .Flow_Map_End, .Flow_Entry, .Value, .Key, .Doc_Start, .Doc_End, .Stream_End:
		n, nerr = alloc_null_node(tok.mark, p.alloc)
	case:
		return nil, Error{kind = .Unexpected_Token, mark = tok.mark, message = "unexpected YAML token"}
	}
	if nerr.kind != .None {
		return nil, nerr
	}

	if len(tag) > 0 {
		ct, cerr := strings.clone(tag, p.alloc)
		if cerr != nil {
			node_destroy(n, p.alloc)
			return nil, Error{kind = .Alloc_Failed, mark = start_mark, message = "out of memory"}
		}
		n.tag = ct
	}
	if len(anchor) > 0 {
		ca, cerr := strings.clone(anchor, p.alloc)
		if cerr != nil {
			node_destroy(n, p.alloc)
			return nil, Error{kind = .Alloc_Failed, mark = start_mark, message = "out of memory"}
		}
		n.anchor = ca
		p.anchors[anchor] = n
	}
	return n, {}
}

@(private = "file", require_results)
parse_block_seq :: proc(p: ^Parser, m: Mark) -> (^Node, Error) {
	p.idx += 1
	items := make([dynamic]^Node, 0, 8, p.alloc)
	ok := false
	defer if !ok {
		for ch in items { node_destroy(ch, p.alloc) }
		delete(items)
	}
	for p_peek(p).kind != .Block_End && p_peek(p).kind != .Stream_End {
		if p_peek(p).kind != .Block_Entry {
			return nil, Error{kind = .Unexpected_Token, mark = p_peek(p).mark, message = "expected '-' in block sequence"}
		}
		p.idx += 1
		ch: ^Node
		cerr: Error
		if p_peek(p).kind == .Block_Entry || p_peek(p).kind == .Block_End {
			ch, cerr = alloc_null_node(p_peek(p).mark, p.alloc)
		} else {
			ch, cerr = parse_node(p)
		}
		if cerr.kind != .None {
			return nil, cerr
		}
		append(&items, ch)
	}
	if p_peek(p).kind == .Block_End {
		p.idx += 1
	}
	n, nerr := alloc_node(.Sequence, m, p.alloc)
	if nerr.kind != .None {
		return nil, nerr
	}
	n.seq = items[:]
	ok = true
	return n, {}
}

@(private = "file", require_results)
parse_block_map :: proc(p: ^Parser, m: Mark) -> (^Node, Error) {
	p.idx += 1
	pairs := make([dynamic]Map_Entry, 0, 8, p.alloc)
	ok := false
	defer if !ok {
		for pr in pairs {
			node_destroy(pr.key, p.alloc)
			node_destroy(pr.value, p.alloc)
		}
		delete(pairs)
	}
	for p_peek(p).kind != .Block_End && p_peek(p).kind != .Stream_End {
		if p_peek(p).kind != .Key && p_peek(p).kind != .Value {
			return nil, Error{kind = .Unexpected_Token, mark = p_peek(p).mark, message = "expected mapping key"}
		}
		k: ^Node
		kerr: Error
		if p_peek(p).kind == .Key {
			p.idx += 1
			if p_peek(p).kind == .Value || p_peek(p).kind == .Block_End {
				k, kerr = alloc_null_node(p_peek(p).mark, p.alloc)
			} else {
				k, kerr = parse_node(p)
			}
		} else {
			k, kerr = alloc_null_node(p_peek(p).mark, p.alloc)
		}
		if kerr.kind != .None {
			return nil, kerr
		}

		v: ^Node
		verr: Error
		if p_peek(p).kind == .Value {
			p.idx += 1
			if p_peek(p).kind == .Key || p_peek(p).kind == .Block_End || p_peek(p).kind == .Doc_Start || p_peek(p).kind == .Doc_End {
				v, verr = alloc_null_node(p_peek(p).mark, p.alloc)
			} else {
				v, verr = parse_node(p)
			}
		} else {
			v, verr = alloc_null_node(p_peek(p).mark, p.alloc)
		}
		if verr.kind != .None {
			node_destroy(k, p.alloc)
			return nil, verr
		}
		append(&pairs, Map_Entry{key = k, value = v})
	}
	if p_peek(p).kind == .Block_End {
		p.idx += 1
	}
	merged, merr := resolve_merges(pairs[:], m, p.alloc)
	if merr.kind != .None {
		return nil, merr
	}
	n, nerr := alloc_node(.Mapping, m, p.alloc)
	if nerr.kind != .None {
		return nil, nerr
	}
	n.pairs = merged
	ok = true
	return n, {}
}

@(private = "file", require_results)
parse_flow_seq :: proc(p: ^Parser, m: Mark) -> (^Node, Error) {
	p.idx += 1
	items := make([dynamic]^Node, 0, 8, p.alloc)
	ok := false
	defer if !ok {
		for ch in items { node_destroy(ch, p.alloc) }
		delete(items)
	}
	for p_peek(p).kind != .Flow_Seq_End && p_peek(p).kind != .Stream_End {
		ch, cerr := parse_node(p)
		if cerr.kind != .None {
			return nil, cerr
		}
		append(&items, ch)
		if p_peek(p).kind == .Flow_Entry {
			p.idx += 1
			continue
		}
		break
	}
	if p_peek(p).kind != .Flow_Seq_End {
		return nil, Error{kind = .Unexpected_Token, mark = p_peek(p).mark, message = "expected ']' closing flow sequence"}
	}
	p.idx += 1
	n, nerr := alloc_node(.Sequence, m, p.alloc)
	if nerr.kind != .None {
		return nil, nerr
	}
	n.seq = items[:]
	ok = true
	return n, {}
}

@(private = "file", require_results)
parse_flow_map :: proc(p: ^Parser, m: Mark) -> (^Node, Error) {
	p.idx += 1
	pairs := make([dynamic]Map_Entry, 0, 8, p.alloc)
	ok := false
	defer if !ok {
		for pr in pairs {
			node_destroy(pr.key, p.alloc)
			node_destroy(pr.value, p.alloc)
		}
		delete(pairs)
	}
	for p_peek(p).kind != .Flow_Map_End && p_peek(p).kind != .Stream_End {
		if p_peek(p).kind == .Key {
			p.idx += 1
		}
		k, kerr := parse_node(p)
		if kerr.kind != .None {
			return nil, kerr
		}
		v: ^Node
		verr: Error
		if p_peek(p).kind == .Value {
			p.idx += 1
			if p_peek(p).kind == .Flow_Entry || p_peek(p).kind == .Flow_Map_End {
				v, verr = alloc_null_node(p_peek(p).mark, p.alloc)
			} else {
				v, verr = parse_node(p)
			}
		} else {
			v, verr = alloc_null_node(p_peek(p).mark, p.alloc)
		}
		if verr.kind != .None {
			node_destroy(k, p.alloc)
			return nil, verr
		}
		append(&pairs, Map_Entry{key = k, value = v})
		if p_peek(p).kind == .Flow_Entry {
			p.idx += 1
			continue
		}
		break
	}
	if p_peek(p).kind != .Flow_Map_End {
		return nil, Error{kind = .Unexpected_Token, mark = p_peek(p).mark, message = "expected '}' closing flow mapping"}
	}
	p.idx += 1
	merged, merr := resolve_merges(pairs[:], m, p.alloc)
	if merr.kind != .None {
		return nil, merr
	}
	n, nerr := alloc_node(.Mapping, m, p.alloc)
	if nerr.kind != .None {
		return nil, nerr
	}
	n.pairs = merged
	ok = true
	return n, {}
}

@(private = "file", require_results)
resolve_merges :: proc(raw: []Map_Entry, m: Mark, alloc: runtime.Allocator) -> ([]Map_Entry, Error) {
	has_merge := false
	for pr in raw {
		if pr.key != nil && pr.key.kind == .String && pr.key.sval == "<<" && pr.key.style == .Plain {
			has_merge = true
			break
		}
	}
	if !has_merge {
		return raw, {}
	}

	explicit := make([dynamic]Map_Entry, 0, len(raw), alloc)
	merged := make([dynamic]Map_Entry, 0, len(raw), alloc)
	seen := make(map[string]bool, len(raw) * 2, context.temp_allocator)
	ok := false
	defer if !ok {
		for pr in merged {
			node_destroy(pr.key, alloc)
			node_destroy(pr.value, alloc)
		}
		delete(merged)
		delete(explicit)
	}

	for pr in raw {
		if pr.key != nil && pr.key.kind == .String && pr.key.sval == "<<" && pr.key.style == .Plain {
			continue
		}
		append(&explicit, pr)
		if pr.key != nil && pr.key.kind == .String {
			seen[pr.key.sval] = true
		}
	}
	for pr in raw {
		if pr.key == nil || pr.key.kind != .String || pr.key.sval != "<<" || pr.key.style != .Plain {
			continue
		}
		if pr.value != nil && pr.value.kind == .Mapping {
			if cerr := copy_missing_pairs(pr.value, &seen, &merged, alloc); cerr.kind != .None {
				return nil, cerr
			}
		} else if pr.value != nil && pr.value.kind == .Sequence {
			for item in pr.value.seq {
				if item != nil && item.kind == .Mapping {
					if cerr := copy_missing_pairs(item, &seen, &merged, alloc); cerr.kind != .None {
						return nil, cerr
					}
				} else {
					return nil, Error{kind = .Unexpected_Token, mark = m, message = "YAML merge '<<' expects mapping or sequence of mappings"}
				}
			}
		} else {
			return nil, Error{kind = .Unexpected_Token, mark = m, message = "YAML merge '<<' expects mapping or sequence of mappings"}
		}
	}
	for pr in raw {
		if pr.key != nil && pr.key.kind == .String && pr.key.sval == "<<" && pr.key.style == .Plain {
			node_destroy(pr.key, alloc)
			node_destroy(pr.value, alloc)
		}
	}
	for ep in explicit {
		append(&merged, ep)
	}
	delete(explicit)
	delete(raw, alloc)
	ok = true
	return merged[:], {}
}

@(private = "file", require_results)
copy_missing_pairs :: proc(src_map: ^Node, seen: ^map[string]bool, out: ^[dynamic]Map_Entry, alloc: runtime.Allocator) -> Error {
	for mp in src_map.pairs {
		if mp.key != nil && mp.key.kind == .String && mp.key.sval in seen^ {
			continue
		}
		ck, kerr := clone_node(mp.key, alloc)
		if kerr.kind != .None {
			return kerr
		}
		cv, verr := clone_node(mp.value, alloc)
		if verr.kind != .None {
			node_destroy(ck, alloc)
			return verr
		}
		if ck.kind == .String {
			seen^[ck.sval] = true
		}
		append(out, Map_Entry{key = ck, value = cv})
	}
	return {}
}

@(private = "file", require_results)
clone_node :: proc(src: ^Node, alloc: runtime.Allocator) -> (^Node, Error) {
	if src == nil {
		return nil, {}
	}
	n, nerr := alloc_node(src.kind, src.mark, alloc)
	if nerr.kind != .None {
		return nil, nerr
	}
	ok := false
	defer if !ok {
		node_destroy(n, alloc)
	}
	n.style = src.style
	n.bval = src.bval
	n.ival = src.ival
	n.fval = src.fval
	if len(src.tag) > 0 {
		n.tag, _ = strings.clone(src.tag, alloc)
	}
	if len(src.sval) > 0 {
		n.sval, _ = strings.clone(src.sval, alloc)
	}
	if src.kind == .Sequence && len(src.seq) > 0 {
		seq := make([]^Node, len(src.seq), alloc)
		for ch, i in src.seq {
			c, cerr := clone_node(ch, alloc)
			if cerr.kind != .None {
				n.seq = seq
				return nil, cerr
			}
			seq[i] = c
		}
		n.seq = seq
	}
	if src.kind == .Mapping && len(src.pairs) > 0 {
		pairs := make([]Map_Entry, len(src.pairs), alloc)
		for pr, i in src.pairs {
			ck, kerr := clone_node(pr.key, alloc)
			if kerr.kind != .None {
				n.pairs = pairs
				return nil, kerr
			}
			pairs[i].key = ck
			cv, verr := clone_node(pr.value, alloc)
			if verr.kind != .None {
				n.pairs = pairs
				return nil, verr
			}
			pairs[i].value = cv
		}
		n.pairs = pairs
	}
	ok = true
	return n, {}
}
