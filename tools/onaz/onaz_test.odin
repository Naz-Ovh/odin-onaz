// Tests for the embedded catalog and CLI helpers.
package main

import "core:strings"
import "core:testing"
import docs_ir "../docs_ir"

@(test)
test_embedded_catalog_valid :: proc(t: ^testing.T) {
	issues, valid := docs_ir.validate_catalog(&EMBEDDED_CATALOG)
	if !valid {
		for issue in issues {
			testing.expectf(t, false, "embedded catalog issue: %s", issue)
		}
	}
	testing.expect(t, valid)
	testing.expect_value(t, len(issues), 0)
	free_issues(issues)
	testing.expect(t, len(EMBEDDED_CATALOG.sections) > 0)
	testing.expect(t, len(EMBEDDED_CATALOG.package_groups) > 0)
}

@(test)
test_embedded_lookup :: proc(t: ^testing.T) {
	overview, overview_ok := docs_ir.find_page(&EMBEDDED_CATALOG, "overview")
	testing.expect(t, overview_ok)
	testing.expect(t, overview != nil)
	if overview != nil {
		testing.expect_value(t, overview.key, "overview")
		testing.expect(t, len(overview.title) > 0)
	}
	paradigm, paradigm_ok := docs_ir.find_page(&EMBEDDED_CATALOG, "paradigm")
	testing.expect(t, paradigm_ok)
	if paradigm != nil {
		testing.expect_value(t, paradigm.key, "paradigm")
	}
	ui_pkg, ui_group, ui_ok := docs_ir.find_package(&EMBEDDED_CATALOG, "onaz:ui")
	testing.expect(t, ui_ok)
	testing.expect(t, ui_pkg != nil)
	testing.expect(t, ui_group != nil)
	if ui_pkg != nil {
		testing.expect_value(t, ui_pkg.import_path, "onaz:ui")
	}
	if ui_group != nil {
		testing.expect_value(t, ui_group.id, "ui")
	}
	yaml_pkg, yaml_group, yaml_ok := find_package_ext(&EMBEDDED_CATALOG, "encoding/yaml")
	testing.expect(t, yaml_ok)
	testing.expect(t, yaml_pkg != nil)
	testing.expect(t, yaml_group != nil)
	if yaml_pkg != nil {
		testing.expect_value(t, yaml_pkg.import_path, "onaz:encoding/yaml")
	}
	if yaml_group != nil {
		testing.expect_value(t, yaml_group.id, "encoding_compress")
	}
}

@(test)
test_cli_helpers :: proc(t: ^testing.T) {
	tokens := []string{"overview", "paradigm", "onaz:ui", "encoding/yaml", "llms.txt", "llms-full.txt"}
	for token in tokens {
		text, ok := render_detail_token(&EMBEDDED_CATALOG, token)
		testing.expectf(t, ok, "detail token not found: %s", token)
		testing.expect(t, len(text) > 0)
		if len(text) > 0 {
			delete(text)
		}
	}
	missing, found := render_detail_token(&EMBEDDED_CATALOG, "not_a_real_docs_key")
	testing.expect(t, !found)
	testing.expect_value(t, len(missing), 0)

	read_args, read_ok := parse_read_args([]string{"overview,paradigm", "--content-dir", "/tmp/docs"})
	testing.expect(t, read_ok)
	testing.expect_value(t, len(read_args.positionals), 1)
	if len(read_args.positionals) == 1 {
		testing.expect_value(t, read_args.positionals[0], "overview,paradigm")
	}
	testing.expect(t, read_args.has_content_dir)
	testing.expect_value(t, read_args.content_dir, "/tmp/docs")
	destroy_read_args(&read_args)

	eq_args, eq_ok := parse_read_args([]string{"--content-dir=docs/content", "search"})
	testing.expect(t, eq_ok)
	testing.expect(t, eq_args.has_content_dir)
	testing.expect_value(t, eq_args.content_dir, "docs/content")
	testing.expect_value(t, len(eq_args.positionals), 1)
	destroy_read_args(&eq_args)

	_, missing_ok := parse_read_args([]string{"--content-dir"})
	testing.expect(t, !missing_ok)

	testing.expect(t, skip_output(""))
	testing.expect(t, skip_output("none"))
	testing.expect(t, !skip_output("docs/website/static"))
}

@(test)
test_symbol_arg_parsing :: proc(t: ^testing.T) {
	parsed, ok := parse_symbol_args([]string{"ono.param", "--lib", "lib", "--content-dir=docs/content"}, false)
	testing.expect(t, ok)
	testing.expect_value(t, len(parsed.positionals), 1)
	if len(parsed.positionals) == 1 {
		testing.expect_value(t, parsed.positionals[0], "ono.param")
	}
	testing.expect_value(t, parsed.lib_root, "lib")
	testing.expect_value(t, parsed.content_dir, "docs/content")
	testing.expect(t, !parsed.missing)
	destroy_symbol_args(&parsed)

	missing_args, missing_ok := parse_symbol_args([]string{"ono", "--missing"}, true)
	testing.expect(t, missing_ok)
	testing.expect(t, missing_args.missing)
	destroy_symbol_args(&missing_args)

	_, bad_ok := parse_symbol_args([]string{"--lib"}, false)
	testing.expect(t, !bad_ok)
	_, bad_flag_ok := parse_symbol_args([]string{"ono.param", "--missing"}, false)
	testing.expect(t, !bad_flag_ok)
}

@(test)
test_ai_example_run_reports_leak :: proc(t: ^testing.T) {
	ai := docs_ir.Ai_Guide{
		example = "package main\n\nmain :: proc() {\n\tp := new(int)\n\t_ = p\n}\n",
		example_runs = true,
	}
	packages := [1]docs_ir.Package_Spec{
		{import_path = "onaz:ui", name = "ui", ai = ai},
	}
	groups := [1]docs_ir.Package_Group{
		{id = "ui", title = "UI", description = "Widgets", packages = packages[:]},
	}
	cat := docs_ir.Catalog{package_groups = groups[:]}
	report, passed := check_ai_examples(&cat, context.allocator)
	defer delete(report, context.allocator)
	testing.expect(t, !passed)
	testing.expect(t, strings.contains(report, "onaz:ui"))
	testing.expect(t, strings.contains(report, "leaked"))
}

@(test)
test_ai_example_check_reports_broken_example :: proc(t: ^testing.T) {
	ai := docs_ir.Ai_Guide{
		example = "package main\n\nmain :: proc() {\n\tundefined_ai_example_symbol()\n}\n",
	}
	packages := [1]docs_ir.Package_Spec{
		{import_path = "onaz:ui", name = "ui", ai = ai},
	}
	groups := [1]docs_ir.Package_Group{
		{id = "ui", title = "UI", description = "Widgets", packages = packages[:]},
	}
	cat := docs_ir.Catalog{package_groups = groups[:]}
	report, passed := check_ai_examples(&cat, context.allocator)
	defer delete(report, context.allocator)
	testing.expect(t, !passed)
	testing.expect(t, strings.contains(report, "onaz:ui"))
	testing.expect(t, strings.contains(report, "undefined_ai_example_symbol"))
}
