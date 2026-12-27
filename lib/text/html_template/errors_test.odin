// Startup errors: syntax, names, types, places, cycles and depth limits.
package html_template

import "core:strconv"
import "core:testing"

@(test)
test_error_locations_multiline :: proc(t: ^testing.T) {
	s: Set
	set_init(&s)
	defer set_destroy(&s)
	add_template(t, &s, "unk", "<div>\n<p>{{ missing }}</p>\n</div>")
	expect_view_error(t, &s, "unk", Test_User, .Unknown_Field, 2, 4, "unk")
	add_template(t, &s, "unsafe_attr", "<a\n  style=\"{{ x }}\">")
	expect_view_error(t, &s, "unsafe_attr", Test_Simple, .Unsafe_Place, 2, 10, "unsafe_attr")
	add_template(t, &s, "bad_else", "x\n{{#if truth}}ok{{else}}<b{{/if}}")
	expect_view_error(t, &s, "bad_else", Test_Flag, .Place_Mismatch, 2, 16, "bad_else")
}

@(test)
test_syntax_errors :: proc(t: ^testing.T) {
	s: Set
	set_init(&s)
	defer set_destroy(&s)
	expect_set_error(t, &s, "a", "abc {{ x", .Syntax, 1, 5)
	expect_set_error(t, &s, "b", "{{#if truth}}x", .Syntax, 1, 1)
	expect_set_error(t, &s, "c", "{{#each items as x}}a{{/if}}", .Syntax, 1, 1)
	expect_set_error(t, &s, "d", "{{#wat}}", .Syntax, 1, 1)
	expect_set_error(t, &s, "e", "{{ a..b }}", .Syntax, 1, 1)
	expect_set_error(t, &s, "f", "{{#each items}}{{/each}}", .Syntax, 1, 1)
	expect_set_error(t, &s, "g", "x{{#extends base}}", .Invalid_Extends, 1, 2)
	expect_set_error(t, &s, "h", "{{#extends a}}{{#extends b}}", .Invalid_Extends, 1, 15)
	expect_set_error(t, &s, "i", "{{#raw}}no end", .Syntax, 1, 1)
}

@(test)
test_layout_errors :: proc(t: ^testing.T) {
	s: Set
	set_init(&s)
	defer set_destroy(&s)
	add_template(t, &s, "base", `{{#block x}}D{{/block}}`)
	add_template(t, &s, "page_content", `{{#extends base}}hello{{#block x}}ok{{/block}}`)
	expect_view_error(t, &s, "page_content", Test_Simple, .Invalid_Extends, 1, 18, "page_content")
	add_template(t, &s, "page_block", `{{#extends base}}{{#block y}}Y{{/block}}`)
	expect_view_error(t, &s, "page_block", Test_Simple, .Unknown_Block, 1, 18, "page_block")
	add_template(t, &s, "page_layout", `{{#extends nope}}`)
	expect_view_error(t, &s, "page_layout", Test_Simple, .Unknown_Layout, 1, 1, "page_layout")
	add_template(t, &s, "self_include", `{{> self_include}}`)
	expect_view_error(t, &s, "self_include", Test_Simple, .Include_Cycle, 1, 1, "self_include")
	add_template(t, &s, "cyc_a", `{{> cyc_b}}`)
	add_template(t, &s, "cyc_b", `{{> cyc_a}}`)
	expect_view_error(t, &s, "cyc_a", Test_Simple, .Include_Cycle, 1, 1, "cyc_b")
	add_template(t, &s, "lay_a", `{{#extends lay_b}}`)
	add_template(t, &s, "lay_b", `{{#extends lay_a}}`)
	expect_view_error(t, &s, "lay_a", Test_Simple, .Layout_Cycle, 1, 1, "lay_b")
}

@(test)
test_name_and_type_errors :: proc(t: ^testing.T) {
	s: Set
	set_init(&s)
	defer set_destroy(&s)
	add_template(t, &s, "u1", `{{ missing }}`)
	expect_view_error(t, &s, "u1", Test_User, .Unknown_Field, 1, 1, "u1")
	add_template(t, &s, "u2", `{{ addr.missing }}`)
	expect_view_error(t, &s, "u2", Test_User, .Unknown_Field, 1, 1, "u2")
	add_template(t, &s, "w1", `{{ name.x }}`)
	expect_view_error(t, &s, "w1", Test_User, .Wrong_Type, 1, 1, "w1")
	add_template(t, &s, "w2", `{{ addr }}`)
	expect_view_error(t, &s, "w2", Test_User, .Wrong_Type, 1, 1, "w2")
	add_template(t, &s, "w3", `{{ items }}`)
	expect_view_error(t, &s, "w3", Test_User, .Wrong_Type, 1, 1, "w3")
	add_template(t, &s, "w4", `{{#if addr}}x{{/if}}`)
	expect_view_error(t, &s, "w4", Test_User, .Wrong_Type, 1, 1, "w4")
	add_template(t, &s, "w5", `{{#each name as c}}{{c}}{{/each}}`)
	expect_view_error(t, &s, "w5", Test_User, .Wrong_Type, 1, 1, "w5")
	add_template(t, &s, "unk_inc", `{{> nope}}`)
	expect_view_error(t, &s, "unk_inc", Test_User, .Unknown_Template, 1, 1, "unk_inc")
	expect_view_error(t, &s, "absent", Test_User, .Unknown_Template, 0, 0, "absent")
	err, ok := set_add(&s, "w1", `x`)
	testing.expect(t, !ok)
	testing.expect_value(t, err.kind, .Duplicate_Name)
	testing.expect_value(t, err.template, "w1")
}

@(test)
test_depth_limits :: proc(t: ^testing.T) {
	s: Set
	set_init(&s)
	defer set_destroy(&s)
	buf: [2048]u8
	n := 0
	for _ in 0 ..< MAX_NESTING + 2 {
		piece := "{{#if truth}}"
		copy(buf[n:], piece)
		n += len(piece)
	}
	err, ok := set_add(&s, "deep", string(buf[:n]))
	testing.expect(t, !ok)
	testing.expect_value(t, err.kind, .Depth_Limit)
	testing.expect_value(t, err.line, 1)
	testing.expect_value(t, err.column, 1 + MAX_NESTING * len("{{#if truth}}"))

	for i in 0 ..< MAX_NESTING + 2 {
		digits: [8]u8
		ds, _ := strconv.write_int(digits[:], i64(i), 10)
		name_buf: [16]u8
		name_buf[0] = 't'
		copy(name_buf[1:], ds)
		name := string(name_buf[:1 + len(ds)])
		if i == MAX_NESTING + 1 {
			add_template(t, &s, name, "end")
			continue
		}
		next_digits: [8]u8
		nds, _ := strconv.write_int(next_digits[:], i64(i + 1), 10)
		next_name_buf: [16]u8
		next_name_buf[0] = 't'
		copy(next_name_buf[1:], nds)
		next_name := string(next_name_buf[:1 + len(nds)])
		src_buf: [32]u8
		copy(src_buf[:], "{{> ")
		copy(src_buf[4:], next_name)
		copy(src_buf[4 + len(next_name):], "}}")
		src := string(src_buf[:6 + len(next_name)])
		add_template(t, &s, name, src)
	}
	last_digits: [8]u8
	lds, _ := strconv.write_int(last_digits[:], 0, 10)
	last_buf: [16]u8
	last_buf[0] = 't'
	copy(last_buf[1:], lds)
	last := string(last_buf[:1 + len(lds)])
	v, verr, vok := view_make(&s, last, Test_Simple)
	if vok {
		view_destroy(&v)
	}
	testing.expect(t, !vok)
	testing.expect_value(t, verr.kind, .Depth_Limit)
}

@(test)
test_root_template_non_struct :: proc(t: ^testing.T) {
	s: Set
	set_init(&s)
	defer set_destroy(&s)
	add_template(t, &s, "t", `hello`)
	v, err, ok := view_make(&s, "t", int)
	if ok {
		view_destroy(&v)
	}
	testing.expect(t, !ok)
	testing.expect_value(t, err.kind, .Wrong_Type)
	testing.expect_value(t, err.template, "t")
}
