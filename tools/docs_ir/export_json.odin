// Deterministic JSON bundle exporter and atomic site file writer.
package docs_ir

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"

@(private)
json_write_string :: proc(b: ^strings.Builder, text: string) {
	strings.write_byte(b, '"')
	for i in 0 ..< len(text) {
		c := text[i]
		switch c {
		case '"':
			strings.write_string(b, "\\\"")
		case '\\':
			strings.write_string(b, "\\\\")
		case '\b':
			strings.write_string(b, "\\b")
		case '\f':
			strings.write_string(b, "\\f")
		case '\n':
			strings.write_string(b, "\\n")
		case '\r':
			strings.write_string(b, "\\r")
		case '\t':
			strings.write_string(b, "\\t")
		case:
			if c < 0x20 || c == 0x7f {
				fmt.sbprintf(b, "\\u%04x", int(c))
			} else {
				strings.write_byte(b, c)
			}
		}
	}
	strings.write_byte(b, '"')
}

@(private)
json_write_string_array :: proc(b: ^strings.Builder, items: []string) {
	strings.write_byte(b, '[')
	for item, idx in items {
		if idx > 0 {
			strings.write_byte(b, ',')
		}
		json_write_string(b, item)
	}
	strings.write_byte(b, ']')
}

@(private)
json_write_tree_nodes :: proc(b: ^strings.Builder, nodes: []Tree_Node) {
	strings.write_byte(b, '[')
	for node, idx in nodes {
		if idx > 0 {
			strings.write_byte(b, ',')
		}
		strings.write_string(b, "{\"name\":")
		json_write_string(b, node.name)
		strings.write_string(b, ",\"children\":")
		json_write_tree_nodes(b, node.children)
		strings.write_byte(b, '}')
	}
	strings.write_byte(b, ']')
}

@(private)
json_write_toc_blocks :: proc(
	b: ^strings.Builder,
	blocks: []Block,
	allocator: runtime.Allocator,
	first: ^bool,
	depth: int,
) {
	if depth > 64 {
		return
	}
	for block in blocks {
		switch value in block {
		case Heading_Block:
			if !first^ {
				strings.write_byte(b, ',')
			}
			first^ = false
			strings.write_string(b, "{\"level\":")
			fmt.sbprintf(b, "%d", int(value.level))
			strings.write_string(b, ",\"id\":")
			anchor := heading_anchor(value.text, allocator)
			json_write_string(b, anchor)
			delete(anchor, allocator)
			strings.write_string(b, ",\"text\":")
			json_write_string(b, value.text)
			strings.write_byte(b, '}')
		case Tabs_Block:
			for item in value.items {
				json_write_toc_blocks(b, item.blocks, allocator, first, depth + 1)
			}
		case Steps_Block:
			for item in value.items {
				json_write_toc_blocks(b, item.blocks, allocator, first, depth + 1)
			}
		case Accordions_Block:
			for item in value.items {
				json_write_toc_blocks(b, item.blocks, allocator, first, depth + 1)
			}
		case Paragraph_Block, Bullets_Block, Code_Block, Callout_Block, Table_Block, File_Tree_Block, Cards_Block,
		     Do_Dont_Block, Package_Group_Block:
		}
	}
}

@(private)
json_write_heading_block :: proc(b: ^strings.Builder, value: Heading_Block, allocator: runtime.Allocator) {
	strings.write_string(b, "{\"type\":\"heading\",\"level\":")
	fmt.sbprintf(b, "%d", int(value.level))
	strings.write_string(b, ",\"id\":")
	anchor := heading_anchor(value.text, allocator)
	json_write_string(b, anchor)
	delete(anchor, allocator)
	strings.write_string(b, ",\"text\":")
	json_write_string(b, value.text)
	strings.write_byte(b, '}')
}

@(private)
json_write_bullets_block :: proc(b: ^strings.Builder, value: Bullets_Block) {
	strings.write_string(b, "{\"type\":\"bullets\",\"items\":")
	json_write_string_array(b, value.items)
	strings.write_byte(b, '}')
}

@(private)
json_write_code_block :: proc(b: ^strings.Builder, value: Code_Block) {
	strings.write_string(b, "{\"type\":\"code\",\"lang\":")
	json_write_string(b, value.lang)
	strings.write_string(b, ",\"title\":")
	json_write_string(b, value.title)
	strings.write_string(b, ",\"code\":")
	json_write_string(b, value.code)
	strings.write_byte(b, '}')
}

@(private)
json_write_callout_block :: proc(b: ^strings.Builder, value: Callout_Block) {
	strings.write_string(b, "{\"type\":\"callout\",\"kind\":")
	kind := "info"
	switch value.kind {
	case .Info:
		kind = "info"
	case .Warn:
		kind = "warn"
	case .Tip:
		kind = "tip"
	}
	json_write_string(b, kind)
	strings.write_string(b, ",\"title\":")
	json_write_string(b, value.title)
	strings.write_string(b, ",\"body\":")
	json_write_string(b, value.body)
	strings.write_byte(b, '}')
}

@(private)
json_write_table_block :: proc(b: ^strings.Builder, value: Table_Block) {
	strings.write_string(b, "{\"type\":\"table\",\"headers\":")
	json_write_string_array(b, value.headers)
	strings.write_string(b, ",\"rows\":[")
	for row, idx in value.rows {
		if idx > 0 {
			strings.write_byte(b, ',')
		}
		json_write_string_array(b, row)
	}
	strings.write_string(b, "]}")
}

@(private)
json_write_nested_blocks :: proc(
	b: ^strings.Builder,
	cat: ^Catalog,
	blocks: []Block,
	allocator: runtime.Allocator,
	depth: int,
) {
	strings.write_byte(b, '[')
	for block, idx in blocks {
		if idx > 0 {
			strings.write_byte(b, ',')
		}
		json_write_block_item(b, cat, block, allocator, depth + 1)
	}
	strings.write_byte(b, ']')
}

@(private)
json_write_tabs_block :: proc(
	b: ^strings.Builder,
	cat: ^Catalog,
	value: Tabs_Block,
	allocator: runtime.Allocator,
	depth: int,
) {
	strings.write_string(b, "{\"type\":\"tabs\",\"items\":[")
	for item, idx in value.items {
		if idx > 0 {
			strings.write_byte(b, ',')
		}
		strings.write_string(b, "{\"label\":")
		json_write_string(b, item.label)
		strings.write_string(b, ",\"blocks\":")
		json_write_nested_blocks(b, cat, item.blocks, allocator, depth)
		strings.write_byte(b, '}')
	}
	strings.write_string(b, "]}")
}

@(private)
json_write_steps_block :: proc(
	b: ^strings.Builder,
	cat: ^Catalog,
	value: Steps_Block,
	allocator: runtime.Allocator,
	depth: int,
) {
	strings.write_string(b, "{\"type\":\"steps\",\"items\":[")
	for item, idx in value.items {
		if idx > 0 {
			strings.write_byte(b, ',')
		}
		strings.write_string(b, "{\"title\":")
		json_write_string(b, item.title)
		strings.write_string(b, ",\"blocks\":")
		json_write_nested_blocks(b, cat, item.blocks, allocator, depth)
		strings.write_byte(b, '}')
	}
	strings.write_string(b, "]}")
}

@(private)
json_write_cards_block :: proc(
	b: ^strings.Builder,
	cat: ^Catalog,
	value: Cards_Block,
	allocator: runtime.Allocator,
) {
	strings.write_string(b, "{\"type\":\"cards\",\"items\":[")
	for item, idx in value.items {
		if idx > 0 {
			strings.write_byte(b, ',')
		}
		strings.write_string(b, "{\"key\":")
		json_write_string(b, item.key)
		strings.write_string(b, ",\"title\":")
		json_write_string(b, item.title)
		strings.write_string(b, ",\"description\":")
		json_write_string(b, item.description)
		strings.write_string(b, ",\"href\":")
		href := ""
		if page, ok := find_page(cat, item.key); ok {
			href = page_doc_path(&cat.site, page, allocator)
		}
		json_write_string(b, href)
		if len(href) > 0 {
			delete(href, allocator)
		}
		strings.write_byte(b, '}')
	}
	strings.write_string(b, "]}")
}

@(private)
json_write_accordions_block :: proc(
	b: ^strings.Builder,
	cat: ^Catalog,
	value: Accordions_Block,
	allocator: runtime.Allocator,
	depth: int,
) {
	strings.write_string(b, "{\"type\":\"accordions\",\"items\":[")
	for item, idx in value.items {
		if idx > 0 {
			strings.write_byte(b, ',')
		}
		strings.write_string(b, "{\"title\":")
		json_write_string(b, item.title)
		strings.write_string(b, ",\"blocks\":")
		json_write_nested_blocks(b, cat, item.blocks, allocator, depth)
		strings.write_byte(b, '}')
	}
	strings.write_string(b, "]}")
}

@(private)
json_write_do_dont_block :: proc(b: ^strings.Builder, value: Do_Dont_Block) {
	strings.write_string(b, "{\"type\":\"do_dont\",\"items\":[")
	for item, idx in value.items {
		if idx > 0 {
			strings.write_byte(b, ',')
		}
		strings.write_string(b, "{\"title\":")
		json_write_string(b, item.title)
		strings.write_string(b, ",\"lang\":")
		json_write_string(b, item.lang)
		strings.write_string(b, ",\"do_code\":")
		json_write_string(b, item.do_code)
		strings.write_string(b, ",\"dont_code\":")
		json_write_string(b, item.dont_code)
		strings.write_string(b, ",\"note\":")
		json_write_string(b, item.note)
		strings.write_byte(b, '}')
	}
	strings.write_string(b, "]}")
}

@(private)
json_write_block_item :: proc(
	b: ^strings.Builder,
	cat: ^Catalog,
	block: Block,
	allocator: runtime.Allocator,
	depth: int,
) {
	switch value in block {
	case Heading_Block:
		json_write_heading_block(b, value, allocator)
	case Paragraph_Block:
		strings.write_string(b, "{\"type\":\"paragraph\",\"text\":")
		json_write_string(b, value.text)
		strings.write_byte(b, '}')
	case Bullets_Block:
		json_write_bullets_block(b, value)
	case Code_Block:
		json_write_code_block(b, value)
	case Callout_Block:
		json_write_callout_block(b, value)
	case Tabs_Block:
		json_write_tabs_block(b, cat, value, allocator, depth)
	case Steps_Block:
		json_write_steps_block(b, cat, value, allocator, depth)
	case Table_Block:
		json_write_table_block(b, value)
	case File_Tree_Block:
		strings.write_string(b, "{\"type\":\"file_tree\",\"nodes\":")
		json_write_tree_nodes(b, value.nodes)
		strings.write_byte(b, '}')
	case Cards_Block:
		json_write_cards_block(b, cat, value, allocator)
	case Accordions_Block:
		json_write_accordions_block(b, cat, value, allocator, depth)
	case Do_Dont_Block:
		json_write_do_dont_block(b, value)
	case Package_Group_Block:
		strings.write_string(b, "{\"type\":\"package_group\",\"group_id\":")
		json_write_string(b, value.group_id)
		strings.write_byte(b, '}')
	}
}

@(private)
json_write_blocks :: proc(
	b: ^strings.Builder,
	cat: ^Catalog,
	blocks: []Block,
	allocator: runtime.Allocator,
	depth: int,
) {
	for block, idx in blocks {
		if idx > 0 {
			strings.write_byte(b, ',')
		}
		json_write_block_item(b, cat, block, allocator, depth)
	}
}

@(private)
json_write_page :: proc(
	b: ^strings.Builder,
	cat: ^Catalog,
	page: ^Page,
	allocator: runtime.Allocator,
) {
	doc := page_doc_path(&cat.site, page, allocator)
	url := page_url(&cat.site, page, allocator)
	strings.write_string(b, "{\"key\":")
	json_write_string(b, page.key)
	strings.write_string(b, ",\"slug\":")
	json_write_string(b, page.slug)
	strings.write_string(b, ",\"folder\":")
	json_write_string(b, page.folder)
	strings.write_string(b, ",\"doc_path\":")
	json_write_string(b, doc)
	strings.write_string(b, ",\"url\":")
	json_write_string(b, url)
	strings.write_string(b, ",\"title\":")
	json_write_string(b, page.title)
	strings.write_string(b, ",\"brief\":")
	json_write_string(b, page.brief)
	strings.write_string(b, ",\"aliases\":")
	json_write_string_array(b, page.aliases)
	strings.write_string(b, ",\"see\":")
	json_write_string_array(b, page.see)
	strings.write_string(b, ",\"toc\":[")
	first := true
	json_write_toc_blocks(b, page.blocks, allocator, &first, 0)
	strings.write_string(b, "],\"blocks\":[")
	json_write_blocks(b, cat, page.blocks, allocator, 0)
	strings.write_string(b, "]}")
	delete(doc, allocator)
	delete(url, allocator)
}

@(private)
json_write_site :: proc(b: ^strings.Builder, site: ^Site_Config) {
	strings.write_string(b, "{\"name\":")
	json_write_string(b, site.name)
	strings.write_string(b, ",\"tagline\":")
	json_write_string(b, site.tagline)
	strings.write_string(b, ",\"base_url\":")
	json_write_string(b, site.base_url)
	strings.write_string(b, ",\"docs_base_path\":")
	json_write_string(b, site.docs_base_path)
	strings.write_string(b, ",\"repo_url\":")
	json_write_string(b, site.repo_url)
	strings.write_string(b, ",\"license\":")
	json_write_string(b, site.license)
	strings.write_byte(b, '}')
}

@(private)
json_write_api_items :: proc(b: ^strings.Builder, api: []Api_Item) {
	strings.write_byte(b, '[')
	for item, idx in api {
		if idx > 0 {
			strings.write_byte(b, ',')
		}
		strings.write_string(b, "{\"name\":")
		json_write_string(b, item.name)
		strings.write_string(b, ",\"sig\":")
		json_write_string(b, item.sig)
		strings.write_string(b, ",\"brief\":")
		json_write_string(b, item.brief)
		strings.write_byte(b, '}')
	}
	strings.write_byte(b, ']')
}

@(private)
json_write_package :: proc(b: ^strings.Builder, pkg: ^Package_Spec) {
	strings.write_string(b, "{\"import_path\":")
	json_write_string(b, pkg.import_path)
	strings.write_string(b, ",\"name\":")
	json_write_string(b, pkg.name)
	strings.write_string(b, ",\"path\":")
	json_write_string(b, pkg.path)
	strings.write_string(b, ",\"brief\":")
	json_write_string(b, pkg.brief)
	strings.write_string(b, ",\"status\":")
	json_write_string(b, pkg.status)
	strings.write_string(b, ",\"guide\":")
	json_write_string(b, pkg.guide)
	strings.write_string(b, ",\"example\":")
	json_write_string(b, pkg.example)
	strings.write_string(b, ",\"platforms\":")
	json_write_string_array(b, pkg.platforms)
	strings.write_string(b, ",\"wasm_safe\":")
	strings.write_string(b, "true" if pkg.wasm_safe else "false")
	strings.write_string(b, ",\"depends\":")
	json_write_string_array(b, pkg.depends)
	strings.write_string(b, ",\"highlights\":")
	json_write_string_array(b, pkg.highlights)
	strings.write_string(b, ",\"api\":")
	json_write_api_items(b, pkg.api)
	strings.write_byte(b, '}')
}

@(private)
json_write_package_groups :: proc(b: ^strings.Builder, groups: []Package_Group) {
	strings.write_byte(b, '[')
	for group, idx in groups {
		if idx > 0 {
			strings.write_byte(b, ',')
		}
		strings.write_string(b, "{\"id\":")
		json_write_string(b, group.id)
		strings.write_string(b, ",\"title\":")
		json_write_string(b, group.title)
		strings.write_string(b, ",\"description\":")
		json_write_string(b, group.description)
		strings.write_string(b, ",\"packages\":[")
		for pidx in 0 ..< len(group.packages) {
			if pidx > 0 {
				strings.write_byte(b, ',')
			}
			pkg := &group.packages[pidx]
			json_write_package(b, pkg)
		}
		strings.write_string(b, "]}")
	}
	strings.write_byte(b, ']')
}

@(private)
json_write_search_entry :: proc(
	b: ^strings.Builder,
	kind, id, title, brief, path, section: string,
	keywords: []string,
) {
	strings.write_string(b, "{\"kind\":")
	json_write_string(b, kind)
	strings.write_string(b, ",\"id\":")
	json_write_string(b, id)
	strings.write_string(b, ",\"title\":")
	json_write_string(b, title)
	strings.write_string(b, ",\"brief\":")
	json_write_string(b, brief)
	strings.write_string(b, ",\"path\":")
	json_write_string(b, path)
	strings.write_string(b, ",\"section\":")
	json_write_string(b, section)
	strings.write_string(b, ",\"keywords\":")
	json_write_string_array(b, keywords)
	strings.write_byte(b, '}')
}

@(private)
json_write_search :: proc(b: ^strings.Builder, cat: ^Catalog, allocator: runtime.Allocator) {
	strings.write_byte(b, '[')
	first := true
	for si in 0 ..< len(cat.sections) {
		section := &cat.sections[si]
		for pi in 0 ..< len(section.pages) {
			page := &section.pages[pi]
			if !first {
				strings.write_byte(b, ',')
			}
			first = false
			doc := page_doc_path(&cat.site, page, allocator)
			json_write_search_entry(b, "page", page.key, page.title, page.brief, doc, section.id, page.aliases)
			delete(doc, allocator)
		}
	}
	for gi in 0 ..< len(cat.package_groups) {
		group := &cat.package_groups[gi]
		for pi in 0 ..< len(group.packages) {
			pkg := &group.packages[pi]
			if !first {
				strings.write_byte(b, ',')
			}
			first = false
			json_write_search_entry(b, "package", pkg.import_path, pkg.name, pkg.brief, pkg.path, group.id, pkg.platforms)
		}
	}
	strings.write_byte(b, ']')
}

// render_site_json serializes the full catalog for the static website.
render_site_json :: proc(cat: ^Catalog, allocator := context.allocator) -> string {
	b: strings.Builder
	strings.builder_init(&b, allocator)
	if cat == nil {
		strings.write_string(&b, "{\"site\":{},\"sections\":[],\"package_groups\":[],\"search\":[]}\n")
		return strings.to_string(b)
	}
	strings.write_string(&b, "{\"site\":")
	json_write_site(&b, &cat.site)
	strings.write_string(&b, ",\"sections\":[")
	for section, idx in cat.sections {
		if idx > 0 {
			strings.write_byte(&b, ',')
		}
		strings.write_string(&b, "{\"id\":")
		json_write_string(&b, section.id)
		strings.write_string(&b, ",\"folder\":")
		json_write_string(&b, section.folder)
		strings.write_string(&b, ",\"title\":")
		json_write_string(&b, section.title)
		strings.write_string(&b, ",\"pages\":[")
		for pidx in 0 ..< len(section.pages) {
			if pidx > 0 {
				strings.write_byte(&b, ',')
			}
			page := &section.pages[pidx]
			json_write_page(&b, cat, page, allocator)
		}
		strings.write_string(&b, "]}")
	}
	strings.write_string(&b, "],\"package_groups\":")
	json_write_package_groups(&b, cat.package_groups)
	strings.write_string(&b, ",\"search\":")
	json_write_search(&b, cat, allocator)
	strings.write_string(&b, "}\n")
	return strings.to_string(b)
}

@(private)
write_text_atomic :: proc(path: string, content: string, allocator: runtime.Allocator) -> Load_Error {
	if len(path) == 0 {
		return make_load_error("", 0, 0, "output path is empty", allocator)
	}
	dir := os.dir(path)
	if len(dir) > 0 && dir != "." && !os.exists(dir) {
		if derr := os.make_directory_all(dir); derr != nil {
			return make_load_error(path, 0, 0, "cannot create parent directory", allocator)
		}
	}
	tmp_path := fmt.aprintf("%s.tmp", path, allocator = allocator)
	defer delete(tmp_path, allocator)
	if werr := os.write_entire_file(tmp_path, content); werr != nil {
		_ = os.remove(tmp_path)
		return make_load_error(path, 0, 0, "cannot write output file", allocator)
	}
	if rerr := os.rename(tmp_path, path); rerr != nil {
		_ = os.remove(tmp_path)
		return make_load_error(path, 0, 0, "cannot replace output file", allocator)
	}
	return {}
}

@(private)
export_llms_bundle :: proc(cat: ^Catalog, dir: string, allocator: runtime.Allocator) -> Load_Error {
	llms_path, jerr := filepath.join({dir, "llms.txt"}, allocator)
	if jerr != nil {
		return make_load_error(dir, 0, 0, "cannot build llms.txt path", allocator)
	}
	defer delete(llms_path, allocator)
	llms_text := render_llms_txt(cat, allocator)
	defer delete(llms_text, allocator)
	if err := write_text_atomic(llms_path, llms_text, allocator); len(err.message) > 0 {
		return err
	}
	full_path, ferr := filepath.join({dir, "llms-full.txt"}, allocator)
	if ferr != nil {
		return make_load_error(dir, 0, 0, "cannot build llms-full.txt path", allocator)
	}
	defer delete(full_path, allocator)
	full_text := render_llms_full_txt(cat, allocator)
	defer delete(full_text, allocator)
	return write_text_atomic(full_path, full_text, allocator)
}

// export_site writes the JSON bundle and optional llms.txt directories atomically.
@(require_results)
export_site :: proc(
	cat: ^Catalog,
	json_out_path: string,
	llms_dir := "",
	root_llms_dir := "",
	allocator := context.allocator,
) -> Load_Error {
	if cat == nil {
		return make_load_error(json_out_path, 0, 0, "catalog is nil", allocator)
	}
	json_text := render_site_json(cat, allocator)
	defer delete(json_text, allocator)
	if err := write_text_atomic(json_out_path, json_text, allocator); len(err.message) > 0 {
		return err
	}
	if len(llms_dir) > 0 {
		if err := export_llms_bundle(cat, llms_dir, allocator); len(err.message) > 0 {
			return err
		}
	}
	if len(root_llms_dir) > 0 {
		if err := export_llms_bundle(cat, root_llms_dir, allocator); len(err.message) > 0 {
			return err
		}
	}
	return {}
}
