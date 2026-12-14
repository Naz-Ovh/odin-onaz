// Document accessors, scalar value resolution (YAML 1.2 Core Schema),
// node builder API, anchor/alias resolution, copy/merge, and key sorting,
// ported from cyaml's cyaml.c.
package yaml

import "core:fmt"
import "core:math"
import "core:strings"

@(private, require_results)
skip_one_break :: proc(raw: string, p: int) -> int {
	if p < len(raw) && raw[p] == '\r' {
		if p + 1 < len(raw) && raw[p + 1] == '\n' {
			return p + 2
		}
		return p + 1
	}
	if p < len(raw) && raw[p] == '\n' {
		return p + 1
	}
	return p
}

@(private)
extract_block_scalar :: proc(raw: string, n: ^Node, b: ^strings.Builder) {
	for _ in 0 ..< int(n.leading_breaks) {
		strings.write_byte(b, '\n')
	}
	indent := int(n.indent)
	is_folded := n.style == .Folded
	prev_more_indented := false
	skip_indent := false
	p := 0

	for p < len(raw) {
		if !skip_indent {
			for i := 0; i < indent && p < len(raw) && raw[p] == ' '; i += 1 {
				p += 1
			}
		}
		skip_indent = false
		more_indented := p < len(raw) && (raw[p] == ' ' || raw[p] == '\t')
		line_start := strings.builder_len(b^)
		for p < len(raw) && !is_break(raw[p]) {
			strings.write_byte(b, raw[p])
			p += 1
		}
		line_len := strings.builder_len(b^) - line_start
		if p < len(raw) && is_break(raw[p]) {
			p = skip_one_break(raw, p)
			if !is_folded {
				strings.write_byte(b, '\n')
				continue
			}
			empty_lines := 0
			look := p
			for look < len(raw) {
				for i := 0; i < indent && look < len(raw) && raw[look] == ' '; i += 1 {
					look += 1
				}
				if look < len(raw) && is_break(raw[look]) {
					empty_lines += 1
					look = skip_one_break(raw, look)
				} else {
					break
				}
			}
			next_more := look < len(raw) && (raw[look] == ' ' || raw[look] == '\t')
			if empty_lines > 0 {
				newlines := empty_lines + (1 if (more_indented || next_more) else 0)
				for _ in 0 ..< newlines {
					strings.write_byte(b, '\n')
				}
				p = look
				skip_indent = true
				prev_more_indented = false
			} else if more_indented || next_more || prev_more_indented || line_len == 0 {
				strings.write_byte(b, '\n')
				prev_more_indented = more_indented
			} else {
				strings.write_byte(b, ' ')
				prev_more_indented = more_indented
			}
		}
	}

	if n.chomp == .Clip && strings.builder_len(b^) > 0 {
		strings.write_byte(b, '\n')
	} else if n.chomp == .Keep {
		for _ in 0 ..< int(n.trailing_breaks) {
			strings.write_byte(b, '\n')
		}
	}
}

@(private)
extract_flow_scalar :: proc(raw: string, n: ^Node, b: ^strings.Builder) {
	p := 0
	for p < len(raw) {
		if n.style == .Single && raw[p] == '\'' && p + 1 < len(raw) && raw[p + 1] == '\'' {
			strings.write_byte(b, '\'')
			p += 2
			continue
		}
		if n.style == .Double && raw[p] == '\\' && p + 1 < len(raw) {
			p += 1
			if raw[p] == '\n' || raw[p] == '\r' {
				if raw[p] == '\r' {
					p += 1
				}
				if p < len(raw) && raw[p] == '\n' {
					p += 1
				}
				for p < len(raw) && is_white(raw[p]) {
					p += 1
				}
			} else {
				cp, consumed := parse_escape(raw[p:])
				if consumed > 0 {
					write_utf8_rune(b, cp)
					p += consumed
				} else {
					strings.write_byte(b, raw[p])
					p += 1
				}
			}
			continue
		}
		if is_white(raw[p]) {
			look := p
			for look < len(raw) && is_white(raw[look]) {
				look += 1
			}
			if look < len(raw) && is_break(raw[look]) {
				p = look
				continue
			}
			strings.write_byte(b, raw[p])
			p += 1
			continue
		}
		if is_break(raw[p]) {
			if raw[p] == '\r' {
				p += 1
			}
			if p < len(raw) && raw[p] == '\n' {
				p += 1
			}
			empty_lines := 0
			for p < len(raw) {
				for p < len(raw) && is_white(raw[p]) {
					p += 1
				}
				if p < len(raw) && is_break(raw[p]) {
					empty_lines += 1
					if raw[p] == '\r' {
						p += 1
					}
					if p < len(raw) && raw[p] == '\n' {
						p += 1
					}
				} else {
					break
				}
			}
			if empty_lines > 0 {
				for _ in 0 ..< empty_lines {
					strings.write_byte(b, '\n')
				}
			} else {
				strings.write_byte(b, ' ')
			}
			continue
		}
		strings.write_byte(b, raw[p])
		p += 1
	}
}

// scalar_string allocates the decoded scalar value with YAML escaping/folding applied.
@(require_results)
scalar_string :: proc(doc: ^Document, n: ^Node, allocator := context.allocator) -> (string, bool) {
	if doc == nil || n == nil || n.kind != .Scalar {
		return "", false
	}
	raw := span_slice(doc, n.span)
	b: strings.Builder
	strings.builder_init_len_cap(&b, 0, len(raw) + 16, allocator)
	if n.style == .Literal || n.style == .Folded {
		extract_block_scalar(raw, n, &b)
	} else {
		extract_flow_scalar(raw, n, &b)
	}
	return strings.to_string(b), true
}

// span_eq compares a Span in doc to s (case-sensitive).
@(require_results)
span_eq :: proc(doc: ^Document, sp: Span, s: string) -> bool {
	if doc == nil || int(sp.len) != len(s) {
		return false
	}
	return span_slice(doc, sp) == s
}

// span_ieq compares a Span in doc to s (ASCII case-insensitive).
@(require_results)
span_ieq :: proc(doc: ^Document, sp: Span, s: string) -> bool {
	if doc == nil || int(sp.len) != len(s) {
		return false
	}
	return ascii_ieq(span_slice(doc, sp), s)
}

// is_null_val reports whether n resolves to YAML 1.2 Core Schema null.
@(require_results)
is_null_val :: proc(doc: ^Document, n: ^Node) -> bool {
	return resolve_scalar_kind(doc, n) == .Null
}

// as_bool parses n as a YAML 1.2 Core Schema boolean.
@(require_results)
as_bool :: proc(doc: ^Document, n: ^Node) -> (val: bool, ok: bool) {
	if resolve_scalar_kind(doc, n) != .Bool {
		return false, false
	}
	alloc := doc_alloc(doc)
	s, salloc, sok := decode_scalar_view(doc, n, alloc)
	defer if salloc {
		delete(s, alloc)
	}
	if !sok {
		return false, false
	}
	return parse_core_bool(s)
}

// as_int parses n as a signed 64-bit integer (dec, 0x hex, 0o octal).
@(require_results)
as_int :: proc(doc: ^Document, n: ^Node) -> (val: i64, ok: bool) {
	if resolve_scalar_kind(doc, n) != .Int {
		return 0, false
	}
	alloc := doc_alloc(doc)
	s, salloc, sok := decode_scalar_view(doc, n, alloc)
	defer if salloc {
		delete(s, alloc)
	}
	if !sok {
		return 0, false
	}
	return parse_i64_str(s)
}

// as_uint parses n as an unsigned 64-bit integer (dec, 0x hex, 0o octal).
@(require_results)
as_uint :: proc(doc: ^Document, n: ^Node) -> (val: u64, ok: bool) {
	if resolve_scalar_kind(doc, n) != .Int {
		return 0, false
	}
	alloc := doc_alloc(doc)
	s, salloc, sok := decode_scalar_view(doc, n, alloc)
	defer if salloc {
		delete(s, alloc)
	}
	if !sok {
		return 0, false
	}
	return parse_u64_str(s)
}

// as_float parses n as a YAML 1.2 float (including .inf, -.inf, .nan).
@(require_results)
as_float :: proc(doc: ^Document, n: ^Node) -> (val: f64, ok: bool) {
	sk := resolve_scalar_kind(doc, n)
	if sk != .Float && sk != .Int {
		return 0, false
	}
	alloc := doc_alloc(doc)
	s, salloc, sok := decode_scalar_view(doc, n, alloc)
	defer if salloc {
		delete(s, alloc)
	}
	if !sok {
		return 0, false
	}
	if fv, fok := parse_core_special_float(s); fok {
		return fv, true
	}
	return parse_f64_str(s)
}

// scalar_kind infers the YAML 1.2 Core Schema type of n (respecting explicit tags).
@(require_results)
scalar_kind :: proc(doc: ^Document, n: ^Node) -> Scalar_Kind {
	return resolve_scalar_kind(doc, n)
}

@(require_results)
seq_len :: proc(n: ^Node) -> int {
	return len(n.seq) if (n != nil && n.kind == .Seq) else 0
}

@(require_results)
seq_get :: proc(n: ^Node, i: int) -> ^Node {
	if n == nil || n.kind != .Seq || i < 0 || i >= len(n.seq) {
		return nil
	}
	return n.seq[i]
}

@(require_results)
map_len :: proc(n: ^Node) -> int {
	return len(n.map_pairs) if (n != nil && n.kind == .Map) else 0
}

@(require_results)
map_at :: proc(n: ^Node, i: int) -> (Pair, bool) {
	if n == nil || n.kind != .Map || i < 0 || i >= len(n.map_pairs) {
		return {}, false
	}
	return n.map_pairs[i], true
}

// map_get looks up a scalar key in a mapping node.
@(require_results)
map_get :: proc(doc: ^Document, n: ^Node, key: string) -> ^Node {
	if doc == nil || n == nil || n.kind != .Map {
		return nil
	}
	alloc := doc_alloc(doc)
	for p in n.map_pairs {
		if p.key == nil || p.key.kind != .Scalar {
			continue
		}
		ks, kalloc, kok := decode_scalar_view(doc, p.key, alloc)
		matched := kok && ks == key
		if kalloc {
			delete(ks, alloc)
		}
		if matched {
			return p.val
		}
	}
	return nil
}

@(require_results)
map_has :: proc(doc: ^Document, n: ^Node, key: string) -> bool {
	return map_get(doc, n, key) != nil
}

// doc_new creates an empty Document in .Building mode.
@(require_results)
doc_new :: proc(allocator := context.allocator) -> Document {
	return Document{
		mode            = .Building,
		version         = Version_Tag{major = 1, minor = 2},
		max_alias_nodes = DEFAULT_MAX_ALIAS_NODES,
		allocator       = allocator,
	}
}

@(require_results)
node_new :: proc(doc: ^Document, kind: Node_Kind) -> (^Node, bool) {
	n, ok := pool_alloc(doc)
	if ok {
		n.kind = kind
	}
	return n, ok
}

@(require_results)
new_null :: proc(doc: ^Document) -> (^Node, bool) {
	return node_new(doc, .Null)
}

@(private, require_results)
new_plain_scalar :: proc(doc: ^Document, str: string) -> (^Node, bool) {
	n, nok := node_new(doc, .Scalar)
	if !nok {
		return nil, false
	}
	off, aok := doc_append_src(doc, str)
	if !aok {
		return nil, false
	}
	n.span = Span{off = off, len = u32(len(str))}
	if len(str) == 0 {
		n.scalar_flags += {.Explicit_Empty}
	}
	return n, true
}

@(require_results)
new_string :: proc(doc: ^Document, str: string) -> (^Node, bool) {
	n, ok := new_plain_scalar(doc, str)
	if !ok {
		return nil, false
	}
	if len(str) > 0 && resolve_plain_scalar(str) != .String {
		n.style = .Double
	}
	return n, true
}

@(require_results)
new_int :: proc(doc: ^Document, val: i64) -> (^Node, bool) {
	buf: [32]u8
	s := fmt.bprintf(buf[:], "%d", val)
	return new_plain_scalar(doc, s)
}

@(require_results)
new_uint :: proc(doc: ^Document, val: u64) -> (^Node, bool) {
	buf: [32]u8
	s := fmt.bprintf(buf[:], "%d", val)
	return new_plain_scalar(doc, s)
}

@(require_results)
new_float :: proc(doc: ^Document, val: f64) -> (^Node, bool) {
	if math.is_nan(val) {
		return new_plain_scalar(doc, ".nan")
	}
	if math.is_inf(val, 0) {
		return new_plain_scalar(doc, ".inf" if val > 0 else "-.inf")
	}
	buf: [64]u8
	s := fmt.bprintf(buf[:], "%g", val)
	return new_plain_scalar(doc, s)
}

@(require_results)
new_bool :: proc(doc: ^Document, val: bool) -> (^Node, bool) {
	return new_plain_scalar(doc, "true" if val else "false")
}

@(require_results)
new_seq :: proc(doc: ^Document) -> (^Node, bool) {
	return node_new(doc, .Seq)
}

@(require_results)
new_map :: proc(doc: ^Document) -> (^Node, bool) {
	return node_new(doc, .Map)
}

@(require_results)
seq_push :: proc(doc: ^Document, seq, item: ^Node) -> bool {
	if doc == nil || seq == nil || seq.kind != .Seq || item == nil {
		return false
	}
	if seq.seq.allocator.procedure == nil {
		arr, err := make([dynamic]^Node, 0, SEQ_INIT_CAP, doc_alloc(doc))
		if err != nil {
			return false
		}
		seq.seq = arr
	}
	_, err := append(&seq.seq, item)
	return err == nil
}

@(require_results)
map_append_pair :: proc(doc: ^Document, m, key, val: ^Node) -> bool {
	if doc == nil || m == nil || m.kind != .Map || key == nil || val == nil {
		return false
	}
	if m.map_pairs.allocator.procedure == nil {
		arr, err := make([dynamic]Pair, 0, MAP_INIT_CAP, doc_alloc(doc))
		if err != nil {
			return false
		}
		m.map_pairs = arr
	}
	_, err := append(&m.map_pairs, Pair{key = key, val = val})
	return err == nil
}

@(require_results)
map_set :: proc(doc: ^Document, m: ^Node, key: string, val: ^Node) -> bool {
	if doc == nil || m == nil || m.kind != .Map || val == nil {
		return false
	}
	for &p in m.map_pairs {
		if p.key != nil && p.key.kind == .Scalar && span_slice(doc, p.key.span) == key {
			p.val = val
			return true
		}
	}
	knode, kok := new_string(doc, key)
	if !kok {
		return false
	}
	return map_append_pair(doc, m, knode, val)
}

set_root :: proc(doc: ^Document, root: ^Node) {
	if doc != nil {
		doc.root = root
	}
}

@(require_results)
set_anchor :: proc(doc: ^Document, node: ^Node, anchor: string) -> bool {
	if doc == nil || node == nil {
		return false
	}
	if len(anchor) == 0 {
		node.anchor = {}
		return true
	}
	off, ok := doc_append_src(doc, anchor)
	if !ok {
		return false
	}
	node.anchor = Span{off = off, len = u32(len(anchor))}
	return true
}

@(require_results)
new_alias :: proc(doc: ^Document, target: ^Node) -> (^Node, bool) {
	if doc == nil || target == nil || target.anchor.len == 0 {
		return nil, false
	}
	node, ok := node_new(doc, .Alias)
	if !ok {
		return nil, false
	}
	node.alias_target = target
	node.span = target.anchor
	return node, true
}

@(private, require_results)
copy_span_to_doc :: proc(dst, src_doc: ^Document, sp: Span) -> (Span, bool) {
	if sp.len == 0 {
		return {}, true
	}
	if dst == src_doc {
		return sp, true
	}
	off, ok := doc_append_src(dst, span_slice(src_doc, sp))
	if !ok {
		return {}, false
	}
	out := sp
	out.off = off
	return out, true
}

// node_copy deep-copies node from src_doc into dst.
@(require_results)
node_copy :: proc(dst, src_doc: ^Document, node: ^Node) -> (^Node, bool) {
	if dst == nil || node == nil {
		return nil, false
	}
	src := src_doc if src_doc != nil else dst
	cp, ok := node_new(dst, node.kind)
	if !ok {
		return nil, false
	}
	cp.style = node.style
	cp.coll = node.coll
	cp.chomp = node.chomp
	cp.indent = node.indent
	cp.leading_breaks = node.leading_breaks
	cp.trailing_breaks = node.trailing_breaks

	cp.span, ok = copy_span_to_doc(dst, src, node.span)
	if !ok {
		return nil, false
	}
	cp.tag, ok = copy_span_to_doc(dst, src, node.tag)
	if !ok {
		return nil, false
	}
	cp.anchor, ok = copy_span_to_doc(dst, src, node.anchor)
	if !ok {
		return nil, false
	}

	#partial switch node.kind {
	case .Scalar:
		cp.scalar_flags = node.scalar_flags
	case .Seq:
		for ch in node.seq {
			child_cp, cok := node_copy(dst, src, ch)
			if !cok || !seq_push(dst, cp, child_cp) {
				return nil, false
			}
		}
	case .Map:
		for pair in node.map_pairs {
			k_cp, kok := node_copy(dst, src, pair.key)
			v_cp, vok := node_copy(dst, src, pair.val)
			if !kok || !vok || !map_append_pair(dst, cp, k_cp, v_cp) {
				return nil, false
			}
		}
	case .Alias:
		cp.alias_target = node.alias_target
	}
	return cp, true
}

// map_merge deep-merges src map entries into dst map in place.
@(require_results)
map_merge :: proc(doc: ^Document, dst, src: ^Node) -> bool {
	if doc == nil || dst == nil || dst.kind != .Map || src == nil || src.kind != .Map {
		return false
	}
	for pair in src.map_pairs {
		idx := -1
		if pair.key != nil && pair.key.kind == .Scalar {
			key_str := span_slice(doc, pair.key.span)
			for dp, i in dst.map_pairs {
				if dp.key != nil && dp.key.kind == .Scalar && span_slice(doc, dp.key.span) == key_str {
					idx = i
					break
				}
			}
		}
		if idx < 0 {
			k_cp, kok := node_copy(doc, doc, pair.key)
			v_cp, vok := node_copy(doc, doc, pair.val)
			if !kok || !vok || !map_append_pair(doc, dst, k_cp, v_cp) {
				return false
			}
		} else {
			dst_val := dst.map_pairs[idx].val
			if dst_val != nil && dst_val.kind == .Map && pair.val != nil && pair.val.kind == .Map {
				if !map_merge(doc, dst_val, pair.val) {
					return false
				}
			} else {
				v_cp, vok := node_copy(doc, doc, pair.val)
				if !vok {
					return false
				}
				dst.map_pairs[idx].val = v_cp
			}
		}
	}
	return true
}

@(private, require_results)
resolve_node_aliases :: proc(doc: ^Document, slot: ^^Node, active: ^[dynamic]^Node) -> bool {
	if slot == nil || slot^ == nil {
		return true
	}
	n := slot^
	if n.kind == .Alias {
		target := n.alias_target
		if target == nil {
			return false
		}
		for seen in active^ {
			if seen == target {
				return false
			}
		}
		append(active, target)
		defer pop(active)
		cp, cok := node_copy(doc, doc, target)
		if !cok {
			return false
		}
		slot^ = cp
		return resolve_node_aliases(doc, slot, active)
	}
	#partial switch n.kind {
	case .Seq:
		for i in 0 ..< len(n.seq) {
			if !resolve_node_aliases(doc, &n.seq[i], active) {
				return false
			}
		}
	case .Map:
		for i in 0 ..< len(n.map_pairs) {
			if !resolve_node_aliases(doc, &n.map_pairs[i].key, active) {
				return false
			}
			if !resolve_node_aliases(doc, &n.map_pairs[i].val, active) {
				return false
			}
		}
	}
	return true
}

// resolve_aliases replaces all alias nodes in doc with deep copies (cycle-checked).
@(require_results)
resolve_aliases :: proc(doc: ^Document, allocator := context.allocator) -> bool {
	if doc == nil {
		return false
	}
	if doc.root == nil {
		return true
	}
	if ok, _ := check_doc_alias_budget(doc, doc.max_alias_nodes, allocator); !ok {
		return false
	}
	active, merr := make([dynamic]^Node, 0, 16, allocator)
	if merr != nil {
		return false
	}
	defer delete(active)
	return resolve_node_aliases(doc, &doc.root, &active)
}

// map_sort_recursive sorts mapping keys lexicographically throughout node.
map_sort_recursive :: proc(doc: ^Document, node: ^Node) {
	if doc == nil || node == nil {
		return
	}
	#partial switch node.kind {
	case .Map:
		if len(node.map_pairs) >= 2 {
			for i in 1 ..< len(node.map_pairs) {
				tmp := node.map_pairs[i]
				j := i
				for j > 0 && pair_key_less(doc, tmp.key, node.map_pairs[j - 1].key) {
					node.map_pairs[j] = node.map_pairs[j - 1]
					j -= 1
				}
				node.map_pairs[j] = tmp
			}
		}
		for p in node.map_pairs {
			map_sort_recursive(doc, p.val)
		}
	case .Seq:
		for ch in node.seq {
			map_sort_recursive(doc, ch)
		}
	}
}

@(private, require_results)
pair_key_less :: proc(doc: ^Document, a, b: ^Node) -> bool {
	if a == nil || b == nil {
		return a == nil && b != nil
	}
	if a.kind != .Scalar || b.kind != .Scalar {
		if a.kind != b.kind {
			return u8(a.kind) < u8(b.kind)
		}
		return a.span.off < b.span.off
	}
	return span_slice(doc, a.span) < span_slice(doc, b.span)
}
