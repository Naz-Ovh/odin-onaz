// Block decoders for canonical documentation YAML pages.
package docs_ir

import yaml "onaz:encoding/yaml"

@(private)
decode_blocks_node :: proc(c: ^Decode_Ctx, node: yaml.Node_Id, depth: int) -> ([]Block, Load_Error) {
	if depth > 64 {
		return nil, ctx_error(c, node, "block nesting is too deep")
	}
	seq, serr := as_seq_node(c, node, "expected 'blocks' sequence")
	if len(serr.message) > 0 {
		return nil, serr
	}
	out: [dynamic]Block
	out.allocator = c.alloc
	for ch := yaml.first_child(c.t, seq); ch != yaml.NO_NODE; ch = yaml.next_sibling(c.t, ch) {
		entry := resolve_node(c.t, ch)
		if entry == yaml.NO_NODE || yaml.node_kind(c.t, entry) != .Map {
			return nil, ctx_error(c, entry, "expected block mapping")
		}
		first := yaml.first_child(c.t, entry)
		if first == yaml.NO_NODE {
			return nil, ctx_error(c, entry, "expected single-key block mapping")
		}
		if yaml.next_sibling(c.t, first) != yaml.NO_NODE {
			return nil, ctx_error(c, first, "block mapping must have exactly one key")
		}
		key := yaml.key_text(c.t, first)
		val := resolve_node(c.t, first)
		block, berr := decode_block_one(c, key, val, depth, first)
		if len(berr.message) > 0 {
			return nil, berr
		}
		append(&out, block)
	}
	return out[:], {}
}

@(private)
decode_blocks_field :: proc(c: ^Decode_Ctx, map_id: yaml.Node_Id, depth: int) -> ([]Block, Load_Error) {
	blocks_node := map_val_id(c, map_id, "blocks")
	if blocks_node == yaml.NO_NODE {
		return nil, {}
	}
	return decode_blocks_node(c, blocks_node, depth)
}

@(private)
decode_tab_items :: proc(c: ^Decode_Ctx, node: yaml.Node_Id, depth: int) -> ([]Tab_Item, Load_Error) {
	seq, serr := as_seq_node(c, node, "expected 'tabs' sequence")
	if len(serr.message) > 0 {
		return nil, serr
	}
	out: [dynamic]Tab_Item
	out.allocator = c.alloc
	for ch := yaml.first_child(c.t, seq); ch != yaml.NO_NODE; ch = yaml.next_sibling(c.t, ch) {
		item := resolve_node(c.t, ch)
		item_map, merr := as_map_node(c, item, "expected tab mapping")
		if len(merr.message) > 0 {
			return nil, merr
		}
		tab: Tab_Item
		err: Load_Error
		tab.label, err = map_string(c, item_map, "label")
		if len(err.message) > 0 {
			return nil, err
		}
		tab.blocks, err = decode_blocks_field(c, item_map, depth + 1)
		if len(err.message) > 0 {
			return nil, err
		}
		append(&out, tab)
	}
	return out[:], {}
}

@(private)
decode_step_items :: proc(c: ^Decode_Ctx, node: yaml.Node_Id, depth: int) -> ([]Step_Item, Load_Error) {
	seq, serr := as_seq_node(c, node, "expected 'steps' sequence")
	if len(serr.message) > 0 {
		return nil, serr
	}
	out: [dynamic]Step_Item
	out.allocator = c.alloc
	for ch := yaml.first_child(c.t, seq); ch != yaml.NO_NODE; ch = yaml.next_sibling(c.t, ch) {
		item := resolve_node(c.t, ch)
		item_map, merr := as_map_node(c, item, "expected step mapping")
		if len(merr.message) > 0 {
			return nil, merr
		}
		step: Step_Item
		err: Load_Error
		step.title, err = map_string(c, item_map, "title")
		if len(err.message) > 0 {
			return nil, err
		}
		step.blocks, err = decode_blocks_field(c, item_map, depth + 1)
		if len(err.message) > 0 {
			return nil, err
		}
		append(&out, step)
	}
	return out[:], {}
}

@(private)
decode_accordion_items :: proc(c: ^Decode_Ctx, node: yaml.Node_Id, depth: int) -> ([]Accordion_Item, Load_Error) {
	seq, serr := as_seq_node(c, node, "expected 'accordions' sequence")
	if len(serr.message) > 0 {
		return nil, serr
	}
	out: [dynamic]Accordion_Item
	out.allocator = c.alloc
	for ch := yaml.first_child(c.t, seq); ch != yaml.NO_NODE; ch = yaml.next_sibling(c.t, ch) {
		item := resolve_node(c.t, ch)
		item_map, merr := as_map_node(c, item, "expected accordion mapping")
		if len(merr.message) > 0 {
			return nil, merr
		}
		acc: Accordion_Item
		err: Load_Error
		acc.title, err = map_string(c, item_map, "title")
		if len(err.message) > 0 {
			return nil, err
		}
		acc.blocks, err = decode_blocks_field(c, item_map, depth + 1)
		if len(err.message) > 0 {
			return nil, err
		}
		append(&out, acc)
	}
	return out[:], {}
}

@(private)
decode_code_block :: proc(c: ^Decode_Ctx, node: yaml.Node_Id) -> (Code_Block, Load_Error) {
	code: Code_Block
	map_id, merr := as_map_node(c, node, "expected 'code' mapping")
	if len(merr.message) > 0 {
		return code, merr
	}
	err: Load_Error
	code.lang, err = map_string(c, map_id, "lang")
	if len(err.message) > 0 {
		return code, err
	}
	code.title, err = map_string(c, map_id, "title")
	if len(err.message) > 0 {
		return code, err
	}
	code.code, err = map_string(c, map_id, "code")
	if len(err.message) > 0 {
		return code, err
	}
	code.svg, err = map_string(c, map_id, "svg")
	if len(err.message) > 0 {
		return code, err
	}
	code.setup, err = map_string(c, map_id, "setup")
	if len(err.message) > 0 {
		return code, err
	}
	code.check, err = map_maybe_bool(c, map_id, "check")
	if len(err.message) > 0 {
		return code, err
	}
	code.check_reason, err = map_string(c, map_id, "check_reason")
	if len(err.message) > 0 {
		return code, err
	}
	return code, {}
}

@(private)
decode_callout_block :: proc(c: ^Decode_Ctx, node: yaml.Node_Id) -> (Callout_Block, Load_Error) {
	callout: Callout_Block
	map_id, merr := as_map_node(c, node, "expected 'callout' mapping")
	if len(merr.message) > 0 {
		return callout, merr
	}
	kind_text, err := map_string(c, map_id, "kind")
	if len(err.message) > 0 {
		return callout, err
	}
	switch kind_text {
	case "info":
		callout.kind = .Info
	case "warn":
		callout.kind = .Warn
	case "tip":
		callout.kind = .Tip
	case:
		return callout, ctx_error(c, map_val_id(c, map_id, "kind"), "invalid callout kind")
	}
	callout.title, err = map_string(c, map_id, "title")
	if len(err.message) > 0 {
		return callout, err
	}
	callout.body, err = map_string(c, map_id, "body")
	if len(err.message) > 0 {
		return callout, err
	}
	return callout, {}
}

@(private)
decode_table_rows :: proc(c: ^Decode_Ctx, node: yaml.Node_Id) -> ([][]string, Load_Error) {
	seq, serr := as_seq_node(c, node, "expected table rows sequence")
	if len(serr.message) > 0 {
		return nil, serr
	}
	out: [dynamic][]string
	out.allocator = c.alloc
	for ch := yaml.first_child(c.t, seq); ch != yaml.NO_NODE; ch = yaml.next_sibling(c.t, ch) {
		row := resolve_node(c.t, ch)
		row_seq, rerr := as_seq_node(c, row, "expected table row sequence")
		if len(rerr.message) > 0 {
			return nil, rerr
		}
		cells, cerr := decode_string_seq(c, row_seq)
		if len(cerr.message) > 0 {
			return nil, cerr
		}
		append(&out, cells)
	}
	return out[:], {}
}

@(private)
decode_table_block :: proc(c: ^Decode_Ctx, node: yaml.Node_Id) -> (Table_Block, Load_Error) {
	table: Table_Block
	map_id, merr := as_map_node(c, node, "expected 'table' mapping")
	if len(merr.message) > 0 {
		return table, merr
	}
	headers_node := map_val_id(c, map_id, "headers")
	if headers_node != yaml.NO_NODE {
		headers, herr := decode_string_seq(c, headers_node)
		if len(herr.message) > 0 {
			return table, herr
		}
		table.headers = headers
	}
	rows_node := map_val_id(c, map_id, "rows")
	if rows_node != yaml.NO_NODE {
		rows, rerr := decode_table_rows(c, rows_node)
		if len(rerr.message) > 0 {
			return table, rerr
		}
		table.rows = rows
	}
	return table, {}
}

@(private)
decode_tree_nodes :: proc(c: ^Decode_Ctx, node: yaml.Node_Id) -> ([]Tree_Node, Load_Error) {
	seq, serr := as_seq_node(c, node, "expected file tree sequence")
	if len(serr.message) > 0 {
		return nil, serr
	}
	out: [dynamic]Tree_Node
	out.allocator = c.alloc
	for ch := yaml.first_child(c.t, seq); ch != yaml.NO_NODE; ch = yaml.next_sibling(c.t, ch) {
		item := resolve_node(c.t, ch)
		item_map, merr := as_map_node(c, item, "expected file tree node mapping")
		if len(merr.message) > 0 {
			return nil, merr
		}
		tree_node: Tree_Node
		err: Load_Error
		tree_node.name, err = map_string(c, item_map, "name")
		if len(err.message) > 0 {
			return nil, err
		}
		children_node := map_val_id(c, item_map, "children")
		if children_node != yaml.NO_NODE {
			tree_node.children, err = decode_tree_nodes(c, children_node)
			if len(err.message) > 0 {
				return nil, err
			}
		}
		append(&out, tree_node)
	}
	return out[:], {}
}

@(private)
decode_card_items :: proc(c: ^Decode_Ctx, node: yaml.Node_Id) -> ([]Card_Item, Load_Error) {
	seq, serr := as_seq_node(c, node, "expected 'cards' sequence")
	if len(serr.message) > 0 {
		return nil, serr
	}
	out: [dynamic]Card_Item
	out.allocator = c.alloc
	for ch := yaml.first_child(c.t, seq); ch != yaml.NO_NODE; ch = yaml.next_sibling(c.t, ch) {
		item := resolve_node(c.t, ch)
		item_map, merr := as_map_node(c, item, "expected card mapping")
		if len(merr.message) > 0 {
			return nil, merr
		}
		card: Card_Item
		err: Load_Error
		card.key, err = map_string(c, item_map, "key")
		if len(err.message) > 0 {
			return nil, err
		}
		card.title, err = map_string(c, item_map, "title")
		if len(err.message) > 0 {
			return nil, err
		}
		card.description, err = map_string(c, item_map, "description")
		if len(err.message) > 0 {
			return nil, err
		}
		append(&out, card)
	}
	return out[:], {}
}

@(private)
decode_do_dont_items :: proc(c: ^Decode_Ctx, node: yaml.Node_Id) -> ([]Do_Dont_Item, Load_Error) {
	seq, serr := as_seq_node(c, node, "expected 'do_dont' sequence")
	if len(serr.message) > 0 {
		return nil, serr
	}
	out: [dynamic]Do_Dont_Item
	out.allocator = c.alloc
	for ch := yaml.first_child(c.t, seq); ch != yaml.NO_NODE; ch = yaml.next_sibling(c.t, ch) {
		item := resolve_node(c.t, ch)
		item_map, merr := as_map_node(c, item, "expected do_dont item mapping")
		if len(merr.message) > 0 {
			return nil, merr
		}
		entry: Do_Dont_Item
		err: Load_Error
		entry.title, err = map_string(c, item_map, "title")
		if len(err.message) > 0 {
			return nil, err
		}
		entry.lang, err = map_string(c, item_map, "lang")
		if len(err.message) > 0 {
			return nil, err
		}
		if len(entry.lang) == 0 {
			entry.lang = clone_arena_string("odin", c.alloc)
		}
		entry.do_code, err = map_string(c, item_map, "do")
		if len(err.message) > 0 {
			return nil, err
		}
		entry.dont_code, err = map_string(c, item_map, "dont")
		if len(err.message) > 0 {
			return nil, err
		}
		entry.note, err = map_string(c, item_map, "note")
		if len(err.message) > 0 {
			return nil, err
		}
		entry.setup, err = map_string(c, item_map, "setup")
		if len(err.message) > 0 {
			return nil, err
		}
		entry.check, err = map_maybe_bool(c, item_map, "check")
		if len(err.message) > 0 {
			return nil, err
		}
		entry.check_reason, err = map_string(c, item_map, "check_reason")
		if len(err.message) > 0 {
			return nil, err
		}
		append(&out, entry)
	}
	return out[:], {}
}

@(private)
decode_block_one :: proc(
	c: ^Decode_Ctx,
	key: string,
	val: yaml.Node_Id,
	depth: int,
	err_node: yaml.Node_Id,
) -> (Block, Load_Error) {
	switch key {
	case "h2", "h3", "h4":
		text, err := decode_string_node(c, val, "expected heading text")
		if len(err.message) > 0 {
			return nil, err
		}
		level := u8(2)
		if key == "h3" {
			level = 3
		} else if key == "h4" {
			level = 4
		}
		return Heading_Block{level = level, text = text}, {}
	case "p":
		text, err := decode_string_node(c, val, "expected paragraph text")
		if len(err.message) > 0 {
			return nil, err
		}
		return Paragraph_Block{text = text}, {}
	case "bullets":
		items, err := decode_string_seq(c, val)
		if len(err.message) > 0 {
			return nil, err
		}
		return Bullets_Block{items = items}, {}
	case "code":
		code, err := decode_code_block(c, val)
		if len(err.message) > 0 {
			return nil, err
		}
		return code, {}
	case "callout":
		callout, err := decode_callout_block(c, val)
		if len(err.message) > 0 {
			return nil, err
		}
		return callout, {}
	case "tabs":
		items, err := decode_tab_items(c, val, depth)
		if len(err.message) > 0 {
			return nil, err
		}
		return Tabs_Block{items = items}, {}
	case "steps":
		items, err := decode_step_items(c, val, depth)
		if len(err.message) > 0 {
			return nil, err
		}
		return Steps_Block{items = items}, {}
	case "table":
		table, err := decode_table_block(c, val)
		if len(err.message) > 0 {
			return nil, err
		}
		return table, {}
	case "file_tree":
		nodes, err := decode_tree_nodes(c, val)
		if len(err.message) > 0 {
			return nil, err
		}
		return File_Tree_Block{nodes = nodes}, {}
	case "cards":
		items, err := decode_card_items(c, val)
		if len(err.message) > 0 {
			return nil, err
		}
		return Cards_Block{items = items}, {}
	case "accordions":
		items, err := decode_accordion_items(c, val, depth)
		if len(err.message) > 0 {
			return nil, err
		}
		return Accordions_Block{items = items}, {}
	case "do_dont":
		items, err := decode_do_dont_items(c, val)
		if len(err.message) > 0 {
			return nil, err
		}
		return Do_Dont_Block{items = items}, {}
	case "package_group":
		group_id, err := decode_string_node(c, val, "expected package group id")
		if len(err.message) > 0 {
			return nil, err
		}
		return Package_Group_Block{group_id = group_id}, {}
	case:
		return nil, ctx_error(c, err_node, "unknown block type")
	}
}
