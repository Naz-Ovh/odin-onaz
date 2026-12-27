// Layouts, blocks, shared rendering and allocation tests.
package html_template

import "core:mem"
import "core:testing"
import "core:thread"

Test_Thread_Ctx :: struct {
	v:    ^View(Test_Table),
	data: ^Test_Table,
	want: string,
	ok:   bool,
}

@(private)
thread_render_worker :: proc(data: rawptr) {
	ctx := (^Test_Thread_Ctx)(data)
	buf: [dynamic]u8
	defer delete(buf)
	for _ in 0 ..< 20 {
		clear(&buf)
		if !render(ctx.v, ctx.data, &buf) {
			ctx.ok = false
			return
		}
		if string(buf[:]) != ctx.want {
			ctx.ok = false
			return
		}
	}
	ctx.ok = true
}

@(test)
test_layout_default_and_page_override :: proc(t: ^testing.T) {
	s: Set
	set_init(&s)
	defer set_destroy(&s)
	add_template(t, &s, "base", `<html><title>{{#block title}}Default{{/block}}</title><body>{{#block body}}Base{{/block}}</body></html>`)
	add_template(t, &s, "page", `{{#extends base}}{{#block title}}{{ x }}{{/block}}{{#block body}}<p>{{ y }}</p>{{/block}}`)
	data := Test_Simple{x = "T", y = "B"}
	expect_render(t, &s, "base", &data, `<html><title>Default</title><body>Base</body></html>`)
	expect_render(t, &s, "page", &data, `<html><title>T</title><body><p>B</p></body></html>`)
}

@(test)
test_chained_layouts :: proc(t: ^testing.T) {
	s: Set
	set_init(&s)
	defer set_destroy(&s)
	add_template(t, &s, "base", `B[{{#block title}}bt{{/block}}|{{#block body}}bb{{/block}}]`)
	add_template(t, &s, "mid", `{{#extends base}}{{#block body}}M{{/block}}`)
	add_template(t, &s, "page", `{{#extends mid}}{{#block title}}P{{/block}}`)
	data := Test_Simple{}
	expect_render(t, &s, "mid", &data, `B[bt|M]`)
	expect_render(t, &s, "page", &data, `B[P|M]`)
}

@(test)
test_block_without_layout :: proc(t: ^testing.T) {
	s: Set
	set_init(&s)
	defer set_destroy(&s)
	add_template(t, &s, "page", `a{{#block part}}{{ x }}{{/block}}b`)
	data := Test_Simple{x = "v"}
	expect_render(t, &s, "page", &data, "avb")
}

@(test)
test_if_inside_tag_is_ok :: proc(t: ^testing.T) {
	s: Set
	set_init(&s)
	defer set_destroy(&s)
	add_template(t, &s, "page", `<input {{#if truth}} checked{{/if}}>`)
	yes := Test_Flag{truth = true}
	no := Test_Flag{truth = false}
	expect_render(t, &s, "page", &yes, `<input  checked>`)
	expect_render(t, &s, "page", &no, `<input >`)
}

@(test)
test_textarea_and_title_are_text :: proc(t: ^testing.T) {
	s: Set
	set_init(&s)
	defer set_destroy(&s)
	add_template(t, &s, "page", `<textarea>{{ x }}<b>{{ y }}</b></textarea><title>{{ x }}<i>{{ y }}</i></title>`)
	data := Test_Simple{x = "</textarea><script>", y = "a&b"}
	want := `<textarea>&lt;/textarea&gt;&lt;script&gt;<b>a&amp;b</b></textarea><title>&lt;/textarea&gt;&lt;script&gt;<i>a&amp;b</i></title>`
	expect_render(t, &s, "page", &data, want)
}

@(test)
test_two_threads_render_one_view :: proc(t: ^testing.T) {
	s: Set
	set_init(&s)
	defer set_destroy(&s)
	add_template(t, &s, "table", `<table>{{#each rows as row, i}}<tr><td>{{i}}</td><td>{{row.name}}</td><td>{{row.count}}</td><td>{{row.price}}</td><td>{{row.note}}</td></tr>{{/each}}</table>`)
	rows: [4]Test_Row
	rows[0] = Test_Row{name = "a", count = 1, price = 1.5, note = "<x>"}
	rows[1] = Test_Row{name = "b", count = 2, price = 2.5, note = "&y"}
	rows[2] = Test_Row{name = "c", count = 3, price = 3.5, note = "z"}
	rows[3] = Test_Row{name = "d", count = 4, price = 4.5, note = "w"}
	data := Test_Table{title = "t", rows = rows[:]}
	v, err, ok := view_make(&s, "table", Test_Table)
	if !ok {
		testing.expectf(t, false, "view_make: %v %s", err.kind, err.detail)
		return
	}
	defer view_destroy(&v)
	want := `<table><tr><td>0</td><td>a</td><td>1</td><td>1.5</td><td>&lt;x&gt;</td></tr><tr><td>1</td><td>b</td><td>2</td><td>2.5</td><td>&amp;y</td></tr><tr><td>2</td><td>c</td><td>3</td><td>3.5</td><td>z</td></tr><tr><td>3</td><td>d</td><td>4</td><td>4.5</td><td>w</td></tr></table>`
	ctx_a := Test_Thread_Ctx{v = &v, data = &data, want = want}
	ctx_b := Test_Thread_Ctx{v = &v, data = &data, want = want}
	ta := thread.create_and_start_with_data(rawptr(&ctx_a), thread_render_worker)
	tb := thread.create_and_start_with_data(rawptr(&ctx_b), thread_render_worker)
	testing.expect(t, ta != nil && tb != nil)
	if ta != nil {
		thread.join(ta)
		thread.destroy(ta)
	}
	if tb != nil {
		thread.join(tb)
		thread.destroy(tb)
	}
	testing.expect(t, ctx_a.ok, "thread a failed")
	testing.expect(t, ctx_b.ok, "thread b failed")
}

@(test)
test_warm_render_allocates_nothing :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	s: Set
	set_init(&s, alloc)
	defer set_destroy(&s)
	add_template(t, &s, "table", `<table>{{#each rows as row, i}}<tr><td>{{i}}</td><td>{{row.name}}</td><td>{{row.count}}</td><td>{{row.price}}</td><td>{{row.note}}</td></tr>{{/each}}</table>`)
	rows: [3]Test_Row
	rows[0] = Test_Row{name = "a", count = 1, price = 1.5, note = "n"}
	rows[1] = Test_Row{name = "b", count = 2, price = 2.5, note = "m"}
	rows[2] = Test_Row{name = "c", count = 3, price = 3.5, note = "k"}
	data := Test_Table{title = "t", rows = rows[:]}
	v, err, ok := view_make(&s, "table", Test_Table)
	if !ok {
		testing.expectf(t, false, "view_make: %v %s", err.kind, err.detail)
		return
	}
	defer view_destroy(&v)
	buf: [dynamic]u8
	buf.allocator = alloc
	defer delete(buf)
	if !render(&v, &data, &buf) {
		testing.expect(t, false, "first render failed")
		return
	}
	first_len := len(buf)
	clear(&buf)
	allocs_before := track.total_allocation_count
	if !render(&v, &data, &buf) {
		testing.expect(t, false, "second render failed")
		return
	}
	testing.expect_value(t, len(buf), first_len)
	testing.expect_value(t, track.total_allocation_count, allocs_before)
	testing.expect_value(t, len(track.bad_free_array), 0)
	_ = err
}
