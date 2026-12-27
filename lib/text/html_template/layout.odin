// Layout chain and block override resolution for one view.
package html_template

@(private)
str_in_list :: proc(list: []string, s: string) -> bool {
	for x in list {
		if x == s {
			return true
		}
	}
	return false
}

@(private)
collect_block_names :: proc(c: ^Compiled, nodes: []Node, out: ^[dynamic]string) -> bool {
	for node in nodes {
		switch node.kind {
		case .Block:
			if !scratch_push(out, node.text) {
				compiled_fail(c, node.tmpl, node.pos, .Out_Of_Memory, "out of memory")
				return false
			}
			if !collect_block_names(c, node.body, out) {
				return false
			}
		case .If:
			for br in node.branches {
				if !collect_block_names(c, br.body, out) {
					return false
				}
			}
			if !collect_block_names(c, node.else_body, out) {
				return false
			}
		case .Each:
			if !collect_block_names(c, node.body, out) {
				return false
			}
			if !collect_block_names(c, node.else_body, out) {
				return false
			}
		case .Text, .Value, .Include:
		}
	}
	return true
}

@(private)
build_layout_chain :: proc(c: ^Compiled, root: int, chain: ^[dynamic]u32) -> bool {
	cur := root
	for {
		entry_idx, pok := ensure_parsed(c, cur)
		if !pok {
			return false
		}
		parsed := c.parsed[entry_idx].parsed
		if !scratch_push(chain, u32(cur)) {
			compiled_fail(c, u32(cur), 0, .Out_Of_Memory, "out of memory")
			return false
		}
		if !parsed.has_extends {
			return true
		}
		next_idx := find_template_index(c.set, parsed.extends_name)
		if next_idx < 0 {
			compiled_fail(c, u32(cur), parsed.extends_pos, .Unknown_Layout, "unknown layout template")
			return false
		}
		for ex in chain^ {
			if int(ex) == next_idx {
				compiled_fail(c, u32(cur), parsed.extends_pos, .Layout_Cycle, "layout cycle")
				return false
			}
		}
		if len(chain^) >= MAX_NESTING {
			compiled_fail(c, u32(cur), parsed.extends_pos, .Depth_Limit, "layout nesting is too deep")
			return false
		}
		cur = next_idx
	}
}

@(private)
validate_extending_template :: proc(c: ^Compiled, tmpl: int) -> bool {
	entry_idx, pok := ensure_parsed(c, tmpl)
	if !pok {
		return false
	}
	parsed := c.parsed[entry_idx].parsed
	for node in parsed.nodes {
		if node.kind == .Block {
			continue
		}
		if node.kind == .Text && len(trim_ascii(node.text)) == 0 {
			continue
		}
		compiled_fail(c, u32(tmpl), node.pos, .Invalid_Extends, "content outside blocks in extending template")
		return false
	}
	return true
}

@(private)
collect_overrides :: proc(c: ^Compiled, chain: []u32) -> bool {
	for ci in 0 ..< len(chain) - 1 {
		tmpl := int(chain[ci])
		entry_idx, pok := ensure_parsed(c, tmpl)
		if !pok {
			return false
		}
		parsed := c.parsed[entry_idx].parsed
		local: [dynamic]string
		local.allocator = c.scratch
		for node in parsed.nodes {
			if node.kind != .Block {
				continue
			}
			if str_in_list(local[:], node.text) {
				compiled_fail(c, u32(tmpl), node.pos, .Syntax, "duplicate block name in template")
				return false
			}
			if !scratch_push(&local, node.text) {
				compiled_fail(c, u32(tmpl), node.pos, .Out_Of_Memory, "out of memory")
				return false
			}
			if !str_in_list(c.base_blocks[:], node.text) {
				compiled_fail(c, u32(tmpl), node.pos, .Unknown_Block, "block is not defined in the layout")
				return false
			}
			if _, existing := find_override(c, node.text); existing {
				continue
			}
			if !scratch_push(&c.overrides, Block_Override{
				name = node.text,
				body = node.body,
				tmpl = u32(tmpl),
				pos = node.pos,
			}) {
				compiled_fail(c, u32(tmpl), node.pos, .Out_Of_Memory, "out of memory")
				return false
			}
		}
	}
	return true
}

// compile_template_chain resolves extends, blocks and includes for root.
@(private)
compile_template_chain :: proc(c: ^Compiled, root: int) -> bool {
	chain: [dynamic]u32
	chain.allocator = c.scratch
	if !build_layout_chain(c, root, &chain) {
		return false
	}
	for ci in 0 ..< len(chain) - 1 {
		if !validate_extending_template(c, int(chain[ci])) {
			return false
		}
	}
	base_idx := int(chain[len(chain) - 1])
	base_entry, pok := ensure_parsed(c, base_idx)
	if !pok {
		return false
	}
	base_parsed := c.parsed[base_entry].parsed
	if !collect_block_names(c, base_parsed.nodes, &c.base_blocks) {
		return false
	}
	if !collect_overrides(c, chain[:]) {
		return false
	}
	pushed_base := false
	if base_idx != root {
		if !scratch_push(&c.include_stack, u32(base_idx)) {
			compiled_fail(c, u32(base_idx), 0, .Out_Of_Memory, "out of memory")
			return false
		}
		pushed_base = true
	}
	if !compile_nodes(c, base_parsed.nodes) {
		return false
	}
	if pushed_base {
		if rerr := resize(&c.include_stack, len(c.include_stack) - 1); rerr != nil {
			compiled_fail(c, u32(base_idx), 0, .Out_Of_Memory, "out of memory")
			return false
		}
	}
	return true
}
