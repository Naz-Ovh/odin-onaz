// Static-data Odin code generator for embedding the catalog in CLI builds.
package docs_ir

import "base:runtime"
import "core:fmt"
import "core:strings"
import vmem "core:mem/virtual"

@(private)
Codegen :: struct {
	out:           strings.Builder,
	decls:         strings.Builder,
	scratch_arena: vmem.Arena,
	scratch_alloc: runtime.Allocator,
	init_stmts:    [dynamic]string,
	next_id:       int,
}

@(private)
fresh_name :: proc(g: ^Codegen, prefix: string) -> string {
	g.next_id += 1
	return fmt.aprintf("%s_%d", prefix, g.next_id, allocator = g.scratch_alloc)
}

@(private)
write_odin_string :: proc(b: ^strings.Builder, text: string) {
	strings.write_byte(b, '"')
	for i in 0 ..< len(text) {
		c := text[i]
		switch c {
		case '"':
			strings.write_string(b, "\\\"")
		case '\\':
			strings.write_string(b, "\\\\")
		case '\n':
			strings.write_string(b, "\\n")
		case '\r':
			strings.write_string(b, "\\r")
		case '\t':
			strings.write_string(b, "\\t")
		case:
			if c < 0x20 || c == 0x7f {
				fmt.sbprintf(b, "\\x%02x", int(c))
			} else {
				strings.write_byte(b, c)
			}
		}
	}
	strings.write_byte(b, '"')
}

@(private)
odin_quote :: proc(g: ^Codegen, text: string) -> string {
	b: strings.Builder
	strings.builder_init(&b, g.scratch_alloc)
	write_odin_string(&b, text)
	return strings.to_string(b)
}

@(private)
array_elem_uses_init :: proc(elem_type: string) -> bool {
	switch elem_type {
	case "string", "[]string", "bool", "int", "i64", "u64", "f32", "f64", "u8", "u32":
		return false
	}
	return true
}

@(private)
slice_of_exprs :: proc(g: ^Codegen, elem_type: string, exprs: []string) -> string {
	if len(exprs) == 0 {
		return "nil"
	}
	name := fresh_name(g, "_docs_ir_arr")
	if array_elem_uses_init(elem_type) {
		fmt.sbprintf(&g.decls, "@(private)\n%s: [%d]%s\n\n", name, len(exprs), elem_type)
		for expr, idx in exprs {
			stmt := fmt.aprintf("%s[%d] = %s", name, idx, expr, allocator = g.scratch_alloc)
			append(&g.init_stmts, stmt)
		}
		return fmt.aprintf("%s[:]", name, allocator = g.scratch_alloc)
	}
	fmt.sbprintf(&g.decls, "@(private)\n%s := [?]%s{{\n", name, elem_type)
	for expr in exprs {
		fmt.sbprintf(&g.decls, "\t%s,\n", expr)
	}
	strings.write_string(&g.decls, "}\n\n")
	return fmt.aprintf("%s[:]", name, allocator = g.scratch_alloc)
}

@(private)
emit_string_slice :: proc(g: ^Codegen, items: []string) -> string {
	if len(items) == 0 {
		return "nil"
	}
	exprs := make([dynamic]string, 0, len(items), g.scratch_alloc)
	for item in items {
		append(&exprs, odin_quote(g, item))
	}
	return slice_of_exprs(g, "string", exprs[:])
}

@(private)
emit_tree_nodes :: proc(g: ^Codegen, nodes: []Tree_Node) -> string {
	if len(nodes) == 0 {
		return "nil"
	}
	exprs := make([dynamic]string, 0, len(nodes), g.scratch_alloc)
	for node in nodes {
		child_expr := ""
		if len(node.children) > 0 {
			child_expr = emit_tree_nodes(g, node.children)
		}
		b: strings.Builder
		strings.builder_init(&b, g.scratch_alloc)
		strings.write_string(&b, "docs_ir.Tree_Node{name = ")
		write_odin_string(&b, node.name)
		if len(node.children) > 0 {
			fmt.sbprintf(&b, ", children = %s", child_expr)
		}
		strings.write_byte(&b, '}')
		append(&exprs, strings.to_string(b))
	}
	return slice_of_exprs(g, "docs_ir.Tree_Node", exprs[:])
}

@(private)
emit_tab_items :: proc(g: ^Codegen, items: []Tab_Item) -> string {
	if len(items) == 0 {
		return "nil"
	}
	exprs := make([dynamic]string, 0, len(items), g.scratch_alloc)
	for item in items {
		block_expr := emit_blocks(g, item.blocks)
		b: strings.Builder
		strings.builder_init(&b, g.scratch_alloc)
		strings.write_string(&b, "docs_ir.Tab_Item{label = ")
		write_odin_string(&b, item.label)
		if len(item.blocks) > 0 {
			fmt.sbprintf(&b, ", blocks = %s", block_expr)
		}
		strings.write_byte(&b, '}')
		append(&exprs, strings.to_string(b))
	}
	return slice_of_exprs(g, "docs_ir.Tab_Item", exprs[:])
}

@(private)
emit_step_items :: proc(g: ^Codegen, items: []Step_Item) -> string {
	if len(items) == 0 {
		return "nil"
	}
	exprs := make([dynamic]string, 0, len(items), g.scratch_alloc)
	for item in items {
		block_expr := emit_blocks(g, item.blocks)
		b: strings.Builder
		strings.builder_init(&b, g.scratch_alloc)
		strings.write_string(&b, "docs_ir.Step_Item{title = ")
		write_odin_string(&b, item.title)
		if len(item.blocks) > 0 {
			fmt.sbprintf(&b, ", blocks = %s", block_expr)
		}
		strings.write_byte(&b, '}')
		append(&exprs, strings.to_string(b))
	}
	return slice_of_exprs(g, "docs_ir.Step_Item", exprs[:])
}

@(private)
emit_accordion_items :: proc(g: ^Codegen, items: []Accordion_Item) -> string {
	if len(items) == 0 {
		return "nil"
	}
	exprs := make([dynamic]string, 0, len(items), g.scratch_alloc)
	for item in items {
		block_expr := emit_blocks(g, item.blocks)
		b: strings.Builder
		strings.builder_init(&b, g.scratch_alloc)
		strings.write_string(&b, "docs_ir.Accordion_Item{title = ")
		write_odin_string(&b, item.title)
		if len(item.blocks) > 0 {
			fmt.sbprintf(&b, ", blocks = %s", block_expr)
		}
		strings.write_byte(&b, '}')
		append(&exprs, strings.to_string(b))
	}
	return slice_of_exprs(g, "docs_ir.Accordion_Item", exprs[:])
}

@(private)
emit_table_rows :: proc(g: ^Codegen, rows: [][]string) -> string {
	if len(rows) == 0 {
		return "nil"
	}
	exprs := make([dynamic]string, 0, len(rows), g.scratch_alloc)
	for row in rows {
		append(&exprs, emit_string_slice(g, row))
	}
	return slice_of_exprs(g, "[]string", exprs[:])
}

@(private)
emit_card_items :: proc(g: ^Codegen, items: []Card_Item) -> string {
	if len(items) == 0 {
		return "nil"
	}
	exprs := make([dynamic]string, 0, len(items), g.scratch_alloc)
	for item in items {
		b: strings.Builder
		strings.builder_init(&b, g.scratch_alloc)
		strings.write_string(&b, "docs_ir.Card_Item{key = ")
		write_odin_string(&b, item.key)
		strings.write_string(&b, ", title = ")
		write_odin_string(&b, item.title)
		strings.write_string(&b, ", description = ")
		write_odin_string(&b, item.description)
		strings.write_byte(&b, '}')
		append(&exprs, strings.to_string(b))
	}
	return slice_of_exprs(g, "docs_ir.Card_Item", exprs[:])
}

@(private)
emit_do_dont_items :: proc(g: ^Codegen, items: []Do_Dont_Item) -> string {
	if len(items) == 0 {
		return "nil"
	}
	exprs := make([dynamic]string, 0, len(items), g.scratch_alloc)
	for item in items {
		b: strings.Builder
		strings.builder_init(&b, g.scratch_alloc)
		strings.write_string(&b, "docs_ir.Do_Dont_Item{title = ")
		write_odin_string(&b, item.title)
		strings.write_string(&b, ", lang = ")
		write_odin_string(&b, item.lang)
		strings.write_string(&b, ", do_code = ")
		write_odin_string(&b, item.do_code)
		strings.write_string(&b, ", dont_code = ")
		write_odin_string(&b, item.dont_code)
		strings.write_string(&b, ", note = ")
		write_odin_string(&b, item.note)
		if len(item.setup) > 0 {
			strings.write_string(&b, ", setup = ")
			write_odin_string(&b, item.setup)
		}
		if chk, has := item.check.?; has {
			fmt.sbprintf(&b, ", check = %v", chk)
		}
		if len(item.check_reason) > 0 {
			strings.write_string(&b, ", check_reason = ")
			write_odin_string(&b, item.check_reason)
		}
		strings.write_byte(&b, '}')
		append(&exprs, strings.to_string(b))
	}
	return slice_of_exprs(g, "docs_ir.Do_Dont_Item", exprs[:])
}

@(private)
emit_blocks :: proc(g: ^Codegen, blocks: []Block) -> string {
	if len(blocks) == 0 {
		return "nil"
	}
	exprs := make([dynamic]string, 0, len(blocks), g.scratch_alloc)
	for block in blocks {
		append(&exprs, emit_block_expr(g, block))
	}
	return slice_of_exprs(g, "docs_ir.Block", exprs[:])
}

@(private)
emit_heading_expr :: proc(g: ^Codegen, value: Heading_Block) -> string {
	b: strings.Builder
	strings.builder_init(&b, g.scratch_alloc)
	fmt.sbprintf(&b, "docs_ir.Heading_Block{{level = %d, text = ", int(value.level))
	write_odin_string(&b, value.text)
	strings.write_byte(&b, '}')
	return strings.to_string(b)
}

@(private)
emit_code_expr :: proc(g: ^Codegen, value: Code_Block) -> string {
	b: strings.Builder
	strings.builder_init(&b, g.scratch_alloc)
	strings.write_string(&b, "docs_ir.Code_Block{lang = ")
	write_odin_string(&b, value.lang)
	strings.write_string(&b, ", title = ")
	write_odin_string(&b, value.title)
	strings.write_string(&b, ", code = ")
	write_odin_string(&b, value.code)
	if len(value.svg) > 0 {
		strings.write_string(&b, ", svg = ")
		write_odin_string(&b, value.svg)
	}
	if len(value.setup) > 0 {
		strings.write_string(&b, ", setup = ")
		write_odin_string(&b, value.setup)
	}
	if chk, has := value.check.?; has {
		fmt.sbprintf(&b, ", check = %v", chk)
	}
	if len(value.check_reason) > 0 {
		strings.write_string(&b, ", check_reason = ")
		write_odin_string(&b, value.check_reason)
	}
	strings.write_byte(&b, '}')
	return strings.to_string(b)
}

@(private)
emit_callout_expr :: proc(g: ^Codegen, value: Callout_Block) -> string {
	kind := ".Info"
	switch value.kind {
	case .Info:
		kind = ".Info"
	case .Warn:
		kind = ".Warn"
	case .Tip:
		kind = ".Tip"
	}
	b: strings.Builder
	strings.builder_init(&b, g.scratch_alloc)
	fmt.sbprintf(&b, "docs_ir.Callout_Block{{kind = %s, title = ", kind)
	write_odin_string(&b, value.title)
	strings.write_string(&b, ", body = ")
	write_odin_string(&b, value.body)
	strings.write_byte(&b, '}')
	return strings.to_string(b)
}

@(private)
emit_block_expr :: proc(g: ^Codegen, block: Block) -> string {
	switch value in block {
	case Heading_Block:
		return emit_heading_expr(g, value)
	case Paragraph_Block:
		b: strings.Builder
		strings.builder_init(&b, g.scratch_alloc)
		strings.write_string(&b, "docs_ir.Paragraph_Block{text = ")
		write_odin_string(&b, value.text)
		strings.write_byte(&b, '}')
		return strings.to_string(b)
	case Bullets_Block:
		items := emit_string_slice(g, value.items)
		b: strings.Builder
		strings.builder_init(&b, g.scratch_alloc)
		fmt.sbprintf(&b, "docs_ir.Bullets_Block{{items = %s}}", items)
		return strings.to_string(b)
	case Code_Block:
		return emit_code_expr(g, value)
	case Callout_Block:
		return emit_callout_expr(g, value)
	case Tabs_Block:
		items := emit_tab_items(g, value.items)
		b: strings.Builder
		strings.builder_init(&b, g.scratch_alloc)
		fmt.sbprintf(&b, "docs_ir.Tabs_Block{{items = %s}}", items)
		return strings.to_string(b)
	case Steps_Block:
		items := emit_step_items(g, value.items)
		b: strings.Builder
		strings.builder_init(&b, g.scratch_alloc)
		fmt.sbprintf(&b, "docs_ir.Steps_Block{{items = %s}}", items)
		return strings.to_string(b)
	case Table_Block:
		headers := emit_string_slice(g, value.headers)
		rows := emit_table_rows(g, value.rows)
		b: strings.Builder
		strings.builder_init(&b, g.scratch_alloc)
		fmt.sbprintf(&b, "docs_ir.Table_Block{{headers = %s, rows = %s}}", headers, rows)
		return strings.to_string(b)
	case File_Tree_Block:
		nodes := emit_tree_nodes(g, value.nodes)
		b: strings.Builder
		strings.builder_init(&b, g.scratch_alloc)
		fmt.sbprintf(&b, "docs_ir.File_Tree_Block{{nodes = %s}}", nodes)
		return strings.to_string(b)
	case Cards_Block:
		items := emit_card_items(g, value.items)
		b: strings.Builder
		strings.builder_init(&b, g.scratch_alloc)
		fmt.sbprintf(&b, "docs_ir.Cards_Block{{items = %s}}", items)
		return strings.to_string(b)
	case Accordions_Block:
		items := emit_accordion_items(g, value.items)
		b: strings.Builder
		strings.builder_init(&b, g.scratch_alloc)
		fmt.sbprintf(&b, "docs_ir.Accordions_Block{{items = %s}}", items)
		return strings.to_string(b)
	case Do_Dont_Block:
		items := emit_do_dont_items(g, value.items)
		b: strings.Builder
		strings.builder_init(&b, g.scratch_alloc)
		fmt.sbprintf(&b, "docs_ir.Do_Dont_Block{{items = %s}}", items)
		return strings.to_string(b)
	case Package_Group_Block:
		b: strings.Builder
		strings.builder_init(&b, g.scratch_alloc)
		strings.write_string(&b, "docs_ir.Package_Group_Block{group_id = ")
		write_odin_string(&b, value.group_id)
		strings.write_byte(&b, '}')
		return strings.to_string(b)
	}
	return "nil"
}

@(private)
emit_api_items :: proc(g: ^Codegen, items: []Api_Item) -> string {
	if len(items) == 0 {
		return "nil"
	}
	exprs := make([dynamic]string, 0, len(items), g.scratch_alloc)
	for item in items {
		b: strings.Builder
		strings.builder_init(&b, g.scratch_alloc)
		strings.write_string(&b, "docs_ir.Api_Item{name = ")
		write_odin_string(&b, item.name)
		strings.write_string(&b, ", sig = ")
		write_odin_string(&b, item.sig)
		strings.write_string(&b, ", brief = ")
		write_odin_string(&b, item.brief)
		if len(item.details) > 0 {
			strings.write_string(&b, ", details = ")
			write_odin_string(&b, item.details)
		}
		if len(item.example) > 0 {
			strings.write_string(&b, ", example = ")
			write_odin_string(&b, item.example)
		}
		strings.write_byte(&b, '}')
		append(&exprs, strings.to_string(b))
	}
	return slice_of_exprs(g, "docs_ir.Api_Item", exprs[:])
}

@(private)
emit_package_spec :: proc(g: ^Codegen, pkg: ^Package_Spec) -> string {
	platforms := emit_string_slice(g, pkg.platforms)
	depends := emit_string_slice(g, pkg.depends)
	highlights := emit_string_slice(g, pkg.highlights)
	api := emit_api_items(g, pkg.api)
	b: strings.Builder
	strings.builder_init(&b, g.scratch_alloc)
	strings.write_string(&b, "docs_ir.Package_Spec{import_path = ")
	write_odin_string(&b, pkg.import_path)
	strings.write_string(&b, ", name = ")
	write_odin_string(&b, pkg.name)
	strings.write_string(&b, ", path = ")
	write_odin_string(&b, pkg.path)
	strings.write_string(&b, ", brief = ")
	write_odin_string(&b, pkg.brief)
	if len(pkg.details) > 0 {
		strings.write_string(&b, ", details = ")
		write_odin_string(&b, pkg.details)
	}
	strings.write_string(&b, ", status = ")
	write_odin_string(&b, pkg.status)
	strings.write_string(&b, ", guide = ")
	write_odin_string(&b, pkg.guide)
	strings.write_string(&b, ", example = ")
	write_odin_string(&b, pkg.example)
	fmt.sbprintf(&b, ", wasm_safe = %v", pkg.wasm_safe)
	if len(pkg.platforms) > 0 {
		fmt.sbprintf(&b, ", platforms = %s", platforms)
	}
	if len(pkg.depends) > 0 {
		fmt.sbprintf(&b, ", depends = %s", depends)
	}
	if len(pkg.highlights) > 0 {
		fmt.sbprintf(&b, ", highlights = %s", highlights)
	}
	if len(pkg.api) > 0 {
		fmt.sbprintf(&b, ", api = %s", api)
	}
	if ai, has_ai := pkg.ai.?; has_ai {
		ai_b: strings.Builder
		strings.builder_init(&ai_b, g.scratch_alloc)
		strings.write_string(&ai_b, "docs_ir.Ai_Guide{purpose = ")
		write_odin_string(&ai_b, ai.purpose)
		strings.write_string(&ai_b, ", use_when = ")
		write_odin_string(&ai_b, ai.use_when)
		strings.write_string(&ai_b, ", not_when = ")
		write_odin_string(&ai_b, ai.not_when)
		strings.write_string(&ai_b, ", memory = ")
		write_odin_string(&ai_b, ai.memory)
		strings.write_string(&ai_b, ", errors = ")
		write_odin_string(&ai_b, ai.errors)
		if runs, has := ai.example_runs.?; has {
			fmt.sbprintf(&ai_b, ", example_runs = %v", runs)
		}
		strings.write_string(&ai_b, ", example = ")
		write_odin_string(&ai_b, ai.example)
		if len(ai.mistakes) > 0 {
			mistakes := emit_string_slice(g, ai.mistakes)
			fmt.sbprintf(&ai_b, ", mistakes = %s", mistakes)
		}
		strings.write_byte(&ai_b, '}')
		fmt.sbprintf(&b, ", ai = %s", strings.to_string(ai_b))
	}
	strings.write_byte(&b, '}')
	return strings.to_string(b)
}

@(private)
emit_package_group :: proc(g: ^Codegen, group: ^Package_Group) -> string {
	exprs := make([dynamic]string, 0, len(group.packages), g.scratch_alloc)
	for pi in 0 ..< len(group.packages) {
		pkg := &group.packages[pi]
		append(&exprs, emit_package_spec(g, pkg))
	}
	pkgs := slice_of_exprs(g, "docs_ir.Package_Spec", exprs[:])
	b: strings.Builder
	strings.builder_init(&b, g.scratch_alloc)
	strings.write_string(&b, "docs_ir.Package_Group{id = ")
	write_odin_string(&b, group.id)
	strings.write_string(&b, ", title = ")
	write_odin_string(&b, group.title)
	strings.write_string(&b, ", description = ")
	write_odin_string(&b, group.description)
	if len(group.packages) > 0 {
		fmt.sbprintf(&b, ", packages = %s", pkgs)
	}
	strings.write_byte(&b, '}')
	return strings.to_string(b)
}

@(private)
emit_page_slice :: proc(g: ^Codegen, pages: []Page) -> string {
	if len(pages) == 0 {
		return "nil"
	}
	exprs := make([dynamic]string, 0, len(pages), g.scratch_alloc)
	for pi in 0 ..< len(pages) {
		append(&exprs, emit_page(g, &pages[pi]))
	}
	return slice_of_exprs(g, "docs_ir.Page", exprs[:])
}

@(private)
emit_page :: proc(g: ^Codegen, page: ^Page) -> string {
	aliases := emit_string_slice(g, page.aliases)
	see := emit_string_slice(g, page.see)
	blocks := emit_blocks(g, page.blocks)
	children := ""
	if len(page.children) > 0 {
		children = emit_page_slice(g, page.children)
	}
	b: strings.Builder
	strings.builder_init(&b, g.scratch_alloc)
	strings.write_string(&b, "docs_ir.Page{key = ")
	write_odin_string(&b, page.key)
	strings.write_string(&b, ", slug = ")
	write_odin_string(&b, page.slug)
	strings.write_string(&b, ", folder = ")
	write_odin_string(&b, page.folder)
	strings.write_string(&b, ", title = ")
	write_odin_string(&b, page.title)
	strings.write_string(&b, ", brief = ")
	write_odin_string(&b, page.brief)
	if len(page.library) > 0 {
		strings.write_string(&b, ", library = ")
		write_odin_string(&b, page.library)
	}
	if len(page.source) > 0 {
		strings.write_string(&b, ", source = ")
		write_odin_string(&b, page.source)
	}
	if len(page.file_path) > 0 {
		strings.write_string(&b, ", file_path = ")
		write_odin_string(&b, page.file_path)
	}
	if len(page.section) > 0 {
		strings.write_string(&b, ", section = ")
		write_odin_string(&b, page.section)
	}
	if len(page.legacy_path) > 0 {
		strings.write_string(&b, ", legacy_path = ")
		write_odin_string(&b, page.legacy_path)
	}
	if len(page.parent) > 0 {
		strings.write_string(&b, ", parent = ")
		write_odin_string(&b, page.parent)
	}
	if len(page.aliases) > 0 {
		fmt.sbprintf(&b, ", aliases = %s", aliases)
	}
	if len(page.see) > 0 {
		fmt.sbprintf(&b, ", see = %s", see)
	}
	if len(page.setup) > 0 {
		strings.write_string(&b, ", setup = ")
		write_odin_string(&b, page.setup)
	}
	if len(page.blocks) > 0 {
		fmt.sbprintf(&b, ", blocks = %s", blocks)
	}
	if len(page.children) > 0 {
		fmt.sbprintf(&b, ", children = %s", children)
	}
	strings.write_byte(&b, '}')
	return strings.to_string(b)
}

@(private)
emit_section :: proc(g: ^Codegen, section: ^Section) -> string {
	pages := emit_page_slice(g, section.pages)
	b: strings.Builder
	strings.builder_init(&b, g.scratch_alloc)
	strings.write_string(&b, "docs_ir.Section{id = ")
	write_odin_string(&b, section.id)
	strings.write_string(&b, ", folder = ")
	write_odin_string(&b, section.folder)
	strings.write_string(&b, ", title = ")
	write_odin_string(&b, section.title)
	if len(section.pages) > 0 {
		fmt.sbprintf(&b, ", pages = %s", pages)
	}
	strings.write_byte(&b, '}')
	return strings.to_string(b)
}

@(private)
emit_site_expr :: proc(g: ^Codegen, site: ^Site_Config) -> string {
	b: strings.Builder
	strings.builder_init(&b, g.scratch_alloc)
	strings.write_string(&b, "docs_ir.Site_Config{name = ")
	write_odin_string(&b, site.name)
	strings.write_string(&b, ", tagline = ")
	write_odin_string(&b, site.tagline)
	strings.write_string(&b, ", base_url = ")
	write_odin_string(&b, site.base_url)
	strings.write_string(&b, ", docs_base_path = ")
	write_odin_string(&b, site.docs_base_path)
	strings.write_string(&b, ", repo_url = ")
	write_odin_string(&b, site.repo_url)
	strings.write_string(&b, ", license = ")
	write_odin_string(&b, site.license)
	strings.write_byte(&b, '}')
	return strings.to_string(b)
}

@(private)
render_init_procs :: proc(g: ^Codegen) {
	if len(g.init_stmts) == 0 {
		return
	}
	chunk_size :: 48
	if len(g.init_stmts) <= chunk_size {
		strings.write_string(&g.out, "@(init)\n@(private)\n_docs_ir_init :: proc \"contextless\"() {\n")
		for stmt in g.init_stmts {
			fmt.sbprintf(&g.out, "\t%s\n", stmt)
		}
		strings.write_string(&g.out, "}\n\n")
		return
	}
	chunk_count := (len(g.init_stmts) + chunk_size - 1) / chunk_size
	for ci in 0 ..< chunk_count {
		start := ci * chunk_size
		end := min(start + chunk_size, len(g.init_stmts))
		fmt.sbprintf(&g.out, "@(private)\n_docs_ir_init_%d :: proc \"contextless\"() {{\n", ci)
		for si in start ..< end {
			fmt.sbprintf(&g.out, "\t%s\n", g.init_stmts[si])
		}
		strings.write_string(&g.out, "}\n\n")
	}
	strings.write_string(&g.out, "@(init)\n@(private)\n_docs_ir_init :: proc \"contextless\"() {\n")
	for ci in 0 ..< chunk_count {
		fmt.sbprintf(&g.out, "\t_docs_ir_init_%d()\n", ci)
	}
	strings.write_string(&g.out, "}\n\n")
}

// render_odin_embedded emits static backing arrays plus a Catalog variable.
render_odin_embedded :: proc(
	cat: ^Catalog,
	pkg_name := "main",
	var_name := "EMBEDDED_CATALOG",
	allocator := context.allocator,
) -> string {
	g: Codegen
	strings.builder_init(&g.out, allocator)
	if aerr := vmem.arena_init_growing(&g.scratch_arena); aerr != nil {
		return strings.to_string(g.out)
	}
	defer vmem.arena_destroy(&g.scratch_arena)
	g.scratch_alloc = vmem.arena_allocator(&g.scratch_arena)
	strings.builder_init(&g.decls, g.scratch_alloc)
	g.init_stmts = make([dynamic]string, 0, 32, g.scratch_alloc)
	fmt.sbprintf(&g.out, "package %s\n\nimport docs_ir \"../docs_ir\"\n\n", pkg_name)
	if cat == nil {
		fmt.sbprintf(&g.out, "%s := docs_ir.Catalog{{}}\n", var_name)
		return strings.to_string(g.out)
	}
	site_expr := emit_site_expr(&g, &cat.site)
	section_exprs := make([dynamic]string, 0, len(cat.sections), g.scratch_alloc)
	for si in 0 ..< len(cat.sections) {
		section := &cat.sections[si]
		append(&section_exprs, emit_section(&g, section))
	}
	sections_expr := slice_of_exprs(&g, "docs_ir.Section", section_exprs[:])
	group_exprs := make([dynamic]string, 0, len(cat.package_groups), g.scratch_alloc)
	for gi in 0 ..< len(cat.package_groups) {
		group := &cat.package_groups[gi]
		append(&group_exprs, emit_package_group(&g, group))
	}
	groups_expr := slice_of_exprs(&g, "docs_ir.Package_Group", group_exprs[:])
	library_exprs := make([dynamic]string, 0, len(cat.libraries), g.scratch_alloc)
	for li in 0 ..< len(cat.libraries) {
		lib := &cat.libraries[li]
		append(&library_exprs, emit_library(&g, lib))
	}
	libraries_expr := slice_of_exprs(&g, "docs_ir.Library", library_exprs[:])
	strings.write_string(&g.out, strings.to_string(g.decls))
	render_init_procs(&g)
	strings.write_string(&g.out, var_name)
	strings.write_string(&g.out, " := docs_ir.Catalog{\n\tsite = ")
	strings.write_string(&g.out, site_expr)
	strings.write_string(&g.out, ",\n\tsections = ")
	strings.write_string(&g.out, sections_expr)
	strings.write_string(&g.out, ",\n\tpackage_groups = ")
	strings.write_string(&g.out, groups_expr)
	strings.write_string(&g.out, ",\n\tlibraries = ")
	strings.write_string(&g.out, libraries_expr)
	strings.write_string(&g.out, ",\n}\n")
	return strings.to_string(g.out)
}

// write_odin_embedded atomically writes the generated embedded catalog source.
@(require_results)
write_odin_embedded :: proc(
	cat: ^Catalog,
	out_path: string,
	pkg_name := "main",
	var_name := "EMBEDDED_CATALOG",
	allocator := context.allocator,
) -> Load_Error {
	text := render_odin_embedded(cat, pkg_name, var_name, allocator)
	defer delete(text, allocator)
	return write_text_atomic(out_path, text, allocator)
}
