// Schema and cross-link validation for the documentation catalog.
package docs_ir

import "base:runtime"
import "core:fmt"
import "core:strings"

@(private)
add_issuef :: proc(issues: ^[dynamic]string, allocator: runtime.Allocator, format: string, args: ..any) {
	append(issues, fmt.aprintf(format, ..args, allocator = allocator))
}

@(private)
list_contains_string :: proc(items: []string, needle: string) -> bool {
	for item in items {
		if item == needle {
			return true
		}
	}
	return false
}

@(private)
validate_site :: proc(cat: ^Catalog, issues: ^[dynamic]string, allocator: runtime.Allocator) {
	if len(cat.site.name) == 0 {
		add_issuef(issues, allocator, "site.name is required")
	}
	if len(cat.site.tagline) == 0 {
		add_issuef(issues, allocator, "site.tagline is required")
	}
	if len(cat.site.base_url) == 0 {
		add_issuef(issues, allocator, "site.base_url is required")
	}
	if len(cat.site.docs_base_path) == 0 {
		add_issuef(issues, allocator, "site.docs_base_path is required")
	}
	if len(cat.site.repo_url) == 0 {
		add_issuef(issues, allocator, "site.repo_url is required")
	}
	if len(cat.site.license) == 0 {
		add_issuef(issues, allocator, "site.license is required")
	}
}

@(private)
collect_pages :: proc(pages: []Page, out: ^[dynamic]^Page, depth := 0) {
	if depth > 64 {
		return
	}
	for pi in 0 ..< len(pages) {
		page := &pages[pi]
		append(out, page)
		if len(page.children) > 0 {
			collect_pages(page.children, out, depth + 1)
		}
	}
}

@(private)
collect_catalog_pages :: proc(cat: ^Catalog, allocator: runtime.Allocator) -> []^Page {
	out: [dynamic]^Page
	out.allocator = allocator
	for si in 0 ..< len(cat.sections) {
		section := &cat.sections[si]
		collect_pages(section.pages, &out)
	}
	for li in 0 ..< len(cat.libraries) {
		lib := &cat.libraries[li]
		for si in 0 ..< len(lib.sections) {
			section := &lib.sections[si]
			collect_pages(section.pages, &out)
		}
	}
	return out[:]
}

@(private)
validate_page_identity :: proc(
	pages: []^Page,
	issues: ^[dynamic]string,
	allocator: runtime.Allocator,
) -> (keys: [dynamic]string, slugs: [dynamic]string, aliases: [dynamic]string) {
	keys.allocator = allocator
	slugs.allocator = allocator
	aliases.allocator = allocator
	for page in pages {
		if len(page.key) == 0 {
			add_issuef(issues, allocator, "page.key is required")
		} else if list_contains_string(keys[:], page.key) {
			add_issuef(issues, allocator, "duplicate page key %q", page.key)
		} else {
			append(&keys, page.key)
		}
		if len(page.slug) == 0 {
			add_issuef(issues, allocator, "page %q has empty slug", page.key)
		} else if list_contains_string(slugs[:], page.slug) {
			add_issuef(issues, allocator, "duplicate page slug %q", page.slug)
		} else {
			append(&slugs, page.slug)
		}
		if len(page.title) == 0 {
			add_issuef(issues, allocator, "page %q is missing title", page.key)
		}
		if len(page.brief) == 0 {
			add_issuef(issues, allocator, "page %q is missing brief", page.key)
		}
	}
	for page in pages {
		for alias in page.aliases {
			if len(alias) == 0 {
				add_issuef(issues, allocator, "page %q has empty alias", page.key)
				continue
			}
			if list_contains_string(aliases[:], alias) {
				add_issuef(issues, allocator, "duplicate page alias %q", alias)
				continue
			}
			if list_contains_string(keys[:], alias) {
				add_issuef(issues, allocator, "page alias %q collides with page key", alias)
				continue
			}
			append(&aliases, alias)
		}
	}
	return keys, slugs, aliases
}

@(private)
validate_section_links :: proc(
	cat: ^Catalog,
	pages: []^Page,
	issues: ^[dynamic]string,
	allocator: runtime.Allocator,
) {
	for section in cat.sections {
		if len(section.id) == 0 {
			add_issuef(issues, allocator, "section.id is required")
		}
		if len(section.title) == 0 {
			add_issuef(issues, allocator, "section.title is required")
		}
	}
	for page in pages {
		for target in page.see {
			if _, ok := find_page(cat, target); !ok {
				add_issuef(issues, allocator, "page %q has broken see reference %q", page.key, target)
			}
		}
	}
}

@(private)
validate_tree_nodes :: proc(
	page_key: string,
	nodes: []Tree_Node,
	issues: ^[dynamic]string,
	allocator: runtime.Allocator,
	depth: int,
) {
	if depth > 64 {
		add_issuef(issues, allocator, "page %q file_tree is too deep", page_key)
		return
	}
	for node in nodes {
		if len(node.name) == 0 {
			add_issuef(issues, allocator, "page %q file_tree node has empty name", page_key)
		}
		validate_tree_nodes(page_key, node.children, issues, allocator, depth + 1)
	}
}

@(private)
validate_heading_block :: proc(page_key: string, value: Heading_Block, issues: ^[dynamic]string, allocator: runtime.Allocator) {
	if value.level < 2 || value.level > 4 {
		add_issuef(issues, allocator, "page %q has invalid heading level %d", page_key, value.level)
	}
	if len(value.text) == 0 {
		add_issuef(issues, allocator, "page %q has empty heading text", page_key)
	}
}

@(private)
validate_bullets_block :: proc(page_key: string, value: Bullets_Block, issues: ^[dynamic]string, allocator: runtime.Allocator) {
	if len(value.items) == 0 {
		add_issuef(issues, allocator, "page %q bullets block has no items", page_key)
	}
	for item in value.items {
		if len(item) == 0 {
			add_issuef(issues, allocator, "page %q bullets block has empty item", page_key)
		}
	}
}

@(private)
setup_has_package_line :: proc(setup: string) -> bool {
	rest := setup
	for len(rest) > 0 {
		line := rest
		if cut := strings.index_byte(rest, '\n'); cut >= 0 {
			line = rest[:cut]
			rest = rest[cut + 1:]
		} else {
			rest = ""
		}
		if strings.has_prefix(strings.trim_left_space(line), "package ") {
			return true
		}
	}
	return false
}

// validate_check_fields checks the setup and check keys of one odin block.
@(private)
validate_check_fields :: proc(
	page_key: string,
	title: string,
	lang: string,
	setup: string,
	check: Maybe(bool),
	reason: string,
	issues: ^[dynamic]string,
	allocator: runtime.Allocator,
) {
	label := title
	if len(label) == 0 {
		label = "(untitled)"
	}
	checks := false
	if value, has := check.?; has && !value {
		checks = true
	}
	if checks {
		if len(strings.trim_space(reason)) == 0 {
			add_issuef(issues, allocator, "page %q block %q check: false needs a check_reason", page_key, label)
		}
		if len(reason) > 120 {
			add_issuef(issues, allocator, "page %q block %q check_reason is too long (want at most 120 characters)", page_key, label)
		}
		if len(strings.trim_space(setup)) > 0 {
			add_issuef(issues, allocator, "page %q block %q has setup but check: false (setup is unused)", page_key, label)
		}
	} else if len(strings.trim_space(reason)) > 0 {
		add_issuef(issues, allocator, "page %q block %q check_reason needs check: false", page_key, label)
	}
	if len(strings.trim_space(setup)) > 0 && lang != "odin" {
		add_issuef(issues, allocator, "page %q block %q setup is only for lang odin", page_key, label)
	}
	if setup_has_package_line(setup) {
		add_issuef(issues, allocator, "page %q block %q setup must not have a package line", page_key, label)
	}
}

@(private)
validate_code_block :: proc(page_key: string, value: Code_Block, issues: ^[dynamic]string, allocator: runtime.Allocator) {
	if len(value.lang) == 0 {
		add_issuef(issues, allocator, "page %q code block is missing lang", page_key)
	}
	if len(value.code) == 0 {
		add_issuef(issues, allocator, "page %q code block is missing code", page_key)
	}
	if len(value.svg) > 0 && (value.lang != "text" || len(value.title) == 0) {
		add_issuef(issues, allocator, "page %q svg %q needs lang text and a title", page_key, value.svg)
	}
	validate_check_fields(page_key, value.title, value.lang, value.setup, value.check, value.check_reason, issues, allocator)
}

@(private)
validate_table_block :: proc(page_key: string, value: Table_Block, issues: ^[dynamic]string, allocator: runtime.Allocator) {
	if len(value.headers) == 0 {
		add_issuef(issues, allocator, "page %q table has no headers", page_key)
	}
	for row, row_idx in value.rows {
		if len(row) != len(value.headers) {
			add_issuef(
				issues,
				allocator,
				"page %q table row %d has %d columns, want %d",
				page_key,
				row_idx + 1,
				len(row),
				len(value.headers),
			)
		}
	}
}

@(private)
validate_do_dont_block :: proc(page_key: string, value: Do_Dont_Block, issues: ^[dynamic]string, allocator: runtime.Allocator) {
	if len(value.items) == 0 {
		add_issuef(issues, allocator, "page %q do_dont block has no items", page_key)
	}
	for item in value.items {
		if len(item.title) == 0 {
			add_issuef(issues, allocator, "page %q do_dont item is missing title", page_key)
		}
		if len(item.lang) == 0 {
			add_issuef(issues, allocator, "page %q do_dont item is missing lang", page_key)
		}
		if len(item.do_code) == 0 {
			add_issuef(issues, allocator, "page %q do_dont item is missing do code", page_key)
		}
		if len(item.dont_code) == 0 {
			add_issuef(issues, allocator, "page %q do_dont item is missing dont code", page_key)
		}
		validate_check_fields(page_key, item.title, item.lang, item.setup, item.check, item.check_reason, issues, allocator)
	}
}

@(private)
validate_blocks :: proc(
	cat: ^Catalog,
	issues: ^[dynamic]string,
	allocator: runtime.Allocator,
	page_key: string,
	blocks: []Block,
	depth: int,
) {
	if depth > 64 {
		add_issuef(issues, allocator, "page %q has excessively nested blocks", page_key)
		return
	}
	for block in blocks {
		switch value in block {
		case Heading_Block:
			validate_heading_block(page_key, value, issues, allocator)
		case Paragraph_Block:
			if len(value.text) == 0 {
				add_issuef(issues, allocator, "page %q has empty paragraph text", page_key)
			}
		case Bullets_Block:
			validate_bullets_block(page_key, value, issues, allocator)
		case Code_Block:
			validate_code_block(page_key, value, issues, allocator)
		case Callout_Block:
			if len(value.body) == 0 {
				add_issuef(issues, allocator, "page %q callout block is missing body", page_key)
			}
		case Tabs_Block:
			if len(value.items) == 0 {
				add_issuef(issues, allocator, "page %q tabs block has no items", page_key)
			}
			for item in value.items {
				if len(item.label) == 0 {
					add_issuef(issues, allocator, "page %q tab is missing label", page_key)
				}
				validate_blocks(cat, issues, allocator, page_key, item.blocks, depth + 1)
			}
		case Steps_Block:
			if len(value.items) == 0 {
				add_issuef(issues, allocator, "page %q steps block has no items", page_key)
			}
			for item in value.items {
				if len(item.title) == 0 {
					add_issuef(issues, allocator, "page %q step is missing title", page_key)
				}
				validate_blocks(cat, issues, allocator, page_key, item.blocks, depth + 1)
			}
		case Table_Block:
			validate_table_block(page_key, value, issues, allocator)
		case File_Tree_Block:
			if len(value.nodes) == 0 {
				add_issuef(issues, allocator, "page %q file_tree block has no nodes", page_key)
			}
			validate_tree_nodes(page_key, value.nodes, issues, allocator, 0)
		case Cards_Block:
			validate_cards_block(cat, page_key, value, issues, allocator)
		case Accordions_Block:
			if len(value.items) == 0 {
				add_issuef(issues, allocator, "page %q accordions block has no items", page_key)
			}
			for item in value.items {
				if len(item.title) == 0 {
					add_issuef(issues, allocator, "page %q accordion is missing title", page_key)
				}
				validate_blocks(cat, issues, allocator, page_key, item.blocks, depth + 1)
			}
		case Do_Dont_Block:
			validate_do_dont_block(page_key, value, issues, allocator)
		case Package_Group_Block:
			if len(value.group_id) == 0 {
				add_issuef(issues, allocator, "page %q package_group block is missing group_id", page_key)
			} else if _, ok := find_package_group(cat, value.group_id); !ok {
				add_issuef(issues, allocator, "page %q package_group block has broken group reference %q", page_key, value.group_id)
			}
		}
	}
}

@(private)
validate_cards_block :: proc(
	cat: ^Catalog,
	page_key: string,
	value: Cards_Block,
	issues: ^[dynamic]string,
	allocator: runtime.Allocator,
) {
	if len(value.items) == 0 {
		add_issuef(issues, allocator, "page %q cards block has no items", page_key)
	}
	for item in value.items {
		if len(item.key) == 0 {
			add_issuef(issues, allocator, "page %q card is missing key", page_key)
		} else if _, ok := find_page(cat, item.key); !ok {
			add_issuef(issues, allocator, "page %q card has broken page reference %q", page_key, item.key)
		}
		if len(item.title) == 0 {
			add_issuef(issues, allocator, "page %q card is missing title", page_key)
		}
		if len(item.description) == 0 {
			add_issuef(issues, allocator, "page %q card is missing description", page_key)
		}
	}
}

@(private)
validate_page_blocks :: proc(cat: ^Catalog, pages: []^Page, issues: ^[dynamic]string, allocator: runtime.Allocator) {
	for page in pages {
		if setup_has_package_line(page.setup) {
			add_issuef(issues, allocator, "page %q setup must not have a package line", page.key)
		}
		validate_blocks(cat, issues, allocator, page.key, page.blocks, 0)
	}
}

@(private)
validate_api_items :: proc(pkg: ^Package_Spec, issues: ^[dynamic]string, allocator: runtime.Allocator) {
	for item in pkg.api {
		if len(item.name) == 0 {
			add_issuef(issues, allocator, "package %q api item is missing name", pkg.import_path)
		}
		if len(item.sig) == 0 {
			add_issuef(issues, allocator, "package %q api item is missing signature", pkg.import_path)
		}
		if len(item.brief) == 0 {
			add_issuef(issues, allocator, "package %q api item is missing brief", pkg.import_path)
		}
	}
}

@(private)
validate_ai_guide :: proc(
	pkg: ^Package_Spec,
	ai: Ai_Guide,
	issues: ^[dynamic]string,
	allocator: runtime.Allocator,
) {
	if len(ai.purpose) == 0 {
		add_issuef(issues, allocator, "package %q ai.purpose is required", pkg.import_path)
	}
	if len(ai.use_when) == 0 {
		add_issuef(issues, allocator, "package %q ai.use_when is required", pkg.import_path)
	}
	if len(ai.not_when) == 0 {
		add_issuef(issues, allocator, "package %q ai.not_when is required", pkg.import_path)
	}
	if len(ai.memory) == 0 {
		add_issuef(issues, allocator, "package %q ai.memory is required", pkg.import_path)
	}
	if len(ai.errors) == 0 {
		add_issuef(issues, allocator, "package %q ai.errors is required", pkg.import_path)
	}
	if _, has_runs := ai.example_runs.?; !has_runs {
		add_issuef(issues, allocator, "package %q ai.example_runs is required", pkg.import_path)
	}
	if len(ai.example) == 0 {
		add_issuef(issues, allocator, "package %q ai.example is required", pkg.import_path)
	} else {
		text := strings.trim_right_space(ai.example)
		lines := 1
		for i in 0 ..< len(text) {
			if text[i] == '\n' {
				lines += 1
			}
		}
		if lines > 45 {
			add_issuef(issues, allocator, "package %q ai.example exceeds 45 lines", pkg.import_path)
		}
	}
	if len(ai.mistakes) < 2 || len(ai.mistakes) > 4 {
		add_issuef(issues, allocator, "package %q ai.mistakes needs 2 to 4 items", pkg.import_path)
	}
	for item in ai.mistakes {
		if len(item) == 0 {
			add_issuef(issues, allocator, "package %q ai.mistakes has an empty item", pkg.import_path)
		}
	}
}

@(private)
validate_package_group :: proc(
	cat: ^Catalog,
	group: ^Package_Group,
	issues: ^[dynamic]string,
	allocator: runtime.Allocator,
	seen_imports: ^[dynamic]string,
) {
	if len(group.id) == 0 {
		add_issuef(issues, allocator, "package group id is required")
	}
	if len(group.title) == 0 {
		add_issuef(issues, allocator, "package group title is required")
	}
	if len(group.description) == 0 {
		add_issuef(issues, allocator, "package group description is required")
	}
	for pki in 0 ..< len(group.packages) {
		pkg := &group.packages[pki]
		if len(pkg.import_path) == 0 {
			add_issuef(issues, allocator, "package group %q has package missing import", group.id)
		} else if list_contains_string(seen_imports[:], pkg.import_path) {
			add_issuef(issues, allocator, "duplicate package import %q", pkg.import_path)
		} else {
			append(seen_imports, pkg.import_path)
		}
		if len(pkg.name) == 0 {
			add_issuef(issues, allocator, "package %q is missing name", pkg.import_path)
		}
		if len(pkg.path) == 0 {
			add_issuef(issues, allocator, "package %q is missing path", pkg.import_path)
		} else if len(pkg.import_path) > 0 {
			if !strings.has_prefix(pkg.import_path, "onaz:") {
				add_issuef(issues, allocator, "package %q import must start with onaz:", pkg.import_path)
			} else {
				expected := fmt.aprintf("lib/%s", pkg.import_path[len("onaz:"):], allocator = allocator)
				if pkg.path != expected {
					add_issuef(issues, allocator, "package %q path %q does not match import", pkg.import_path, pkg.path)
				}
				delete(expected, allocator)
			}
		}
		if len(pkg.brief) == 0 {
			add_issuef(issues, allocator, "package %q is missing brief", pkg.import_path)
		}
		if len(pkg.status) == 0 {
			add_issuef(issues, allocator, "package %q is missing status", pkg.import_path)
		}
		if len(pkg.platforms) == 0 {
			add_issuef(issues, allocator, "package %q has no platforms", pkg.import_path)
		}
		if len(pkg.guide) > 0 {
			if _, ok := find_page(cat, pkg.guide); !ok {
				add_issuef(issues, allocator, "package %q guide references unknown page %q", pkg.import_path, pkg.guide)
			}
		}
		validate_api_items(pkg, issues, allocator)
		if ai, has_ai := pkg.ai.?; has_ai {
			validate_ai_guide(pkg, ai, issues, allocator)
		} else {
			add_issuef(issues, allocator, "package %q ai is required", pkg.import_path)
		}
	}
}

@(private)
validate_package_groups :: proc(cat: ^Catalog, issues: ^[dynamic]string, allocator: runtime.Allocator) {
	seen_ids: [dynamic]string
	seen_ids.allocator = allocator
	defer delete(seen_ids)
	seen_imports: [dynamic]string
	seen_imports.allocator = allocator
	defer delete(seen_imports)
	for gi in 0 ..< len(cat.package_groups) {
		group := &cat.package_groups[gi]
		if len(group.id) > 0 && list_contains_string(seen_ids[:], group.id) {
			add_issuef(issues, allocator, "duplicate package group id %q", group.id)
		} else if len(group.id) > 0 {
			append(&seen_ids, group.id)
		}
		validate_package_group(cat, group, issues, allocator, &seen_imports)
	}
}

@(private)
validate_unlisted_package_files :: proc(cat: ^Catalog, issues: ^[dynamic]string, allocator: runtime.Allocator) {
	for file in cat.unlisted_package_files {
		add_issuef(issues, allocator, "package file %q is not listed by any package group", file)
	}
}

// validate_catalog checks schema constraints and cross-links, returning owned issue strings.
@(require_results)
validate_catalog :: proc(cat: ^Catalog, allocator := context.allocator) -> ([]string, bool) {
	issues: [dynamic]string
	issues.allocator = allocator
	if cat == nil {
		add_issuef(&issues, allocator, "catalog is nil")
		return issues[:], false
	}
	validate_site(cat, &issues, allocator)
	all_pages := collect_catalog_pages(cat, allocator)
	defer delete(all_pages)
	keys, slugs, aliases := validate_page_identity(all_pages, &issues, allocator)
	defer delete(keys)
	defer delete(slugs)
	defer delete(aliases)
	validate_section_links(cat, all_pages, &issues, allocator)
	validate_page_blocks(cat, all_pages, &issues, allocator)
	validate_package_groups(cat, &issues, allocator)
	validate_unlisted_package_files(cat, &issues, allocator)
	validate_libraries(cat, &issues, allocator)
	validate_duplicate_paths(cat, all_pages, &issues, allocator)
	validate_package_sources(cat, &issues, allocator)
	return issues[:], len(issues) == 0
}
