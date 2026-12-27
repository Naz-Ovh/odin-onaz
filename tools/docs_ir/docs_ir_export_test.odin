// JSON export and embedded-code generator tests moved out of docs_ir_test.
package docs_ir

import json "core:encoding/json"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"

@(private)
verify_site_json_blocks :: proc(t: ^testing.T, page_obj: json.Object) {
	blocks := jarr(page_obj["blocks"])
	testing.expect_value(t, len(blocks), 16)
	all_types := [13]string{
		"heading",
		"paragraph",
		"bullets",
		"code",
		"callout",
		"tabs",
		"steps",
		"table",
		"file_tree",
		"cards",
		"accordions",
		"do_dont",
		"package_group",
	}
	seen: [13]bool
	callout_kind := ""
	card_href := ""
	for block_value in blocks {
		block_obj := jobj(block_value)
		btype := jstr(block_obj["type"])
		for candidate, idx in all_types {
			if btype == candidate {
				seen[idx] = true
			}
		}
		if btype == "callout" {
			callout_kind = jstr(block_obj["kind"])
		}
		if btype == "cards" {
			cards := jarr(block_obj["items"])
			card_href = jstr(jobj(cards[0])["href"])
		}
		if btype == "heading" {
			testing.expect(t, len(jstr(block_obj["id"])) > 0)
		}
	}
	for was_seen, idx in seen {
		if !was_seen {
			testing.expectf(t, false, "missing JSON block type %q", all_types[idx])
		}
	}
	testing.expect_value(t, callout_kind, "warn")
	testing.expect_value(t, card_href, "/docs/guide/nested")
	paragraph_obj := jobj(blocks[3])
	testing.expect_value(t, jstr(paragraph_obj["text"]), `A paragraph with "quotes" and a backslash \ for JSON.`)
	testing.expect_value(t, jint(jobj(blocks[0])["level"]), i64(2))

}

@(test)
test_site_page_and_menu_json :: proc(t: ^testing.T) {
	root, ok := make_full_fixture(t)
	if !ok {
		return
	}
	defer cleanup_temp_root(root)
	lc, err := load_catalog(root, context.allocator)
	if len(err.message) > 0 {
		testing.expectf(t, false, "load failed: %s", err.message)
		load_error_destroy(&err, context.allocator)
		return
	}
	defer loaded_catalog_destroy(&lc)
	cat := &lc.catalog

	flat := flat_pages_of_part(cat, "docs", context.allocator)
	defer delete(flat, context.allocator)
	page, found := find_page(cat, "all_blocks")
	testing.expect(t, found)
	page_index := -1
	for candidate, idx in flat {
		if candidate == page {
			page_index = idx
		}
	}
	testing.expect(t, page_index >= 0)
	text := render_page_json(cat, page, flat, page_index, context.allocator)
	defer delete(text, context.allocator)
	root_value, jerr := json.parse_string(text, .JSON, true, context.allocator)
	if jerr != nil {
		testing.expectf(t, false, "page JSON did not parse: %v", jerr)
		return
	}
	defer json.destroy_value(root_value, context.allocator)
	root_obj := jobj(root_value)
	testing.expect(t, root_obj != nil)
	testing.expect_value(t, jstr(root_obj["title"]), "All Blocks")
	testing.expect_value(t, jstr(root_obj["path"]), "/docs/guide/all-blocks")
	testing.expect_value(t, jstr(root_obj["section"]), "Guide")
	testing.expect_value(t, jstr(jobj(root_obj["next"])["title"]), "Nested Page")
	see_items := jarr(root_obj["see"])
	testing.expect_value(t, len(see_items), 1)
	testing.expect_value(t, jstr(jobj(see_items[0])["path"]), "/docs/guide/nested")
	toc := jarr(root_obj["toc"])
	testing.expect_value(t, len(toc), 4)
	testing.expect_value(t, jstr(jobj(toc[0])["id"]), "getting-started")
	verify_site_json_blocks(t, root_obj)

	menu_text := render_menu_json(cat, "docs", context.allocator)
	defer delete(menu_text, context.allocator)
	menu_value, merr := json.parse_string(menu_text, .JSON, true, context.allocator)
	if merr != nil {
		testing.expectf(t, false, "menu JSON did not parse: %v", merr)
		return
	}
	defer json.destroy_value(menu_value, context.allocator)
	menu_obj := jobj(menu_value)
	testing.expect_value(t, jstr(menu_obj["name"]), "Onaz Docs")
	menu_sections := jarr(menu_obj["menu"])
	testing.expect_value(t, len(menu_sections), 2)
	first_items := jarr(jobj(menu_sections[0])["items"])
	testing.expect_value(t, len(first_items), 2)
	testing.expect_value(t, jstr(jobj(first_items[0])["path"]), "/docs/guide/all-blocks")
	menu_pkgs := jarr(menu_obj["packages"])
	testing.expect_value(t, len(menu_pkgs), 2)

	b: strings.Builder
	strings.builder_init(&b, context.allocator)
	defer strings.builder_destroy(&b)
	strings.write_byte(&b, '[')
	search_first := true
	json_write_part_search(&b, cat, "docs", nil, false, &search_first, context.allocator)
	strings.write_byte(&b, ']')
	search_value, serr := json.parse_string(strings.to_string(b), .JSON, true, context.allocator)
	if serr != nil {
		testing.expectf(t, false, "search JSON did not parse: %v", serr)
		return
	}
	defer json.destroy_value(search_value, context.allocator)
	found_page_search := false
	found_package := false
	for entry_value in jarr(search_value) {
		entry := jobj(entry_value)
		if jstr(entry["k"]) == "page" && jstr(entry["t"]) == "All Blocks" {
			found_page_search = strings.has_suffix(jstr(entry["p"]), "/docs/guide/all-blocks")
		}
		if jstr(entry["k"]) == "package" && jstr(entry["t"]) == "ui" {
			found_package = true
		}
	}
	testing.expect(t, found_page_search)
	testing.expect(t, found_package)
}

@(private)
verify_codegen_output :: proc(t: ^testing.T, cat: ^Catalog, root: string) {
	gen_text := render_odin_embedded(cat, "demopkg", "TEST_CATALOG", context.allocator)
	defer delete(gen_text, context.allocator)
	gen_checks := []string{
		"package demopkg",
		"import docs_ir \"../docs_ir\"",
		"TEST_CATALOG := docs_ir.Catalog{",
		"@(private)\n",
		"@(init)\n@(private)\n_docs_ir_init :: proc \"contextless\"() {",
		"_docs_ir_arr_",
		"docs_ir.Heading_Block",
		"docs_ir.Paragraph_Block",
		"docs_ir.Bullets_Block",
		"docs_ir.Code_Block",
		"docs_ir.Callout_Block",
		"docs_ir.Tabs_Block",
		"docs_ir.Steps_Block",
		"docs_ir.Table_Block",
		"docs_ir.File_Tree_Block",
		"docs_ir.Cards_Block",
		"docs_ir.Accordions_Block",
		"docs_ir.Do_Dont_Block",
		"docs_ir.Package_Group_Block",
		"ui.button()",
	}
	for needle in gen_checks {
		if !strings.contains(gen_text, needle) {
			testing.expectf(t, false, "codegen missing %q", needle)
		}
	}
	testing.expect(t, strings.contains(gen_text, "\t"))
	gen_path, gerr := filepath.join({root, "generated", "catalog.odin"}, context.allocator)
	if gerr != nil {
		testing.expect(t, false, "join generated path failed")
		return
	}
	defer delete(gen_path, context.allocator)
	write_err := write_odin_embedded(cat, gen_path, "demopkg", "TEST_CATALOG", context.allocator)
	if len(write_err.message) > 0 {
		testing.expectf(t, false, "write_odin_embedded failed: %s", write_err.message)
		load_error_destroy(&write_err, context.allocator)
		return
	}
	written, wjerr := os.read_entire_file(gen_path, context.allocator)
	testing.expect(t, wjerr == nil)
	testing.expect_value(t, string(written), gen_text)
	delete(written, context.allocator)
}

@(test)
test_export_site_dir_and_codegen :: proc(t: ^testing.T) {
	root, ok := make_full_fixture(t)
	if !ok {
		return
	}
	defer cleanup_temp_root(root)
	lc, err := load_catalog(root, context.allocator)
	if len(err.message) > 0 {
		testing.expectf(t, false, "load failed: %s", err.message)
		load_error_destroy(&err, context.allocator)
		return
	}
	defer loaded_catalog_destroy(&lc)
	cat := &lc.catalog
	dist, dok := new_temp_root(t, "export dist")
	if !dok {
		return
	}
	defer cleanup_temp_root(dist)
	export_err, sizes := export_site_dir(cat, dist, {}, context.allocator)
	if len(export_err.message) > 0 {
		testing.expectf(t, false, "export_site_dir failed: %s", export_err.message)
		load_error_destroy(&export_err, context.allocator)
		return
	}
	defer {
		for size in sizes {
			delete(size.rel_path, context.allocator)
		}
		delete(sizes, context.allocator)
	}
	export_rels := [8]string{
		"data/site.json",
		"data/redirects.json",
		"data/search.json",
		"data/docs/menu.json",
		"data/docs/search.json",
		"data/files.json",
		"llms.txt",
		"llms-full.txt",
	}
	for rel in export_rels {
		path := exported_path(t, dist, rel)
		testing.expectf(t, os.exists(path), "export file missing: %s", rel)
		delete(path, context.allocator)
	}
	bundle_path, berr := filepath.join({dist, "site.json"}, context.allocator)
	if berr != nil {
		testing.expect(t, false, "join bundle path failed")
		return
	}
	defer delete(bundle_path, context.allocator)
	testing.expect(t, !os.exists(bundle_path))

	files_path := exported_path(t, dist, "data/files.json")
	files_data, read_ferr := os.read_entire_file(files_path, context.allocator)
	delete(files_path, context.allocator)
	testing.expect(t, read_ferr == nil && strings.contains(string(files_data), "data/site.json"))
	testing.expect(t, read_ferr == nil && strings.contains(string(files_data), "data/docs/menu.json"))
	testing.expect(t, read_ferr == nil && strings.contains(string(files_data), "data/docs/pages/"))
	delete(files_data, context.allocator)
	llms_path := exported_path(t, dist, "llms.txt")
	llms_data, read_lerr := os.read_entire_file(llms_path, context.allocator)
	delete(llms_path, context.allocator)
	testing.expect(t, read_lerr == nil && strings.contains(string(llms_data), "# Onaz Docs"))
	delete(llms_data, context.allocator)

	verify_codegen_output(t, cat, root)
}

@(test)
test_codegen_large_package_group_uses_init_procs :: proc(t: ^testing.T) {
	api_items := [1]Api_Item{
		{name = "run", sig = ":: proc()", brief = "Runs the package."},
	}
	packages := make([]Package_Spec, 30, context.allocator)
	defer delete(packages)
	for pi in 0 ..< len(packages) {
		packages[pi] = Package_Spec{
			import_path = "onaz:gen",
			name        = "gen",
			path        = "lib/gen",
			brief       = "Generated package.",
			status      = "stable",
			api         = api_items[:],
		}
	}
	groups := [1]Package_Group{
		{id = "big", title = "Big Group", description = "Thirty packages.", packages = packages[:]},
	}
	aliases := [1]string{"home-alias"}
	blocks := [1]Block{Paragraph_Block{text = "Home body."}}
	pages := [1]Page{
		{
			key = "home",
			slug = "home",
			folder = "guide",
			title = "Home",
			brief = "Home brief.",
			aliases = aliases[:],
			blocks = blocks[:],
		},
	}
	sections := [1]Section{
		{id = "guide", folder = "guide", title = "Guide", pages = pages[:]},
	}
	cat := Catalog{
		site = valid_test_site(),
		sections = sections[:],
		package_groups = groups[:],
	}
	gen_text := render_odin_embedded(&cat, "demopkg", "BIG_CATALOG", context.allocator)
	defer delete(gen_text, context.allocator)
	checks := []string{
		"@(init)\n@(private)\n_docs_ir_init :: proc \"contextless\"() {",
		"_docs_ir_init_0 :: proc \"contextless\"() {",
		"\t_docs_ir_init_0()\n",
		": [30]docs_ir.Package_Spec\n",
		"[29] = docs_ir.Package_Spec{",
		":= [?]string{",
		"home-alias",
	}
	for needle in checks {
		if !strings.contains(gen_text, needle) {
			testing.expectf(t, false, "large codegen missing %q", needle)
		}
	}
	bad_literals := []string{
		":= [?]docs_ir.Package_Spec",
		":= [?]docs_ir.Package_Group",
		":= [?]docs_ir.Section",
		":= [?]docs_ir.Page",
		":= [?]docs_ir.Block",
		":= [?]docs_ir.Api_Item",
	}
	for needle in bad_literals {
		if strings.contains(gen_text, needle) {
			testing.expectf(t, false, "large codegen still emits literal %q", needle)
		}
	}
}

@(private)
fmt_join :: proc(dir, name: string) -> string {
	out, jerr := filepath.join({dir, name}, context.allocator)
	if jerr != nil {
		return ""
	}
	return out
}
