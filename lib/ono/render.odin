package ono

import "base:runtime"
import tmpl "onaz:text/html_template"

// RENDER_FIRST_BYTES is the first buffer size for a rendered page. One
// allocation covers a usual page, so a growing page rarely resizes.
@(private)
RENDER_FIRST_BYTES :: 4096

// render renders view with data into the request arena and answers with it as HTML.
// Fails: 500 for a nil context, view or data, an arena failure, or a template that fails.
// Memory: the page lives in the request arena until the answer is sent.
// Use: return ono.render(c, c.app.view, &page)
// See: html, text
render :: proc(c: ^Ctx($S), view: ^tmpl.View($T), data: ^T, status: u16 = 200) -> Res {
	if c == nil || view == nil || data == nil {
		return err(500, "template render error")
	}
	buf: [dynamic]u8
	buf.allocator = c.arena
	first := view.estimate
	if first < RENDER_FIRST_BYTES {
		first = RENDER_FIRST_BYTES
	}
	if rerr := runtime.non_zero_reserve(&buf, first); rerr != nil {
		return err(500, "template render error")
	}
	if !tmpl.render(view, data, &buf) {
		return err(500, "template render error")
	}
	return html(status, string(buf[:]))
}
