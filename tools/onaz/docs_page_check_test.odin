// Tests for page block checking: fragments, setups, context, and skipped blocks.
package main

import "core:strings"
import "core:testing"
import vmem "core:mem/virtual"
import docs_ir "../docs_ir"

// page_test_catalog wraps one page in a minimal catalog for check_ai_examples.
@(private)
page_test_catalog :: proc(page: docs_ir.Page, sections: ^[1]docs_ir.Section, pages: ^[1]docs_ir.Page) -> docs_ir.Catalog {
	pages^ = [1]docs_ir.Page{page}
	sections^ = [1]docs_ir.Section{{id = "guide", title = "Guide", pages = pages[:]}}
	return docs_ir.Catalog{sections = sections[:]}
}

@(test)
test_page_fragment_with_page_setup :: proc(t: ^testing.T) {
	blocks := [1]docs_ir.Block{
		docs_ir.Code_Block{
			lang = "odin",
			title = "Use the helper",
			code = "make_it :: proc() -> int {\n\treturn helper_value()\n}\n",
		},
	}
	page := docs_ir.Page{
		key   = "setuppage",
		title = "Setup Page",
		brief = "Brief.",
		setup = "helper_value :: proc() -> int {\n\treturn 7\n}\n",
		blocks = blocks[:],
	}
	sections: [1]docs_ir.Section
	pages: [1]docs_ir.Page
	cat := page_test_catalog(page, &sections, &pages)
	report, passed := check_ai_examples(&cat, context.allocator)
	defer delete(report, context.allocator)
	testing.expectf(t, passed, "report: %s", report)
	testing.expect(t, strings.contains(report, "1 fragments"))
}

@(test)
test_page_context_from_first_program :: proc(t: ^testing.T) {
	blocks := [2]docs_ir.Block{
		docs_ir.Code_Block{
			lang = "odin",
			title = "Program",
			code = "package main\n\nhelper_value :: proc() -> int {\n\treturn 7\n}\n\nmain :: proc() {\n\t_ = helper_value()\n}\n",
		},
		docs_ir.Code_Block{
			lang = "odin",
			title = "Later fragment",
			code = "later :: proc() -> int {\n\treturn helper_value()\n}\n",
		},
	}
	page := docs_ir.Page{key = "ctxpage", title = "Context Page", brief = "Brief.", blocks = blocks[:]}
	sections: [1]docs_ir.Section
	pages: [1]docs_ir.Page
	cat := page_test_catalog(page, &sections, &pages)
	report, passed := check_ai_examples(&cat, context.allocator)
	defer delete(report, context.allocator)
	testing.expectf(t, passed, "report: %s", report)
}

@(test)
test_page_statements_with_header_setup :: proc(t: ^testing.T) {
	blocks := [1]docs_ir.Block{
		docs_ir.Code_Block{
			lang = "odin",
			title = "Statements",
			code = "v := fallible() or_return\n_ = v\n",
		},
	}
	page := docs_ir.Page{
		key   = "stmtpage",
		title = "Statements Page",
		brief = "Brief.",
		setup = "E :: enum {\n\tNone,\n\tBad,\n}\n\nfallible :: proc() -> (int, E) {\n\treturn 1, .None\n}\n\ndocs_fragment :: proc() -> E {\n",
		blocks = blocks[:],
	}
	sections: [1]docs_ir.Section
	pages: [1]docs_ir.Page
	cat := page_test_catalog(page, &sections, &pages)
	report, passed := check_ai_examples(&cat, context.allocator)
	defer delete(report, context.allocator)
	testing.expectf(t, passed, "report: %s", report)
}

@(test)
test_page_check_false_and_dont_are_skipped :: proc(t: ^testing.T) {
	items := [1]docs_ir.Do_Dont_Item{
		{
			title     = "Right way",
			lang      = "odin",
			do_code   = "x := 1\n_ = x\n",
			dont_code = "package main\n\nmain :: proc() {\n\tundefined_dont_symbol()\n}\n",
		},
	}
	blocks := [2]docs_ir.Block{
		docs_ir.Code_Block{
			lang         = "odin",
			title        = "Skipped",
			code         = "undefined_skipped_symbol()\n",
			check        = false,
			check_reason = "needs a live socket",
		},
		docs_ir.Do_Dont_Block{items = items[:]},
	}
	page := docs_ir.Page{key = "skippage", title = "Skip Page", brief = "Brief.", blocks = blocks[:]}
	sections: [1]docs_ir.Section
	pages: [1]docs_ir.Page
	cat := page_test_catalog(page, &sections, &pages)
	report, passed := check_ai_examples(&cat, context.allocator)
	defer delete(report, context.allocator)
	testing.expectf(t, passed, "report: %s", report)
	testing.expect(t, strings.contains(report, "1 skipped"))
	testing.expect(t, !strings.contains(report, "undefined_skipped_symbol"))
	testing.expect(t, !strings.contains(report, "undefined_dont_symbol"))
}

@(test)
test_page_broken_fragment_reports_page_and_title :: proc(t: ^testing.T) {
	blocks := [1]docs_ir.Block{
		docs_ir.Code_Block{
			lang  = "odin",
			title = "Broken fragment",
			code  = "broken :: proc() {\n\tmissing_fragment_symbol()\n}\n",
		},
	}
	page := docs_ir.Page{key = "brokenpage", title = "Broken Page", brief = "Brief.", blocks = blocks[:]}
	sections: [1]docs_ir.Section
	pages: [1]docs_ir.Page
	cat := page_test_catalog(page, &sections, &pages)
	report, passed := check_ai_examples(&cat, context.allocator)
	defer delete(report, context.allocator)
	testing.expect(t, !passed)
	testing.expect(t, strings.contains(report, "brokenpage [Broken fragment]"))
	testing.expect(t, strings.contains(report, "missing_fragment_symbol"))
}

@(test)
test_batch_syntax_error_does_not_hide_other_failures :: proc(t: ^testing.T) {
	blocks := [3]docs_ir.Block{
		docs_ir.Code_Block{
			lang  = "odin",
			title = "Syntax",
			code  = "package main\n\nmain :: proc() {\n\tx :=\n}\n",
		},
		docs_ir.Code_Block{
			lang  = "odin",
			title = "Semantic",
			code  = "package main\n\nmain :: proc() {\n\tmissing_semantic_symbol()\n}\n",
		},
		docs_ir.Code_Block{
			lang  = "odin",
			title = "Good",
			code  = "package main\n\nmain :: proc() {\n}\n",
		},
	}
	page := docs_ir.Page{key = "batchpage", title = "Batch Page", brief = "Brief.", blocks = blocks[:]}
	sections: [1]docs_ir.Section
	pages: [1]docs_ir.Page
	cat := page_test_catalog(page, &sections, &pages)
	report, passed := check_ai_examples(&cat, context.allocator)
	defer delete(report, context.allocator)
	testing.expect(t, !passed)
	testing.expect(t, strings.contains(report, "batchpage [Syntax]"))
	testing.expect(t, strings.contains(report, "batchpage [Semantic]"))
	testing.expect(t, strings.contains(report, "missing_semantic_symbol"))
	testing.expect(t, strings.contains(report, "2 of 3 examples failed"))
}

@(test)
test_block_source_mixed_segmentation :: proc(t: ^testing.T) {
	arena: vmem.Arena
	testing.expect(t, vmem.arena_init_growing(&arena) == nil)
	defer vmem.arena_destroy(&arena)
	alloc := vmem.arena_allocator(&arena)
	source := "import \"core:fmt\"\n\nThing :: struct {\n\tn: int,\n}\n\nmake_thing :: proc() -> Thing {\n\treturn Thing{n = 1}\n}\n\nx := make_thing()\n_ = x\n"
	parsed := parse_block_source(source, alloc)
	testing.expect_value(t, len(parsed.imports), 1)
	kinds := 0
	decls := 0
	for seg in parsed.segments {
		if seg.kind == .Decl {
			decls += 1
		} else {
			kinds += 1
		}
	}
	testing.expect_value(t, decls, 2)
	testing.expect_value(t, kinds, 1)
	setup := parse_setup("T :: struct {}\n\ndocs_fragment :: proc(c: int) -> bool {\n", alloc)
	testing.expect_value(t, setup.header_name, "docs_fragment")
	testing.expect(t, len(setup.header) > 0)
}
