// AI guide validation, rendering and export tests.
package docs_ir

import json "core:encoding/json"
import "core:strings"
import "core:testing"

@(private)
TEST_AI_MISSING_YAML :: `
import: "onaz:ui"
name: "ui"
path: "lib/ui"
brief: "Core UI widgets."
status: "stable"
platforms: [linux]
wasm_safe: false
api:
  - name: "button"
    sig: "button :: proc()"
    brief: "Draws a button."
`

@(private)
TEST_AI_MISSING_FIELD_YAML :: `
import: "onaz:ui"
name: "ui"
path: "lib/ui"
brief: "Core UI widgets."
status: "stable"
platforms: [linux]
wasm_safe: false
api:
  - name: "button"
    sig: "button :: proc()"
    brief: "Draws a button."
ai:
  purpose: "Example purpose."
  use_when: "When testing."
  not_when: "Never."
  memory: "Caller owns storage."
  example_runs: false
  example: |
    package main

    main :: proc() {}
  mistakes:
    - "Wrong -> right."
    - "Other wrong -> other right."
`

@(private)
TEST_AI_MISSING_RUNS_YAML :: `
import: "onaz:ui"
name: "ui"
path: "lib/ui"
brief: "Core UI widgets."
status: "stable"
platforms: [linux]
wasm_safe: false
api:
  - name: "button"
    sig: "button :: proc()"
    brief: "Draws a button."
ai:
  purpose: "Example purpose."
  use_when: "When testing."
  not_when: "Never."
  memory: "Caller owns storage."
  errors: "Errors are values."
  example: |
    package main

    main :: proc() {}
  mistakes:
    - "Wrong -> right."
    - "Other wrong -> other right."
`

@(private)
TEST_AI_UNKNOWN_API_YAML :: `
import: "onaz:ui"
name: "ui"
path: "lib/ui"
brief: "Core UI widgets."
status: "stable"
platforms: [linux]
wasm_safe: false
api:
  - name: "button"
    sig: "button :: proc()"
    brief: "Draws a button."
  - name: "definitely_missing_proc"
    sig: "definitely_missing_proc :: proc()"
    brief: "Missing from source."
ai:
  purpose: "Example purpose."
  use_when: "When testing."
  not_when: "Never."
  memory: "Caller owns storage."
  errors: "Errors are values."
  example_runs: false
  example: |
    package main

    main :: proc() {}
  mistakes:
    - "Wrong -> right."
    - "Other wrong -> other right."
`

@(private)
load_ai_fixture :: proc(t: ^testing.T, package_yaml: string) -> (Loaded_Catalog, bool) {
	root, ok := make_full_fixture(t)
	if !ok {
		return {}, false
	}
	defer cleanup_temp_root(root)
	if !write_file_under(root, "packages/ui.yaml", package_yaml) {
		testing.expect(t, false, "could not overwrite package file")
		return {}, false
	}
	lc, loaded := load_fixture_catalog(t, root)
	return lc, loaded
}

@(test)
test_ai_missing_is_error :: proc(t: ^testing.T) {
	lc, loaded := load_ai_fixture(t, TEST_AI_MISSING_YAML)
	if !loaded {
		return
	}
	defer loaded_catalog_destroy(&lc)
	expect_invalid_catalog(t, &lc.catalog, "ai is required")
}

@(test)
test_ai_missing_field_is_error :: proc(t: ^testing.T) {
	lc, loaded := load_ai_fixture(t, TEST_AI_MISSING_FIELD_YAML)
	if !loaded {
		return
	}
	defer loaded_catalog_destroy(&lc)
	expect_invalid_catalog(t, &lc.catalog, "ai.errors is required")
}

@(test)
test_ai_missing_example_runs_is_error :: proc(t: ^testing.T) {
	lc, loaded := load_ai_fixture(t, TEST_AI_MISSING_RUNS_YAML)
	if !loaded {
		return
	}
	defer loaded_catalog_destroy(&lc)
	expect_invalid_catalog(t, &lc.catalog, "ai.example_runs is required")
}

@(test)
test_unknown_api_name_is_error :: proc(t: ^testing.T) {
	lc, loaded := load_ai_fixture(t, TEST_AI_UNKNOWN_API_YAML)
	if !loaded {
		return
	}
	defer loaded_catalog_destroy(&lc)
	expect_invalid_catalog(t, &lc.catalog, "api \"definitely_missing_proc\" not found in source")
}

@(test)
test_ai_guide_loads_and_renders :: proc(t: ^testing.T) {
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
	pkg, group, found := find_package(cat, "onaz:ui")
	testing.expect(t, found)
	if !found {
		return
	}
	ai, has_ai := pkg.ai.?
	testing.expect(t, has_ai)
	testing.expect_value(t, ai.purpose, "Example UI package.")
	testing.expect_value(t, len(ai.mistakes), 2)
	expect_valid_catalog(t, cat)

	detail := render_package_detail(cat, pkg, group, context.allocator)
	defer delete(detail, context.allocator)
	testing.expect(t, strings.contains(detail, "## AI Guide"))
	testing.expect(t, strings.contains(detail, "Purpose: Example UI package."))
	testing.expect(t, strings.contains(detail, "- Applying effects before commit -> stage them and apply after frame_end."))

	llms := render_llms_txt(cat, context.allocator)
	defer delete(llms, context.allocator)
	testing.expect(t, strings.contains(llms, "- **ui** (`onaz:ui`): Example UI package. - YAML: `docs/content/packages/ui.yaml`"))

	full := render_llms_full_txt(cat, context.allocator)
	defer delete(full, context.allocator)
	testing.expect(t, strings.contains(full, "## AI Guide"))
	testing.expect(t, strings.contains(full, "Memory: Caller owns the storage passed to context_init."))

	json_text := render_site_json(cat, context.allocator)
	defer delete(json_text, context.allocator)
	root_value, jerr := json.parse_string(json_text, .JSON, true, context.allocator)
	if jerr != nil {
		testing.expectf(t, false, "site JSON did not parse: %v", jerr)
		return
	}
	defer json.destroy_value(root_value, context.allocator)
	root_obj := jobj(root_value)
	groups := jarr(root_obj["package_groups"])
	pkg_obj := jobj(jarr(jobj(groups[0])["packages"])[0])
	ai_obj := jobj(pkg_obj["ai"])
	testing.expect_value(t, jstr(ai_obj["purpose"]), "Example UI package.")
	testing.expect_value(t, len(jarr(ai_obj["mistakes"])), 2)
	runs_value, runs_ok := ai_obj["example_runs"].(json.Boolean)
	testing.expect(t, runs_ok && !bool(runs_value))

	gen_text := render_odin_embedded(cat, "demopkg", "TEST_CATALOG", context.allocator)
	defer delete(gen_text, context.allocator)
	testing.expect(t, strings.contains(gen_text, "ai = docs_ir.Ai_Guide{purpose = \"Example UI package.\""))
}

@(test)
test_llms_lists_agents_then_packages_with_purpose_and_yaml_path :: proc(t: ^testing.T) {
	agents_blocks := [1]Block{Paragraph_Block{text = "Start here."}}
	other_blocks := [1]Block{Paragraph_Block{text = "Overview."}}
	pages := [2]Page{
		{key = "overview", slug = "index", title = "Overview", brief = "Overview brief.", blocks = other_blocks[:]},
		{key = "agents", slug = "agents", title = "Agents Start", brief = "Agents brief.", blocks = agents_blocks[:]},
	}
	sections := [1]Section{{id = "start", title = "Start", pages = pages[:]}}
	platforms := [1]string{"linux"}
	packages := [2]Package_Spec{
		{
			import_path = "onaz:ui",
			name = "ui",
			path = "lib/ui",
			brief = "UI brief.",
			platforms = platforms[:],
			ai = Ai_Guide{
				purpose = "AI purpose for ui.",
				use_when = "When testing.",
				not_when = "Never.",
				memory = "Caller owns storage.",
				errors = "Errors are values.",
				example_runs = false,
				example = "package main\nmain :: proc() {}\n",
				mistakes = []string{"Wrong -> right.", "Other wrong -> other right."},
			},
		},
		{
			import_path = "onaz:gfx/canvas",
			name = "canvas",
			path = "lib/gfx/canvas",
			brief = "Canvas brief.",
			platforms = platforms[:],
		},
	}
	groups := [1]Package_Group{{id = "ui", title = "UI", packages = packages[:]}}
	site := Site_Config{name = "Onaz", base_url = "https://example.test", docs_base_path = "/docs"}
	cat := Catalog{site = site, sections = sections[:], package_groups = groups[:]}

	llms := render_llms_txt(&cat, context.allocator)
	defer delete(llms, context.allocator)
	agents_link := strings.index(llms, "[Agents Start](https://example.test/docs/agents)")
	overview_link := strings.index(llms, "[Overview](https://example.test/docs/index)")
	package_ui := strings.index(llms, "**ui**")
	testing.expect(t, agents_link >= 0 && overview_link >= 0 && package_ui >= 0)
	testing.expect(t, agents_link < overview_link && agents_link < package_ui)
	testing.expect(t, strings.contains(llms, "- **ui** (`onaz:ui`): AI purpose for ui. - YAML: `docs/content/packages/ui.yaml`"))
	testing.expect(t, strings.contains(llms, "- **canvas** (`onaz:gfx/canvas`): Canvas brief. - YAML: `docs/content/packages/gfx/canvas.yaml`"))

	full := render_llms_full_txt(&cat, context.allocator)
	defer delete(full, context.allocator)
	testing.expect(t, strings.contains(full, "## AI Guide"))
	testing.expect(t, strings.contains(full, "Purpose: AI purpose for ui."))
	testing.expect(t, strings.contains(full, "Memory: Caller owns storage."))
}
