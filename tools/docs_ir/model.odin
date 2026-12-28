// Core documentation IR model, lookup helpers, and path/anchor helpers.
package docs_ir

import "core:strings"
import vmem "core:mem/virtual"

Site_Config :: struct {
	name:            string,
	tagline:         string,
	base_url:        string,
	docs_base_path:  string,
	repo_url:        string,
	license:         string,
}

Section :: struct {
	id:     string,
	folder: string,
	title:  string,
	pages:  []Page,
}

Page :: struct {
	key:         string,
	slug:        string,
	folder:      string,
	title:       string,
	brief:       string,
	parent:      string,
	library:     string,
	source:      string,
	file_path:   string,
	section:     string,
	legacy_path: string,
	aliases:     []string,
	see:         []string,
	setup:       string,
	blocks:      []Block,
	children:    []Page,
}

Callout_Kind :: enum {
	Info,
	Warn,
	Tip,
}

Heading_Block :: struct {
	level: u8,
	text:  string,
}

Paragraph_Block :: struct {
	text: string,
}

Bullets_Block :: struct {
	items: []string,
}

Code_Block :: struct {
	lang:         string,
	title:        string,
	code:         string,
	// Name of the drawing the website shows instead of code. The terminal and the AI text show code.
	svg:          string,
	setup:        string,
	check:        Maybe(bool),
	check_reason: string,
}

Callout_Block :: struct {
	kind:  Callout_Kind,
	title: string,
	body:  string,
}

Tab_Item :: struct {
	label:  string,
	blocks: []Block,
}

Tabs_Block :: struct {
	items: []Tab_Item,
}

Step_Item :: struct {
	title:  string,
	blocks: []Block,
}

Steps_Block :: struct {
	items: []Step_Item,
}

Table_Block :: struct {
	headers: []string,
	rows:    [][]string,
}

Tree_Node :: struct {
	name:     string,
	children: []Tree_Node,
}

File_Tree_Block :: struct {
	nodes: []Tree_Node,
}

Card_Item :: struct {
	key:         string,
	title:       string,
	description: string,
}

Cards_Block :: struct {
	items: []Card_Item,
}

Accordion_Item :: struct {
	title:  string,
	blocks: []Block,
}

Accordions_Block :: struct {
	items: []Accordion_Item,
}

Do_Dont_Item :: struct {
	title:        string,
	lang:         string,
	do_code:      string,
	dont_code:    string,
	note:         string,
	setup:        string,
	check:        Maybe(bool),
	check_reason: string,
}

Do_Dont_Block :: struct {
	items: []Do_Dont_Item,
}

Package_Group_Block :: struct {
	group_id: string,
}

Block :: union {
	Heading_Block,
	Paragraph_Block,
	Bullets_Block,
	Code_Block,
	Callout_Block,
	Tabs_Block,
	Steps_Block,
	Table_Block,
	File_Tree_Block,
	Cards_Block,
	Accordions_Block,
	Do_Dont_Block,
	Package_Group_Block,
}

Api_Item :: struct {
	name:    string,
	sig:     string,
	brief:   string,
	details: string,
	example: string,
}

Ai_Guide :: struct {
	purpose:      string,
	use_when:     string,
	not_when:     string,
	memory:       string,
	errors:       string,
	example:      string,
	example_runs: Maybe(bool),
	mistakes:     []string,
}

Package_Spec :: struct {
	import_path: string,
	name:        string,
	path:        string,
	brief:       string,
	details:     string,
	status:      string,
	guide:       string,
	example:     string,
	platforms:   []string,
	wasm_safe:   bool,
	depends:     []string,
	highlights:  []string,
	api:         []Api_Item,
	ai:          Maybe(Ai_Guide),
}

Package_Group :: struct {
	id:          string,
	title:       string,
	description: string,
	packages:    []Package_Spec,
}

// One measured number on a library landing page.
Library_Landing_Number :: struct {
	label: string,
	value: string,
	note:  string,
}

// Landing page facts of one key library.
Library_Landing :: struct {
	headline: string,
	text:     string,
	code:     string,
	drawing:  string,
	numbers:  []Library_Landing_Number,
	does:     []string,
	does_not: []string,
}

// One key library with its own site.yaml, menu pages and packages.
Library :: struct {
	id:            string,
	name:          string,
	tagline:       string,
	accent:        string,
	packages:      []string,
	site_packages: []Package_Spec,
	landing:       Library_Landing,
	sections:      []Section,
}

Catalog :: struct {
	site:                   Site_Config,
	sections:               []Section,
	libraries:              []Library,
	package_groups:         []Package_Group,
	unlisted_package_files: []string,
	unlisted_library_files: []string,
	missing_menu_files:     []string,
}

Loaded_Catalog :: struct {
	catalog: Catalog,
	arena:   vmem.Arena,
}

Load_Error :: struct {
	file:    string,
	line:    u32,
	col:     u32,
	message: string,
}

// loaded_catalog_destroy frees the arena backing every string and slice in lc.
loaded_catalog_destroy :: proc(lc: ^Loaded_Catalog) {
	if lc == nil {
		return
	}
	vmem.arena_destroy(&lc.arena)
	lc^ = {}
}

// load_error_destroy frees the file and message strings owned by err.
load_error_destroy :: proc(err: ^Load_Error, allocator := context.allocator) {
	if err == nil {
		return
	}
	if len(err.file) > 0 {
		delete(err.file, allocator)
	}
	if len(err.message) > 0 {
		delete(err.message, allocator)
	}
	err^ = {}
}

// slugify lowercases text and joins alphanumeric runs with single hyphens.
slugify :: proc(text: string, allocator := context.allocator) -> string {
	b: strings.Builder
	strings.builder_init(&b, allocator)
	pending_dash := false
	has_any := false
	for raw_c in text {
		c := raw_c
		if c >= 'A' && c <= 'Z' {
			c = c + ('a' - 'A')
		}
		is_alpha := c >= 'a' && c <= 'z'
		is_digit := c >= '0' && c <= '9'
		if is_alpha || is_digit {
			if pending_dash && has_any {
				strings.write_byte(&b, '-')
			}
			strings.write_rune(&b, c)
			pending_dash = false
			has_any = true
		} else {
			pending_dash = true
		}
	}
	if !has_any {
		strings.write_string(&b, "section")
	}
	return strings.to_string(b)
}

// heading_anchor returns the deterministic HTML anchor for a heading's text.
heading_anchor :: proc(text: string, allocator := context.allocator) -> string {
	return slugify(text, allocator)
}

@(private)
trim_route_part :: proc(part: string) -> string {
	out := strings.trim_space(part)
	for len(out) > 0 && (out[0] == '/' || out[0] == '\\') {
		out = out[1:]
	}
	for len(out) > 0 && (out[len(out) - 1] == '/' || out[len(out) - 1] == '\\') {
		out = out[:len(out) - 1]
	}
	return out
}

// page_doc_path returns the site-relative route for page under docs_base_path.
page_doc_path :: proc(site: ^Site_Config, page: ^Page, allocator := context.allocator) -> string {
	if page == nil {
		return ""
	}
	if len(page.library) > 0 && page.library != "docs" {
		b: strings.Builder
		strings.builder_init(&b, allocator)
		strings.write_byte(&b, '/')
		strings.write_string(&b, trim_route_part(page.library))
		strings.write_string(&b, "/docs")
		rel := trim_route_part(page.file_path)
		if len(rel) == 0 {
			rel = trim_route_part(page.slug)
		}
		if len(rel) == 0 {
			rel = trim_route_part(page.key)
		}
		if len(rel) > 0 {
			strings.write_byte(&b, '/')
			strings.write_string(&b, rel)
		}
		return strings.to_string(b)
	}
	base := "/docs"
	if site != nil && len(site.docs_base_path) > 0 {
		base = site.docs_base_path
	}
	base = strings.trim_right(base, "/")
	b: strings.Builder
	strings.builder_init(&b, allocator)
	if len(base) == 0 {
		strings.write_byte(&b, '/')
	} else {
		if base[0] != '/' {
			strings.write_byte(&b, '/')
		}
		strings.write_string(&b, base)
	}
	folder := trim_route_part(page.folder)
	if len(folder) > 0 {
		if b.buf[len(b.buf) - 1] != '/' {
			strings.write_byte(&b, '/')
		}
		strings.write_string(&b, folder)
	}
	s := trim_route_part(page.slug)
	if len(s) == 0 {
		s = trim_route_part(page.key)
	}
	if len(s) > 0 {
		if b.buf[len(b.buf) - 1] != '/' {
			strings.write_byte(&b, '/')
		}
		strings.write_string(&b, s)
	}
	return strings.to_string(b)
}

// page_url returns the absolute page URL joined from site.base_url and doc path.
page_url :: proc(site: ^Site_Config, page: ^Page, allocator := context.allocator) -> string {
	doc := page_doc_path(site, page, allocator)
	if site == nil || len(site.base_url) == 0 {
		return doc
	}
	if len(doc) == 0 {
		return strings.clone(site.base_url, allocator)
	}
	b: strings.Builder
	strings.builder_init(&b, allocator)
	base := strings.trim_right(site.base_url, "/")
	strings.write_string(&b, base)
	if doc[0] != '/' {
		strings.write_byte(&b, '/')
	}
	strings.write_string(&b, doc)
	delete(doc, allocator)
	return strings.to_string(b)
}

@(private)
find_page_key_in :: proc(pages: []Page, key: string, depth := 0) -> (^Page, bool) {
	if depth > 64 {
		return nil, false
	}
	for pi in 0 ..< len(pages) {
		page := &pages[pi]
		if page.key == key {
			return page, true
		}
		if found, ok := find_page_key_in(page.children, key, depth + 1); ok {
			return found, true
		}
	}
	return nil, false
}

@(private)
find_page_alias_in :: proc(pages: []Page, alias: string, depth := 0) -> (^Page, bool) {
	if depth > 64 {
		return nil, false
	}
	for pi in 0 ..< len(pages) {
		page := &pages[pi]
		for candidate in page.aliases {
			if candidate == alias {
				return page, true
			}
		}
		if found, ok := find_page_alias_in(page.children, alias, depth + 1); ok {
			return found, true
		}
	}
	return nil, false
}

// find_page resolves a page key or alias to its catalog page recursively.
find_page :: proc(cat: ^Catalog, key_or_alias: string) -> (^Page, bool) {
	if cat == nil || len(key_or_alias) == 0 {
		return nil, false
	}
	for si in 0 ..< len(cat.sections) {
		sweep := &cat.sections[si]
		if found, ok := find_page_key_in(sweep.pages, key_or_alias); ok {
			return found, true
		}
	}
	for li in 0 ..< len(cat.libraries) {
		lib := &cat.libraries[li]
		for si in 0 ..< len(lib.sections) {
			sweep := &lib.sections[si]
			if found, ok := find_page_key_in(sweep.pages, key_or_alias); ok {
				return found, true
			}
		}
	}
	for si in 0 ..< len(cat.sections) {
		sweep := &cat.sections[si]
		if found, ok := find_page_alias_in(sweep.pages, key_or_alias); ok {
			return found, true
		}
	}
	for li in 0 ..< len(cat.libraries) {
		lib := &cat.libraries[li]
		for si in 0 ..< len(lib.sections) {
			sweep := &lib.sections[si]
			if found, ok := find_page_alias_in(sweep.pages, key_or_alias); ok {
				return found, true
			}
		}
	}
	return nil, false
}

// find_package resolves import_path, path, or name case-insensitively.
find_package :: proc(cat: ^Catalog, query: string) -> (^Package_Spec, ^Package_Group, bool) {
	if cat == nil || len(query) == 0 {
		return nil, nil, false
	}
	for gi in 0 ..< len(cat.package_groups) {
		group := &cat.package_groups[gi]
		for pi in 0 ..< len(group.packages) {
			pkg := &group.packages[pi]
			if strings.equal_fold(pkg.import_path, query) ||
			   strings.equal_fold(pkg.path, query) ||
			   strings.equal_fold(pkg.name, query) {
				return pkg, group, true
			}
		}
	}
	return nil, nil, false
}

// find_library resolves a key library id exactly.
find_library :: proc(cat: ^Catalog, id: string) -> (^Library, bool) {
	if cat == nil || len(id) == 0 {
		return nil, false
	}
	for li in 0 ..< len(cat.libraries) {
		lib := &cat.libraries[li]
		if lib.id == id {
			return lib, true
		}
	}
	return nil, false
}

// package_library_id returns the key library of a package, or "docs".
package_library_id :: proc(cat: ^Catalog, import_path: string) -> string {
	if cat != nil {
		for li in 0 ..< len(cat.libraries) {
			lib := &cat.libraries[li]
			for owned in lib.packages {
				if owned == import_path {
					return lib.id
				}
			}
		}
	}
	return "docs"
}

// package_rel_path returns the import path without the onaz: prefix.
package_rel_path :: proc(pkg: ^Package_Spec) -> string {
	if pkg == nil {
		return ""
	}
	return strings.trim_prefix(pkg.import_path, "onaz:")
}

// package_reference_path returns the site route of a package reference page.
package_reference_path :: proc(cat: ^Catalog, pkg: ^Package_Spec, allocator := context.allocator) -> string {
	if pkg == nil {
		return ""
	}
	lib_id := package_library_id(cat, pkg.import_path)
	rel := package_rel_path(pkg)
	b: strings.Builder
	strings.builder_init(&b, allocator)
	if lib_id != "docs" {
		strings.write_byte(&b, '/')
		strings.write_string(&b, lib_id)
	}
	strings.write_string(&b, "/docs/reference/")
	strings.write_string(&b, rel)
	return strings.to_string(b)
}

// find_package_group resolves a package group id exactly.
find_package_group :: proc(cat: ^Catalog, id: string) -> (^Package_Group, bool) {
	if cat == nil || len(id) == 0 {
		return nil, false
	}
	for gi in 0 ..< len(cat.package_groups) {
		group := &cat.package_groups[gi]
		if group.id == id {
			return group, true
		}
	}
	return nil, false
}
