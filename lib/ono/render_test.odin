package ono

import "core:testing"
import vmem "core:mem/virtual"
import tmpl "onaz:text/html_template"

Render_Row :: struct {
	name: string,
	qty:  int,
}

Render_Page :: struct {
	title: string,
	rows:  []Render_Row,
}

Render_State :: struct {
	view: ^tmpl.View(Render_Page),
}

@(private)
render_make_view :: proc(set: ^tmpl.Set) -> tmpl.View(Render_Page) {
	_, _ = tmpl.set_add(set, "layout", `<!doctype html>
<html>
<head><title>{{#block title}}Site{{/block}}</title></head>
<body>{{#block body}}{{/block}}</body>
</html>`)
	_, _ = tmpl.set_add(set, "list", `{{#extends layout}}
{{#block title}}{{ title }}{{/block}}
{{#block body}}
<ul>
{{#each rows as row}}
<li>{{ row.name }} x {{ row.qty }}</li>
{{else}}
<li>none</li>
{{/each}}
</ul>
{{/block}}`)
	view, _, ok := tmpl.view_make(set, "list", Render_Page)
	if !ok {
		return {}
	}
	return view
}

@(private)
render_test_rows := [1]Render_Row{{name = "apple & pear", qty = 3}}

@(private)
render_test_page :: proc() -> Render_Page {
	return Render_Page{
		title = "List <one>",
		rows = render_test_rows[:],
	}
}

@(private)
render_page_handler :: proc(c: ^Ctx(Render_State)) -> Res {
	page := render_test_page()
	return render(c, c.app.view, &page)
}

@(private)
render_created_handler :: proc(c: ^Ctx(Render_State)) -> Res {
	page := render_test_page()
	return render(c, c.app.view, &page, 201)
}

@(private)
render_fail_handler :: proc(c: ^Ctx(Render_State)) -> Res {
	page := render_test_page()
	bad: ^tmpl.View(Render_Page) = nil
	return render(c, bad, &page)
}

@(test)
test_render_end_to_end :: proc(t: ^testing.T) {
	set: tmpl.Set
	tmpl.set_init(&set)
	defer tmpl.set_destroy(&set)
	view := render_make_view(&set)
	if view.estimate == 0 {
		testing.expect(t, false, "view did not compile")
		return
	}
	defer tmpl.view_destroy(&view)

	app := app_init(Render_State, Render_State{view = &view})
	defer app_destroy(&app)
	get(&app, "/list", render_page_handler)
	get(&app, "/created", render_created_handler)
	get(&app, "/fail", render_fail_handler)
	rs, serr := start(&app, "127.0.0.1", 0)
	if serr != .None {
		testing.expectf(t, false, "start failed: %v", serr)
		return
	}
	defer stop(&rs)

	res := raw_request(rs.port, "GET /list HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	testing.expectf(t, res.ok && res.status == 200, "list status %d", res.status)
	body := string(res.body[:res.body_len])
	testing.expect(t, contains_sub(body, "<title>List &lt;one&gt;</title>"), body)
	testing.expect(t, contains_sub(body, "<li>apple &amp; pear x 3</li>"), body)
	ct, has_ct := resp_header(&res, "Content-Type")
	testing.expect(t, has_ct && ct == "text/html; charset=utf-8", ct)

	res = raw_request(rs.port, "GET /created HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	testing.expectf(t, res.ok && res.status == 201, "created status %d", res.status)

	res = raw_request(rs.port, "GET /fail HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	testing.expectf(t, res.ok && res.status == 500, "fail status %d", res.status)
	testing.expect_value(t, string(res.body[:res.body_len]), "template render error")
}

@(test)
test_render_writes_request_arena :: proc(t: ^testing.T) {
	set: tmpl.Set
	tmpl.set_init(&set)
	defer tmpl.set_destroy(&set)
	view := render_make_view(&set)
	if view.estimate == 0 {
		testing.expect(t, false, "view did not compile")
		return
	}
	defer tmpl.view_destroy(&view)

	arena: vmem.Arena
	if aerr := vmem.arena_init_growing(&arena); aerr != .None {
		testing.expectf(t, false, "arena init failed: %v", aerr)
		return
	}
	defer vmem.arena_destroy(&arena)

	ctx := Ctx(Render_State){arena = vmem.arena_allocator(&arena)}
	page := render_test_page()
	res := render(&ctx, &view, &page)
	body, is_body := res.(Body)
	testing.expect(t, is_body, "render returns a Body")
	if !is_body {
		return
	}
	testing.expect_value(t, body.status, u16(200))
	testing.expect_value(t, body.content_type, "text/html; charset=utf-8")
	text := string(body.data)
	testing.expect(t, contains_sub(text, "<li>apple &amp; pear x 3</li>"), text)
	testing.expect(t, arena.curr_block != nil && arena.curr_block.used > 0, "body uses the arena")

	empty := Ctx(Render_State){arena = vmem.arena_allocator(&arena)}
	none: ^Render_Page
	res = render(&empty, &view, none)
	_, is_err := res.(Http_Error)
	testing.expect(t, is_err, "render with nil data returns the 500 error")
}
