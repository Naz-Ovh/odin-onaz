#+build !js
// Focus outline: a 2px ring 2px outside a control; a field takes a
// green border and a 1px ring instead. Painted against the ancestor
// clip, with prev-focus outset damage so
// focus gain/loss/move/removal/scroll/disable/theme/cancel
// transitions leave no ghost pixels. Incremental frames must
// match forced-full frames pixel for pixel.
package ui

import "core:strings"
import "core:testing"
import "onaz:gfx/canvas"
import theme "onaz:ui/theme"

// fp_field is a text field over a throwaway copy of value.
fp_field :: proc(ctx: ^Context, value: string, opts: Text_Field_Opts) {
	buf: [32]u8
	b := strings.builder_from_bytes(buf[:])
	strings.write_string(&b, value)
	_ = text_field(ctx, &b, opts)
}

@(test)
test_focus_outline_geometry_and_scale :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	shipped(r)
	draw :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8})
		_ = button(&r.ctx, "Ghost", {id = "g", kind = .Ghost})
		fp_field(&r.ctx, "x", {id = "f"})
		end(&r.ctx)
	}
	rig_frame(t, r, draw)
	th := &r.theme
	// Focus ghost button (first focusable): a 2px ring 2px outside
	// it, interior untouched (transparent over surface).
	h1, _ := dispatch(&r.ctx, Event(Key{code = .Tab, down = true}))
	testing.expect(t, h1, "tab to ghost")
	rig_frame(t, r, draw)
	g := r.ctx.nodes[find_id(&r.ctx, "g")].c_rect
	gx := g.x + g.w / 2
	testing.expect(t, px_at(r, gx, g.y - 4) == u32(th.focus), "ghost focus outer top pixel")
	testing.expect(t, px_at(r, gx, g.y - 3) == u32(th.focus), "ghost focus inner ring row")
	testing.expect(t, px_at(r, gx, g.y - 2) == u32(th.surface) && px_at(r, gx, g.y) == u32(th.surface), "ghost focus gap and edge clear")
	testing.expect(t, px_at(r, g.x - 4, g.y + g.h / 2) == u32(th.focus), "ghost focus outer left pixel")
	testing.expect(t, px_at(r, g.x - 3, g.y + g.h / 2) == u32(th.focus), "ghost focus left ring column")
	testing.expect(t, px_at(r, g.x - 1, g.y + g.h / 2) == u32(th.surface), "ghost focus left gap untouched")
	// Move focus to the field: ghost outline must be gone
	// (prev-focus outset damage), field outline centred.
	h2, _ := dispatch(&r.ctx, Event(Key{code = .Tab, down = true}))
	testing.expect(t, h2, "tab to field")
	rig_frame(t, r, draw)
	g2 := r.ctx.nodes[find_id(&r.ctx, "g")].c_rect
	f := r.ctx.nodes[find_id(&r.ctx, "f")].c_rect
	fx := f.x + f.w / 2
	testing.expect(t, px_at(r, gx, g2.y - 3) == u32(th.surface), "ghost outline cleared after focus move")
	testing.expect(t, px_at(r, gx, g2.y) == u32(th.surface), "ghost edge row restored after focus move")
	testing.expect(t, px_at(r, fx, f.y - 1) == u32(th.accent), "field focus outer top pixel")
	testing.expect(t, px_at(r, fx, f.y) == u32(th.accent), "field focus replaces border row")
	testing.expect(t, px_at(r, fx, f.y + 1) == u32(th.surface), "field focus never inward of border")
	testing.expect(t, px_at(r, f.x - 1, f.y + f.h / 2) == u32(th.accent), "field focus outer left pixel")
	testing.expect(t, px_at(r, f.x + f.w, f.y + f.h / 2) == u32(th.accent), "field focus outer right pixel")
	// Text and caret interior preserved: fake glyph block for
	// "x" starts at x+pad, baseline-centred.
	testing.expect(t, px_at(r, f.x + 10, f.y + 8) == u32(th.text), "field text glyphs intact under focus")
	// Scaled 2x (bw=2): a field takes exactly two device px outside
	// and two replacing the border, none further inward.
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 100, 100, 2000) == nil)
	draw(r)
	cm, fe := frame_end(&r.ctx)
	testing.expect(t, cm && fe == nil)
	testing.expect(t, context_present_ack(&r.ctx, true) == nil)
	fs := r.ctx.nodes[find_id(&r.ctx, "f")].c_rect
	fxs := fs.x + fs.w / 2
	testing.expect(t, px_at(r, fxs, fs.y - 2) == u32(th.accent), "scaled focus outer row -2")
	testing.expect(t, px_at(r, fxs, fs.y - 1) == u32(th.accent), "scaled focus outer row -1")
	testing.expect(t, px_at(r, fxs, fs.y) == u32(th.accent), "scaled focus border row 0")
	testing.expect(t, px_at(r, fxs, fs.y + 1) == u32(th.accent), "scaled focus border row 1")
	testing.expect(t, px_at(r, fxs, fs.y + 2) == u32(th.surface), "scaled focus never inward of border rows")
	testing.expect(t, px_at(r, fs.x - 2, fs.y + fs.h / 2) == u32(th.accent), "scaled focus outer col -2")
	testing.expect(t, px_at(r, fs.x + 2, fs.y + fs.h / 2) == u32(th.surface), "scaled focus left interior untouched")
	testing.expect(t, fs.h == 56, "scaled field height unchanged by focus paint")
}

focus_switch_draw :: proc(r: ^Rig) {
	column(&r.ctx, {id = "root", gap = 4, pad = 8})
	if r.step != 5 && r.step != 6 {
		fp_field(&r.ctx, "aa", {id = "f1"})
	}
	fp_field(&r.ctx, "bb", {id = "f2", disabled = r.step == 6})
	_ = button(&r.ctx, "B", {id = "b"})
	end(&r.ctx)
}

// Two-field oracle: incremental rig vs forced-full rig over
// focus gain, field-to-field-to-button moves, Escape, removal
// of the focused field, and disabling the focused field.
@(test)
test_focus_switch_pixel_oracle :: proc(t: ^testing.T) {
	a := rig_make(t)
	b := rig_make(t)
	defer rig_free(a)
	defer rig_free(b)
	shipped(a)
	shipped(b)
	for step in 0..<7 {
		a.step = step
		b.step = step
		if step >= 1 {
			for r in ([2]^Rig{a, b}) {
				if step == 4 {
					eh, _ := dispatch(&r.ctx, Event(Key{code = .Escape, down = true}))
					testing.expect(t, eh, "escape clears focus")
				} else if step != 6 {
					th, _ := dispatch(&r.ctx, Event(Key{code = .Tab, down = true}))
					testing.expect(t, th, "tab moves focus")
				}
			}
		}
		testing.expect(t, frame_begin(&a.ctx, rig_canvas(a), 200, 200, 1000) == nil)
		focus_switch_draw(a)
		ca, ea := frame_end(&a.ctx)
		testing.expect(t, ca && ea == nil, "incremental focus frame commits")
		testing.expect(t, context_present_ack(&a.ctx, true) == nil)
		for i in 0..<len(b.pixels) {
			b.pixels[i] = 0xDEADBEEF
		}
		testing.expect(t, frame_begin(&b.ctx, rig_canvas(b), 200, 200, 1000) == nil)
		testing.expect(t, context_damage_all(&b.ctx) == nil)
		focus_switch_draw(b)
		cb, eb := frame_end(&b.ctx)
		testing.expect(t, cb && eb == nil, "forced focus frame commits")
		testing.expect(t, context_present_ack(&b.ctx, true) == nil)
		mismatch := 0
		for i in 0..<len(a.pixels) {
			if a.pixels[i] != b.pixels[i] {
				mismatch += 1
			}
		}
		testing.expect(t, mismatch == 0, "focus transitions: incremental == forced")
		th := &a.theme
		if step == 2 {
			// Focus moved f1 -> f2: f1 outline fully restored.
			f1 := a.ctx.nodes[find_id(&a.ctx, "f1")].c_rect
			f2 := a.ctx.nodes[find_id(&a.ctx, "f2")].c_rect
			testing.expect(t, px_at(a, f1.x + f1.w / 2, f1.y - 1) == u32(th.surface), "f1 outer pixel restored after move")
			testing.expect(t, px_at(a, f1.x + f1.w / 2, f1.y) == u32(th.line_strong), "f1 border row restored after move")
			testing.expect(t, px_at(a, f2.x + f2.w / 2, f2.y - 1) == u32(th.accent), "f2 outer pixel focused after move")
		}
		if step == 4 {
			f1 := a.ctx.nodes[find_id(&a.ctx, "f1")].c_rect
			f2 := a.ctx.nodes[find_id(&a.ctx, "f2")].c_rect
			testing.expect(t, px_at(a, f1.x + f1.w / 2, f1.y - 1) == u32(th.surface), "f1 outer pixel clear after escape")
			testing.expect(t, px_at(a, f2.x + f2.w / 2, f2.y - 1) == u32(th.surface), "f2 outer pixel clear after escape")
		}
		if step == 6 {
			// Focused field disabled by the app: focus repaired
			// away, outline gone, neutral disabled border.
			f2 := a.ctx.nodes[find_id(&a.ctx, "f2")].c_rect
			testing.expect(t, px_at(a, f2.x + f2.w / 2, f2.y - 1) == u32(th.surface), "disabled field outer pixel cleared")
			testing.expect(t, px_at(a, f2.x + f2.w / 2, f2.y) == over(th.surface, faded(th.line_strong)), "disabled field border neutral")
		}
	}
}

// The outline respects ancestor/scroll clipping: scrolled so
// the focused field pokes above the viewport, the outer stroke
// above the field must not paint outside the viewport, while
// the parts inside the clip still paint.
@(test)
test_focus_outline_scroll_clipped :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	shipped(r)
	draw :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8})
		scroll_area(&r.ctx, {id = "view", grow = 1})
		column(&r.ctx, {id = "content", pad = 0, gap = 8})
		fp_field(&r.ctx, "x", {id = "sf"})
		for i in 0..<8 {
			_ = button(&r.ctx, "row", {id = fmt_id(i)})
		}
		end(&r.ctx)
		end(&r.ctx)
		end(&r.ctx)
	}
	rig_frame(t, r, draw)
	th := &r.theme
	// Tabs: scroll area itself is focusable, then the field.
	for _ in 0..<2 {
		h, _ := dispatch(&r.ctx, Event(Key{code = .Tab, down = true}))
		testing.expect(t, h, "tab toward scrolled field")
	}
	testing.expect(t, r.ctx.focus_idx == find_id(&r.ctx, "sf"), "scrolled field focused")
	// Scroll the content up 12px directly (same state wheel
	// dispatch maintains), then repaint incrementally.
	vi := find_id(&r.ctx, "view")
	r.ctx.nodes[vi].scroll_y = 12
	rig_frame(t, r, draw)
	vp := r.ctx.nodes[find_id(&r.ctx, "view")].c_rect
	sf := r.ctx.nodes[find_id(&r.ctx, "sf")].c_rect
	testing.expect(t, sf.y < vp.y && sf.y + sf.h > vp.y, "field partially above viewport")
	midx := sf.x + sf.w / 2
	testing.expect(t, px_at(r, midx, vp.y - 1) == u32(th.surface), "outline clipped above viewport")
	testing.expect(t, px_at(r, midx, sf.y + sf.h) == u32(th.accent), "bottom outline pixel inside viewport paints")
	testing.expect(t, px_at(r, midx, sf.y + sf.h - 1) == u32(th.accent), "bottom border row inside viewport paints")
	testing.expect(t, px_at(r, midx, sf.y + sf.h + 1) != u32(th.accent), "no focus pixel below bottom outline")
}

// Cancelled presents and theme changes leave no outline ghosts:
// retained damage repaints the outset on the next frame, and a
// theme swap repaints outer pixels in the new focus tone, then
// clears them on focus loss.
@(test)
test_focus_cancel_and_theme_no_ghost :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	shipped(r)
	draw :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8})
		fp_field(&r.ctx, "hi", {id = "f"})
		_ = button(&r.ctx, "B", {id = "b"})
		end(&r.ctx)
	}
	manual_frame :: proc(t: ^testing.T, r: ^Rig, present: bool) {
		testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil)
		draw(r)
		cm, fe := frame_end(&r.ctx)
		testing.expect(t, cm && fe == nil, "manual frame commits")
		testing.expect(t, context_present_ack(&r.ctx, present) == nil, "ack settles")
	}
	rig_frame(t, r, draw)
	th := &r.theme
	_, _ = dispatch(&r.ctx, Event(Key{code = .Tab, down = true}))
	manual_frame(t, r, false) // cancelled present retains damage
	f := r.ctx.nodes[find_id(&r.ctx, "f")].c_rect
	fx := f.x + f.w / 2
	testing.expect(t, px_at(r, fx, f.y - 1) == u32(th.accent), "focused outline painted (cancelled frame)")
	manual_frame(t, r, true) // repaint retained damage
	testing.expect(t, px_at(r, fx, f.y - 1) == u32(th.accent), "focused outline survives cancel+repaint")
	// Lose focus, cancel that present too: outset must clear.
	eh, _ := dispatch(&r.ctx, Event(Key{code = .Escape, down = true}))
	testing.expect(t, eh, "escape handled")
	manual_frame(t, r, false)
	manual_frame(t, r, true)
	testing.expect(t, px_at(r, fx, f.y - 1) == u32(th.surface), "outline cleared after focus loss + cancel")
	testing.expect(t, px_at(r, fx, f.y) == u32(th.line_strong), "border row neutral after focus loss + cancel")
	// Theme swap while focused: damage-all with new green, then
	// focus loss clears in the new palette.
	_, _ = dispatch(&r.ctx, Event(Key{code = .Tab, down = true}))
	theme.init_dark(&r.theme)
	testing.expect(t, context_theme_changed(&r.ctx) == nil)
	rig_frame(t, r, draw)
	testing.expect(t, px_at(r, fx, f.y - 1) == u32(th.accent), "dark focus outline after theme change")
	testing.expect(t, u32(th.focus) == 0xff_9c_d3_af, "dark focus is bright green")
	eh2, _ := dispatch(&r.ctx, Event(Key{code = .Escape, down = true}))
	testing.expect(t, eh2, "escape in dark handled")
	rig_frame(t, r, draw)
	testing.expect(t, px_at(r, fx, f.y - 1) == u32(th.surface), "dark outline outer pixel cleared on focus loss")
	testing.expect(t, u32(th.surface) == 0xff_19_1e_1b, "dark surface constant")
}

// Unchanged focused outline must add zero damage: a stable idle
// frame commits with an empty damage set and nothing to ack.
// Real transitions (gain, move, loss, clip/scroll move, theme
// swap via its full damage) still damage the actual old/new
// outset regions.
@(test)
test_focus_idle_no_damage_and_transitions :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	shipped(r)
	draw :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", gap = 4, pad = 8})
		fp_field(&r.ctx, "hi", {id = "f"})
		fp_field(&r.ctx, "yo", {id = "f2"})
		end(&r.ctx)
	}
	// One manual frame; returns the damage-rect count snapshot
	// taken after frame_end, before any ack.
	frame_damage_n :: proc(t: ^testing.T, r: ^Rig) -> int {
		testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil)
		draw(r)
		cm, fe := frame_end(&r.ctx)
		testing.expect(t, cm && fe == nil, "idle-test frame commits")
		n := len(canvas.damage_rects(&r.ctx.damage))
		if context_needs_ack(&r.ctx) {
			testing.expect(t, context_present_ack(&r.ctx, true) == nil)
		}
		return n
	}
	rig_frame(t, r, draw)
	th := &r.theme
	testing.expect(t, frame_damage_n(t, r) == 0, "unfocused idle frame adds no damage")
	_, _ = dispatch(&r.ctx, Event(Key{code = .Tab, down = true}))
	testing.expect(t, r.ctx.focus_idx == find_id(&r.ctx, "f"), "first field focused")
	testing.expect(t, frame_damage_n(t, r) > 0, "focus gain damages outline outset")
	f := r.ctx.nodes[find_id(&r.ctx, "f")].c_rect
	testing.expect(t, px_at(r, f.x + f.w / 2, f.y - 1) == u32(th.accent), "focused outer pixel painted")
	testing.expect(t, frame_damage_n(t, r) == 0, "unchanged focused outline: idle frame damage empty")
	testing.expect(t, frame_damage_n(t, r) == 0, "stable idle stays empty frame after frame")
	testing.expect(t, px_at(r, f.x + f.w / 2, f.y - 1) == u32(th.accent), "outline pixels retained in idle")
	// Move focus to the second field: transition damages both.
	_, _ = dispatch(&r.ctx, Event(Key{code = .Tab, down = true}))
	testing.expect(t, frame_damage_n(t, r) > 0, "focus move damages old+new outset")
	f2 := r.ctx.nodes[find_id(&r.ctx, "f2")].c_rect
	testing.expect(t, px_at(r, f.x + f.w / 2, f.y - 1) == u32(th.surface), "old field outer cleared on move")
	testing.expect(t, px_at(r, f2.x + f2.w / 2, f2.y - 1) == u32(th.accent), "new field outer painted on move")
	testing.expect(t, frame_damage_n(t, r) == 0, "idle again after move")
	// Lose focus: old outset damaged exactly once, then idle.
	eh, _ := dispatch(&r.ctx, Event(Key{code = .Escape, down = true}))
	testing.expect(t, eh, "escape handled")
	testing.expect(t, frame_damage_n(t, r) > 0, "focus loss damages old outset")
	testing.expect(t, px_at(r, f2.x + f2.w / 2, f2.y - 1) == u32(th.surface), "outer cleared on loss")
	testing.expect(t, frame_damage_n(t, r) == 0, "idle after loss adds nothing")
	// Theme swap: context_theme_changed full damage paints the
	// outline in the new palette; the following idle is empty.
	_, _ = dispatch(&r.ctx, Event(Key{code = .Tab, down = true}))
	testing.expect(t, frame_damage_n(t, r) > 0, "refocus after loss damages outset")
	theme.init_dark(&r.theme)
	testing.expect(t, context_theme_changed(&r.ctx) == nil)
	testing.expect(t, frame_damage_n(t, r) > 0, "theme change full damage repaints outline")
	testing.expect(t, px_at(r, f.x + f.w / 2, f.y - 1) == u32(th.accent), "dark outline after theme swap")
	testing.expect(t, frame_damage_n(t, r) == 0, "idle in new theme adds nothing")
}

// Scroll/clip transition on a focused field: moving the rect
// (scroll) damages old+new outset; idle after settling is empty.
@(test)
test_focus_scroll_transition_then_idle :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	shipped(r)
	draw :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8})
		scroll_area(&r.ctx, {id = "view", grow = 1})
		column(&r.ctx, {id = "content", pad = 0})
		fp_field(&r.ctx, "x", {id = "sf"})
		for i in 0..<8 {
			_ = button(&r.ctx, "row", {id = fmt_id(i)})
		}
		end(&r.ctx)
		end(&r.ctx)
		end(&r.ctx)
	}
	frame_damage_n :: proc(t: ^testing.T, r: ^Rig) -> int {
		testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil)
		draw(r)
		cm, fe := frame_end(&r.ctx)
		testing.expect(t, cm && fe == nil, "scroll-test frame commits")
		n := len(canvas.damage_rects(&r.ctx.damage))
		if context_needs_ack(&r.ctx) {
			testing.expect(t, context_present_ack(&r.ctx, true) == nil)
		}
		return n
	}
	rig_frame(t, r, draw)
	for _ in 0..<2 {
		h, _ := dispatch(&r.ctx, Event(Key{code = .Tab, down = true}))
		testing.expect(t, h, "tab toward scrolled field")
	}
	testing.expect(t, r.ctx.focus_idx == find_id(&r.ctx, "sf"), "field focused")
	testing.expect(t, frame_damage_n(t, r) > 0, "focus gain damages outset")
	testing.expect(t, frame_damage_n(t, r) == 0, "focused scrolled field idle is empty")
	vi := find_id(&r.ctx, "view")
	r.ctx.nodes[vi].scroll_y = 12
	testing.expect(t, frame_damage_n(t, r) > 0, "scroll move damages old+new outset")
	testing.expect(t, frame_damage_n(t, r) == 0, "idle after scroll settle is empty")
}

// Pointer clicks on non-text controls (nav rows, buttons) keep
// keyboard focus without painting the focus outline (:focus-visible).
// Keyboard Tab shows the outline; clicking a text field keeps its
// outline; clicking back to a nav row clears the old outline cleanly.
@(test)
test_focus_outline_pointer_hidden :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	shipped(r)
	draw :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", gap = 6, pad = 8})
		_ = nav_row(&r.ctx, "Compressed", canvas.Icon(0), true, {id = "nav"})
		_ = button(&r.ctx, "Go", {id = "btn", kind = .Default})
		fp_field(&r.ctx, "x", {id = "fld"})
		end(&r.ctx)
	}
	rig_frame(t, r, draw)
	th := &r.theme
	nav_idx := find_id(&r.ctx, "nav")
	nav_r := r.ctx.nodes[nav_idx].c_rect
	nx, ny := nav_r.x + nav_r.w / 2, nav_r.y + nav_r.h / 2
	_, _ = dispatch(&r.ctx, Event(Pointer_Down{x = nx, y = ny, button = 1, time_ms = 10}))
	_, _ = dispatch(&r.ctx, Event(Pointer_Up{x = nx, y = ny, button = 1, time_ms = 20}))
	_, _ = dispatch(&r.ctx, Event(Pointer_Move{x = 1, y = 1}))
	rig_frame(t, r, draw)
	testing.expect_value(t, r.ctx.focus_idx, nav_idx)
	testing.expect(t, !r.ctx.focus_visible, "pointer click keeps focus_visible false")
	testing.expect(t, px_at(r, nx, nav_r.y - 3) == u32(th.surface), "no outer focus ring on pointer-clicked nav row")

	// Tab reveals focus outline on the next widget (btn).
	btn_idx := find_id(&r.ctx, "btn")
	_, _ = dispatch(&r.ctx, Event(Key{code = .Tab, down = true}))
	rig_frame(t, r, draw)
	testing.expect_value(t, r.ctx.focus_idx, btn_idx)
	testing.expect(t, r.ctx.focus_visible, "tab turns focus_visible true")
	btn_r := r.ctx.nodes[btn_idx].c_rect
	testing.expect(t, px_at(r, btn_r.x + btn_r.w / 2, btn_r.y - 3) == u32(th.focus), "tab paints focus ring on button")

	// Clicking nav row clears the old button ring and paints no ring on nav.
	_, _ = dispatch(&r.ctx, Event(Pointer_Down{x = nx, y = ny, button = 1, time_ms = 100}))
	_, _ = dispatch(&r.ctx, Event(Pointer_Up{x = nx, y = ny, button = 1, time_ms = 110}))
	_, _ = dispatch(&r.ctx, Event(Pointer_Move{x = 1, y = 1}))
	rig_frame(t, r, draw)
	testing.expect_value(t, r.ctx.focus_idx, nav_idx)
	testing.expect(t, px_at(r, btn_r.x + btn_r.w / 2, btn_r.y - 3) == u32(th.surface), "old button focus ring cleared on pointer click")
	testing.expect(t, px_at(r, nx, nav_r.y - 3) == u32(th.surface), "nav row still has no focus ring after pointer click")

	// Clicking a text_field still shows its focus outline.
	fld_idx := find_id(&r.ctx, "fld")
	fld_r := r.ctx.nodes[fld_idx].c_rect
	fx, fy := fld_r.x + fld_r.w / 2, fld_r.y + fld_r.h / 2
	_, _ = dispatch(&r.ctx, Event(Pointer_Down{x = fx, y = fy, button = 1, time_ms = 200}))
	_, _ = dispatch(&r.ctx, Event(Pointer_Up{x = fx, y = fy, button = 1, time_ms = 210}))
	rig_frame(t, r, draw)
	testing.expect_value(t, r.ctx.focus_idx, fld_idx)
	testing.expect(t, px_at(r, fx, fld_r.y - 1) == u32(th.accent), "text field shows focus outline on pointer click")
}
