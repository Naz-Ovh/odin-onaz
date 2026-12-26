#+build !js
// Single-line editing over the real fonts: hits, words and the caret in
// Bangla, Arabic and mixed text.
package text_bridge

import "core:strings"
import "core:testing"
import "onaz:gfx/canvas"
import dl "onaz:gfx/display_list"
import ui "onaz:ui"
import theme "onaz:ui/theme"

Edit_Rig :: struct {
	bridge: Bridge,
	ctx:    ui.Context,
	theme:  theme.Theme,
	list:   dl.List,
	nodes:  [16]ui.Node,
	sa, sb: [1024]u8,
	damage: [16]canvas.Rect,
	pixels: [400 * 80]u32,
	buf:    [256]u8,
	text:   strings.Builder,
}

edit_frame :: proc(t: ^testing.T, r: ^Edit_Rig) {
	testing.expect(t, ui.frame_begin(&r.ctx, canvas.canvas_make(r.pixels[:], 400, 80, 400), 400, 80, 1000) == nil)
	ui.column(&r.ctx, {pad = 8})
	_ = ui.text_field(&r.ctx, &r.text, {id = "f"})
	ui.end(&r.ctx)
	committed, err := ui.frame_end(&r.ctx)
	testing.expect(t, committed && err == nil, "frame")
	if ui.context_needs_ack(&r.ctx) {
		testing.expect(t, ui.context_present_ack(&r.ctx, true) == nil)
	}
}

// edit_make returns nil on a host without the fonts.
edit_make :: proc(t: ^testing.T, value: string) -> ^Edit_Rig {
	r := new(Edit_Rig)
	if load(&r.bridge) != nil {
		free(r)
		return nil
	}
	theme.init(&r.theme)
	dl.init(&r.list)
	r.text = strings.builder_from_bytes(r.buf[:])
	strings.write_string(&r.text, value)
	err := ui.context_init(&r.ctx, ui.Config{nodes = r.nodes[:], strings_a = r.sa[:], strings_b = r.sb[:], damage = r.damage[:], display_list = &r.list, theme = &r.theme, text = iface(&r.bridge)})
	testing.expect(t, err == nil, "init")
	edit_frame(t, r)
	return r
}

edit_free :: proc(r: ^Edit_Rig) {
	dl.destroy(&r.list)
	unload(&r.bridge)
	free(r)
	free_all(context.temp_allocator)
}

edit_node :: proc(r: ^Edit_Rig) -> ^ui.Node {
	for &n in r.nodes {
		if n.used && n.c_id == "f" {
			return &n
		}
	}
	return nil
}

// edit_click presses at dx pixels into the text, clicks times.
edit_click :: proc(t: ^testing.T, r: ^Edit_Rig, dx: i32, ms: u64, clicks := 1) -> string {
	n := edit_node(r)
	x0, _ := ui.field_view(&r.ctx, n)
	for i in 0 ..< clicks {
		at := ms + u64(i) * 50
		_, err := ui.dispatch(&r.ctx, ui.Event(ui.Pointer_Down{x = x0 + dx, y = n.c_rect.y + n.c_rect.h / 2, button = 1, time_ms = at}))
		testing.expect(t, err == nil)
		_, err = ui.dispatch(&r.ctx, ui.Event(ui.Pointer_Up{x = x0 + dx, y = n.c_rect.y + n.c_rect.h / 2, button = 1, time_ms = at + 10}))
		testing.expect(t, err == nil)
	}
	edit_frame(t, r)
	return ui.committed_text(&r.ctx, n)[min(n.caret, n.anchor):max(n.caret, n.anchor)]
}

edit_width :: proc(r: ^Edit_Rig, s: string) -> i32 {
	w, _, _ := bridge_measure(&r.bridge, s, ui.committed_style(&r.ctx, edit_node(r), false))
	return w
}

@(test)
test_arabic_field_hits_right_to_left :: proc(t: ^testing.T) {
	r := edit_make(t, "مرحبا بالعالم")
	if r == nil {
		return
	}
	defer edit_free(r)
	total := edit_width(r, "مرحبا بالعالم")
	n := edit_node(r)
	edit_click(t, r, 0, 100)
	testing.expect_value(t, int(n.caret), len("مرحبا بالعالم"))
	edit_click(t, r, total, 2000)
	testing.expect_value(t, n.caret, 0)
	area, ok := ui.ime_caret_rect(&r.ctx)
	x0, _ := ui.field_view(&r.ctx, n)
	testing.expectf(t, ok && abs(area.x - (x0 + total)) <= 2, "caret of offset 0 is at the right, got %d", area.x - x0)
	// The first word is the right-hand one.
	testing.expect_value(t, edit_click(t, r, total - 4, 4000, 2), "مرحبا")
	testing.expect_value(t, edit_click(t, r, 4, 6000, 2), "بالعالم")
}

@(test)
test_mixed_field_hits_follow_the_screen :: proc(t: ^testing.T) {
	r := edit_make(t, "abc مرحبا xyz")
	if r == nil {
		return
	}
	defer edit_free(r)
	testing.expect_value(t, edit_click(t, r, 4, 100, 2), "abc")
	testing.expect_value(t, edit_click(t, r, edit_width(r, "abc مرحبا xyz") - 4, 2000, 2), "xyz")
	testing.expect_value(t, edit_click(t, r, edit_width(r, "abc ") + 8, 4000, 2), "مرحبا")
}

@(test)
test_bangla_field_hits_whole_clusters_and_words :: proc(t: ^testing.T) {
	value :: "আমি ক্ষিপ্র বাংলা"
	r := edit_make(t, value)
	if r == nil {
		return
	}
	defer edit_free(r)
	n := edit_node(r)
	x0, _ := ui.field_view(&r.ctx, n)
	for dx in 0 ..= edit_width(r, value) {
		near, under := ui.field_hit(&r.ctx, n, x0 + dx)
		for off in ([2]i32{near, under}) {
			testing.expectf(t, ui.grapheme_floor(&r.ctx, value, 0, off) == off, "x %d stops inside a cluster at %d", dx, off)
		}
	}
	testing.expect_value(t, edit_click(t, r, edit_width(r, "আমি ") + 4, 100, 2), "ক্ষিপ্র")
	testing.expect_value(t, edit_click(t, r, edit_width(r, value) - 3, 2000, 2), "বাংলা")
}

// area_make is edit_make for a text area of three rows.
area_make :: proc(t: ^testing.T, value: string, wrap: bool) -> ^Edit_Rig {
	r := new(Edit_Rig)
	if load(&r.bridge) != nil {
		free(r)
		return nil
	}
	theme.init(&r.theme)
	dl.init(&r.list)
	r.text = strings.builder_from_bytes(r.buf[:])
	strings.write_string(&r.text, value)
	err := ui.context_init(&r.ctx, ui.Config{nodes = r.nodes[:], strings_a = r.sa[:], strings_b = r.sb[:], damage = r.damage[:], display_list = &r.list, theme = &r.theme, text = iface(&r.bridge)})
	testing.expect(t, err == nil, "init")
	area_frame(t, r, wrap)
	return r
}

area_frame :: proc(t: ^testing.T, r: ^Edit_Rig, wrap: bool) {
	testing.expect(t, ui.frame_begin(&r.ctx, canvas.canvas_make(r.pixels[:], 400, 80, 400), 400, 80, 1000) == nil)
	_ = ui.text_area(&r.ctx, &r.text, {id = "f", wrap = wrap, rows = 3})
	committed, err := ui.frame_end(&r.ctx)
	testing.expect(t, committed && err == nil, "frame")
	if ui.context_needs_ack(&r.ctx) {
		testing.expect(t, ui.context_present_ack(&r.ctx, true) == nil)
	}
}

area_key :: proc(t: ^testing.T, r: ^Edit_Rig, code: ui.Key_Code) {
	_, err := ui.dispatch(&r.ctx, ui.Event(ui.Key{code = code, down = true}))
	testing.expect(t, err == nil)
}

// area_round_trip sets the caret on every cluster of [from, to), clicks
// where it is shown and expects a caret at that same place.
area_round_trip :: proc(t: ^testing.T, r: ^Edit_Rig, value: string, from, to: i32, wrap: bool) {
	n := edit_node(r)
	for off := from; off <= to; off = ui.next_boundary(&r.ctx, value, off) {
		n.caret, n.anchor = off, off
		area_frame(t, r, wrap)
		shown, ok := ui.ime_caret_rect(&r.ctx)
		n.caret, n.anchor = 0, 0 // the click alone must find the place again
		_, err := ui.dispatch(&r.ctx, ui.Event(ui.Pointer_Down{x = shown.x, y = shown.y + shown.h / 2, button = 1}))
		testing.expect(t, ok && err == nil)
		_, err = ui.dispatch(&r.ctx, ui.Event(ui.Pointer_Up{x = shown.x, y = shown.y + shown.h / 2, button = 1}))
		testing.expect(t, err == nil)
		got, _ := ui.ime_caret_rect(&r.ctx)
		testing.expectf(t, abs(got.x - shown.x) <= 1 && got.y == shown.y, "wrap %v: offset %d shown at %d,%d, click there went to %d at %d,%d", wrap, off, shown.x, shown.y, n.caret, got.x, got.y)
		if off == to {
			break
		}
	}
}

// selected_span is the leftmost and rightmost selection pixel of row y.
selected_span :: proc(r: ^Edit_Rig, y: i32, plain: []u32) -> (lo, hi: i32) {
	lo, hi = 400, -1
	for x in i32(2) ..< 398 {
		if r.pixels[y * 400 + x] != plain[y * 400 + x] {
			lo, hi = min(lo, x), max(hi, x)
		}
	}
	return
}

@(test)
test_area_arabic_and_mixed_lines :: proc(t: ^testing.T) {
	arabic :: "مرحبا بالعالم"
	for value in ([]string{"first\n" + arabic, "first\nabc مرحبا xyz", "first\nمرحبا abc بكم"}) {
		for wrap in ([]bool{false, true}) {
			r := area_make(t, value, wrap)
			if r == nil {
				return
			}
			defer edit_free(r)
			area_key(t, r, .Tab)
			area_round_trip(t, r, value, 6, i32(len(value)), wrap)
		}
	}
}

@(test)
test_area_arabic_caret_selection_and_arrows :: proc(t: ^testing.T) {
	value :: "first\nمرحبا بالعالم"
	for wrap in ([]bool{false, true}) {
		r := area_make(t, value, wrap)
		if r == nil {
			return
		}
		defer edit_free(r)
		area_key(t, r, .Tab)
		n := edit_node(r)
		n.caret, n.anchor = 6, 6
		area_frame(t, r, wrap)
		start, _ := ui.ime_caret_rect(&r.ctx)
		area_key(t, r, .Left)
		area_frame(t, r, wrap)
		next, _ := ui.ime_caret_rect(&r.ctx)
		testing.expectf(t, n.caret == 8 && next.x < start.x, "Left moves left, wrap %v: %d %d -> %d", wrap, n.caret, start.x, next.x)
		area_key(t, r, .Right)
		testing.expect_value(t, n.caret, 6)
		// The first word is painted at the right, from the caret's start.
		plain := make([]u32, len(r.pixels), context.allocator)
		defer delete(plain)
		area_frame(t, r, wrap)
		copy(plain, r.pixels[:])
		n.anchor, n.caret = 6, 6 + i32(len("مرحبا"))
		testing.expect(t, ui.context_damage_all(&r.ctx) == nil) // state set by hand
		area_frame(t, r, wrap)
		end, _ := ui.ime_caret_rect(&r.ctx)
		lo, hi := selected_span(r, start.y + 1, plain)
		testing.expectf(t, abs(lo - end.x) <= 2 && abs(hi - start.x) <= 2, "wrap %v: selected %d..%d, carets %d and %d", wrap, lo, hi, end.x, start.x)
	}
}

@(test)
test_unfocused_rtl_field_shows_its_start :: proc(t: ^testing.T) {
	value :: "البداية ثم نص عربي طويل جدا لا يتسع له هذا الحقل الصغير أبدا مهما حاولنا ذلك"
	r := edit_make(t, value)
	if r == nil {
		return
	}
	defer edit_free(r)
	n := edit_node(r)
	x0, w := ui.field_view(&r.ctx, n)
	testing.expect_value(t, ui.field_scroll_of(&r.ctx, 0, n), edit_width(r, value) - w)
	// A click at the right edge of the unfocused field is the start, and
	// the text does not move under it.
	near, _ := ui.field_hit(&r.ctx, n, x0 + w)
	testing.expect_value(t, near, 0)
	edit_click(t, r, w - 30, 100)
	area, _ := ui.ime_caret_rect(&r.ctx)
	testing.expectf(t, abs(area.x - (x0 + w - 30)) <= 12, "caret stays at the click, %d for %d", area.x - x0, w - 30)
}

@(test)
test_area_long_rtl_line :: proc(t: ^testing.T) {
	value :: "البداية ثم نص عربي طويل جدا لا يتسع له هذا السطر الصغير أبدا مهما حاولنا ذلك ومهما كررنا القول فيه"
	for wrap in ([]bool{false, true}) {
		r := area_make(t, value, wrap)
		if r == nil {
			return
		}
		defer edit_free(r)
		area_key(t, r, .Tab)
		n := edit_node(r)
		// The start shows at the right edge, wrapped or cut.
		n.caret, n.anchor = 0, 0
		area_frame(t, r, wrap)
		start, _ := ui.ime_caret_rect(&r.ctx)
		testing.expectf(t, start.x > n.c_rect.x + n.c_rect.w - 40, "wrap %v: start shown at %d", wrap, start.x)
		area_round_trip(t, r, value, 0, wrap ? i32(len(value)) : 40, wrap)
	}
}
