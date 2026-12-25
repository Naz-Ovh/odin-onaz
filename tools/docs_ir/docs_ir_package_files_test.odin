// Package file layout validation tests for the split catalog.
package docs_ir

import "core:testing"

@(private)
TEST_MISMATCHED_UI_PACKAGE_YAML :: `
import: "onaz:ui"
name: "ui"
path: "lib/other/ui"
brief: "Core UI widgets."
status: "stable"
platforms: [linux]
wasm_safe: false
`

@(private)
TEST_DUPLICATE_UI_GROUP_YAML :: `
id: ui
title: "UI"
description: "Desktop widgets."
packages:
  - "onaz:ui"
  - "onaz:ui"
  - "onaz:gfx/canvas"
`

@(private)
TEST_UNLISTED_PACKAGE_YAML :: `
import: "onaz:extra/thing"
name: "thing"
path: "lib/extra/thing"
brief: "Unlisted package."
status: "stable"
platforms: [linux]
wasm_safe: false
`

@(private)
load_fixture_catalog :: proc(t: ^testing.T, root: string) -> (Loaded_Catalog, bool) {
	lc, err := load_catalog(root, context.allocator)
	if len(err.message) > 0 {
		testing.expectf(t, false, "load failed: %s: %s", err.file, err.message)
		load_error_destroy(&err, context.allocator)
		return {}, false
	}
	return lc, true
}

@(test)
test_package_path_import_mismatch_is_error :: proc(t: ^testing.T) {
	root, ok := make_full_fixture(t)
	if !ok {
		return
	}
	defer cleanup_temp_root(root)
	testing.expect(t, write_file_under(root, "packages/ui.yaml", TEST_MISMATCHED_UI_PACKAGE_YAML))
	lc, loaded := load_fixture_catalog(t, root)
	if !loaded {
		return
	}
	defer loaded_catalog_destroy(&lc)
	expect_invalid_catalog(t, &lc.catalog, "does not match import")
}

@(test)
test_duplicate_package_listing_is_error :: proc(t: ^testing.T) {
	root, ok := make_full_fixture(t)
	if !ok {
		return
	}
	defer cleanup_temp_root(root)
	testing.expect(t, write_file_under(root, "packages/groups/ui.yaml", TEST_DUPLICATE_UI_GROUP_YAML))
	lc, loaded := load_fixture_catalog(t, root)
	if !loaded {
		return
	}
	defer loaded_catalog_destroy(&lc)
	expect_invalid_catalog(t, &lc.catalog, "duplicate package import")
}

@(test)
test_unlisted_package_file_is_error :: proc(t: ^testing.T) {
	root, ok := make_full_fixture(t)
	if !ok {
		return
	}
	defer cleanup_temp_root(root)
	testing.expect(t, write_file_under(root, "packages/extra/thing.yaml", TEST_UNLISTED_PACKAGE_YAML))
	lc, loaded := load_fixture_catalog(t, root)
	if !loaded {
		return
	}
	defer loaded_catalog_destroy(&lc)
	testing.expect_value(t, len(lc.catalog.unlisted_package_files), 1)
	expect_invalid_catalog(t, &lc.catalog, "not listed by any package group")
}
