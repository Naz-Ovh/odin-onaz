// JSON export and embedded-code generator tests moved out of docs_ir_test.
package docs_ir

import json "core:encoding/json"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"

@(private)
verify_site_json_blocks :: proc(t: ^testing.T, root_obj: json.Object, page_obj: json.Object) {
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

	groups := jarr(root_obj["package_groups"])
	testing.expect_value(t, len(groups), 1)
	group_obj := jobj(groups[0])
	group_pkgs := jarr(group_obj["packages"])
	testing.expect_value(t, len(group_pkgs), 2)
	testing.expect_value(t, jstr(jobj(group_pkgs[1])["status"]), "stable")
	testing.expect_value(t, len(jarr(jobj(group_pkgs[0])["api"])), 1)

	search := jarr(root_obj["search"])
	found_page := false
	found_package := false
	for entry_value in search {
		entry := jobj(entry_value)
		if jstr(entry["kind"]) == "page" && jstr(entry["id"]) == "all_blocks" {
			found_page = strings.has_suffix(jstr(entry["path"]), "/docs/guide/all-blocks")
		}
		if jstr(entry["kind"]) == "package" && jstr(entry["id"]) == "onaz:ui" {
			found_package = true
		}
	}
	testing.expect(t, found_page)
	testing.expect(t, found_package)
}

@(test)
test_site_json :: proc(t: ^testing.T) {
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
	text := render_site_json(&lc.catalog, context.allocator)
	defer delete(text, context.allocator)
	root_value, jerr := json.parse_string(text, .JSON, true, context.allocator)
	if jerr != nil {
		testing.expectf(t, false, "site JSON did not parse: %v", jerr)
		return
	}
	defer json.destroy_value(root_value, context.allocator)
	root_obj := jobj(root_value)
	testing.expect(t, root_obj != nil)
	testing.expect_value(t, jstr(root_obj["site"].(json.Object)["name"]), "Onaz Docs")
	section_array := jarr(root_obj["sections"])
	testing.expect_value(t, len(section_array), 2)
	section_obj := jobj(section_array[0])
	page_array := jarr(section_obj["pages"])
	testing.expect_value(t, len(page_array), 2)
	page_obj := jobj(page_array[0])
	testing.expect_value(t, jstr(page_obj["key"]), "all_blocks")
	testing.expect_value(t, jstr(page_obj["parent"]), "")
	testing.expect_value(t, len(jarr(page_obj["children"])), 0)
	testing.expect_value(t, jstr(page_obj["doc_path"]), "/docs/guide/all-blocks")
	testing.expect_value(t, jstr(page_obj["url"]), "https://example.test/docs/guide/all-blocks")
	toc := jarr(page_obj["toc"])
	testing.expect_value(t, len(toc), 4)
	testing.expect_value(t, jstr(jobj(toc[0])["id"]), "getting-started")
	verify_site_json_blocks(t, root_obj, page_obj)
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
		"ui.init()",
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
test_export_site_and_codegen :: proc(t: ^testing.T) {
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
	json_path, jerr := filepath.join({root, "dist", "site.json"}, context.allocator)
	if jerr != nil {
		testing.expect(t, false, "join json path failed")
		return
	}
	defer delete(json_path, context.allocator)
	llms_dir, lerr := filepath.join({root, "site-docs"}, context.allocator)
	if lerr != nil {
		testing.expect(t, false, "join llms path failed")
		return
	}
	defer delete(llms_dir, context.allocator)
	root_llms, rerr := filepath.join({root, "public"}, context.allocator)
	if rerr != nil {
		testing.expect(t, false, "join root llms path failed")
		return
	}
	defer delete(root_llms, context.allocator)
	export_err := export_site(cat, json_path, llms_dir, root_llms, context.allocator)
	if len(export_err.message) > 0 {
		testing.expectf(t, false, "export_site failed: %s", export_err.message)
		load_error_destroy(&export_err, context.allocator)
		return
	}
	testing.expect(t, os.exists(json_path))
	llms_file := fmt_join(llms_dir, "llms.txt")
	defer delete(llms_file, context.allocator)
	full_file := fmt_join(llms_dir, "llms-full.txt")
	defer delete(full_file, context.allocator)
	root_llms_file := fmt_join(root_llms, "llms.txt")
	defer delete(root_llms_file, context.allocator)
	testing.expect(t, os.exists(llms_file))
	testing.expect(t, os.exists(full_file))
	testing.expect(t, os.exists(root_llms_file))
	json_data, read_jerr := os.read_entire_file(json_path, context.allocator)
	testing.expect(t, read_jerr == nil && strings.contains(string(json_data), "\"package_groups\""))
	delete(json_data, context.allocator)
	llms_data, read_lerr := os.read_entire_file(llms_file, context.allocator)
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
