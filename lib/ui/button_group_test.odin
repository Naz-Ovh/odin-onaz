#+build !js
// Button rounding and button_group tests: Full/Custom corner
// pixels, grouped overlap/seam/corners, clicks, hover z-order,
// single-child groups and incremental-vs-forced parity.
package ui

import "core:testing"
import "onaz:gfx/canvas"

// --- shared draws ---

bg_h_default :: proc(r: ^Rig) {
	column(&r.ctx, {id = "root", pad = 8, gap = 0})
	button_group(&r.ctx, {id = "grp"})
	_ = button(&r.ctx, "Cut", {id = "ga", align = .Start})
	_ = button(&r.ctx, "Copy", {id = "gb", align = .Start})
	_ = button(&r.ctx, "Paste", {id = "gc", align = .Start})
	end(&r.ctx)
	end(&r.ctx)
}

bg_h_primary_custom :: proc(r: ^Rig) {
	column(&r.ctx, {id = "root", pad = 8, gap = 0})
	button_group(&r.ctx, {id = "grp", rounding = .Custom, corners = {12, 12, 12, 12}})
	_ = button(&r.ctx, "Cut", {id = "ga", kind = .Primary, align = .Start})
	_ = button(&r.ctx, "Copy", {id = "gb", kind = .Primary, align = .Start})
	_ = button(&r.ctx, "Paste", {id = "gc", kind = .Primary, align = .Start})
	end(&r.ctx)
	end(&r.ctx)
}

bg_v_primary_custom :: proc(r: ^Rig) {
	column(&r.ctx, {id = "root", pad = 8, gap = 0})
	button_group(&r.ctx, {id = "grp", vertical = true, rounding = .Custom, corners = {12, 12, 12, 12}})
	_ = button(&r.ctx, "Cut", {id = "ga", kind = .Primary})
	_ = button(&r.ctx, "Copy", {id = "gb", kind = .Primary})
	_ = button(&r.ctx, "Paste", {id = "gc", kind = .Primary})
	end(&r.ctx)
	end(&r.ctx)
}

bg_single_primary_custom :: proc(r: ^Rig) {
	column(&r.ctx, {id = "root", pad = 8, gap = 0})
	button_group(&r.ctx, {id = "grp", rounding = .Custom, corners = {12, 12, 12, 12}})
	_ = button(&r.ctx, "Only", {id = "only", kind = .Primary, align = .Start})
	end(&r.ctx)
	end(&r.ctx)
}

bg_hover :: proc(r: ^Rig) {
	column(&r.ctx, {id = "root", pad = 8, gap = 0})
	button_group(&r.ctx, {id = "grp"})
	_ = button(&r.ctx, "Cut", {id = "ha", align = .Start})
	_ = button(&r.ctx, "Copy", {id = "hm", kind = .Primary, align = .Start})
	_ = button(&r.ctx, "Paste", {id = "hc", align = .Start})
	end(&r.ctx)
	end(&r.ctx)
}

bg_clicks :: proc(r: ^Rig) {
	column(&r.ctx, {id = "root", pad = 8, gap = 0})
	button_group(&r.ctx, {id = "grp"})
	ca := button(&r.ctx, "Cut", {id = "ga", align = .Start})
	if ca {
		r.step += 1
	}
	cb := button(&r.ctx, "Copy", {id = "gb", align = .Start})
	if cb {
		r.step += 10
	}
	cc := button(&r.ctx, "Paste", {id = "gc", align = .Start})
	if cc {
		r.step += 100
	}
	end(&r.ctx)
	end(&r.ctx)
}

bg_hidden :: proc(r: ^Rig) {
	column(&r.ctx, {id = "root", pad = 8, gap = 0})
	button_group(&r.ctx, {id = "grp", rounding = .Custom, corners = {12, 12, 12, 12}})
	_ = button(&r.ctx, "Cut", {id = "ga", kind = .Primary, align = .Start})
	_ = button(&r.ctx, "Copy", {id = "gb", kind = .Primary, align = .Start, hidden = r.step >= 1})
	end(&r.ctx)
	end(&r.ctx)
}

@(test)
test_button_full_pill_pixels :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	shipped(r)
	draw :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8, gap = 0})
		_ = button(&r.ctx, "Pill", {id = "pill", kind = .Primary, rounding = .Full, align = .Start})
		_ = button(&r.ctx, "Pill", {id = "def", kind = .Primary, align = .Start})
		end(&r.ctx)
	}
	rig_frame(t, r, draw)
	th := &r.theme
	pill := r.ctx.nodes[find_id(&r.ctx, "pill")]
	def := r.ctx.nodes[find_id(&r.ctx, "def")].c_rect
	testing.expect(t, pill.c_rounding == .Full, "Full rounding committed")
	testing.expect(t, px_at(r, pill.c_rect.x, pill.c_rect.y) == u32(th.surface), "pill top-left corner cut to parent surface")
	testing.expect(t, px_at(r, pill.c_rect.x + 2, pill.c_rect.y + 2) == u32(th.surface), "pill second corner pixel outside the arc")
	testing.expect(t, px_at(r, pill.c_rect.x + 8, pill.c_rect.y + 3) == u32(th.accent), "pill interior inside the arc")
	testing.expect(t, px_at(r, pill.c_rect.x + pill.c_rect.w / 2, pill.c_rect.y) == u32(th.accent), "pill top middle filled")
	testing.expect(t, px_at(r, def.x + 2, def.y + 2) == u32(th.accent), "default radius keeps its corner pixel")
	// Direct resolution: Full follows the rect height, Custom scales.
	r.ctx.scale = 2000
	full := own_button_corners(&r.ctx, .Full, {}, {0, 0, 80, 24})
	testing.expect(t, full == canvas.corners_all(12), "Full radius is height/2 in device px")
	cust := own_button_corners(&r.ctx, .Custom, {-4, 5, 0, 10}, {0, 0, 80, 24})
	testing.expect(t, cust.tl == 0 && cust.tr == 10 && cust.br == 0 && cust.bl == 20, "Custom corners scale and clamp negatives")
}

@(test)
test_button_custom_asymmetric_pixels :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	shipped(r)
	draw :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8, gap = 0})
		_ = button(&r.ctx, "Asym", {id = "asym", kind = .Primary, rounding = .Custom, corners = {12, 0, 0, 0}, align = .Start})
		end(&r.ctx)
	}
	rig_frame(t, r, draw)
	th := &r.theme
	n := r.ctx.nodes[find_id(&r.ctx, "asym")]
	rect := n.c_rect
	testing.expect(t, n.c_rounding == .Custom && n.c_corners.tl == 12, "custom rounding committed")
	testing.expect(t, px_at(r, rect.x, rect.y) == u32(th.surface), "custom TL corner rounded away")
	testing.expect(t, px_at(r, rect.x + 2, rect.y + 2) == u32(th.surface), "custom TL arc cuts second pixel too")
	testing.expect(t, px_at(r, rect.x + rect.w - 1, rect.y) == u32(th.accent), "custom TR corner stays sharp")
	testing.expect(t, px_at(r, rect.x, rect.y + rect.h - 2) == u32(th.accent), "custom BL corner stays sharp")
	testing.expect(t, px_at(r, rect.x + rect.w - 1, rect.y + rect.h - 2) == u32(th.accent), "custom BR corner stays sharp")
	testing.expect(t, px_at(r, rect.x + rect.w / 2, rect.y) == u32(th.accent), "custom top edge filled")
	// Changing only the corners damages and repaints (Default again).
	draw_def :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8, gap = 0})
		_ = button(&r.ctx, "Asym", {id = "asym", kind = .Primary, align = .Start})
		end(&r.ctx)
	}
	rig_frame(t, r, draw_def)
	n2 := r.ctx.nodes[find_id(&r.ctx, "asym")]
	testing.expect(t, n2.c_rounding == .Default, "rounding mode switches back to Default")
	testing.expect(t, px_at(r, rect.x + 2, rect.y + 2) == u32(th.accent), "Default corner pixel repainted after switch")
}

@(test)
test_button_group_horizontal_seam :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	shipped(r)
	rig_frame(t, r, bg_h_default)
	th := &r.theme
	ga := r.ctx.nodes[find_id(&r.ctx, "ga")].c_rect
	gb := r.ctx.nodes[find_id(&r.ctx, "gb")].c_rect
	gc := r.ctx.nodes[find_id(&r.ctx, "gc")].c_rect
	testing.expect(t, gb.x == ga.x + ga.w - 1, "horizontal group overlaps by 1px (ga/gb)")
	testing.expect(t, gc.x == gb.x + gb.w - 1, "horizontal group overlaps by 1px (gb/gc)")
	midy := ga.y + ga.h / 2
	testing.expect(t, px_at(r, gb.x, midy) == u32(th.line_strong), "shared seam is the single border column")
	testing.expect(t, px_at(r, gb.x - 1, midy) == u32(th.surface), "no second border column before the seam")
	testing.expect(t, px_at(r, gb.x + 1, midy) == u32(th.surface), "no second border column after the seam")
	testing.expect(t, px_at(r, gc.x, midy) == u32(th.line_strong), "second seam is the single border column")
	testing.expect(t, px_at(r, gc.x - 1, midy) == u32(th.surface), "no double seam at the second join")
	gidx := find_id(&r.ctx, "grp")
	testing.expect(t, gidx >= 0 && r.ctx.nodes[gidx].kind == .Button_Group, "group node committed")
}

@(test)
test_button_group_horizontal_corners :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	shipped(r)
	rig_frame(t, r, bg_h_primary_custom)
	th := &r.theme
	ga := r.ctx.nodes[find_id(&r.ctx, "ga")].c_rect
	gb := r.ctx.nodes[find_id(&r.ctx, "gb")].c_rect
	gc := r.ctx.nodes[find_id(&r.ctx, "gc")].c_rect
	testing.expect(t, px_at(r, ga.x, ga.y) == u32(th.surface), "first button TL is a group outer corner")
	testing.expect(t, px_at(r, ga.x, ga.y + ga.h - 1) == u32(th.surface), "first button BL is a group outer corner")
	testing.expect(t, px_at(r, gb.x, gb.y) == u32(th.accent), "middle TL inner corner is sharp")
	testing.expect(t, px_at(r, gb.x + gb.w - 1, gb.y + gb.h - 2) == u32(th.accent), "middle BR inner corner is sharp")
	testing.expect(t, px_at(r, gc.x, gc.y) == u32(th.accent), "last TL inner corner is sharp")
	testing.expect(t, px_at(r, gc.x + gc.w - 1, gc.y) == u32(th.surface), "last button TR is a group outer corner")
	testing.expect(t, px_at(r, gc.x + gc.w - 1, gc.y + gc.h - 1) == u32(th.surface), "last button BR is a group outer corner")
}

@(test)
test_button_group_vertical_layout_corners :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	shipped(r)
	rig_frame(t, r, bg_v_primary_custom)
	th := &r.theme
	ga := r.ctx.nodes[find_id(&r.ctx, "ga")].c_rect
	gb := r.ctx.nodes[find_id(&r.ctx, "gb")].c_rect
	gc := r.ctx.nodes[find_id(&r.ctx, "gc")].c_rect
	testing.expect(t, gb.y == ga.y + ga.h - 1, "vertical group overlaps by 1px (ga/gb)")
	testing.expect(t, gc.y == gb.y + gb.h - 1, "vertical group overlaps by 1px (gb/gc)")
	testing.expect(t, gb.x == ga.x && gc.x == ga.x, "vertical group shares one column")
	testing.expect(t, px_at(r, ga.x, ga.y) == u32(th.surface), "first button TL is a group outer corner")
	testing.expect(t, px_at(r, ga.x + ga.w - 1, ga.y) == u32(th.surface), "first button TR is a group outer corner")
	testing.expect(t, px_at(r, ga.x, ga.y + ga.h - 2) == u32(th.accent), "first button BL inner corner is sharp")
	testing.expect(t, px_at(r, gb.x, gb.y) == u32(th.accent), "middle TL inner corner is sharp")
	testing.expect(t, px_at(r, gc.x, gc.y + gc.h - 1) == u32(th.surface), "last button BL is a group outer corner")
	testing.expect(t, px_at(r, gc.x + gc.w - 1, gc.y + gc.h - 1) == u32(th.surface), "last button BR is a group outer corner")
}

@(test)
test_button_group_single_child_corners :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	shipped(r)
	rig_frame(t, r, bg_single_primary_custom)
	th := &r.theme
	rect := r.ctx.nodes[find_id(&r.ctx, "only")].c_rect
	testing.expect(t, px_at(r, rect.x, rect.y) == u32(th.surface), "single child TL rounded")
	testing.expect(t, px_at(r, rect.x + rect.w - 1, rect.y) == u32(th.surface), "single child TR rounded")
	testing.expect(t, px_at(r, rect.x, rect.y + rect.h - 1) == u32(th.surface), "single child BL rounded")
	testing.expect(t, px_at(r, rect.x + rect.w - 1, rect.y + rect.h - 1) == u32(th.surface), "single child BR rounded")
	testing.expect(t, px_at(r, rect.x + 8, rect.y + 3) == u32(th.accent), "single child interior filled")
}

@(test)
test_button_group_hit_and_clicks :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	shipped(r)
	rig_frame(t, r, bg_clicks)
	ga := r.ctx.nodes[find_id(&r.ctx, "ga")].c_rect
	gb := r.ctx.nodes[find_id(&r.ctx, "gb")].c_rect
	midy := ga.y + ga.h / 2
	testing.expect(t, hit_test(&r.ctx, 0, ga.x + 2, midy) == find_id(&r.ctx, "ga"), "hit inside first button")
	testing.expect(t, hit_test(&r.ctx, 0, gb.x, midy) == find_id(&r.ctx, "gb"), "overlap column hits the later sibling unambiguously")
	testing.expect(t, hit_test(&r.ctx, 0, gb.x - 1, midy) == find_id(&r.ctx, "ga"), "column before the seam hits the first button")
	ids := [3]string{"ga", "gb", "gc"}
	want := [3]int{1, 11, 111}
	for i in 0..<3 {
		rect := r.ctx.nodes[find_id(&r.ctx, ids[i])].c_rect
		cx, cy := center_of(rect)
		click(t, r, cx, cy)
		rig_frame(t, r, bg_clicks)
		testing.expect(t, r.step == want[i], "each grouped button clicks exactly once")
	}
}

@(test)
test_button_group_hovered_on_top_and_focus :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	shipped(r)
	rig_frame(t, r, bg_hover)
	th := &r.theme
	hm := r.ctx.nodes[find_id(&r.ctx, "hm")].c_rect
	hc := r.ctx.nodes[find_id(&r.ctx, "hc")].c_rect
	midy := hm.y + hm.h / 2
	testing.expect(t, px_at(r, hc.x, midy) == u32(th.line_strong), "rest seam right of middle is the next button border")
	mcx, mcy := center_of(hm)
	_, _ = dispatch(&r.ctx, Event(Pointer_Move{x = mcx, y = mcy}))
	rig_frame(t, r, bg_hover)
	testing.expect(t, px_at(r, hc.x, midy) == u32(th.accent_hover), "hovered middle repaints its seam on top")
	testing.expect(t, px_at(r, hc.x, midy) != u32(th.line_strong), "hovered seam is not overwritten by the next sibling")
	// Focus the middle button: its ring survives the next sibling.
	_, _ = dispatch(&r.ctx, Event(Pointer_Move{x = 199, y = 199}))
	for _ in 0..<2 {
		h, _ := dispatch(&r.ctx, Event(Key{code = .Tab, down = true}))
		testing.expect(t, h, "tab handled")
	}
	testing.expect(t, r.ctx.focus_idx == find_id(&r.ctx, "hm"), "middle grouped button focused")
	rig_frame(t, r, bg_hover)
	testing.expect(t, px_at(r, hm.x + hm.w + 2, midy) == u32(th.focus), "focused middle ring pixel outside its right edge")
	testing.expect(t, px_at(r, hm.x + hm.w + 3, midy) == u32(th.focus), "focused middle ring is two columns")
}

@(test)
test_button_group_partial_parity :: proc(t: ^testing.T) {
	a := rig_make(t)
	b := rig_make(t)
	defer rig_free(a)
	defer rig_free(b)
	shipped(a)
	shipped(b)
	for step in 0..<2 {
		a.step = step
		b.step = step
		if step == 1 {
			for r in ([2]^Rig{a, b}) {
				hm := r.ctx.nodes[find_id(&r.ctx, "hm")].c_rect
				mcx, mcy := center_of(hm)
				_, _ = dispatch(&r.ctx, Event(Pointer_Move{x = mcx, y = mcy}))
			}
		}
		testing.expect(t, frame_begin(&a.ctx, rig_canvas(a), 200, 200, 1000) == nil)
		bg_hover(a)
		ca, ea := frame_end(&a.ctx)
		testing.expect(t, ca && ea == nil, "incremental group frame commits")
		testing.expect(t, context_present_ack(&a.ctx, true) == nil)
		for i in 0..<len(b.pixels) {
			b.pixels[i] = 0xDEADBEEF
		}
		testing.expect(t, frame_begin(&b.ctx, rig_canvas(b), 200, 200, 1000) == nil)
		testing.expect(t, context_damage_all(&b.ctx) == nil)
		bg_hover(b)
		cb, eb := frame_end(&b.ctx)
		testing.expect(t, cb && eb == nil, "forced group frame commits")
		testing.expect(t, context_present_ack(&b.ctx, true) == nil)
		mismatch := 0
		for i in 0..<len(a.pixels) {
			if a.pixels[i] != b.pixels[i] {
				mismatch += 1
			}
		}
		testing.expect(t, mismatch == 0, "group incremental pixels equal forced pixels")
	}
}

@(test)
test_button_group_hidden_corner_parity :: proc(t: ^testing.T) {
	a := rig_make(t)
	b := rig_make(t)
	defer rig_free(a)
	defer rig_free(b)
	shipped(a)
	shipped(b)
	for step in 0..<2 {
		a.step = step
		b.step = step
		testing.expect(t, frame_begin(&a.ctx, rig_canvas(a), 200, 200, 1000) == nil)
		bg_hidden(a)
		ca, ea := frame_end(&a.ctx)
		testing.expect(t, ca && ea == nil, "incremental hidden frame commits")
		if context_needs_ack(&a.ctx) {
			testing.expect(t, context_present_ack(&a.ctx, true) == nil)
		}
		for i in 0..<len(b.pixels) {
			b.pixels[i] = 0xDEADBEEF
		}
		testing.expect(t, frame_begin(&b.ctx, rig_canvas(b), 200, 200, 1000) == nil)
		testing.expect(t, context_damage_all(&b.ctx) == nil)
		bg_hidden(b)
		cb, eb := frame_end(&b.ctx)
		testing.expect(t, cb && eb == nil, "forced hidden frame commits")
		if context_needs_ack(&b.ctx) {
			testing.expect(t, context_present_ack(&b.ctx, true) == nil)
		}
		mismatch := 0
		for i in 0..<len(a.pixels) {
			if a.pixels[i] != b.pixels[i] {
				mismatch += 1
			}
		}
		testing.expect(t, mismatch == 0, "hidden-sibling corner change repaints incrementally")
	}
}

@(test)
test_button_group_no_alloc :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	shipped(r)
	draw :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8, gap = 0})
		button_group(&r.ctx, {id = "grp", rounding = .Full})
		_ = button(&r.ctx, "Cut", {id = "ga", align = .Start})
		_ = button(&r.ctx, "Copy", {id = "gb", align = .Start})
		end(&r.ctx)
		end(&r.ctx)
	}
	rig_frame(t, r, draw)
	testing.expect(t, context_damage_all(&r.ctx) == nil)
	g: Counting_Guard
	ls_guard_install(&g)
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil)
	draw(r)
	cm, fe := frame_end(&r.ctx)
	testing.expect(t, cm && fe == nil, "guarded group frame commits")
	testing.expect(t, context_present_ack(&r.ctx, true) == nil)
	calls := ls_guard_done(&g)
	testing.expect(t, calls == 0, "button_group frame made no heap or temp allocations")
}
