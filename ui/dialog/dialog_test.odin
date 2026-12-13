#+build !js
// dialog tests: fake text (overlay/toast style), scripted
// events, exact geometry/pixels. Package-internal state is
// inspected where geometry is the contract (hit rects).
package dialog

import "core:testing"
import "onaz:gfx/canvas"
import ui "onaz:ui"
import theme "onaz:ui/theme"

Fake_Text :: struct {
	char_w: i32,
}

fake_measure :: proc(ctx: rawptr, text: string, style: ui.Text_Style) -> (i32, i32, ui.Error) {
	ft := cast(^Fake_Text)ctx
	return i32(len(text)) * ft.char_w, style.size_px, nil
}

fake_draw :: proc(ctx: rawptr, c: ^canvas.Canvas, x: i32, baseline: i32, text: string, style: ui.Text_Style, color: canvas.Color, max_w: i32) -> (i32, ui.Error) {
	ft := cast(^Fake_Text)ctx
	w := min(i32(len(text)) * ft.char_w, max_w)
	h := max(1, style.size_px * 2 / 3)
	if w > 0 && h > 0 {
		canvas.fill_rect(c, {x, baseline - h, w, h}, color)
	}
	return w, nil
}

fake_metrics :: proc(ctx: rawptr, style: ui.Text_Style) -> (i32, i32, i32) {
	_ = ctx
	return style.size_px * 4 / 5, style.size_px / 5, style.size_px * 6 / 5
}

Rig :: struct {
	st:     State,
	fake:   Fake_Text,
	th:     theme.Theme,
	pixels: []u32,
	w:      i32,
	h:      i32,
}

rig_make :: proc(t: ^testing.T, w: i32 = 800, h: i32 = 600) -> ^Rig {
	_ = t
	r := new(Rig)
	r.w, r.h = w, h
	r.pixels = make([]u32, int(w) * int(h))
	r.fake.char_w = 6
	theme.init(&r.th)
	return r
}

rig_free :: proc(r: ^Rig) {
	delete(r.pixels)
	free(r)
}

rig_canvas :: proc(r: ^Rig) -> canvas.Canvas {
	return canvas.canvas_make(r.pixels, r.w, r.h, r.w)
}

iface_of :: proc(r: ^Rig) -> ui.Text_Iface {
	return ui.Text_Iface{
		ctx = &r.fake, measure = fake_measure, draw = fake_draw, metrics = fake_metrics,
	}
}

px_at :: proc(r: ^Rig, x: i32, y: i32) -> u32 {
	return r.pixels[int(y) * int(r.w) + int(x)]
}

fill_all :: proc(r: ^Rig, col: u32) {
	for i in 0 ..< len(r.pixels) {
		r.pixels[i] = col
	}
}

count_color_in :: proc(r: ^Rig, rect: canvas.Rect, col: u32) -> int {
	n := 0
	for yy in rect.y ..< rect.y + rect.h {
		for xx in rect.x ..< rect.x + rect.w {
			if xx >= 0 && yy >= 0 && xx < r.w && yy < r.h && px_at(r, xx, yy) == col {
				n += 1
			}
		}
	}
	return n
}

center_of :: proc(rect: canvas.Rect) -> (i32, i32) {
	return rect.x + rect.w / 2, rect.y + rect.h / 2
}

full_cfg :: proc() -> Config {
	return Config{
		title = "Settings",
		modal = true,
		show_close = true,
		primary_label = "OK",
		secondary_label = "Cancel",
	}
}

draw_cfg :: proc(r: ^Rig, cfg: Config) -> (canvas.Rect, bool) {
	return draw_frame(&r.st, rig_canvas(r), cfg, iface_of(r), r.th)
}

open_draw :: proc(r: ^Rig, cfg: Config) -> canvas.Rect {
	open(&r.st, cfg)
	content, ok := draw_cfg(r, cfg)
	_ = ok
	return content
}

send_move :: proc(r: ^Rig, x: i32, y: i32) -> Result {
	return input(&r.st, ui.Event(ui.Pointer_Move{x = x, y = y}))
}

send_down :: proc(r: ^Rig, x: i32, y: i32, button: i32 = 1) -> Result {
	return input(&r.st, ui.Event(ui.Pointer_Down{x = x, y = y, button = button, serial = 1}))
}

send_up :: proc(r: ^Rig, x: i32, y: i32, button: i32 = 1) -> Result {
	return input(&r.st, ui.Event(ui.Pointer_Up{x = x, y = y, button = button, serial = 1}))
}

send_key :: proc(r: ^Rig, code: ui.Key_Code, shift: bool = false, ctrl: bool = false) -> Result {
	return input(&r.st, ui.Event(ui.Key{code = code, down = true, shift = shift, ctrl = ctrl}))
}

click_matched :: proc(r: ^Rig, x: i32, y: i32) -> Result {
	_ = send_down(r, x, y)
	return send_up(r, x, y)
}

@(test)
test_zero_and_nil_safe :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	testing.expect(t, !is_open(nil))
	testing.expect(t, !is_open(&r.st))
	open(nil, full_cfg())
	close(nil)
	close(&r.st)
	testing.expect(t, bounds(nil) == canvas.Rect{})
	testing.expect(t, bounds(&r.st) == canvas.Rect{})
	testing.expect(t, content_rect(nil) == canvas.Rect{})
	testing.expect(t, content_rect(&r.st) == canvas.Rect{})
	testing.expect(t, cursor_kind(nil) == .Default)
	testing.expect(t, cursor_kind(&r.st) == .Default)
	esc := ui.Event(ui.Key{code = .Escape, down = true})
	testing.expect(t, input(nil, esc) == Result{})
	testing.expect(t, input(&r.st, esc) == Result{})
	if _, ok := layout(nil, 800, 600, full_cfg(), iface_of(r), r.th); ok {
		testing.expect(t, false, "nil layout fails")
	}
	if _, ok := layout(&r.st, 800, 600, full_cfg(), iface_of(r), r.th); ok {
		testing.expect(t, false, "closed layout fails")
	}
	if _, ok := draw_frame(nil, rig_canvas(r), full_cfg(), iface_of(r), r.th); ok {
		testing.expect(t, false, "nil draw_frame fails")
	}
	if _, ok := draw_cfg(r, full_cfg()); ok {
		testing.expect(t, false, "closed draw_frame fails")
	}
}

@(test)
test_open_close_defaults_centering :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	cfg := full_cfg()
	open(&r.st, cfg)
	testing.expect(t, is_open(&r.st))
	testing.expect(t, bounds(&r.st) == canvas.Rect{}, "no geometry before layout")
	content, ok := layout(&r.st, 800, 600, cfg, iface_of(r), r.th)
	testing.expect(t, ok, "layout ok")
	b := bounds(&r.st)
	testing.expect(t, b.w == DEFAULT_WIDTH && b.h == DEFAULT_HEIGHT, "default size 420x260")
	testing.expect(t, b.x == (800 - 420) / 2 && b.y == (600 - 260) / 2, "panel centered")
	testing.expect(t, content == content_rect(&r.st), "layout returns stored content")
	testing.expect(t, content.x > b.x && content.y > b.y, "content inset from panel")
	testing.expect(t, content.x + content.w < b.x + b.w, "content right inset")
	testing.expect(t, content.y + content.h < b.y + b.h, "content above footer/bottom")
	testing.expect(t, content.y > r.st.header_rect.y + r.st.header_rect.h, "content below header")
	testing.expect(t, content.y + content.h < r.st.footer_rect.y, "content above footer")
	testing.expect(t, r.st.has_primary && r.st.has_secondary, "both footer buttons laid out")
	testing.expect(t, r.st.close_r.w > 0 && r.st.close_r.h > 0, "close button laid out")
	close(&r.st)
	testing.expect(t, !is_open(&r.st))
	testing.expect(t, bounds(&r.st) == canvas.Rect{}, "bounds zero when closed")
	testing.expect(t, content_rect(&r.st) == canvas.Rect{}, "content zero when closed")
}

@(test)
test_explicit_size_and_tiny_clamp :: proc(t: ^testing.T) {
	r := rig_make(t, 320, 240)
	defer rig_free(r)
	cfg := Config{title = "T", width = 420, height = 260, modal = true, primary_label = "OK"}
	open(&r.st, cfg)
	_, ok := layout(&r.st, 320, 240, cfg, iface_of(r), r.th)
	testing.expect(t, ok)
	b := bounds(&r.st)
	testing.expect(t, b.w == 320 - 2 * EDGE_MARGIN && b.h == 240 - 2 * EDGE_MARGIN, "clamped to canvas minus margin")
	testing.expect(t, b.x == EDGE_MARGIN && b.y == EDGE_MARGIN, "clamped panel at margin")
	cfg2 := Config{title = "T", width = 200, height = 120, modal = true}
	open(&r.st, cfg2)
	content, ok2 := layout(&r.st, 320, 240, cfg2, iface_of(r), r.th)
	testing.expect(t, ok2)
	b2 := bounds(&r.st)
	testing.expect(t, b2.w == 200 && b2.h == 120, "explicit size kept")
	testing.expect(t, b2.x == (320 - 200) / 2 && b2.y == (240 - 120) / 2, "explicit size centered")
	testing.expect(t, content.w > 0 && content.h > 0, "content positive without footer")
	r2 := rig_make(t, 90, 70)
	defer rig_free(r2)
	open(&r2.st, full_cfg())
	c3, ok3 := layout(&r2.st, 90, 70, full_cfg(), iface_of(r2), r2.th)
	testing.expect(t, ok3)
	b3 := bounds(&r2.st)
	testing.expect(t, b3.x >= 0 && b3.y >= 0 && b3.x + b3.w <= 90 && b3.y + b3.h <= 70, "tiny canvas bounds inside")
	testing.expect(t, c3.x >= b3.x && c3.y >= b3.y && c3.x + c3.w <= b3.x + b3.w, "tiny content inside panel horizontally")
	testing.expect(t, c3.y + c3.h <= b3.y + b3.h, "tiny content inside panel vertically")
	r3 := rig_make(t, 12, 10)
	defer rig_free(r3)
	open(&r3.st, full_cfg())
	_, ok4 := layout(&r3.st, 12, 10, full_cfg(), iface_of(r3), r3.th)
	testing.expect(t, ok4)
	b4 := bounds(&r3.st)
	testing.expect(t, b4.x == 0 && b4.y == 0 && b4.w == 12 && b4.h == 10, "micro canvas fills canvas")
	if _, ok5 := layout(&r3.st, 0, 10, full_cfg(), iface_of(r3), r3.th); ok5 {
		testing.expect(t, false, "empty canvas layout fails")
	}
	if _, ok6 := layout(&r3.st, 12, 0, full_cfg(), iface_of(r3), r3.th); ok6 {
		testing.expect(t, false, "zero-height canvas layout fails")
	}
}

@(test)
test_draw_frame_validation_and_paint :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	cfg := full_cfg()
	open(&r.st, cfg)
	if _, ok := draw_frame(&r.st, rig_canvas(r), cfg, ui.Text_Iface{}, r.th); ok {
		testing.expect(t, false, "nil text draw_frame fails")
	}
	if _, ok := draw_frame(&r.st, canvas.Canvas{}, cfg, iface_of(r), r.th); ok {
		testing.expect(t, false, "zero canvas draw_frame fails")
	}
	testing.expect(t, is_open(&r.st), "failed draws keep dialog open")
	fill_all(r, 0x11223344)
	content, ok := draw_cfg(r, cfg)
	testing.expect(t, ok && is_open(&r.st), "valid draw_frame paints")
	testing.expect(t, content == content_rect(&r.st), "draw_frame returns content")
	b := bounds(&r.st)
	testing.expect(t, px_at(r, 1, 1) != 0x11223344, "modal backdrop wash over corner")
	testing.expect(t, px_at(r, b.x + b.w / 2, b.y) == u32(r.th.border), "top border tone")
	// The frame fills around the content rect, never over
	// it: the pre-filled caller pixel survives untouched,
	// while the padding beside content is panel surface.
	testing.expect(t, px_at(r, content.x + 2, content.y + 2) == 0x11223344, "frame leaves caller content untouched")
	testing.expect(t, px_at(r, content.x - 2, content.y + 2) == u32(r.th.surface), "panel surface beside content")
	testing.expect(t, count_color_in(r, r.st.header_rect, u32(r.th.text)) > 0, "title ink in header")
	testing.expect(t, count_color_in(r, r.st.primary_r, u32(r.th.accent_text)) > 0, "primary label ink")
	testing.expect(t, count_color_in(r, r.st.secondary_r, u32(r.th.text)) > 0, "secondary label ink")
	testing.expect(t, count_color_in(r, r.st.close_r, u32(r.th.muted)) > 0, "close glyph ink when idle")
}

@(test)
test_modeless_no_backdrop_paint :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	cfg := full_cfg()
	cfg.modal = false
	open(&r.st, cfg)
	fill_all(r, 0x11223344)
	_, ok := draw_cfg(r, cfg)
	testing.expect(t, ok)
	testing.expect(t, px_at(r, 1, 1) == 0x11223344, "modeless leaves backdrop untouched")
}

@(test)
test_content_passthrough_modal :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	cfg := full_cfg()
	content := open_draw(r, cfg)
	cx, cy := center_of(content)
	testing.expect(t, send_move(r, cx, cy) == Result{}, "move inside content passes through")
	testing.expect(t, send_down(r, cx, cy) == Result{}, "down inside content passes through")
	testing.expect(t, send_up(r, cx, cy) == Result{}, "up inside content passes through")
	res := input(&r.st, ui.Event(ui.Pointer_Wheel{x = cx, y = cy, dy = 120}))
	testing.expect(t, res == Result{}, "wheel inside content passes through")
	testing.expect(t, is_open(&r.st), "content clicks do not close")
	// Caller paints into exactly this rect (custom content).
	cc := rig_canvas(r)
	canvas.fill_rect(&cc, content, canvas.Color(0xff0000ff))
	testing.expect(t, px_at(r, cx, cy) == 0xff0000ff, "caller content fills returned rect")
	// Down inside content does not arm a footer button.
	px, py := center_of(r.st.primary_r)
	_ = send_down(r, cx, cy)
	res = send_up(r, px, py)
	testing.expect(t, !res.closed && is_open(&r.st), "down-in/up-on-primary does not activate")
}

@(test)
test_modal_backdrop_blocking :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	cfg := full_cfg()
	_ = open_draw(r, cfg)
	testing.expect(t, send_move(r, 2, 2).handled, "modal move outside consumed")
	res := send_down(r, 2, 2)
	testing.expect(t, res.handled && !res.closed && res.action == .None, "modal backdrop down consumed, stays open")
	testing.expect(t, send_up(r, 2, 2).handled, "modal backdrop up consumed")
	res = input(&r.st, ui.Event(ui.Pointer_Wheel{x = 2, y = 2, dy = 120}))
	testing.expect(t, res.handled && !res.closed, "modal wheel outside consumed")
	// Panel chrome outside content is consumed too.
	b := bounds(&r.st)
	res = send_down(r, b.x + 3, b.y + 3)
	testing.expect(t, res.handled && !res.closed && is_open(&r.st), "modal header padding consumed")
	testing.expect(t, is_open(&r.st), "still open after blocked backdrop clicks")
}

@(test)
test_modal_dismiss_on_backdrop :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	cfg := full_cfg()
	cfg.dismiss_on_backdrop = true
	_ = open_draw(r, cfg)
	res := send_down(r, 2, 2)
	testing.expect(t, res.handled && res.closed && res.action == .Backdrop, "backdrop down dismisses")
	testing.expect(t, !is_open(&r.st))
	testing.expect(t, send_up(r, 2, 2) == Result{}, "closing result fires exactly once")
	// A down inside the panel is not a backdrop dismiss.
	open(&r.st, cfg)
	_, _ = draw_cfg(r, cfg)
	b := bounds(&r.st)
	res = send_down(r, b.x + 3, b.y + 3)
	testing.expect(t, !res.closed && is_open(&r.st), "panel down is not backdrop")
	close(&r.st)
}

@(test)
test_modeless_outside_passthrough :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	cfg := full_cfg()
	cfg.modal = false
	cfg.dismiss_on_backdrop = true
	_ = open_draw(r, cfg)
	testing.expect(t, send_move(r, 2, 2) == Result{}, "modeless move outside passes")
	testing.expect(t, send_down(r, 2, 2) == Result{}, "modeless down outside passes, no backdrop dismiss")
	testing.expect(t, send_up(r, 2, 2) == Result{}, "modeless up outside passes")
	res := input(&r.st, ui.Event(ui.Pointer_Wheel{x = 2, y = 2, dy = 120}))
	testing.expect(t, res == Result{}, "modeless wheel outside passes")
	testing.expect(t, is_open(&r.st), "modeless stays open")
	// Panel chrome is still consumed in modeless mode.
	b := bounds(&r.st)
	res = send_down(r, b.x + 3, b.y + 3)
	testing.expect(t, res.handled && !res.closed, "modeless panel padding consumed")
}

@(test)
test_escape_dismiss :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	cfg := full_cfg()
	_ = open_draw(r, cfg)
	res := input(&r.st, ui.Event(ui.Key{code = .Escape, down = false}))
	testing.expect(t, res == Result{} && is_open(&r.st), "escape release ignored")
	res = send_key(r, .Escape, false, true)
	testing.expect(t, res == Result{} && is_open(&r.st), "ctrl+escape forwarded")
	res = send_key(r, .Escape)
	testing.expect(t, res.handled && res.closed && res.action == .Escape, "escape closes")
	testing.expect(t, !is_open(&r.st))
	testing.expect(t, send_key(r, .Escape) == Result{}, "escape fires exactly once")
}

@(test)
test_close_button_matched :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	cfg := full_cfg()
	_ = open_draw(r, cfg)
	cx, cy := center_of(r.st.close_r)
	res := send_down(r, cx, cy)
	testing.expect(t, res.handled && !res.closed, "close down arms only")
	testing.expect(t, is_open(&r.st))
	res = send_up(r, cx, cy)
	testing.expect(t, res.handled && res.closed && res.action == .Close, "matched close up closes")
	// Mismatch: down on close, up inside content passes through.
	open(&r.st, cfg)
	_, _ = draw_cfg(r, cfg)
	ccx, ccy := center_of(content_rect(&r.st))
	_ = ccx
	_ = ccy
	_ = send_down(r, cx, cy)
	res = send_up(r, ccx, ccy)
	testing.expect(t, !res.closed && is_open(&r.st), "close down/content up does not close")
	testing.expect(t, !res.handled, "content up passes through")
	// Show-close off: no close hit target in the header corner.
	cfg_no := cfg
	cfg_no.show_close = false
	open(&r.st, cfg_no)
	_, _ = draw_cfg(r, cfg_no)
	testing.expect(t, r.st.close_r == canvas.Rect{}, "no close rect when hidden")
	res = click_matched(r, cx, cy)
	testing.expect(t, !res.closed && is_open(&r.st), "hidden close corner does not close")
}

@(test)
test_footer_buttons_matched :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	cfg := full_cfg()
	_ = open_draw(r, cfg)
	px, py := center_of(r.st.primary_r)
	sx, sy := center_of(r.st.secondary_r)
	res := send_down(r, px, py)
	testing.expect(t, res.handled && !res.closed && is_open(&r.st), "primary down arms only")
	res = send_up(r, px, py)
	testing.expect(t, res.handled && res.closed && res.action == .Primary, "primary matched up activates")
	open(&r.st, cfg)
	_, _ = draw_cfg(r, cfg)
	res = click_matched(r, sx, sy)
	testing.expect(t, res.closed && res.action == .Secondary, "secondary matched click activates")
	// Mismatched pair stays open.
	open(&r.st, cfg)
	_, _ = draw_cfg(r, cfg)
	_ = send_down(r, px, py)
	res = send_up(r, sx, sy)
	testing.expect(t, res.handled && !res.closed && is_open(&r.st), "primary down/secondary up does not activate")
	// Down on primary, up outside (modal): consumed, no activation.
	_ = send_down(r, px, py)
	res = send_up(r, 2, 2)
	testing.expect(t, res.handled && !res.closed && is_open(&r.st), "primary down/outside up does not activate")
	// Non-primary button never arms.
	res = send_down(r, px, py, 2)
	testing.expect(t, res.handled && !res.closed, "right down consumed in modal chrome")
	res = send_up(r, px, py, 2)
	testing.expect(t, !res.closed && is_open(&r.st), "right up does not activate")
}

@(test)
test_footer_single_labels :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	cfg := Config{title = "T", modal = true, primary_label = "Go"}
	_ = open_draw(r, cfg)
	testing.expect(t, r.st.has_primary && !r.st.has_secondary, "primary only")
	b := bounds(&r.st)
	testing.expect(t, r.st.primary_r.x + r.st.primary_r.w <= b.x + b.w, "primary inside panel")
	testing.expect(t, r.st.footer_rect.h > 0, "footer present with one label")
	cfg.secondary_label = "Back"
	open(&r.st, cfg)
	_, _ = draw_cfg(r, cfg)
	testing.expect(t, r.st.has_secondary, "secondary appears with label")
	testing.expect(t, r.st.secondary_r.x + r.st.secondary_r.w <= r.st.primary_r.x, "secondary left of primary")
	cfg.primary_label = ""
	open(&r.st, cfg)
	_, _ = draw_cfg(r, cfg)
	testing.expect(t, !r.st.has_primary && r.st.has_secondary, "secondary only")
	res := click_matched(r, center_of(r.st.secondary_r))
	testing.expect(t, res.closed && res.action == .Secondary, "lone secondary activates")
}

@(test)
test_keyboard_buttons :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	cfg := full_cfg()
	_ = open_draw(r, cfg)
	res := send_key(r, .Enter)
	testing.expect(t, res.closed && res.action == .Primary, "enter activates default primary")
	open(&r.st, cfg)
	_, _ = draw_cfg(r, cfg)
	res = send_key(r, .Tab)
	testing.expect(t, res.handled && !res.closed, "tab cycles focus")
	res = send_key(r, .Enter)
	testing.expect(t, res.closed && res.action == .Close, "tab from primary wraps to close, enter activates")
	open(&r.st, cfg)
	_, _ = draw_cfg(r, cfg)
	_ = send_key(r, .Tab, true)
	res = send_key(r, .Space)
	testing.expect(t, res.closed && res.action == .Secondary, "shift+tab to secondary, space activates")
	// No focusable buttons: Tab/Enter forward to inner widgets.
	cfg_plain := Config{title = "T", modal = true}
	open(&r.st, cfg_plain)
	_, _ = draw_cfg(r, cfg_plain)
	testing.expect(t, send_key(r, .Tab) == Result{}, "tab forwarded with no buttons")
	testing.expect(t, send_key(r, .Enter) == Result{}, "enter forwarded with no focus")
	testing.expect(t, is_open(&r.st))
	// Other keys always forward (inner text/widgets).
	open(&r.st, cfg)
	_, _ = draw_cfg(r, cfg)
	testing.expect(t, send_key(r, .A) == Result{}, "letter keys forwarded")
	testing.expect(t, is_open(&r.st))
}

@(test)
test_danger_primary_paint :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	cfg := full_cfg()
	open(&r.st, cfg)
	_ = send_key(r, .Tab, true)
	_, ok := draw_cfg(r, cfg)
	testing.expect(t, ok)
	testing.expect(t, count_color_in(r, r.st.primary_r, u32(r.th.accent)) > 0, "normal primary uses accent")
	testing.expect(t, count_color_in(r, r.st.primary_r, u32(r.th.danger_bg)) == 0, "normal primary has no danger fill")
	cfg_d := cfg
	cfg_d.danger_primary = true
	open(&r.st, cfg_d)
	_ = send_key(r, .Tab, true)
	_, ok = draw_cfg(r, cfg_d)
	testing.expect(t, ok)
	testing.expect(t, count_color_in(r, r.st.primary_r, u32(r.th.danger_bg)) > 0, "danger primary uses danger_bg")
	testing.expect(t, count_color_in(r, r.st.primary_r, u32(r.th.danger_text)) > 0, "danger primary label uses danger_text")
	testing.expect(t, count_color_in(r, r.st.primary_r, u32(r.th.accent)) == 0, "danger primary has no accent fill")
	res := click_matched(r, center_of(r.st.primary_r))
	testing.expect(t, res.closed && res.action == .Primary, "danger primary still activates as Primary")
}

@(test)
test_cursor_kind :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	cfg := full_cfg()
	content := open_draw(r, cfg)
	testing.expect(t, cursor_kind(&r.st) == .Default, "no pointer tracked yet")
	cx, cy := center_of(r.st.close_r)
	_ = send_move(r, cx, cy)
	testing.expect(t, cursor_kind(&r.st) == .Pointer, "pointer over close")
	px, py := center_of(r.st.primary_r)
	_ = send_move(r, px, py)
	testing.expect(t, cursor_kind(&r.st) == .Pointer, "pointer over primary")
	sx, sy := center_of(r.st.secondary_r)
	_ = send_move(r, sx, sy)
	testing.expect(t, cursor_kind(&r.st) == .Pointer, "pointer over secondary")
	ccx, ccy := center_of(content)
	_ = send_move(r, ccx, ccy)
	testing.expect(t, cursor_kind(&r.st) == .Default, "default over content")
	_ = send_move(r, 2, 2)
	testing.expect(t, cursor_kind(&r.st) == .Default, "default over backdrop")
	_ = input(&r.st, ui.Event(ui.Cancel{}))
	testing.expect(t, cursor_kind(&r.st) == .Default, "default after cancel")
	close(&r.st)
	testing.expect(t, cursor_kind(&r.st) == .Default, "default when closed")
}

@(test)
test_no_footer_content_extends :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	cfg := Config{title = "Plain", modal = true, width = 300, height = 200}
	content := open_draw(r, cfg)
	testing.expect(t, r.st.footer_rect.h == 0, "no footer without labels")
	testing.expect(t, !r.st.has_primary && !r.st.has_secondary, "no footer buttons")
	b := bounds(&r.st)
	testing.expect(t, content.y + content.h < b.y + b.h, "content keeps bottom inset")
	testing.expect(t, content.y + content.h > b.y + b.h - 20, "content extends near bottom without footer")
	res := send_key(r, .Escape)
	testing.expect(t, res.closed && res.action == .Escape, "escape still closes plain dialog")
}

@(test)
test_layout_nil_text_fallback :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	cfg := full_cfg()
	open(&r.st, cfg)
	c1, ok1 := layout(&r.st, 800, 600, cfg, iface_of(r), r.th)
	testing.expect(t, ok1)
	c2, ok2 := layout(&r.st, 800, 600, cfg, ui.Text_Iface{}, r.th)
	testing.expect(t, ok2, "layout tolerates nil text iface")
	testing.expect(t, c1 == c2, "fallback metrics match fake metrics at 13px")
	res := input(&r.st, ui.Event(ui.Text_Input{bytes = []u8{'a'}}))
	testing.expect(t, res == Result{} && is_open(&r.st), "text input forwarded")
	close(&r.st)
}
@(test)
test_danger_unset_tokens_fallback :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	cfg := full_cfg()
	cfg.danger_primary = true
	r.th.danger_bg = {}
	r.th.danger_text = {}
	r.th.danger_border = {}
	open(&r.st, cfg)
	_ = send_key(r, .Tab, true)
	_, ok := draw_cfg(r, cfg)
	testing.expect(t, ok)
	testing.expect(t, count_color_in(r, r.st.primary_r, u32(r.th.surface)) > 0, "unset danger_bg falls back to surface")
	testing.expect(t, count_color_in(r, r.st.primary_r, u32(r.th.text)) > 0, "unset danger_text falls back to text ink")
	testing.expect(t, count_color_in(r, r.st.primary_r, u32(r.th.accent)) == 0, "danger fallback never uses accent")
}

@(test)
test_draw_frame_keeps_caller_content_visible :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	cfg := full_cfg()
	open(&r.st, cfg)
	content, ok := layout(&r.st, r.w, r.h, cfg, iface_of(r), r.th)
	testing.expect(t, ok, "layout ok")
	// Caller paints content into the content rect BEFORE
	// draw_frame (the layout -> paint -> frame pattern).
	marker := canvas.Color(0xff_12_34_56)
	inner := canvas.Rect{content.x + 4, content.y + 4, 40, 16}
	c := rig_canvas(r)
	canvas.fill_rect(&c, inner, marker)
	content2, ok2 := draw_frame(&r.st, rig_canvas(r), cfg, iface_of(r), r.th)
	testing.expect(t, ok2 && content2 == content, "draw_frame ok, same content rect")
	testing.expect(t, px_at(r, inner.x + 2, inner.y + 2) == u32(marker), "caller content drawn before draw_frame stays visible")
	testing.expect(t, count_color_in(r, inner, u32(marker)) == int(inner.w) * int(inner.h), "whole caller patch survives the panel fill")
	// The panel look is unchanged outside the content rect:
	// header/footer strips and the padding around content are
	// surface, and the border is stroked.
	b := bounds(&r.st)
	pad_pt := canvas.Rect{content.x - 2, content.y + 2, 1, 1}
	d_ := px_at(r, pad_pt.x, pad_pt.y)
	testing.expect(t, d_ == u32(r.th.surface), "padding beside content is panel surface")
	thead := canvas.Rect{b.x + 4, b.y + 2, 8, 2}
	testing.expect(t, count_color_in(r, thead, u32(r.th.surface)) > 0, "header strip painted")
	testing.expect(t, px_at(r, b.x, b.y + b.h / 2) == u32(r.th.border), "left border stroked")
	corner := px_at(r, b.x + 1, b.y + 1)
	testing.expect(t, corner != u32(marker), "corner not marker")
}

@(test)
test_draw_frame_content_after_still_visible :: proc(t: ^testing.T) {
	// The draw_frame-then-paint pattern (playground) keeps
	// working: content painted afterwards is untouched.
	r := rig_make(t)
	defer rig_free(r)
	cfg := full_cfg()
	open(&r.st, cfg)
	content, ok := draw_cfg(r, cfg)
	testing.expect(t, ok, "draw_frame ok")
	marker := canvas.Color(0xff_65_43_21)
	c := rig_canvas(r)
	canvas.fill_rect(&c, content, marker)
	testing.expect(t, px_at(r, content.x + 3, content.y + 3) == u32(marker), "content painted after draw_frame visible")
	testing.expect(t, count_color_in(r, content, u32(marker)) == int(content.w) * int(content.h), "full content rect painted by caller")
}
