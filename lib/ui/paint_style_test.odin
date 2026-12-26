#+build !js
// Precision Compact visual regression probes: shipped default
// metrics/colours, crisp edges, thin progress, real check mark,
// focus band, baseline accuracy, clicks, incremental == forced.
package ui

import "core:testing"
import "onaz:gfx/canvas"
import theme "onaz:ui/theme"

// shipped restores the built-in defaults on a rig. rig_make pins
// the original explicit metrics for the older exact-rect tests;
// these probes exercise what callers get from theme.init.
shipped :: proc(r: ^Rig) {
	theme.init(&r.theme)
}

// faded is a colour as a disabled control records it: at 45%.
faded :: proc(c: canvas.Color) -> canvas.Color {
	out: u32
	for shift := u32(0); shift < 32; shift += 8 {
		out |= ((u32(c) >> shift & 0xff) * DISABLED_OPACITY + 127) / 255 << shift
	}
	return canvas.Color(out)
}

// over is the pixel a translucent colour leaves on an opaque one.
over :: proc(under, c: canvas.Color) -> u32 {
	px := [1]u32{u32(under)}
	cv := canvas.Canvas{pixels = px[:], width = 1, height = 1, stride = 1, clip = {0, 0, 1, 1}}
	canvas.fill_rect(&cv, {0, 0, 1, 1}, c)
	return px[0]
}

px_at :: proc(r: ^Rig, x: i32, y: i32) -> u32 {
	return r.pixels[int(y) * 200 + int(x)]
}

count_px :: proc(r: ^Rig, rect: canvas.Rect, col: canvas.Color) -> int {
	n := 0
	for yy in rect.y..<rect.y + rect.h {
		for xx in rect.x..<rect.x + rect.w {
			if px_at(r, xx, yy) == u32(col) {
				n += 1
			}
		}
	}
	return n
}

@(test)
test_precision_default_metrics_and_baseline :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	shipped(r)
	draw :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8, gap = 8})
		label(&r.ctx, "Label", {id = "lab"})
		_ = button(&r.ctx, "B", {id = "btn"})
		_ = text_field(&r.ctx, rig_text(r, "x"), {id = "fld"})
		on := false
		_ = checkbox(&r.ctx, "c", &on, {id = "chk"})
		progress(&r.ctx, 0.5, {id = "prg"})
		end(&r.ctx)
	}
	rig_frame(t, r, draw)
	btn := r.ctx.nodes[find_id(&r.ctx, "btn")]
	fld := r.ctx.nodes[find_id(&r.ctx, "fld")]
	chk := r.ctx.nodes[find_id(&r.ctx, "chk")]
	lab := r.ctx.nodes[find_id(&r.ctx, "lab")]
	prg := r.ctx.nodes[find_id(&r.ctx, "prg")]
	testing.expect(t, btn.c_rect.h == 24, "button nominal 24px height")
	testing.expect(t, fld.c_rect.h == 28, "field nominal 28px height")
	testing.expect(t, chk.c_rect.h == 24, "checkbox nominal 24px height")
	testing.expect(t, lab.c_rect.h == 23, "label height follows real line metrics")
	testing.expect(t, prg.c_rect.h == 6, "progress slot is the 6px bar")
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 100, 100, 2000) == nil)
	draw(r)
	cm, fe := frame_end(&r.ctx)
	testing.expect(t, cm && fe == nil)
	testing.expect(t, context_present_ack(&r.ctx, true) == nil)
	testing.expect(t, r.ctx.nodes[find_id(&r.ctx, "btn")].c_rect.h == 48, "scaled nominal height 48px")
	shipped(r)
	draw_row :: proc(r: ^Rig) {
		row(&r.ctx, {id = "bar", gap = -1, pad = 8})
		_ = button(&r.ctx, "A", {id = "b1"})
		_ = button(&r.ctx, "B", {id = "b2"})
		end(&r.ctx)
	}
	rig_frame(t, r, draw_row)
	b1 := r.ctx.nodes[find_id(&r.ctx, "b1")]
	b2 := r.ctx.nodes[find_id(&r.ctx, "b2")]
	testing.expect(t, b2.c_rect.x - b1.c_rect.x - b1.c_rect.w == 8, "default gap is 8px")
	r.ctx.scale = 1000
	st := text_style(&r.ctx, false)
	testing.expect(t, baseline_for(&r.ctx, {5, 7, 100, 24}, st) == 21, "baseline centred 24px rect")
	testing.expect(t, baseline_for(&r.ctx, {5, 7, 100, 25}, st) == 22, "baseline odd-extra-pixel rect")
	testing.expect(t, baseline_for(&r.ctx, {5, 7, 100, 10}, st) == 17, "baseline never above ascent")
	r.ctx.scale = 2000
	st2 := text_style(&r.ctx, false)
	testing.expect(t, baseline_for(&r.ctx, {0, 0, 100, 48}, st2) == 28, "baseline scaled 2x")
}

@(test)
test_precision_button_edges :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	shipped(r)
	draw :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8, gap = 8})
		_ = button(&r.ctx, "Save", {id = "pri", kind = .Primary})
		_ = button(&r.ctx, "Cancel", {id = "def"})
		_ = button(&r.ctx, "Apply", {id = "dis", disabled = true})
		label(&r.ctx, "Label", {id = "lab"})
		end(&r.ctx)
	}
	rig_frame(t, r, draw)
	th := &r.theme
	pri := r.ctx.nodes[find_id(&r.ctx, "pri")].c_rect
	def := r.ctx.nodes[find_id(&r.ctx, "def")].c_rect
	dis := r.ctx.nodes[find_id(&r.ctx, "dis")].c_rect
	lab := r.ctx.nodes[find_id(&r.ctx, "lab")].c_rect
	midx := pri.x + pri.w / 2
	testing.expect(t, px_at(r, pri.x + 2, pri.y + 2) == u32(th.accent), "primary interior is accent")
	testing.expect(t, px_at(r, midx, pri.y) == u32(th.accent), "primary top row is accent")
	testing.expect(t, px_at(r, midx, pri.y + pri.h - 1) == u32(th.accent), "primary bottom row is outlined with the fill")
	testing.expect(t, px_at(r, midx, pri.y + pri.h - 1) != u32(shade(th.accent, 3, 4)), "primary bottom has no darker tone")
	defx := def.x + def.w / 2
	testing.expect(t, px_at(r, defx, def.y) == u32(th.line_strong), "default top border 1px")
	testing.expect(t, px_at(r, defx, def.y + def.h - 1) == u32(th.border_bottom), "default bottom border tone")
	testing.expect(t, px_at(r, def.x + 4, def.y + 4) == u32(th.surface), "default interior surface")
	testing.expect(t, px_at(r, defx, def.y + 1) == u32(th.surface), "no inner line under default border")
	disx := dis.x + dis.w / 2
	testing.expect(t, px_at(r, dis.x + 4, dis.y + 4) == over(th.surface, faded(th.control_bg)), "disabled interior is the faded button")
	testing.expect(t, px_at(r, disx, dis.y) == over(th.surface, faded(th.line_strong)), "disabled top border")
	testing.expect(t, px_at(r, disx, dis.y + dis.h - 1) == over(th.surface, faded(th.line_strong)), "disabled bottom uniform")
	testing.expect(t, px_at(r, lab.x + lab.w - 2, lab.y + 1) == u32(th.surface), "label transparent over surface")
}

@(test)
test_precision_checkbox_progress_field :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	shipped(r)
	draw :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8, gap = 8})
		on, off, dis := true, false, true
		_ = checkbox(&r.ctx, "On", &on, {id = "on"})
		_ = checkbox(&r.ctx, "Off", &off, {id = "off"})
		_ = checkbox(&r.ctx, "Dis", &dis, {id = "dis", disabled = true})
		progress(&r.ctx, 0.5, {id = "prg"})
		_ = text_field(&r.ctx, rig_text(r, "name"), {id = "fld"})
		end(&r.ctx)
	}
	rig_frame(t, r, draw)
	th := &r.theme
	on := r.ctx.nodes[find_id(&r.ctx, "on")].c_rect
	off := r.ctx.nodes[find_id(&r.ctx, "off")].c_rect
	dis := r.ctx.nodes[find_id(&r.ctx, "dis")].c_rect
	prg := r.ctx.nodes[find_id(&r.ctx, "prg")].c_rect
	fld := r.ctx.nodes[find_id(&r.ctx, "fld")].c_rect
	box_of :: proc(rect: canvas.Rect) -> (i32, i32) {
		return rect.x + 8, rect.y + (rect.h - 16) / 2
	}
	bx, by := box_of(on)
	testing.expect(t, px_at(r, bx + 3, by + 3) == u32(th.accent), "checked box accent fill")
	mark_n := 0
	for yy in by..<by + 16 {
		for xx in bx..<bx + 16 {
			if px_at(r, xx, yy) == u32(th.accent_text) {
				mark_n += 1
			}
		}
	}
	testing.expect(t, mark_n > 0, "real check mark pixels in checked box")
	testing.expect(t, px_at(r, bx + 8, by + 15) == u32(th.accent), "checked box bottom is the fill")
	bx2, by2 := box_of(off)
	testing.expect(t, px_at(r, bx2 + 3, by2 + 3) == u32(th.surface), "unchecked box surface fill")
	testing.expect(t, px_at(r, bx2 + 8, by2) == u32(th.control_outline), "unchecked box border tone")
	bx3, by3 := box_of(dis)
	testing.expect(t, px_at(r, bx3 + 3, by3 + 3) == over(th.surface, faded(th.accent)), "disabled checked box fill")
	dmark_n := 0
	for yy in by3..<by3 + 16 {
		for xx in bx3..<bx3 + 16 {
			if px_at(r, xx, yy) == over(canvas.Color(over(th.surface, faded(th.accent))), faded(th.accent_text)) {
				dmark_n += 1
			}
		}
	}
	testing.expect(t, dmark_n > 0, "disabled check mark in disabled tone")
	bar_y := prg.y + (prg.h - 4) / 2
	testing.expect(t, px_at(r, prg.x + 2, bar_y + 1) == u32(th.accent), "progress fill is accent")
	testing.expect(t, px_at(r, prg.x + prg.w - 3, bar_y + 1) == u32(th.track), "progress track right of fill")
	testing.expect(t, px_at(r, prg.x + 2, prg.y - 1) == u32(th.surface), "above the progress bar is container surface")
	testing.expect(t, px_at(r, prg.x + 2, prg.y + prg.h) == u32(th.surface), "below the progress bar is surface")
	fx := fld.x + fld.w / 2
	testing.expect(t, px_at(r, fx, fld.y) == u32(th.line_strong), "field top border")
	testing.expect(t, px_at(r, fx, fld.y + fld.h - 1) == u32(th.border_bottom), "field bottom border tone")
	// Focusables in this draw: on, off, fld (disabled skipped).
	for _ in 0..<3 {
		h, _ := dispatch(&r.ctx, Event(Key{code = .Tab, down = true}))
		testing.expect(t, h, "tab handled toward field")
	}
	testing.expect(t, r.ctx.focus_idx == find_id(&r.ctx, "fld"), "field focused after tabs")
	rig_frame(t, r, draw)
	fld2 := r.ctx.nodes[find_id(&r.ctx, "fld")].c_rect
	fx2 := fld2.x + fld2.w / 2
	focus_n := 0
	for yy in fld2.y..<fld2.y + fld2.h {
		for xx in fld2.x..<fld2.x + fld2.w {
			if px_at(r, xx, yy) == u32(th.accent) {
				focus_n += 1
			}
		}
	}
	testing.expect(t, px_at(r, fx2, fld2.y) == u32(th.accent), "focused field border row replaced by focus tone")
	testing.expect(t, px_at(r, fx2, fld2.y - 1) == u32(th.accent), "focus stroke outer pixel above field")
	testing.expect(t, px_at(r, fx2, fld2.y + fld2.h) == u32(th.accent), "focus stroke outer pixel below field")
	testing.expect(t, px_at(r, fx2, fld2.y + fld2.h - 1) == u32(th.accent), "focused field bottom border row")
	testing.expect(t, px_at(r, fx2, fld2.y + 1) == u32(th.surface), "no focus pixel inward of border row")
	testing.expect(t, px_at(r, fx2, fld2.y + fld2.h - 2) == u32(th.surface), "no focus pixel inward of bottom border row")
	testing.expect(t, focus_n > 40, "focus border+band+caret pixels present")
}

step_draw :: proc(r: ^Rig) {
	on := r.step >= 1
	column(&r.ctx, {id = "root", pad = 8, gap = 8})
	_ = button(&r.ctx, "Save", {id = "pri", kind = .Primary})
	_ = checkbox(&r.ctx, "check", &on, {id = "chk"})
	progress(&r.ctx, f32(0.25) + f32(r.step) * f32(0.25), {id = "prg"})
	_ = text_field(&r.ctx, rig_text(r, "zz"), {id = "fld"})
	scroll_area(&r.ctx, {id = "view", grow = 1})
	column(&r.ctx, {id = "content", pad = 0, gap = 0})
	for i in 0..<6 {
		_ = button(&r.ctx, "row", {id = fmt_id(i)})
	}
	end(&r.ctx)
	end(&r.ctx)
	end(&r.ctx)
}

@(test)
test_precision_incremental_vs_forced_and_hits :: proc(t: ^testing.T) {
	a := rig_make(t)
	b := rig_make(t)
	defer rig_free(a)
	defer rig_free(b)
	shipped(a)
	shipped(b)
	for step in 0..<3 {
		a.step = step
		b.step = step
		if step == 1 {
			for r in ([2]^Rig{a, b}) {
				for _ in 0..<2 {
					h, _ := dispatch(&r.ctx, Event(Key{code = .Tab, down = true}))
					testing.expect(t, h, "script tab")
				}
				vi := find_id(&r.ctx, "view")
				vx, vy := center_of(r.ctx.nodes[vi].c_rect)
				wh, _ := dispatch(&r.ctx, Event(Pointer_Wheel{x = vx, y = vy, dy = 90}))
				testing.expect(t, wh, "script wheel")
			}
		}
		testing.expect(t, frame_begin(&a.ctx, rig_canvas(a), 200, 200, 1000) == nil)
		step_draw(a)
		ca, ea := frame_end(&a.ctx)
		testing.expect(t, ca && ea == nil, "incremental frame commits")
		testing.expect(t, context_present_ack(&a.ctx, true) == nil)
		for i in 0..<len(b.pixels) {
			b.pixels[i] = 0xDEADBEEF
		}
		testing.expect(t, frame_begin(&b.ctx, rig_canvas(b), 200, 200, 1000) == nil)
		testing.expect(t, context_damage_all(&b.ctx) == nil)
		step_draw(b)
		cb, eb := frame_end(&b.ctx)
		testing.expect(t, cb && eb == nil, "forced frame commits")
		testing.expect(t, context_present_ack(&b.ctx, true) == nil)
		mismatch := 0
		for i in 0..<len(a.pixels) {
			if a.pixels[i] != b.pixels[i] {
				mismatch += 1
			}
		}
		testing.expect(t, mismatch == 0, "incremental pixels equal forced-full pixels (precision skin)")
	}
	clicks := 0
	hit_frame :: proc(t: ^testing.T, r: ^Rig, clicks: ^int) {
		testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil)
		column(&r.ctx, {id = "root", pad = 8, gap = 8})
		c := button(&r.ctx, "Go", {id = "go"})
		if c {
			clicks^ += 1
		}
		v := false
		_ = checkbox(&r.ctx, "agree", &v, {id = "c"})
		end(&r.ctx)
		cm, fe := frame_end(&r.ctx)
		testing.expect(t, cm && fe == nil)
		if context_needs_ack(&r.ctx) {
			testing.expect(t, context_present_ack(&r.ctx, true) == nil)
		}
	}
	hit_frame(t, a, &clicks)
	bi := find_id(&a.ctx, "go")
	cx, cy := center_of(a.ctx.nodes[bi].c_rect)
	click(t, a, cx, cy)
	hit_frame(t, a, &clicks)
	hit_frame(t, a, &clicks)
	testing.expect(t, clicks == 1, "button fires once with shipped metrics")
	ci := find_id(&a.ctx, "c")
	cx2, cy2 := center_of(a.ctx.nodes[ci].c_rect)
	click(t, a, cx2, cy2)
	testing.expect(t, frame_begin(&a.ctx, rig_canvas(a), 200, 200, 1000) == nil)
	column(&a.ctx, {id = "root", pad = 8, gap = 8})
	_ = button(&a.ctx, "Go", {id = "go"})
	vv := false
	_ = checkbox(&a.ctx, "agree", &vv, {id = "c"})
	end(&a.ctx)
	cm2, fe2 := frame_end(&a.ctx)
	testing.expect(t, cm2 && fe2 == nil)
	testing.expect(t, context_present_ack(&a.ctx, true) == nil)
	testing.expect(t, vv, "checkbox toggles with shipped metrics")
}

@(test)
test_precision_paint_no_alloc :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	shipped(r)
	draw :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8, gap = 8})
		_ = button(&r.ctx, "Save", {id = "pri", kind = .Primary})
		on := true
		_ = checkbox(&r.ctx, "check", &on, {id = "chk"})
		progress(&r.ctx, 0.5, {id = "prg"})
		_ = text_field(&r.ctx, rig_text(r, "zz"), {id = "fld"})
		end(&r.ctx)
	}
	rig_frame(t, r, draw)
	// Force damage so the guarded frame actually paints (an
	// unchanged frame has no damage and nothing to ack).
	testing.expect(t, context_damage_all(&r.ctx) == nil)
	g: Counting_Guard
	ls_guard_install(&g)
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil)
	draw(r)
	cm, fe := frame_end(&r.ctx)
	testing.expect(t, cm && fe == nil, "guarded frame commits")
	testing.expect(t, context_present_ack(&r.ctx, true) == nil)
	calls := ls_guard_done(&g)
	testing.expect(t, calls == 0, "precision paint/layout made no heap or temp allocations")
}

// R2: primary hover is a distinct subtle tint, the focus band
// contrasts directly against the primary fill, and a disabled
// primary is flat neutral with no accent anywhere in its rect.
@(test)
test_precision_primary_hover_focus_disabled :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	shipped(r)
	draw :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8, gap = 8})
		_ = button(&r.ctx, "Save", {id = "pri", kind = .Primary})
		_ = button(&r.ctx, "Cancel", {id = "def"})
		_ = button(&r.ctx, "Apply", {id = "dpri", kind = .Primary, disabled = true})
		end(&r.ctx)
	}
	rig_frame(t, r, draw)
	th := &r.theme
	pri := r.ctx.nodes[find_id(&r.ctx, "pri")].c_rect
	def := r.ctx.nodes[find_id(&r.ctx, "def")].c_rect
	dpri := r.ctx.nodes[find_id(&r.ctx, "dpri")].c_rect
	testing.expect(t, px_at(r, pri.x + 2, pri.y + 2) == u32(th.accent), "primary rest fill")
	// Hover the primary: fill tints subtly, border tracks it.
	pcx, pcy := center_of(pri)
	_, _ = dispatch(&r.ctx, Event(Pointer_Move{x = pcx, y = pcy}))
	rig_frame(t, r, draw)
	pri_h := r.ctx.nodes[find_id(&r.ctx, "pri")].c_rect
	hover_fill := th.accent_hover
	midx := pri_h.x + pri_h.w / 2
	testing.expect(t, px_at(r, pri_h.x + 2, pri_h.y + 2) == u32(hover_fill), "primary hover fill tinted")
	testing.expect(t, px_at(r, pri_h.x + 2, pri_h.y + 2) != u32(th.accent), "primary hover differs from rest")
	testing.expect(t, px_at(r, midx, pri_h.y) == u32(hover_fill), "primary hover top border tracks fill")
	testing.expect(t, px_at(r, midx, pri_h.y + pri_h.h - 1) == u32(hover_fill), "primary hover bottom tracks fill")
	testing.expect(t, px_at(r, def.x + 4, def.y + 4) == u32(th.surface), "unhovered default stays surface")
	// Keyboard-focus the primary (first focusable): the band
	// directly inside the border contrasts against the fill.
	fh, _ := dispatch(&r.ctx, Event(Key{code = .Tab, down = true}))
	testing.expect(t, fh, "tab to primary")
	testing.expect(t, r.ctx.focus_idx == find_id(&r.ctx, "pri"), "primary focused")
	rig_frame(t, r, draw)
	pri_f := r.ctx.nodes[find_id(&r.ctx, "pri")].c_rect
	fmidx := pri_f.x + pri_f.w / 2
	testing.expect(t, px_at(r, fmidx, pri_f.y - 3) == u32(th.focus), "primary focus ring is outside the gap")
	testing.expect(t, px_at(r, fmidx, pri_f.y) == u32(hover_fill), "primary focus keeps the border row")
	testing.expect(t, px_at(r, fmidx, pri_f.y - 1) != u32(th.focus), "primary focus stroke is not the invisible green")
	testing.expect(t, px_at(r, fmidx, pri_f.y + 1) == u32(hover_fill), "primary focus never inward of border row")
	testing.expect(t, px_at(r, fmidx, pri_f.y + pri_f.h - 1) == u32(hover_fill), "primary focus keeps the bottom border row")
	testing.expect(t, px_at(r, fmidx, pri_f.y + pri_f.h + 2) == u32(th.focus), "primary focus bottom ring")
	testing.expect(t, px_at(r, fmidx, pri_f.y + pri_f.h - 2) == u32(hover_fill), "primary focus bottom interior untouched")
	testing.expect(t, px_at(r, pri_f.x + 4, pri_f.y + 4) == u32(hover_fill), "primary ring stays outside, fill intact inside")
	// Disabled primary: flat neutral, zero accent pixels in rect.
	dx := dpri.x + dpri.w / 2
	testing.expect(t, px_at(r, dpri.x + 4, dpri.y + 4) == over(th.surface, faded(th.accent)), "disabled primary fill is faded")
	testing.expect(t, px_at(r, dx, dpri.y) == over(canvas.Color(over(th.surface, faded(th.accent))), faded(th.accent)), "disabled primary top border is faded")
	testing.expect(t, px_at(r, dx, dpri.y + dpri.h - 1) == over(canvas.Color(over(th.surface, faded(th.accent))), faded(th.accent)), "disabled primary bottom border is faded")
	accent_n, ink_n, disink_n := 0, 0, 0
	for yy in dpri.y + 4..<dpri.y + dpri.h - 4 {
		for xx in dpri.x + 6..<dpri.x + dpri.w - 6 {
			p := px_at(r, xx, yy)
			if p == u32(th.accent) || p == u32(th.accent_text) {
				accent_n += 1
			}
			if p == u32(th.focus) {
				ink_n += 1
			}
			if p == over(canvas.Color(over(th.surface, faded(th.accent))), faded(th.accent_text)) {
				disink_n += 1
			}
		}
	}
	testing.expect(t, accent_n == 0, "disabled primary has no accent/accent_text pixels")
	testing.expect(t, ink_n == 0, "disabled primary has no focus-accent pixels")
	testing.expect(t, disink_n > 0, "disabled primary ink is disabled tone")
	// Focus the default button too: band keeps the focus tone
	// there (green on surface is already contrasting).
	th2 := r.ctx.nodes[find_id(&r.ctx, "def")].c_rect
	dh, _ := dispatch(&r.ctx, Event(Key{code = .Tab, down = true}))
	testing.expect(t, dh, "tab to default")
	rig_frame(t, r, draw)
	def_f := r.ctx.nodes[find_id(&r.ctx, "def")].c_rect
	testing.expect(t, px_at(r, def_f.x + def_f.w / 2, def_f.y - 3) == u32(th.focus), "default focus outer pixel keeps focus tone")
	testing.expect(t, px_at(r, def_f.x + def_f.w / 2, def_f.y) == u32(th.line_strong), "default focus keeps the border row")
	testing.expect(t, px_at(r, def_f.x + def_f.w / 2, def_f.y + 1) == u32(th.surface), "default focus interior untouched")
	_ = th2
}

// R2: with a host radius override the rounded corners cut the
// fill properly — corner pixels show the page bg, never square
// fill poking past the continuous rounded border.
@(test)
test_precision_rounded_corners_no_poke :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	shipped(r)
	r.theme.radius = 10 // host override; shipped default is 5
	draw :: proc(r: ^Rig) {
		// Root-level widgets: backdrop is theme.bg, not a column.
		_ = button(&r.ctx, "PrimaryLongLabel", {id = "pri", kind = .Primary})
		_ = button(&r.ctx, "DefaultLongLabel", {id = "def"})
		_ = text_field(&r.ctx, rig_text(r, "fieldvalue"), {id = "fld"})
	}
	rig_frame(t, r, draw)
	th := &r.theme
	ids := [3]string{"pri", "def", "fld"}
	for id in ids {
		rect := r.ctx.nodes[find_id(&r.ctx, id)].c_rect
		testing.expect(t, px_at(r, rect.x, rect.y) == u32(th.bg), "top-left corner cut to bg")
		testing.expect(t, px_at(r, rect.x + rect.w - 1, rect.y) == u32(th.bg), "top-right corner cut to bg")
		testing.expect(t, px_at(r, rect.x, rect.y + rect.h - 1) == u32(th.bg), "bottom-left corner cut to bg")
		testing.expect(t, px_at(r, rect.x + rect.w - 1, rect.y + rect.h - 1) == u32(th.bg), "bottom-right corner cut to bg")
	}
	pri := r.ctx.nodes[find_id(&r.ctx, "pri")].c_rect
	testing.expect(t, px_at(r, pri.x + 8, pri.y + 5) == u32(th.accent), "primary fill full inside corner radius")
	def := r.ctx.nodes[find_id(&r.ctx, "def")].c_rect
	testing.expect(t, px_at(r, def.x + 8, def.y + 5) == u32(th.surface), "default fill full inside corner radius")
}

// R2: host theme overrides carry through every derived tone,
// and a host focus colour far from the primary fill is honoured
// instead of the contrasting-ink fallback. Dark palette checked
// with its own green/ink pairing.
@(test)
test_precision_theme_overrides_and_dark :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	shipped(r)
	custom := canvas.Color(0xff_8a_5a_00)
	r.theme.accent = custom
	r.theme.accent_hover = {} // an unset hover tone is derived
	draw :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8, gap = 8})
		_ = button(&r.ctx, "Save", {id = "pri", kind = .Primary})
		end(&r.ctx)
	}
	rig_frame(t, r, draw)
	pri := r.ctx.nodes[find_id(&r.ctx, "pri")].c_rect
	midx := pri.x + pri.w / 2
	testing.expect(t, px_at(r, pri.x + 2, pri.y + 2) == u32(custom), "override accent fill")
	testing.expect(t, px_at(r, midx, pri.y + pri.h - 1) == u32(custom), "override accent bottom outlines with it")
	pcx, pcy := center_of(pri)
	_, _ = dispatch(&r.ctx, Event(Pointer_Move{x = pcx, y = pcy}))
	rig_frame(t, r, draw)
	testing.expect(t, px_at(r, pri.x + 2, pri.y + 2) == u32(tint(custom, 10)), "override accent hover tint derived")
	// Host focus far from the fill: honoured verbatim.
	host_focus := canvas.Color(0xff_d6_33_6c)
	r.theme.focus = host_focus
	_, _ = dispatch(&r.ctx, Event(Key{code = .Tab, down = true}))
	rig_frame(t, r, draw)
	pri_f := r.ctx.nodes[find_id(&r.ctx, "pri")].c_rect
	testing.expect(t, px_at(r, pri_f.x + pri_f.w / 2, pri_f.y - 3) == u32(host_focus), "host focus outer pixel honoured on primary")
	testing.expect(t, px_at(r, pri_f.x + pri_f.w / 2, pri_f.y) == u32(tint(custom, 10)), "host focus leaves the primary border row")
	// Dark palette: bright green fill, dark ink text and band.
	theme.init_dark(&r.theme)
	_, _ = dispatch(&r.ctx, Event(Pointer_Move{x = 1, y = 1}))
	rig_frame(t, r, draw)
	pri_d := r.ctx.nodes[find_id(&r.ctx, "pri")].c_rect
	testing.expect(t, px_at(r, pri_d.x + 4, pri_d.y + 4) == u32(r.theme.accent), "dark primary fill bright green")
	ink_n := 0
	for yy in pri_d.y..<pri_d.y + pri_d.h {
		for xx in pri_d.x..<pri_d.x + pri_d.w {
			if px_at(r, xx, yy) == u32(r.theme.accent_text) {
				ink_n += 1
			}
		}
	}
	testing.expect(t, ink_n > 0, "dark primary ink pixels present (band and/or text)")
	testing.expect(t, px_at(r, pri_d.x + pri_d.w / 2, pri_d.y - 3) == u32(r.theme.focus), "dark primary focus ring in the dark focus tone")
	testing.expect(t, px_at(r, pri_d.x + pri_d.w / 2, pri_d.y) == u32(r.theme.accent), "dark primary focus keeps the border row")
	testing.expect(t, u32(r.theme.accent) == 0xff_00_88_4b, "dark accent constant")
	testing.expect(t, u32(r.theme.accent_text) == 0xff_ff_ff_ff, "dark accent ink constant")
}

// T8: Danger buttons paint the danger tokens (light-red fill,
// deep-red ink, red border with darker bottom shade), derive
// hover/pressed fills from danger_bg, keep the normal focus band,
// and go flat neutral when disabled.
@(test)
test_precision_danger_light_states :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	shipped(r)
	draw :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8, gap = 8})
		_ = button(&r.ctx, "Delete", {id = "del", kind = .Danger})
		_ = button(&r.ctx, "Delete", {id = "ddel", kind = .Danger, disabled = true})
		end(&r.ctx)
	}
	rig_frame(t, r, draw)
	th := &r.theme
	del := r.ctx.nodes[find_id(&r.ctx, "del")].c_rect
	ddel := r.ctx.nodes[find_id(&r.ctx, "ddel")].c_rect
	midx := del.x + del.w / 2
	testing.expect(t, px_at(r, del.x + 2, del.y + 2) == u32(th.danger_bg), "danger rest fill is danger_bg")
	testing.expect(t, px_at(r, midx, del.y) == u32(th.danger_bg), "danger top border is the fill")
	testing.expect(t, px_at(r, midx, del.y + del.h - 1) == u32(th.danger_bg), "danger bottom border is the fill")
	testing.expect(t, count_px(r, del, th.on_danger) > 0, "danger ink pixels are on_danger")
	testing.expect(t, px_at(r, del.x + 2, del.y + 2) != u32(th.surface), "danger fill is not plain surface")
	// Disabled danger is flat neutral before any focus stroke.
	dx := ddel.x + ddel.w / 2
	testing.expect(t, px_at(r, ddel.x + 4, ddel.y + 4) == over(th.surface, faded(th.danger_bg)), "disabled danger fill is faded")
	testing.expect(t, px_at(r, dx, ddel.y) == over(canvas.Color(over(th.surface, faded(th.danger_bg))), faded(th.danger_bg)), "disabled danger top border is faded")
	testing.expect(t, px_at(r, dx, ddel.y + ddel.h - 1) == over(canvas.Color(over(th.surface, faded(th.danger_bg))), faded(th.danger_bg)), "disabled danger bottom border is faded")
	testing.expect(t, count_px(r, ddel, th.danger_bg) == 0, "disabled danger has no danger_bg pixels")
	testing.expect(t, count_px(r, ddel, th.danger_text) == 0, "disabled danger has no danger_text pixels")
	testing.expect(t, count_px(r, ddel, th.danger_border) == 0, "disabled danger has no danger_border pixels")
	testing.expect(t, count_px(r, ddel, canvas.Color(over(canvas.Color(over(th.surface, faded(th.danger_bg))), faded(th.on_danger)))) > 0, "disabled danger ink is disabled tone")
	cx, cy := center_of(del)
	_, _ = dispatch(&r.ctx, Event(Pointer_Move{x = cx, y = cy}))
	rig_frame(t, r, draw)
	hover_fill := tint(th.danger_bg, 10)
	testing.expect(t, px_at(r, del.x + 4, del.y + 4) == u32(hover_fill), "danger hover fill tinted from danger_bg")
	testing.expect(t, px_at(r, midx, del.y) == u32(tint(th.danger_bg, 10)), "danger hover border steady")
	_, _ = dispatch(&r.ctx, Event(Pointer_Down{x = cx, y = cy, button = 1, serial = 8}))
	testing.expect(t, r.ctx.nodes[find_id(&r.ctx, "del")].pressed, "danger pressed")
	rig_frame(t, r, draw)
	testing.expect(t, px_at(r, del.x + 2, del.y + 2) == u32(shade(th.danger_bg, 85, 100)), "danger pressed fill shaded from danger_bg")
	_, _ = dispatch(&r.ctx, Event(Pointer_Up{x = cx, y = cy, button = 1, serial = 8}))
	_, _ = dispatch(&r.ctx, Event(Pointer_Move{x = 1, y = 1}))
	fh, _ := dispatch(&r.ctx, Event(Key{code = .Tab, down = true}))
	testing.expect(t, fh, "tab handled toward danger")
	rig_frame(t, r, draw)
	del_f := r.ctx.nodes[find_id(&r.ctx, "del")].c_rect
	fmid := del_f.x + del_f.w / 2
	testing.expect(t, px_at(r, fmid, del_f.y - 3) == u32(th.focus), "danger focus outer pixel keeps focus tone")
	testing.expect(t, px_at(r, fmid, del_f.y) == u32(th.danger_bg), "danger focus keeps the border row")
	testing.expect(t, px_at(r, fmid, del_f.y + 1) == u32(th.danger_bg), "danger focus interior untouched")
// (disabled-neutral checks run before the focus section below:
	// the focused row's outer stroke paints over the adjacent
	// sibling's top pixel in this gap-0 column.)
}

@(test)
test_precision_danger_dark_and_fallback :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	draw :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8, gap = 8})
		_ = button(&r.ctx, "Delete", {id = "del", kind = .Danger})
		end(&r.ctx)
	}
	theme.init_dark(&r.theme)
	rig_frame(t, r, draw)
	th := &r.theme
	del := r.ctx.nodes[find_id(&r.ctx, "del")].c_rect
	midx := del.x + del.w / 2
	testing.expect(t, px_at(r, del.x + 2, del.y + 2) == u32(th.danger_bg), "dark danger fill")
	testing.expect(t, px_at(r, midx, del.y) == u32(th.danger_bg), "dark danger top border")
	testing.expect(t, px_at(r, midx, del.y + del.h - 1) == u32(th.danger_bg), "dark danger bottom border")
	testing.expect(t, count_px(r, del, th.on_danger) > 0, "dark danger ink pixels")
	testing.expect(t, u32(th.danger_bg) == 0xff_c5_2b_30, "dark danger_bg constant")
	testing.expect(t, u32(th.danger_text) == 0xff_fd_a1_9e, "dark danger_text constant")
	testing.expect(t, u32(th.danger_border) == 0xff_fd_a1_9e, "dark danger_border constant")
	shipped(r)
	r.theme.danger_bg = {}
	r.theme.danger_text = {}
	r.theme.danger_border = {}
	testing.expect(t, context_theme_changed(&r.ctx) == nil, "fallback theme damages all")
	rig_frame(t, r, draw)
	testing.expect(t, px_at(r, del.x + 4, del.y + 4) == u32(th.surface), "unset danger_bg falls back to surface")
	testing.expect(t, px_at(r, midx, del.y) == u32(th.line_strong), "unset danger fill keeps the neutral outline")
	testing.expect(t, px_at(r, midx, del.y + del.h - 1) == u32(th.border_bottom), "unset danger fill keeps the neutral bottom")
	testing.expect(t, count_px(r, del, th.text) > 0, "unset danger_text falls back to text ink")
}

@(test)
test_precision_danger_partial_parity :: proc(t: ^testing.T) {
	a := rig_make(t)
	b := rig_make(t)
	defer rig_free(a)
	defer rig_free(b)
	shipped(a)
	shipped(b)
	draw :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8, gap = 8})
		_ = button(&r.ctx, "Delete", {id = "del", kind = .Danger})
		end(&r.ctx)
	}
	rig_frame(t, a, draw)
	rig_frame(t, b, draw)
	del := a.ctx.nodes[find_id(&a.ctx, "del")].c_rect
	cx, cy := center_of(del)
	for r in ([2]^Rig{a, b}) {
		_, _ = dispatch(&r.ctx, Event(Pointer_Move{x = cx, y = cy}))
	}
	rig_frame(t, a, draw)
	for i in 0..<len(b.pixels) {
		b.pixels[i] = 0xDEADBEEF
	}
	testing.expect(t, context_damage_all(&b.ctx) == nil, "forced rig damages all")
	rig_frame(t, b, draw)
	mismatch := 0
	for i in 0..<len(a.pixels) {
		if a.pixels[i] != b.pixels[i] {
			mismatch += 1
		}
	}
	testing.expect(t, mismatch == 0, "danger incremental pixels equal forced-full pixels")
	testing.expect(t, px_at(a, del.x + 2, del.y + 2) == u32(tint(a.theme.danger_bg, 10)), "parity frame shows danger hover fill")
}
