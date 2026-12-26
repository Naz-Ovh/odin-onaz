#+build !js
// tooltip tests: fake text (overlay style), scripted clocks
// and exact placement geometry. Package-internal state is
// inspected where placement is the contract (bounds rect,
// resolved side, armed timing).
package tooltip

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

rig_make :: proc(t: ^testing.T, w: i32 = 320, h: i32 = 240) -> ^Rig {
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

px_at :: proc(r: ^Rig, x: i32, y: i32) -> u32 {
	return r.pixels[int(y) * int(r.w) + int(x)]
}

iface_of :: proc(r: ^Rig) -> ui.Text_Iface {
	return ui.Text_Iface{
		ctx = &r.fake, measure = fake_measure, draw = fake_draw, metrics = fake_metrics,
	}
}

count_color_in :: proc(r: ^Rig, rect: canvas.Rect, col: u32) -> int {
	n := 0
	for yy in rect.y..<rect.y + rect.h {
		for xx in rect.x..<rect.x + rect.w {
			if xx >= 0 && yy >= 0 && xx < r.w && yy < r.h && px_at(r, xx, yy) == col {
				n += 1
			}
		}
	}
	return n
}

// show arms at t=0 with the default delay, promotes, and draws.
show :: proc(r: ^Rig, cfg: Config) -> bool {
	arm(&r.st, cfg.anchor, cfg.text, 0, cfg.delay_ms)
	_ = tick(&r.st, u64(effective_delay(cfg.delay_ms)))
	return draw(&r.st, rig_canvas(r), cfg, iface_of(r), r.th)
}

tip_cfg :: proc(anchor: canvas.Rect, side: Side, text: string = "Hello") -> Config {
	return Config{text = text, anchor = anchor, side = side}
}

inside_margins :: proc(r: ^Rig, b: canvas.Rect) -> bool {
	return b.x >= EDGE_MARGIN && b.y >= EDGE_MARGIN &&
	       b.x + b.w <= r.w - EDGE_MARGIN && b.y + b.h <= r.h - EDGE_MARGIN
}

@(test)
test_zero_and_nil_safe :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	testing.expect(t, !is_visible(nil))
	testing.expect(t, !is_visible(&r.st), "zero state is hidden")
	testing.expect(t, !tick(nil, 1000))
	testing.expect(t, !tick(&r.st, 1000), "zero-state tick is a no-op")
	testing.expect(t, !hide(nil))
	testing.expect(t, !hide(&r.st), "zero-state hide changes nothing")
	testing.expect(t, bounds(nil) == canvas.Rect{})
	testing.expect(t, bounds(&r.st) == canvas.Rect{})
	d, armed := next_deadline_ms(nil)
	testing.expect(t, d == 0 && !armed, "nil deadline")
	d, armed = next_deadline_ms(&r.st)
	testing.expect(t, d == 0 && !armed, "zero-state deadline")
	arm(nil, {0, 0, 10, 10}, "Hello", 0)
	cfg := tip_cfg({100, 100, 40, 20}, .Top)
	testing.expect(t, !draw(nil, rig_canvas(r), cfg, iface_of(r), r.th), "nil draw paints nothing")
	testing.expect(t, !draw(&r.st, rig_canvas(r), cfg, iface_of(r), r.th), "hidden draw paints nothing")
}

@(test)
test_delay_timing_and_deadline :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	anchor := canvas.Rect{100, 100, 40, 20}
	arm(&r.st, anchor, "Hello", 1000, 450)
	d, armed := next_deadline_ms(&r.st)
	testing.expect(t, armed && d == 1450, "deadline is armed_ms + delay")
	testing.expect(t, !tick(&r.st, 1449), "not yet at deadline")
	testing.expect(t, !is_visible(&r.st))
	testing.expect(t, tick(&r.st, 1450), "promotes exactly at deadline")
	testing.expect(t, is_visible(&r.st))
	testing.expect(t, !tick(&r.st, 1450), "promote fires exactly once")
	testing.expect(t, !tick(&r.st, 99999), "visible tick stays a no-op")
	d, armed = next_deadline_ms(&r.st)
	testing.expect(t, !armed && d == 0, "no deadline once visible (no busy timer)")
	// Default delay when delay_ms == 0.
	testing.expect(t, DEFAULT_DELAY_MS == 250, "default delay is 250ms")
	s2: State
	arm(&s2, anchor, "Hello", 0)
	d, armed = next_deadline_ms(&s2)
	testing.expect(t, armed && d == DEFAULT_DELAY_MS, "zero delay uses the default")
	testing.expect(t, !tick(&s2, DEFAULT_DELAY_MS - 1))
	testing.expect(t, tick(&s2, DEFAULT_DELAY_MS))
	// Custom short delay.
	s3: State
	arm(&s3, anchor, "Hello", 5000, 100)
	d, armed = next_deadline_ms(&s3)
	testing.expect(t, armed && d == 5100, "custom delay deadline")
	testing.expect(t, tick(&s3, 5100))
}

@(test)
test_clock_regression_and_deadline_saturation :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	anchor := canvas.Rect{100, 100, 40, 20}
	arm(&r.st, anchor, "Hello", 1000, 450)
	testing.expect(t, !tick(&r.st, 500), "regressed clock never promotes (no unsigned wrap)")
	testing.expect(t, !tick(&r.st, 999))
	testing.expect(t, !tick(&r.st, 1000), "zero elapsed does not promote")
	testing.expect(t, tick(&r.st, 1450), "normal promotion after regression")
	// Deadline saturates instead of wrapping past max(u64).
	s2: State
	arm(&s2, anchor, "Hello", max(u64) - 10, 450)
	d, armed := next_deadline_ms(&s2)
	testing.expect(t, armed && d == max(u64), "deadline saturates at max(u64)")
	testing.expect(t, !tick(&s2, max(u64)), "saturated deadline has not elapsed 450ms of real time")
}

@(test)
test_same_target_maintains_and_change_resets :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	a := canvas.Rect{100, 100, 40, 20}
	b_anchor := canvas.Rect{120, 100, 40, 20}
	// Re-arming the same target every frame keeps the timer.
	arm(&r.st, a, "Hello", 1000, 450)
	arm(&r.st, a, "Hello", 1300, 450)
	d, armed := next_deadline_ms(&r.st)
	testing.expect(t, armed && d == 1450, "same-target re-arm does not reset the timer")
	testing.expect(t, tick(&r.st, 1450), "original deadline still fires")
	// While visible, same-target arm stays visible.
	arm(&r.st, a, "Hello", 2000, 450)
	testing.expect(t, is_visible(&r.st), "same-target re-arm keeps visibility")
	// A text change resets and hides immediately.
	arm(&r.st, a, "Other", 2000, 450)
	testing.expect(t, !is_visible(&r.st), "text change hides immediately")
	d, armed = next_deadline_ms(&r.st)
	testing.expect(t, armed && d == 2450, "text change restarts the timer")
	testing.expect(t, !tick(&r.st, 2449))
	testing.expect(t, tick(&r.st, 2450))
	// An anchor change (same text) also resets.
	arm(&r.st, b_anchor, "Other", 3000, 450)
	testing.expect(t, !is_visible(&r.st), "anchor change hides immediately")
	d, armed = next_deadline_ms(&r.st)
	testing.expect(t, armed && d == 3450, "anchor change restarts the timer")
	// Empty text disarms and hides.
	arm(&r.st, b_anchor, "", 4000, 450)
	testing.expect(t, !is_visible(&r.st))
	_, armed = next_deadline_ms(&r.st)
	testing.expect(t, !armed, "empty text disarms")
}

@(test)
test_hide_semantics :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	anchor := canvas.Rect{100, 100, 40, 20}
	// Hiding an armed (not yet visible) tooltip disarms it and
	// reports no visibility change.
	arm(&r.st, anchor, "Hello", 0, 450)
	testing.expect(t, !hide(&r.st), "armed hide reports no visible change")
	_, armed := next_deadline_ms(&r.st)
	testing.expect(t, !armed, "armed hide disarms the timer")
	testing.expect(t, !tick(&r.st, 450), "disarmed tick never promotes")
	// Hiding a visible tooltip reports the change exactly once
	// and clears published bounds.
	arm(&r.st, anchor, "Hello", 0, 450)
	testing.expect(t, tick(&r.st, 450))
	cfg := tip_cfg(anchor, .Top)
	testing.expect(t, draw(&r.st, rig_canvas(r), cfg, iface_of(r), r.th))
	testing.expect(t, bounds(&r.st) != canvas.Rect{})
	testing.expect(t, hide(&r.st), "visible hide reports the change")
	testing.expect(t, !hide(&r.st), "second hide is a no-op")
	testing.expect(t, bounds(&r.st) == canvas.Rect{}, "hide clears bounds")
	testing.expect(t, !draw(&r.st, rig_canvas(r), cfg, iface_of(r), r.th), "hidden draw paints nothing")
	// Re-arm after hide starts a fresh timer (no stale target).
	arm(&r.st, anchor, "Hello", 10000, 450)
	d, armed2 := next_deadline_ms(&r.st)
	testing.expect(t, armed2 && d == 10450, "re-arm after hide restarts timing")
}

@(test)
test_all_sides_and_auto_geometry :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	// "Hello" is 5 chars x 6px = 30 wide; panel is
	// 30 + 2*8 + 2 = 48 wide, 2 + 2*4 + 18 = 28 high.
	anchor := canvas.Rect{100, 100, 40, 20}
	cases := [5]struct {
		side:    Side,
		placed:  Side,
		x, y:    i32,
	}{
		{.Top, .Top, 96, 68},
		{.Bottom, .Bottom, 96, 124},
		{.Left, .Left, 48, 96},
		{.Right, .Right, 144, 96},
		{Side.Auto, .Top, 96, 68},
	}
	for c in cases {
		hide(&r.st)
		if !show(r, tip_cfg(anchor, c.side)) {
			testing.expect(t, false, "draw succeeds")
		}
		b := bounds(&r.st)
		testing.expect(t, b.w == 48 && b.h == 28, "panel sized to one line + padding + border")
		testing.expect(t, b.x == c.x && b.y == c.y, "panel centred on the requested side")
		testing.expect(t, r.st.placed_side == c.placed, "resolved side recorded")
		testing.expect(t, count_color_in(r, b, u32(r.th.tooltip_bg)) > 0, "tooltip fill painted")
		testing.expect(t, count_color_in(r, b, u32(r.th.tooltip_text)) > 0, "text painted")
		testing.expect(t, count_color_in(r, b, u32(r.th.border)) == 0, "a filled tooltip has no border")
	}
	// Auto near the top falls back to Bottom.
	hide(&r.st)
	testing.expect(t, show(r, tip_cfg({100, 10, 40, 20}, .Auto)))
	b := bounds(&r.st)
	testing.expect(t, r.st.placed_side == .Bottom, "Auto flips to Bottom at the top edge")
	testing.expect(t, b.y == 10 + 20 + GAP, "Auto fallback sits below the anchor")
}

@(test)
test_flip_on_every_edge :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	// Top near the top flips below the anchor.
	hide(&r.st)
	testing.expect(t, show(r, tip_cfg({100, 10, 40, 20}, .Top)))
	testing.expect(t, bounds(&r.st).y == 34, "Top flips to Bottom near the top edge")
	testing.expect(t, r.st.placed_side == .Bottom)
	// Bottom near the bottom flips above the anchor.
	hide(&r.st)
	testing.expect(t, show(r, tip_cfg({100, 200, 40, 20}, .Bottom)))
	b := bounds(&r.st)
	testing.expect(t, b.y + b.h == 200 - GAP, "Bottom flips to Top near the bottom edge")
	testing.expect(t, r.st.placed_side == .Top)
	// Left near the left edge flips right of the anchor.
	hide(&r.st)
	testing.expect(t, show(r, tip_cfg({10, 100, 40, 20}, .Left)))
	b = bounds(&r.st)
	testing.expect(t, b.x == 10 + 40 + GAP, "Left flips to Right near the left edge")
	testing.expect(t, r.st.placed_side == .Right)
	// Right near the right edge flips left of the anchor.
	hide(&r.st)
	testing.expect(t, show(r, tip_cfg({280, 100, 40, 20}, .Right)))
	b = bounds(&r.st)
	testing.expect(t, b.x + b.w == 280 - GAP, "Right flips to Left near the right edge")
	testing.expect(t, r.st.placed_side == .Left)
}

@(test)
test_narrow_and_tiny_canvas_clamping :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	// Anchor at the bottom-right corner: preferred side flips
	// or clamps, but bounds always stay inside the margins.
	hide(&r.st)
	testing.expect(t, show(r, tip_cfg({280, 220, 40, 20}, .Bottom)))
	testing.expect(t, inside_margins(r, bounds(&r.st)), "corner anchor stays inside margins")
	hide(&r.st)
	testing.expect(t, show(r, tip_cfg({295, 5, 40, 20}, .Right)))
	testing.expect(t, inside_margins(r, bounds(&r.st)), "edge anchor stays inside margins")
	// Narrow canvas: panel width caps to the canvas.
	r2 := rig_make(t, 90, 70)
	defer rig_free(r2)
	testing.expect(t, show(r2, tip_cfg({80, 60, 30, 20}, .Bottom)))
	b2 := bounds(&r2.st)
	testing.expect(t, b2.x >= 0 && b2.y >= 0 && b2.x + b2.w <= 90 && b2.y + b2.h <= 70, "narrow canvas bounds inside")
	testing.expect(t, b2.x >= EDGE_MARGIN && b2.x + b2.w <= 90 - EDGE_MARGIN, "narrow canvas keeps the edge margin")
	// Tiny canvas: still fully inside, never off-canvas.
	r3 := rig_make(t, 40, 30)
	defer rig_free(r3)
	testing.expect(t, show(r3, tip_cfg({30, 20, 20, 10}, .Bottom, "Hello world")))
	b3 := bounds(&r3.st)
	testing.expect(t, b3.x >= 0 && b3.y >= 0 && b3.x + b3.w <= 40 && b3.y + b3.h <= 30, "tiny canvas bounds inside")
}

@(test)
test_wrapping_and_line_cap :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	anchor := canvas.Rect{60, 100, 40, 20}
	// max_width 80 caps the inner width at 80-18=62px (~10
	// chars): "alpha beta" / "gamma" / "delta" / "epsilon".
	cfg := Config{
		text = "alpha beta gamma delta epsilon", anchor = anchor,
		side = .Top, max_width = 80,
	}
	testing.expect(t, show(r, cfg))
	b := bounds(&r.st)
	testing.expect(t, b.w == 80, "panel width capped at max_width")
	testing.expect(t, b.h == 2 + 2 * 4 + 4 * 18, "four wrapped lines of height")
	// Explicit newlines break lines and size to the longest
	// segment only (3 chars x 6px = 18 -> panel 36 wide).
	hide(&r.st)
	cfg2 := Config{text = "one\ntwo", anchor = anchor, side = .Top}
	testing.expect(t, show(r, cfg2))
	b = bounds(&r.st)
	testing.expect(t, b.w == 18 + 18, "newline segments size the panel")
	testing.expect(t, b.h == 2 + 2 * 4 + 2 * 18, "two explicit lines")
	// Default max_width caps a long single line at 260.
	hide(&r.st)
	long := "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
	cfg3 := Config{text = long, anchor = anchor, side = .Top}
	testing.expect(t, show(r, cfg3))
	testing.expect(t, bounds(&r.st).w == DEFAULT_MAX_WIDTH, "default max_width cap applies")
	// Many words never exceed MAX_LINES lines.
	hide(&r.st)
	many := "one two three four five six seven eight nine ten eleven twelve thirteen fourteen"
	cfg4 := Config{text = many, anchor = anchor, side = .Top, max_width = 80}
	testing.expect(t, show(r, cfg4))
	testing.expect(t, bounds(&r.st).h == 2 + 2 * 4 + MAX_LINES * 18, "line count capped at MAX_LINES")
}

@(test)
test_draw_unusable_inputs :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	anchor := canvas.Rect{100, 100, 40, 20}
	cfg := tip_cfg(anchor, .Top)
	// Armed but not yet promoted: draw paints nothing.
	arm(&r.st, anchor, "Hello", 0, 450)
	testing.expect(t, !draw(&r.st, rig_canvas(r), cfg, iface_of(r), r.th), "pre-delay draw paints nothing")
	_ = tick(&r.st, 450)
	// Broken text interface (nil procs).
	testing.expect(t, !draw(&r.st, rig_canvas(r), cfg, ui.Text_Iface{}, r.th), "nil text procs rejected")
	// Empty canvas dimensions / pixels.
	testing.expect(t, !draw(&r.st, canvas.Canvas{}, cfg, iface_of(r), r.th), "zero canvas rejected")
	// Empty tip text.
	cfg_empty := Config{text = "", anchor = anchor, side = .Top}
	testing.expect(t, !draw(&r.st, rig_canvas(r), cfg_empty, iface_of(r), r.th), "empty text rejected")
	// A good draw still works afterwards.
	testing.expect(t, draw(&r.st, rig_canvas(r), cfg, iface_of(r), r.th), "valid draw after failures")
	testing.expect(t, is_visible(&r.st), "failed draws keep visibility")
	// Pixel sanity: interior surface differs from the sentinel
	// background and text ink was laid down inside bounds.
	b := bounds(&r.st)
	testing.expect(t, count_color_in(r, b, u32(r.th.tooltip_text)) > 0, "text ink inside bounds")
	testing.expect(t, px_at(r, b.x + 2, b.y + b.h - 3) == u32(r.th.tooltip_bg) || count_color_in(r, b, u32(r.th.tooltip_bg)) > 0, "panel fill painted")
}

@(test)
test_extreme_anchor_saturation :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	// Anchors hand-built from i32 extremes must not overflow:
	// placement saturates, then clamps inside the canvas.
	for side in ([5]Side{.Auto, .Top, .Bottom, .Left, .Right}) {
		hide(&r.st)
		cfg := tip_cfg({max(i32) - 10, min(i32) + 10, max(i32), max(i32)}, side)
		if show(r, cfg) {
			b := bounds(&r.st)
			testing.expect(t, b.x >= 0 && b.y >= 0 && b.x + b.w <= r.w && b.y + b.h <= r.h, "extreme anchor stays in canvas")
		} else {
			testing.expect(t, false, "extreme anchor draw succeeds")
		}
	}
	hide(&r.st)
	cfg2 := tip_cfg({min(i32) + 10, max(i32) - 10, max(i32), max(i32)}, .Right)
	testing.expect(t, show(r, cfg2))
	b := bounds(&r.st)
	testing.expect(t, b.x >= 0 && b.y >= 0 && b.x + b.w <= r.w && b.y + b.h <= r.h, "mirrored extreme anchor stays in canvas")
}

@(test)
test_surface_coloured_tooltip_is_outlined :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	theme.init_plain(&r.th)
	testing.expect(t, show(r, tip_cfg({100, 100, 40, 20}, .Top)))
	b := bounds(&r.st)
	testing.expect(t, count_color_in(r, b, u32(r.th.border)) > 0, "plain tooltip has a border")
}
