// Terminal manual renderers and llms.txt emitters.
package docs_ir

import "base:runtime"
import "core:fmt"
import "core:strings"

@(private)
write_indent :: proc(b: ^strings.Builder, indent: int) {
	for _ in 0 ..< indent {
		strings.write_string(b, "  ")
	}
}

@(private)
write_joined :: proc(b: ^strings.Builder, items: []string, sep: string) {
	for item, idx in items {
		if idx > 0 {
			strings.write_string(b, sep)
		}
		strings.write_string(b, item)
	}
}

@(private)
write_cli_tree_nodes :: proc(b: ^strings.Builder, nodes: []Tree_Node, indent: int) {
	for node in nodes {
		write_indent(b, indent)
		strings.write_string(b, "- ")
		strings.write_string(b, node.name)
		strings.write_byte(b, '\n')
		if len(node.children) > 0 {
			write_cli_tree_nodes(b, node.children, indent + 1)
		}
	}
}

@(private)
write_cli_heading :: proc(b: ^strings.Builder, value: Heading_Block, indent: int) {
	write_indent(b, indent)
	for _ in 0 ..< int(value.level) {
		strings.write_byte(b, '#')
	}
	strings.write_byte(b, ' ')
	strings.write_string(b, value.text)
	strings.write_string(b, "\n\n")
}

@(private)
write_cli_code :: proc(b: ^strings.Builder, value: Code_Block, indent: int) {
	write_indent(b, indent)
	strings.write_string(b, "```")
	strings.write_string(b, value.lang)
	if len(value.title) > 0 {
		strings.write_string(b, " [")
		strings.write_string(b, value.title)
		strings.write_byte(b, ']')
	}
	strings.write_byte(b, '\n')
	strings.write_string(b, value.code)
	if len(value.code) == 0 || value.code[len(value.code) - 1] != '\n' {
		strings.write_byte(b, '\n')
	}
	write_indent(b, indent)
	strings.write_string(b, "```\n\n")
}

@(private)
write_cli_callout :: proc(b: ^strings.Builder, value: Callout_Block, indent: int) {
	write_indent(b, indent)
	kind := "INFO"
	switch value.kind {
	case .Info:
		kind = "INFO"
	case .Warn:
		kind = "WARN"
	case .Tip:
		kind = "TIP"
	}
	fmt.sbprintf(b, "[%s]", kind)
	if len(value.title) > 0 {
		strings.write_byte(b, ' ')
		strings.write_string(b, value.title)
	}
	strings.write_byte(b, '\n')
	write_indent(b, indent)
	strings.write_string(b, value.body)
	strings.write_string(b, "\n\n")
}

@(private)
write_cli_table :: proc(b: ^strings.Builder, value: Table_Block, indent: int) {
	write_indent(b, indent)
	write_joined(b, value.headers, " | ")
	strings.write_byte(b, '\n')
	for row in value.rows {
		write_indent(b, indent)
		write_joined(b, row, " | ")
		strings.write_byte(b, '\n')
	}
	strings.write_byte(b, '\n')
}

@(private)
write_cli_do_dont :: proc(b: ^strings.Builder, value: Do_Dont_Block, indent: int) {
	for item in value.items {
		write_indent(b, indent)
		fmt.sbprintf(b, "%s (%s)\n", item.title, item.lang)
		write_indent(b, indent + 1)
		strings.write_string(b, "DO:\n")
		write_indent(b, indent + 1)
		strings.write_string(b, item.do_code)
		strings.write_string(b, "\n")
		write_indent(b, indent + 1)
		strings.write_string(b, "DON'T:\n")
		write_indent(b, indent + 1)
		strings.write_string(b, item.dont_code)
		strings.write_string(b, "\n")
		if len(item.note) > 0 {
			write_indent(b, indent + 1)
			fmt.sbprintf(b, "Note: %s\n", item.note)
		}
	}
	strings.write_byte(b, '\n')
}

@(private)
write_cli_blocks :: proc(b: ^strings.Builder, blocks: []Block, indent: int, depth := 0) {
	if depth > 64 {
		return
	}
	for block in blocks {
		switch value in block {
		case Heading_Block:
			write_cli_heading(b, value, indent)
		case Paragraph_Block:
			write_indent(b, indent)
			strings.write_string(b, value.text)
			strings.write_string(b, "\n\n")
		case Bullets_Block:
			for item in value.items {
				write_indent(b, indent)
				strings.write_string(b, "- ")
				strings.write_string(b, item)
				strings.write_byte(b, '\n')
			}
			strings.write_byte(b, '\n')
		case Code_Block:
			write_cli_code(b, value, indent)
		case Callout_Block:
			write_cli_callout(b, value, indent)
		case Tabs_Block:
			for item in value.items {
				write_indent(b, indent)
				fmt.sbprintf(b, "[Tab: %s]\n", item.label)
				write_cli_blocks(b, item.blocks, indent + 1, depth + 1)
			}
		case Steps_Block:
			for item, idx in value.items {
				write_indent(b, indent)
				fmt.sbprintf(b, "%d. %s\n", idx + 1, item.title)
				write_cli_blocks(b, item.blocks, indent + 1, depth + 1)
			}
			strings.write_byte(b, '\n')
		case Table_Block:
			write_cli_table(b, value, indent)
		case File_Tree_Block:
			write_cli_tree_nodes(b, value.nodes, indent)
			strings.write_byte(b, '\n')
		case Cards_Block:
			for item in value.items {
				write_indent(b, indent)
				fmt.sbprintf(b, "- [%s] (%s): %s\n", item.title, item.key, item.description)
			}
			strings.write_byte(b, '\n')
		case Accordions_Block:
			for item in value.items {
				write_indent(b, indent)
				fmt.sbprintf(b, "[Accordion] %s\n", item.title)
				write_cli_blocks(b, item.blocks, indent + 1, depth + 1)
			}
		case Do_Dont_Block:
			write_cli_do_dont(b, value, indent)
		case Package_Group_Block:
			write_indent(b, indent)
			fmt.sbprintf(b, "[Packages: %s]\n\n", value.group_id)
		}
	}
}

@(private)
write_cli_child_listing :: proc(b: ^strings.Builder, pages: []Page, indent: int, depth: int) {
	if depth > 64 {
		return
	}
	for page in pages {
		write_indent(b, indent)
		fmt.sbprintf(b, "- %s [%s]: %s\n", page.title, page.key, page.brief)
		if len(page.children) > 0 {
			write_cli_child_listing(b, page.children, indent + 1, depth + 1)
		}
	}
}

@(private)
write_page_cli :: proc(
	b: ^strings.Builder,
	site: ^Site_Config,
	page: ^Page,
	allocator: runtime.Allocator,
	heading_level := 1,
) {
	for _ in 0 ..< heading_level {
		strings.write_byte(b, '#')
	}
	fmt.sbprintf(b, " %s\n\n", page.title)
	if len(page.brief) > 0 {
		strings.write_string(b, page.brief)
		strings.write_string(b, "\n\n")
	}
	doc := page_doc_path(site, page, allocator)
	url := page_url(site, page, allocator)
	fmt.sbprintf(b, "- Key: %s\n- Slug: %s\n", page.key, page.slug)
	if len(page.folder) > 0 {
		fmt.sbprintf(b, "- Folder: %s\n", page.folder)
	}
	if len(page.parent) > 0 {
		fmt.sbprintf(b, "- Parent: %s\n", page.parent)
	}
	fmt.sbprintf(b, "- Doc: %s\n- URL: %s\n", doc, url)
	if len(page.aliases) > 0 {
		strings.write_string(b, "- Aliases: ")
		write_joined(b, page.aliases, ", ")
		strings.write_byte(b, '\n')
	}
	if len(page.see) > 0 {
		strings.write_string(b, "- See: ")
		write_joined(b, page.see, ", ")
		strings.write_byte(b, '\n')
	}
	strings.write_byte(b, '\n')
	delete(doc, allocator)
	delete(url, allocator)
	if len(page.children) > 0 {
		strings.write_string(b, "- Children:\n")
		write_cli_child_listing(b, page.children, 1, 0)
		strings.write_byte(b, '\n')
	}
	write_cli_blocks(b, page.blocks, 0)
}

@(private)
write_index_pages :: proc(b: ^strings.Builder, pages: []Page, indent: int, depth: int) {
	if depth > 64 {
		return
	}
	for page in pages {
		write_indent(b, indent)
		fmt.sbprintf(b, "- %s [%s]: %s\n", page.title, page.key, page.brief)
		if len(page.children) > 0 {
			write_index_pages(b, page.children, indent + 1, depth + 1)
		}
	}
}

// render_index renders the documentation home index.
render_index :: proc(cat: ^Catalog, allocator := context.allocator) -> string {
	b: strings.Builder
	strings.builder_init(&b, allocator)
	if cat == nil {
		return strings.to_string(b)
	}
	fmt.sbprintf(&b, "# %s\n\n", cat.site.name)
	if len(cat.site.tagline) > 0 {
		fmt.sbprintf(&b, "%s\n\n", cat.site.tagline)
	}
	strings.write_string(&b, "## Documentation\n\n")
	for section in cat.sections {
		fmt.sbprintf(&b, "### %s (%s)\n", section.title, section.id)
		write_index_pages(&b, section.pages, 0, 0)
		strings.write_byte(&b, '\n')
	}
	if len(cat.libraries) > 0 {
		strings.write_string(&b, "## Libraries\n\n")
		for lib in cat.libraries {
			fmt.sbprintf(&b, "### %s (%s) /%s: %s\n", lib.name, lib.id, lib.id, lib.tagline)
			for section in lib.sections {
				fmt.sbprintf(&b, "#### %s\n", section.title)
				write_index_pages(&b, section.pages, 0, 0)
			}
			strings.write_byte(&b, '\n')
		}
	}
	strings.write_string(&b, "## Package Groups\n\n")
	for group in cat.package_groups {
		fmt.sbprintf(&b, "### %s (%s)\n", group.title, group.id)
		if len(group.description) > 0 {
			fmt.sbprintf(&b, "%s\n", group.description)
		}
		for pkg in group.packages {
			fmt.sbprintf(&b, "- %s (%s): %s\n", pkg.name, pkg.import_path, pkg.brief)
		}
		strings.write_byte(&b, '\n')
	}
	return strings.to_string(b)
}

// render_page renders one documentation page as a terminal manual page.
render_page :: proc(cat: ^Catalog, page: ^Page, allocator := context.allocator) -> string {
	b: strings.Builder
	strings.builder_init(&b, allocator)
	if page == nil {
		return strings.to_string(b)
	}
	site: ^Site_Config
	if cat != nil {
		site = &cat.site
	}
	write_page_cli(&b, site, page, allocator)
	return strings.to_string(b)
}

// render_packages renders package group summaries, optionally filtered by group id.
render_packages :: proc(cat: ^Catalog, group_filter := "", allocator := context.allocator) -> string {
	b: strings.Builder
	strings.builder_init(&b, allocator)
	if cat == nil {
		return strings.to_string(b)
	}
	strings.write_string(&b, "# Packages\n\n")
	found := false
	for group in cat.package_groups {
		if len(group_filter) > 0 && group.id != group_filter {
			continue
		}
		found = true
		fmt.sbprintf(&b, "## %s (%s)\n", group.title, group.id)
		if len(group.description) > 0 {
			fmt.sbprintf(&b, "%s\n", group.description)
		}
		for pkg in group.packages {
			fmt.sbprintf(&b, "- %s [%s] - %s\n", pkg.name, pkg.import_path, pkg.brief)
		}
		strings.write_byte(&b, '\n')
	}
	if !found && len(group_filter) > 0 {
		fmt.sbprintf(&b, "No package group found for %q.\n", group_filter)
	}
	return strings.to_string(b)
}

@(private)
write_ai_guide_markdown :: proc(b: ^strings.Builder, ai: Ai_Guide) {
	strings.write_string(b, "## AI Guide\n\n")
	fmt.sbprintf(b, "Purpose: %s\n\n", ai.purpose)
	fmt.sbprintf(b, "Use when: %s\n\n", ai.use_when)
	fmt.sbprintf(b, "Not when: %s\n\n", ai.not_when)
	fmt.sbprintf(b, "Memory: %s\n\n", ai.memory)
	fmt.sbprintf(b, "Errors: %s\n\n", ai.errors)
	if runs, has := ai.example_runs.?; has {
		fmt.sbprintf(b, "Example runs in check: %v\n\n", runs)
	}
	strings.write_string(b, "### Example\n\n```odin\n")
	strings.write_string(b, ai.example)
	if len(ai.example) > 0 && ai.example[len(ai.example) - 1] != '\n' {
		strings.write_byte(b, '\n')
	}
	strings.write_string(b, "```\n\n### Mistakes\n\n")
	for item in ai.mistakes {
		fmt.sbprintf(b, "- %s\n", item)
	}
	strings.write_byte(b, '\n')
}

// render_package_detail renders one package and its API summary.
render_package_detail :: proc(cat: ^Catalog, pkg: ^Package_Spec, group: ^Package_Group, allocator := context.allocator) -> string {
	b: strings.Builder
	strings.builder_init(&b, allocator)
	if pkg == nil {
		return strings.to_string(b)
	}
	_ = cat
	fmt.sbprintf(&b, "# %s\n\n", pkg.name)
	if len(pkg.brief) > 0 {
		fmt.sbprintf(&b, "%s\n\n", pkg.brief)
	}
	if len(pkg.details) > 0 {
		fmt.sbprintf(&b, "%s\n\n", pkg.details)
	}
	fmt.sbprintf(&b, "- Import: %s\n- Path: %s\n- Status: %s\n", pkg.import_path, pkg.path, pkg.status)
	if group != nil {
		fmt.sbprintf(&b, "- Group: %s (%s)\n", group.title, group.id)
	}
	if len(pkg.platforms) > 0 {
		strings.write_string(&b, "- Platforms: ")
		write_joined(&b, pkg.platforms, ", ")
		strings.write_byte(&b, '\n')
	}
	fmt.sbprintf(&b, "- WASM safe: %v\n", pkg.wasm_safe)
	if len(pkg.depends) > 0 {
		strings.write_string(&b, "- Depends: ")
		write_joined(&b, pkg.depends, ", ")
		strings.write_byte(&b, '\n')
	}
	if len(pkg.guide) > 0 {
		fmt.sbprintf(&b, "- Guide: %s\n", pkg.guide)
	}
	strings.write_byte(&b, '\n')
	if ai, has_ai := pkg.ai.?; has_ai {
		write_ai_guide_markdown(&b, ai)
	}
	if len(pkg.highlights) > 0 {
		strings.write_string(&b, "## Highlights\n\n")
		for item in pkg.highlights {
			fmt.sbprintf(&b, "- %s\n", item)
		}
		strings.write_byte(&b, '\n')
	}
	if len(pkg.api) > 0 {
		strings.write_string(&b, "## API\n\n")
		for item in pkg.api {
			fmt.sbprintf(&b, "- %s%s - %s\n", item.name, item.sig, item.brief)
			if len(item.details) > 0 {
				fmt.sbprintf(&b, "  %s\n", item.details)
			}
			if len(item.example) > 0 {
				strings.write_string(&b, "  ```odin\n")
				strings.write_string(&b, item.example)
				if item.example[len(item.example) - 1] != '\n' {
					strings.write_byte(&b, '\n')
				}
				strings.write_string(&b, "  ```\n")
			}
		}
		strings.write_byte(&b, '\n')
	}
	if len(pkg.example) > 0 {
		strings.write_string(&b, "## Example\n\n")
		strings.write_string(&b, pkg.example)
		strings.write_string(&b, "\n")
	}
	return strings.to_string(b)
}

@(private)
fold_contains :: proc(text: string, needle_low: string, allocator: runtime.Allocator) -> bool {
	if len(text) == 0 {
		return false
	}
	low, _ := strings.to_lower(text, allocator)
	defer if len(low) > 0 {
		delete(low, allocator)
	}
	return strings.contains(low, needle_low)
}

@(private)
page_matches_query :: proc(page: ^Page, query_low: string, allocator: runtime.Allocator) -> bool {
	if fold_contains(page.title, query_low, allocator) || fold_contains(page.key, query_low, allocator) ||
	   fold_contains(page.slug, query_low, allocator) || fold_contains(page.brief, query_low, allocator) {
		return true
	}
	for alias in page.aliases {
		if fold_contains(alias, query_low, allocator) {
			return true
		}
	}
	return false
}

@(private)
package_matches_query :: proc(pkg: ^Package_Spec, query_low: string, allocator: runtime.Allocator) -> bool {
	if fold_contains(pkg.name, query_low, allocator) || fold_contains(pkg.import_path, query_low, allocator) ||
	   fold_contains(pkg.path, query_low, allocator) || fold_contains(pkg.brief, query_low, allocator) {
		return true
	}
	for item in pkg.highlights {
		if fold_contains(item, query_low, allocator) {
			return true
		}
	}
	return false
}

@(private)
write_search_pages :: proc(
	b: ^strings.Builder,
	cat: ^Catalog,
	pages: []Page,
	query_low: string,
	matches: ^int,
	allocator: runtime.Allocator,
	depth: int,
) {
	if depth > 64 {
		return
	}
	for pi in 0 ..< len(pages) {
		page := &pages[pi]
		if page_matches_query(page, query_low, allocator) {
			matches^ += 1
			doc := page_doc_path(&cat.site, page, allocator)
			fmt.sbprintf(b, "page %s: %s [%s] - %s\n", page.key, page.title, doc, page.brief)
			delete(doc, allocator)
		}
		if len(page.children) > 0 {
			write_search_pages(b, cat, page.children, query_low, matches, allocator, depth + 1)
		}
	}
}

// render_search renders case-insensitive page and package search results.
render_search :: proc(cat: ^Catalog, query: string, allocator := context.allocator) -> string {
	b: strings.Builder
	strings.builder_init(&b, allocator)
	if cat == nil || len(query) == 0 {
		strings.write_string(&b, "Search query is empty.\n")
		return strings.to_string(b)
	}
	query_low, _ := strings.to_lower(query, allocator)
	defer if len(query_low) > 0 {
		delete(query_low, allocator)
	}
	fmt.sbprintf(&b, "Search results for %q:\n\n", query)
	matches := 0
	for si in 0 ..< len(cat.sections) {
		section := &cat.sections[si]
		write_search_pages(&b, cat, section.pages, query_low, &matches, allocator, 0)
	}
	for li in 0 ..< len(cat.libraries) {
		lib := &cat.libraries[li]
		for si in 0 ..< len(lib.sections) {
			section := &lib.sections[si]
			write_search_pages(&b, cat, section.pages, query_low, &matches, allocator, 0)
		}
	}
	for gi in 0 ..< len(cat.package_groups) {
		group := &cat.package_groups[gi]
		for pi in 0 ..< len(group.packages) {
			pkg := &group.packages[pi]
			if !package_matches_query(pkg, query_low, allocator) {
				continue
			}
			matches += 1
			fmt.sbprintf(&b, "package %s: %s [%s] - %s\n", pkg.import_path, pkg.name, group.id, pkg.brief)
		}
	}
	if matches == 0 {
		strings.write_string(&b, "No matches.\n")
	}
	return strings.to_string(b)
}

@(private)
write_llms_page_link :: proc(
	b: ^strings.Builder,
	cat: ^Catalog,
	page: ^Page,
	indent: int,
	allocator: runtime.Allocator,
) {
	write_indent(b, indent)
	url := page_url(&cat.site, page, allocator)
	fmt.sbprintf(b, "- [%s](%s): %s\n", page.title, url, page.brief)
	delete(url, allocator)
}

@(private)
write_llms_page_links :: proc(
	b: ^strings.Builder,
	cat: ^Catalog,
	pages: []Page,
	indent: int,
	allocator: runtime.Allocator,
	depth: int,
	skip_key := "",
) {
	if depth > 64 {
		return
	}
	for pi in 0 ..< len(pages) {
		page := &pages[pi]
		if len(skip_key) > 0 && page.key == skip_key {
			continue
		}
		write_llms_page_link(b, cat, page, indent, allocator)
		if len(page.children) > 0 {
			write_llms_page_links(b, cat, page.children, indent + 1, allocator, depth + 1)
		}
	}
}

@(private)
write_llms_txt_body :: proc(b: ^strings.Builder, cat: ^Catalog, allocator: runtime.Allocator) {
	fmt.sbprintf(b, "# %s\n\n", cat.site.name)
	if len(cat.site.tagline) > 0 {
		fmt.sbprintf(b, "> %s\n\n", cat.site.tagline)
	}
	if len(cat.site.repo_url) > 0 {
		fmt.sbprintf(b, "Repository: %s\n", cat.site.repo_url)
	}
	if len(cat.site.license) > 0 {
		fmt.sbprintf(b, "License: %s\n", cat.site.license)
	}
	if agents, has_agents := find_page(cat, "agents"); has_agents && agents != nil {
		strings.write_string(b, "\n## Start Here\n\n")
		write_llms_page_link(b, cat, agents, 0, allocator)
	}
	strings.write_string(b, "\n## Packages\n\n")
	for group in cat.package_groups {
		fmt.sbprintf(b, "### %s (`%s`)\n\n", group.title, group.id)
		if len(group.description) > 0 {
			fmt.sbprintf(b, "%s\n\n", group.description)
		}
		for pkg in group.packages {
			purpose := pkg.brief
			if ai, has_ai := pkg.ai.?; has_ai {
				purpose = ai.purpose
			}
			rel := strings.trim_prefix(pkg.import_path, "onaz:")
			fmt.sbprintf(b, "- **%s** (`%s`): %s - YAML: `docs/content/packages/%s.yaml`\n", pkg.name, pkg.import_path, purpose, rel)
		}
		strings.write_byte(b, '\n')
	}
	tops := top_folders_of_catalog(cat, allocator)
	for top in tops {
		fmt.sbprintf(b, "- %s: /%s/symbols.txt\n", top, top)
	}
	free_string_list(tops, allocator)
	strings.write_string(b, "\n## Docs\n\n")
	for si in 0 ..< len(cat.sections) {
		section := &cat.sections[si]
		write_llms_page_links(b, cat, section.pages, 0, allocator, 0, "agents")
	}
	for lib in cat.libraries {
		fmt.sbprintf(b, "\n### %s\n\n", lib.name)
		for section in lib.sections {
			write_llms_page_links(b, cat, section.pages, 0, allocator, 0)
		}
	}
}

// render_llms_txt emits the concise llms.txt index.
render_llms_txt :: proc(cat: ^Catalog, allocator := context.allocator) -> string {
	b: strings.Builder
	strings.builder_init(&b, allocator)
	if cat == nil {
		return strings.to_string(b)
	}
	write_llms_txt_body(&b, cat, allocator)
	return strings.to_string(b)
}

@(private)
write_llms_package :: proc(b: ^strings.Builder, pkg: ^Package_Spec) {
	fmt.sbprintf(b, "### %s\n\n", pkg.name)
	fmt.sbprintf(b, "Import: `%s` | Path: `%s` | Status: %s\n\n", pkg.import_path, pkg.path, pkg.status)
	fmt.sbprintf(b, "%s\n\n", pkg.brief)
	if len(pkg.details) > 0 {
		fmt.sbprintf(b, "%s\n\n", pkg.details)
	}
	if len(pkg.platforms) > 0 {
		strings.write_string(b, "Platforms: ")
		write_joined(b, pkg.platforms, ", ")
		strings.write_string(b, "\n\n")
	}
	if len(pkg.depends) > 0 {
		strings.write_string(b, "Depends: ")
		write_joined(b, pkg.depends, ", ")
		strings.write_string(b, "\n\n")
	}
	if len(pkg.highlights) > 0 {
		for item in pkg.highlights {
			fmt.sbprintf(b, "- %s\n", item)
		}
		strings.write_byte(b, '\n')
	}
	if ai, has_ai := pkg.ai.?; has_ai {
		write_ai_guide_markdown(b, ai)
	}
	if len(pkg.api) > 0 {
		for item in pkg.api {
			fmt.sbprintf(b, "- %s%s - %s\n", item.name, item.sig, item.brief)
			if len(item.details) > 0 {
				fmt.sbprintf(b, "  %s\n", item.details)
			}
			if len(item.example) > 0 {
				strings.write_string(b, "  ```odin\n")
				strings.write_string(b, item.example)
				if item.example[len(item.example) - 1] != '\n' {
					strings.write_byte(b, '\n')
				}
				strings.write_string(b, "  ```\n")
			}
		}
		strings.write_byte(b, '\n')
	}
	if len(pkg.example) > 0 {
		strings.write_string(b, pkg.example)
		strings.write_string(b, "\n\n")
	}
}

@(private)
write_llms_full_pages :: proc(
	b: ^strings.Builder,
	cat: ^Catalog,
	pages: []Page,
	depth: int,
	allocator: runtime.Allocator,
) {
	if depth > 64 {
		return
	}
	for pi in 0 ..< len(pages) {
		page := &pages[pi]
		write_page_cli(b, &cat.site, page, allocator, depth + 1)
		strings.write_string(b, "\n---\n\n")
		if len(page.children) > 0 {
			write_llms_full_pages(b, cat, page.children, depth + 1, allocator)
		}
	}
}

@(private)
write_llms_full_body :: proc(b: ^strings.Builder, cat: ^Catalog, allocator: runtime.Allocator) {
	fmt.sbprintf(b, "# %s\n\n", cat.site.name)
	if len(cat.site.tagline) > 0 {
		fmt.sbprintf(b, "> %s\n\n", cat.site.tagline)
	}
	for section in cat.sections {
		fmt.sbprintf(b, "# %s\n\n", section.title)
		write_llms_full_pages(b, cat, section.pages, 0, allocator)
	}
	for lib in cat.libraries {
		for section in lib.sections {
			fmt.sbprintf(b, "# %s\n\n", section.title)
			write_llms_full_pages(b, cat, section.pages, 0, allocator)
		}
	}
	strings.write_string(b, "# Package Reference\n\n")
	for group in cat.package_groups {
		fmt.sbprintf(b, "## %s\n\n", group.title)
		if len(group.description) > 0 {
			fmt.sbprintf(b, "%s\n\n", group.description)
		}
		for pi in 0 ..< len(group.packages) {
			pkg := &group.packages[pi]
			write_llms_package(b, pkg)
		}
	}
}

// render_llms_full_txt emits the complete manual for LLM ingestion.
render_llms_full_txt :: proc(cat: ^Catalog, allocator := context.allocator) -> string {
	b: strings.Builder
	strings.builder_init(&b, allocator)
	if cat == nil {
		return strings.to_string(b)
	}
	write_llms_full_body(&b, cat, allocator)
	return strings.to_string(b)
}
