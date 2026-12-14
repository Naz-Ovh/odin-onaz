// YAML 1.2 document & stream emitter (emit / emit_node / stream_emit)
// for onaz:encoding/yaml, ported from cyaml's cyaml_emitter.c.
package yaml

import "base:runtime"
import "core:fmt"
import "core:strings"

@(private)
emit_comments_before_line :: proc(e: ^Emitter, line: u32, depth: int) {
	if !e.opts.preserve_comments || e.doc == nil {
		return
	}
	for e.comment_idx < len(e.doc.comments) {
		sp := e.doc.comments[e.comment_idx]
		if sp.start_line >= line {
			break
		}
		if emit_needs_nl(e) {
			strings.write_byte(&e.b, '\n')
		}
		emit_indent(e, depth)
		strings.write_string(&e.b, span_slice(e.doc, sp))
		e.comment_idx += 1
		e.last_line = sp.end_line
	}
}

@(private)
emit_inline_comment :: proc(e: ^Emitter, line: u32) {
	if !e.opts.preserve_comments || e.doc == nil {
		return
	}
	for e.comment_idx < len(e.doc.comments) {
		sp := e.doc.comments[e.comment_idx]
		if sp.start_line > line {
			break
		}
		if sp.start_line == line {
			strings.write_string(&e.b, "  ")
			strings.write_string(&e.b, span_slice(e.doc, sp))
			e.comment_idx += 1
			e.last_line = sp.end_line
			return
		}
		e.comment_idx += 1
	}
}

@(private)
emit_remaining_comments :: proc(e: ^Emitter, depth: int) {
	if !e.opts.preserve_comments || e.doc == nil {
		return
	}
	for e.comment_idx < len(e.doc.comments) {
		sp := e.doc.comments[e.comment_idx]
		if emit_needs_nl(e) {
			strings.write_byte(&e.b, '\n')
		}
		emit_indent(e, depth)
		strings.write_string(&e.b, span_slice(e.doc, sp))
		e.comment_idx += 1
	}
}

@(private)
emit_props :: proc(e: ^Emitter, n: ^Node) {
	if n.anchor.len > 0 {
		strings.write_byte(&e.b, '&')
		strings.write_string(&e.b, span_slice(e.doc, n.anchor))
		strings.write_byte(&e.b, ' ')
	}
	if n.tag.len > 0 {
		tag := span_slice(e.doc, n.tag)
		handle_len := 1
		if len(tag) > 1 && tag[0] == '!' && tag[1] != '<' {
			for i in 1 ..< len(tag) {
				if tag[i] == '!' {
					handle_len = i + 1
					break
				}
			}
			for td in e.doc.tags[:e.doc.tag_count] {
				if span_slice(e.doc, td.handle) == tag[:handle_len] {
					strings.write_string(&e.b, "!<")
					strings.write_string(&e.b, span_slice(e.doc, td.prefix))
					strings.write_string(&e.b, tag[handle_len:])
					strings.write_string(&e.b, "> ")
					return
				}
			}
		}
		strings.write_string(&e.b, tag)
		strings.write_byte(&e.b, ' ')
	}
}

@(private)
emit_compact_seq :: proc(e: ^Emitter, n: ^Node, depth: int) {
	for ch, i in n.seq {
		if i > 0 {
			strings.write_byte(&e.b, '\n')
			emit_indent(e, depth)
		}
		strings.write_string(&e.b, "- ")
		emit_node_impl(e, ch, depth + 1, false)
	}
}

@(private)
emit_block_seq :: proc(e: ^Emitter, n: ^Node, depth: int) {
	for item, i in n.seq {
		if item != nil && e.opts.preserve_comments {
			emit_comments_before_line(e, item.span.start_line, depth)
		}
		if i > 0 || (depth > 0 && emit_last(e) != '\n') {
			strings.write_byte(&e.b, '\n')
		}
		emit_indent(e, depth)
		strings.write_string(&e.b, "- ")
		emit_node_impl(e, item, depth + 1, false)
		if item != nil && e.opts.preserve_comments && item.kind == .Scalar {
			emit_inline_comment(e, item.span.end_line)
		}
	}
}

@(private)
emit_block_map_pair :: proc(e: ^Emitter, pair: Pair, idx, depth: int) {
	key, val := pair.key, pair.val
	if key != nil && e.opts.preserve_comments {
		emit_comments_before_line(e, key.span.start_line, depth)
	}
	just_after_dash := emit_prev(e) == '-' && emit_last(e) == ' '
	already_nl := emit_last(e) == '\n'
	if idx > 0 || (depth > 0 && !just_after_dash && !already_nl) {
		strings.write_byte(&e.b, '\n')
	}
	if idx > 0 || (!just_after_dash && (depth > 0 || already_nl)) {
		emit_indent(e, depth)
	}

	key_empty := key == nil || key.kind == .Null || key.kind == .None
	key_complex := key != nil && (key.kind == .Map || key.kind == .Seq)
	if key_complex {
		strings.write_string(&e.b, "? ")
		if key.kind == .Seq {
			emit_compact_seq(e, key, depth + 1)
		} else {
			emit_node_impl(e, key, depth, false)
		}
		strings.write_byte(&e.b, '\n')
		emit_indent(e, depth)
	} else if !key_empty {
		emit_node_impl(e, key, depth, false)
	}

	val_empty := val == nil || val.kind == .Null || val.kind == .None
	if !val_empty && val.kind == .Scalar && val.style == .Plain {
		vs, ok := scalar_string(e.doc, val, e.alloc)
		defer delete(vs, e.alloc)
		if ok && len(vs) == 0 {
			val_empty = true
		}
	}
	val_block := false
	if val != nil && (val.kind == .Map || val.kind == .Seq) {
		if val.coll != .Flow {
			val_block = true
		} else if !e.opts.preserve_style && !e.is_dump {
			cnt := len(val.map_pairs) if val.kind == .Map else len(val.seq)
			if cnt > 0 {
				val_block = true
			}
		}
	}

	if val_empty {
		strings.write_byte(&e.b, ':')
		return
	}
	if key_complex && val.kind == .Seq {
		strings.write_string(&e.b, ": ")
		emit_compact_seq(e, val, depth + 1)
	} else if val_block {
		val_has_props := val.anchor.len > 0 || val.tag.len > 0
		val_depth := depth if val.kind == .Seq else depth + 1
		if val_has_props {
			strings.write_string(&e.b, ": ")
			emit_props(e, val)
			strings.write_byte(&e.b, '\n')
			if val.kind == .Seq {
				emit_block_seq(e, val, val_depth)
			} else {
				for p, pi in val.map_pairs {
					emit_block_map_pair(e, p, pi, val_depth)
				}
			}
		} else {
			strings.write_string(&e.b, ":\n")
			emit_node_impl(e, val, val_depth, false)
		}
	} else {
		strings.write_string(&e.b, ": ")
		emit_node_impl(e, val, depth + 1, false)
	}

	if e.opts.preserve_comments && val != nil && val.kind == .Scalar {
		emit_inline_comment(e, val.span.end_line)
	}
}

@(private)
emit_node_impl :: proc(e: ^Emitter, n: ^Node, depth: int, skip_props: bool) {
	if n == nil || n.kind == .None {
		strings.write_string(&e.b, "null")
		return
	}
	switch n.kind {
	case .None:
		strings.write_string(&e.b, "null")
	case .Null:
		if !skip_props {
			emit_props(e, n)
		}
		strings.write_string(&e.b, "null")
	case .Scalar:
		if !skip_props {
			emit_props(e, n)
		}
		emit_scalar(e, n, depth)
	case .Seq:
		if !skip_props {
			emit_props(e, n)
		}
		use_flow := n.coll == .Flow || e.opts.coll == .Flow || len(n.seq) == 0
		convert_to_block := !e.opts.preserve_style && !e.is_dump && n.coll == .Flow && len(n.seq) > 0
		if convert_to_block || !use_flow {
			emit_block_seq(e, n, depth)
		} else {
			strings.write_byte(&e.b, '[')
			for ch, i in n.seq {
				if i > 0 {
					strings.write_string(&e.b, ", ")
				}
				emit_node_impl(e, ch, depth, false)
			}
			strings.write_byte(&e.b, ']')
		}
	case .Map:
		if !skip_props {
			emit_props(e, n)
		}
		use_flow := n.coll == .Flow || e.opts.coll == .Flow || len(n.map_pairs) == 0
		convert_to_block := !e.opts.preserve_style && !e.is_dump && n.coll == .Flow && len(n.map_pairs) > 0
		if convert_to_block || !use_flow {
			for p, i in n.map_pairs {
				emit_block_map_pair(e, p, i, depth)
			}
		} else {
			strings.write_byte(&e.b, '{')
			for p, i in n.map_pairs {
				if i > 0 {
					strings.write_string(&e.b, ", ")
				}
				emit_node_impl(e, p.key, depth, false)
				strings.write_string(&e.b, ": ")
				emit_node_impl(e, p.val, depth, false)
			}
			strings.write_byte(&e.b, '}')
		}
	case .Alias:
		strings.write_byte(&e.b, '*')
		strings.write_string(&e.b, span_slice(e.doc, n.anchor))
	}
}

@(private, require_results)
has_block_scalar_tabs :: proc(doc: ^Document, n: ^Node) -> bool {
	if n == nil {
		return false
	}
	#partial switch n.kind {
	case .Scalar:
		if (n.style == .Literal || n.style == .Folded) && n.span.len > 0 {
			for b in transmute([]u8)span_slice(doc, n.span) {
				if b == '\t' {
					return true
				}
			}
		}
	case .Seq:
		for ch in n.seq {
			if has_block_scalar_tabs(doc, ch) {
				return true
			}
		}
	case .Map:
		for p in n.map_pairs {
			if has_block_scalar_tabs(doc, p.key) || has_block_scalar_tabs(doc, p.val) {
				return true
			}
		}
	}
	return false
}

@(private, require_results)
has_folding_tabs_in_collection :: proc(doc: ^Document, n: ^Node) -> bool {
	if n == nil {
		return false
	}
	#partial switch n.kind {
	case .Scalar:
		if n.style == .Double && n.span.len > 0 {
			after_nl := false
			for c in transmute([]u8)span_slice(doc, n.span) {
				if c == '\n' || c == '\r' {
					after_nl = true
				} else if after_nl {
					if c == ' ' {
						continue
					}
					if c == '\t' {
						return true
					}
					after_nl = false
				}
			}
		}
	case .Seq:
		for ch in n.seq {
			if has_folding_tabs_in_collection(doc, ch) {
				return true
			}
		}
	case .Map:
		for p in n.map_pairs {
			if has_folding_tabs_in_collection(doc, p.key) || has_folding_tabs_in_collection(doc, p.val) {
				return true
			}
		}
	}
	return false
}

@(private, require_results)
block_scalar_needs_conversion :: proc(doc: ^Document, n: ^Node, alloc: runtime.Allocator) -> bool {
	if n == nil {
		return false
	}
	#partial switch n.kind {
	case .Scalar:
		if (n.style == .Literal || n.style == .Folded) && n.chomp != .Keep {
			s, ok := scalar_string(doc, n, alloc)
			defer delete(s, alloc)
			if ok {
				clen := len(s)
				for clen > 0 && s[clen - 1] == '\n' {
					clen -= 1
				}
				if clen > 0 && is_white(s[clen - 1]) {
					return true
				}
			}
		}
	case .Seq:
		for ch in n.seq {
			if block_scalar_needs_conversion(doc, ch, alloc) {
				return true
			}
		}
	case .Map:
		for p in n.map_pairs {
			if block_scalar_needs_conversion(doc, p.key, alloc) ||
				block_scalar_needs_conversion(doc, p.val, alloc) {
				return true
			}
		}
	}
	return false
}

@(private, require_results)
src_has_structural_tabs :: proc(src: string) -> bool {
	in_leading_ws := true
	in_block_scalar := false
	in_quoted := false
	quote_char := u8(0)
	block_indent, cur_indent: int

	for k := 0; k < len(src); k += 1 {
		c := src[k]
		if !in_block_scalar {
			if !in_quoted && (c == '"' || c == '\'') {
				in_quoted = true
				quote_char = c
				in_leading_ws = false
				continue
			} else if in_quoted && c == quote_char {
				if quote_char == '"' && k > 0 && src[k - 1] == '\\' {
					continue
				}
				in_quoted = false
				continue
			}
		}
		if in_quoted || c == '\n' {
			if c == '\n' {
				in_leading_ws = true
				cur_indent = 0
			} else {
				in_leading_ws = false
			}
			continue
		}
		if in_leading_ws {
			if c == ' ' {
				cur_indent += 1
			} else if c == '\t' {
				if !in_block_scalar || cur_indent < block_indent {
					return true
				}
				cur_indent += 1
			} else {
				if in_block_scalar && cur_indent < block_indent {
					in_block_scalar = false
				}
				in_leading_ws = false
			}
			continue
		}
		if (c == '|' || c == '>') && k + 1 < len(src) {
			for j in (k + 1) ..< len(src) {
				if src[j] == '\n' {
					in_block_scalar = true
					block_indent = 0
					for m in (j + 1) ..< len(src) {
						if src[m] == ' ' {
							block_indent += 1
						} else if src[m] == '\n' {
							block_indent = 0
						} else {
							break
						}
					}
					break
				}
				if src[j] != ' ' && src[j] != '+' && src[j] != '-' && !is_digit(src[j]) {
					break
				}
			}
		}
	}
	return false
}

// emit serializes a YAML Document to string. Caller frees with delete(s, allocator).
@(require_results)
emit :: proc(
	doc: ^Document,
	opts := EMIT_DEFAULT,
	allocator := context.allocator,
) -> (string, bool) {
	if doc == nil {
		return "", false
	}
	e := Emitter{opts = opts, doc = doc, alloc = allocator}
	strings.builder_init_len_cap(&e.b, 0, EMIT_INIT_CAP, allocator)

	if opts.preserve_comments && doc.root != nil {
		emit_comments_before_line(&e, doc.root.span.start_line, 0)
	}
	if opts.doc_start {
		strings.write_string(&e.b, "---\n")
	}
	if doc.root != nil {
		emit_node_impl(&e, doc.root, 0, false)
	}
	if opts.preserve_comments {
		emit_remaining_comments(&e, 0)
	}
	strings.write_byte(&e.b, '\n')
	if opts.doc_end {
		strings.write_string(&e.b, "...\n")
	}
	return strings.to_string(e.b), true
}

// emit_node serializes a single Node within doc to string.
@(require_results)
emit_node :: proc(
	doc: ^Document,
	node: ^Node,
	opts := EMIT_DEFAULT,
	allocator := context.allocator,
) -> (string, bool) {
	if doc == nil || node == nil {
		return "", false
	}
	e := Emitter{opts = opts, doc = doc, alloc = allocator}
	strings.builder_init_len_cap(&e.b, 0, EMIT_INIT_CAP, allocator)
	emit_node_impl(&e, node, 0, false)
	return strings.to_string(e.b), true
}

// stream_emit serializes every Document in stream to YAML.
@(require_results)
stream_emit :: proc(stream: ^Stream, allocator := context.allocator) -> (string, bool) {
	if stream == nil {
		return "", false
	}
	e := Emitter{opts = EMIT_DEFAULT, alloc = allocator}
	strings.builder_init_len_cap(&e.b, 0, EMIT_INIT_CAP, allocator)

	for &doc in stream.docs {
		e.doc = &doc
		skip_directive := false
		if .Has_Yaml_Directive in doc.flags && doc.version.major > 0 {
			src := doc_src(&doc)
			for j in 0 ..< len(src) {
				if src[j] == '\t' {
					skip_directive = true
					break
				}
				if j + 2 < len(src) && src[j : j + 3] == "---" {
					break
				}
			}
			if !skip_directive {
				fmt.sbprintf(&e.b, "%%YAML %d.%d\n", doc.version.major, doc.version.minor)
			}
		}

		needs_doc_start := .Doc_Start in doc.flags
		if !needs_doc_start && doc.root != nil {
			r := doc.root
			is_coll := r.kind == .Seq || r.kind == .Map
			if is_coll && r.coll == .Flow && r.span.start_col > 1 {
				needs_doc_start = true
			}
			if !needs_doc_start && is_coll {
				needs_doc_start = src_has_structural_tabs(doc_src(&doc))
			}
			if !needs_doc_start {
				needs_doc_start = block_scalar_needs_conversion(&doc, r, allocator)
			}
			if !needs_doc_start && is_coll && !has_block_scalar_tabs(&doc, r) {
				needs_doc_start = has_folding_tabs_in_collection(&doc, r)
			}
		}
		if !needs_doc_start && .Has_Directive in doc.flags {
			needs_doc_start = true
		}

		if needs_doc_start {
			strings.write_string(&e.b, "---")
			if doc.root != nil && doc.root.kind != .Null && doc.root.kind != .None {
				use_space := doc.root.kind == .Scalar
				if !use_space && doc.root.coll == .Flow {
					cnt := len(doc.root.seq) if doc.root.kind == .Seq else (len(doc.root.map_pairs) if doc.root.kind == .Map else 0)
					if cnt == 0 {
						use_space = true
					}
				}
				strings.write_byte(&e.b, ' ' if use_space else '\n')
			} else if skip_directive {
				strings.write_string(&e.b, " null\n")
			} else {
				strings.write_byte(&e.b, '\n')
			}
		}

		if doc.root != nil && doc.root.kind != .Null && doc.root.kind != .None {
			emit_node_impl(&e, doc.root, 0, false)
			strings.write_byte(&e.b, '\n')
		} else if emit_needs_nl(&e) {
			strings.write_byte(&e.b, '\n')
		}
		if .Doc_End in doc.flags {
			strings.write_string(&e.b, "...\n")
		}
	}
	if emit_needs_nl(&e) {
		strings.write_byte(&e.b, '\n')
	}
	return strings.to_string(e.b), true
}
