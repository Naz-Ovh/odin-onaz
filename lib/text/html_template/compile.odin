// Compiler: checks places and types, then stores flat render operations.
package html_template

import "base:runtime"

Binding_Kind :: enum u8 {
	Item,
	Index,
}

Binding :: struct {
	name:  string,
	kind:  Binding_Kind,
	depth: u16,
	ti:    ^runtime.Type_Info,
}

Block_Override :: struct {
	name: string,
	body: []Node,
	tmpl: u32,
	pos:  int,
}

Parsed_Entry :: struct {
	tmpl:   u32,
	parsed: Parsed_Template,
}

Compiled :: struct {
	set:           ^Set,
	root_ti:       ^runtime.Type_Info,
	root_tmpl:     u32,
	alloc:         runtime.Allocator,
	scratch:       runtime.Allocator,
	parsed:        [dynamic]Parsed_Entry,
	ops:           [dynamic]Op,
	paths:         [dynamic]Path_Info,
	steps:         [dynamic]Path_Step,
	text:          [dynamic]u8,
	place:         Place,
	bindings:      [dynamic]Binding,
	loop_depth:    int,
	include_stack: [dynamic]u32,
	overrides:     [dynamic]Block_Override,
	base_blocks:   [dynamic]string,
	err:           Error,
	failed:        bool,
	merge_text:    bool,
}

@(private)
fits_u32 :: #force_inline proc(n: int) -> bool {
	return n >= 0 && u64(n) <= u64(0xFFFF_FFFF)
}

@(private)
compiled_fail :: proc(c: ^Compiled, tmpl: u32, pos: int, kind: Error_Kind, detail: string) {
	if c.failed {
		return
	}
	c.failed = true
	if c.set != nil && int(tmpl) < len(c.set.templates) {
		t := c.set.templates[int(tmpl)]
		c.err = error_at(t.name, t.source, pos, kind, detail)
	} else {
		c.err = Error{kind = kind, template = "", line = 0, column = 0, detail = detail}
	}
}

@(private, require_results)
scratch_push :: proc(arr: ^[dynamic]$T, value: T) -> bool {
	_, aerr := runtime.non_zero_append(arr, value)
	return aerr == nil
}

@(private)
find_template_index :: proc(s: ^Set, name: string) -> int {
	for t, i in s.templates {
		if t.name == name {
			return i
		}
	}
	return -1
}

@(private)
ensure_parsed :: proc(c: ^Compiled, tmpl: int) -> (entry: int, ok: bool) {
	for p, i in c.parsed {
		if int(p.tmpl) == tmpl {
			return i, true
		}
	}
	t := c.set.templates[tmpl]
	parsed, perr, pok := parse_template(t.source, t.name, u32(tmpl), c.scratch)
	if !pok {
		if !c.failed {
			c.failed = true
			c.err = perr
		}
		return -1, false
	}
	if !scratch_push(&c.parsed, Parsed_Entry{tmpl = u32(tmpl), parsed = parsed}) {
		compiled_fail(c, c.root_tmpl, 0, .Out_Of_Memory, "out of memory")
		return -1, false
	}
	return len(c.parsed) - 1, true
}

@(private)
emit_op :: proc(c: ^Compiled, op: Op) -> bool {
	if !fits_u32(len(c.ops)) {
		compiled_fail(c, c.root_tmpl, 0, .Out_Of_Memory, "template is too large")
		return false
	}
	_, aerr := runtime.non_zero_append(&c.ops, op)
	if aerr != nil {
		compiled_fail(c, c.root_tmpl, 0, .Out_Of_Memory, "out of memory")
		return false
	}
	if op.kind != .Text {
		c.merge_text = false
	}
	return true
}

@(private)
emit_fixed :: proc(c: ^Compiled, s: string) -> bool {
	if len(s) == 0 {
		return true
	}
	old_len := len(c.text)
	_, aerr := runtime.non_zero_append(&c.text, ..transmute([]u8)s)
	if aerr != nil {
		compiled_fail(c, c.root_tmpl, 0, .Out_Of_Memory, "out of memory")
		return false
	}
	if !fits_u32(len(c.text)) || !fits_u32(len(s)) {
		compiled_fail(c, c.root_tmpl, 0, .Out_Of_Memory, "template is too large")
		return false
	}
	place_advance(&c.place, s)
	merged := false
	if c.merge_text && len(c.ops) > 0 {
		last := &c.ops[len(c.ops) - 1]
		if last.kind == .Text && int(last.text_off) + int(last.text_len) == old_len {
			last.text_len += u32(len(s))
			merged = true
		}
	}
	if !merged {
		op := Op{kind = .Text, text_off = u32(old_len), text_len = u32(len(s))}
		if !emit_op(c, op) {
			return false
		}
	}
	c.merge_text = true
	return true
}

@(private)
compile_value_node :: proc(c: ^Compiled, node: Node) -> bool {
	tmpl := node.tmpl
	if node.json {
		mode, kind, detail, mok := place_value_mode(c.place, true)
		if !mok {
			compiled_fail(c, tmpl, node.pos, kind, detail)
			return false
		}
		pidx, pok := compile_json_path(c, node.text, tmpl, node.pos)
		if !pok {
			return false
		}
		json_ti := c.paths[int(pidx)].json_type
		for {
			if m, ok := maybe_parts(json_ti); ok {
				json_ti = m.inner
				continue
			}
			break
		}
		if json_ti != nil && json_ti.id == typeid_of(Safe_Html) {
			compiled_fail(c, tmpl, node.pos, .Unsafe_Place, "Safe_Html is only allowed in text")
			return false
		}
		if c.place.kind == .Script {
			js_after_value(&c.place)
		}
		if !emit_op(c, Op{kind = .Value, mode = mode, path = pidx}) {
			return false
		}
		return true
	}
	mode, kind, detail, mok := place_value_mode(c.place, false)
	if !mok {
		compiled_fail(c, tmpl, node.pos, kind, detail)
		return false
	}
	pidx, leaf, pok := compile_value_path(c, node.text, tmpl, node.pos)
	if !pok {
		return false
	}
	if leaf == .Safe_Html {
		if c.place.kind != .Text || mode != .Text {
			compiled_fail(c, tmpl, node.pos, .Unsafe_Place, "Safe_Html is only allowed in text")
			return false
		}
	}
	if !emit_op(c, Op{kind = .Value, mode = mode, path = pidx}) {
		return false
	}
	if c.place.kind == .Attr_Quoted {
		if tag_name_eq(c.place, "meta") && attr_name_eq(c.place, "content") {
			c.place.meta_content_value = true
		}
		place_after_url_value(&c.place)
	}
	return true
}

@(private)
compile_if :: proc(c: ^Compiled, node: Node) -> bool {
	mark_name_boundary(&c.place)
	start := c.place
	jumps: [dynamic]u32
	jumps.allocator = c.scratch
	outcomes: [dynamic]Place
	outcomes.allocator = c.scratch
	for br, bi in node.branches {
		pidx, negate, cok := compile_condition_path(c, br.cond, node.tmpl, br.pos)
		if !cok {
			return false
		}
		cond_idx := len(c.ops)
		flags: u8 = 1 if negate else 0
		if !emit_op(c, Op{kind = .Cond_Jump, path = pidx, flags = flags}) {
			return false
		}
		c.place = start
		if !compile_nodes(c, br.body) {
			return false
		}
		body_end := c.place
		if !place_same(body_end, start) {
			compiled_fail(c, node.tmpl, br.pos, .Place_Mismatch, "if branch changes HTML place")
			return false
		}
		jump_idx := len(c.ops)
		if !emit_op(c, Op{kind = .Jump}) {
			return false
		}
		if cond_idx >= len(c.ops) || jump_idx >= len(c.ops) {
			return false
		}
		c.ops[cond_idx].target = u32(len(c.ops))
		if !scratch_push(&jumps, u32(jump_idx)) || !scratch_push(&outcomes, body_end) {
			compiled_fail(c, node.tmpl, br.pos, .Out_Of_Memory, "out of memory")
			return false
		}
		_ = bi
	}
	has_else := node.else_pos != 0 || len(node.else_body) > 0
	if has_else {
		c.place = start
		if !compile_nodes(c, node.else_body) {
			return false
		}
		endp := c.place
		if !place_same(endp, start) {
			compiled_fail(c, node.tmpl, node.else_pos, .Place_Mismatch, "else branch changes HTML place")
			return false
		}
		if !scratch_push(&outcomes, endp) {
			compiled_fail(c, node.tmpl, node.else_pos, .Out_Of_Memory, "out of memory")
			return false
		}
	} else {
		if !scratch_push(&outcomes, start) {
			compiled_fail(c, node.tmpl, node.pos, .Out_Of_Memory, "out of memory")
			return false
		}
	}
	end_idx := len(c.ops)
	for j in jumps {
		c.ops[int(j)].target = u32(end_idx)
	}
	c.place = place_merge(start, outcomes[:])
	mark_name_boundary(&c.place)
	c.merge_text = false
	return true
}

@(private)
compile_each :: proc(c: ^Compiled, node: Node) -> bool {
	mark_name_boundary(&c.place)
	start := c.place
	pidx, elem, lok := compile_list_path(c, node.each_expr, node.tmpl, node.pos)
	if !lok {
		return false
	}
	begin_idx := len(c.ops)
	if !emit_op(c, Op{kind = .Each_Begin, path = pidx}) {
		return false
	}
	binding_base := len(c.bindings)
	loop_level := c.loop_depth
	if c.loop_depth + 1 > MAX_NESTING {
		compiled_fail(c, node.tmpl, node.pos, .Depth_Limit, "loop nesting is too deep")
		return false
	}
	c.loop_depth += 1
	if !scratch_push(&c.bindings, Binding{
		name = node.item_name,
		kind = .Item,
		depth = u16(loop_level),
		ti = elem,
	}) {
		compiled_fail(c, node.tmpl, node.pos, .Out_Of_Memory, "out of memory")
		return false
	}
	if len(node.index_name) > 0 {
		if !scratch_push(&c.bindings, Binding{
			name = node.index_name,
			kind = .Index,
			depth = u16(loop_level),
			ti = type_info_of(typeid_of(int)),
		}) {
			compiled_fail(c, node.tmpl, node.pos, .Out_Of_Memory, "out of memory")
			return false
		}
	}
	outcomes: [dynamic]Place
	outcomes.allocator = c.scratch
	c.place = start
	if !compile_nodes(c, node.body) {
		return false
	}
	body_end := c.place
	if !place_same(body_end, start) {
		compiled_fail(c, node.tmpl, node.pos, .Place_Mismatch, "loop body changes HTML place")
		return false
	}
	if !scratch_push(&outcomes, body_end) {
		compiled_fail(c, node.tmpl, node.pos, .Out_Of_Memory, "out of memory")
		return false
	}
	if rerr := resize(&c.bindings, binding_base); rerr != nil {
		compiled_fail(c, node.tmpl, node.pos, .Out_Of_Memory, "out of memory")
		return false
	}
	next_idx := len(c.ops)
	if !emit_op(c, Op{kind = .Each_Next, target = u32(begin_idx + 1)}) {
		return false
	}
	else_start := len(c.ops)
	has_else := node.else_pos != 0 || len(node.else_body) > 0
	if has_else {
		c.place = start
		if !compile_nodes(c, node.else_body) {
			return false
		}
		else_end := c.place
		if !place_same(else_end, start) {
			compiled_fail(c, node.tmpl, node.else_pos, .Place_Mismatch, "loop else changes HTML place")
			return false
		}
		if !scratch_push(&outcomes, else_end) {
			compiled_fail(c, node.tmpl, node.pos, .Out_Of_Memory, "out of memory")
			return false
		}
	} else {
		if !scratch_push(&outcomes, start) {
			compiled_fail(c, node.tmpl, node.pos, .Out_Of_Memory, "out of memory")
			return false
		}
	}
	end_idx := len(c.ops)
	if !emit_op(c, Op{kind = .Each_End}) {
		return false
	}
	target_else := u32(end_idx)
	if has_else {
		target_else = u32(else_start)
	}
	c.ops[begin_idx].target = target_else
	c.ops[next_idx].target2 = u32(end_idx)
	c.loop_depth -= 1
	c.place = place_merge(start, outcomes[:])
	mark_name_boundary(&c.place)
	return true
}

@(private)
find_override :: proc(c: ^Compiled, name: string) -> (ov: Block_Override, found: bool) {
	for o in c.overrides {
		if o.name == name {
			return o, true
		}
	}
	return {}, false
}

@(private)
compile_block :: proc(c: ^Compiled, node: Node) -> bool {
	mark_name_boundary(&c.place)
	start := c.place
	body := node.body
	body_tmpl := node.tmpl
	body_pos := node.pos
	if ov, found := find_override(c, node.text); found {
		body = ov.body
		body_tmpl = ov.tmpl
		body_pos = ov.pos
	}
	if !compile_nodes(c, body) {
		return false
	}
	if !place_same(c.place, start) {
		compiled_fail(c, body_tmpl, body_pos, .Place_Mismatch, "block changes HTML place")
		return false
	}
	mark_name_boundary(&c.place)
	return true
}

@(private)
compile_include :: proc(c: ^Compiled, node: Node) -> bool {
	target_idx := find_template_index(c.set, node.text)
	if target_idx < 0 {
		compiled_fail(c, node.tmpl, node.pos, .Unknown_Template, "unknown include template")
		return false
	}
	for id in c.include_stack {
		if int(id) == target_idx {
			compiled_fail(c, node.tmpl, node.pos, .Include_Cycle, "include cycle")
			return false
		}
	}
	if len(c.include_stack) >= MAX_NESTING {
		compiled_fail(c, node.tmpl, node.pos, .Depth_Limit, "include nesting is too deep")
		return false
	}
	entry_idx, pok := ensure_parsed(c, target_idx)
	if !pok {
		return false
	}
	parsed := c.parsed[entry_idx].parsed
	if parsed.has_extends {
		compiled_fail(c, u32(target_idx), parsed.extends_pos, .Invalid_Extends, "included template uses extends")
		return false
	}
	mark_name_boundary(&c.place)
	start := c.place
	if !scratch_push(&c.include_stack, u32(target_idx)) {
		compiled_fail(c, node.tmpl, node.pos, .Out_Of_Memory, "out of memory")
		return false
	}
	if !compile_nodes(c, parsed.nodes) {
		return false
	}
	if rerr := resize(&c.include_stack, len(c.include_stack) - 1); rerr != nil {
		compiled_fail(c, node.tmpl, node.pos, .Out_Of_Memory, "out of memory")
		return false
	}
	if !place_same(c.place, start) {
		compiled_fail(c, node.tmpl, node.pos, .Place_Mismatch, "include changes HTML place")
		return false
	}
	mark_name_boundary(&c.place)
	return true
}

// compile_nodes compiles one node list in the current HTML place and scope.
@(private)
compile_nodes :: proc(c: ^Compiled, nodes: []Node) -> bool {
	for node in nodes {
		switch node.kind {
		case .Text:
			if !emit_fixed(c, node.text) {
				return false
			}
		case .Value:
			if !compile_value_node(c, node) {
				return false
			}
		case .If:
			if !compile_if(c, node) {
				return false
			}
		case .Each:
			if !compile_each(c, node) {
				return false
			}
		case .Include:
			if !compile_include(c, node) {
				return false
			}
		case .Block:
			if !compile_block(c, node) {
				return false
			}
		}
		if c.failed {
			return false
		}
		if c.place.name_error != .None {
			detail := "a tag or attribute name must be written in one piece of fixed text"
			if c.place.name_error == .Ambiguous {
				detail = "an attribute name differs between branches before '='"
			}
			compiled_fail(c, node.tmpl, node.pos, .Unsafe_Place, detail)
			return false
		}
		if c.place.script_bad_comment {
			compiled_fail(c, node.tmpl, node.pos, .Unsafe_Place, "HTML comment inside script")
			return false
		}
		if c.place.meta_bad {
			compiled_fail(c, node.tmpl, node.pos, .Unsafe_Place, "value in a meta refresh content attribute")
			return false
		}
	}
	return true
}
