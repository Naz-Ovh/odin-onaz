#+build !js
// Headless image widget tests: fit geometry, sampling, rounding,
// borders, placeholders, damage, rollback, partial parity and
// zero allocation. Shared rig/helpers come from ui_test.odin,
// paint_style_test.odin and toggle_radio_test.odin.
package ui

import "core:testing"
import "onaz:gfx/canvas"

img_src_4x2 := [8]u32{
	0xffff0000, 0xff00ff00, 0xff0000ff, 0xffffffff,
	0xffffff00, 0xff00ffff, 0xffff00ff, 0xff000000,
}
img_src_2x2 := [4]u32{0xffff0000, 0xff00ff00, 0xff0000ff, 0xffffffff}
img_red := [1]u32{0xffff0000}
img_green := [1]u32{0xff00ff00}
img_blue := [1]u32{0xff0000ff}
img_padded := [8]u32{
	0xffff0000, 0xff00ff00, 0xff123456, 0xff123456,
	0xff0000ff, 0xffffffff, 0xff123456, 0xff123456,
}

img_frame :: proc(t: ^testing.T, r: ^Rig, view: Image_View, opts: Image_Opts, pad: i32 = 0) {
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil, "image frame_begin")
	_ = column(&r.ctx, "root", {gap = 0, pad = pad})
	testing.expect(t, image(&r.ctx, "img", view, opts) == nil, "image staged")
	_ = end(&r.ctx)
	committed, ferr := frame_end(&r.ctx)
	testing.expect(t, committed && ferr == nil, "image frame committed")
	if context_needs_ack(&r.ctx) {
		testing.expect(t, context_present_ack(&r.ctx, true) == nil, "image ack")
	}
}

img_node :: proc(t: ^testing.T, r: ^Rig) -> ^Node {
	idx := find_id(&r.ctx, "img")
	testing.expect(t, idx >= 0, "image node exists")
	if idx < 0 {
		return &r.ctx.nodes[0]
	}
	return &r.ctx.nodes[idx]
}

@(test)
test_image_natural_explicit_and_alt :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	view := Image_View{img_src_4x2[:], 4, 2, 0}
	img_frame(t, r, view, {alt = "dot", align = .Start})
	n := img_node(t, r)
	testing.expect(t, n.c_rect == canvas.Rect{0, 0, 4, 2}, "natural size 4x2 at Start align")
	testing.expect(t, n.c_name == "dot", "alt stored as accessible name")
	testing.expect(t, n.c_img_w == 4 && n.c_img_h == 2 && n.c_img_stride == 0, "view metadata committed")
	img_frame(t, r, view, {width = 10, height = 6, align = .Start})
	testing.expect(t, img_node(t, r).c_rect == canvas.Rect{0, 0, 10, 6}, "explicit size 10x6")
	testing.expect(t, img_node(t, r).c_name == "", "empty alt clears name")
	img_frame(t, r, view, {width = 10, align = .Start})
	testing.expect(t, img_node(t, r).c_rect == canvas.Rect{0, 0, 10, 2}, "width only: natural height")
	img_frame(t, r, view, {height = 7, align = .Start})
	testing.expect(t, img_node(t, r).c_rect == canvas.Rect{0, 0, 4, 7}, "height only: natural width")
	img_frame(t, r, view, {hidden = true, align = .Start})
	testing.expect(t, img_node(t, r).c_rect == canvas.Rect{}, "hidden image takes no rect")
	img_frame(t, r, {}, {width = 12, align = .Start})
	testing.expect(t, img_node(t, r).c_rect == canvas.Rect{0, 0, 12, 0}, "invalid view: explicit width, zero natural height")
}

@(test)
test_image_fit_modes :: proc(t: ^testing.T) {
	base := Image_Opts{width = 8, height = 8, sample = .Nearest, rounding = .Custom, align = .Start}
	view := Image_View{img_src_4x2[:], 4, 2, 0}
	// Contain: 8x4 centred vertically (rows 2..5), letterbox surface beyond.
	r := rig_make(t)
	defer rig_free(r)
	th := r.theme
	opts := base
	opts.fit = .Contain
	img_frame(t, r, view, opts)
	testing.expect(t, px_at(r, 0, 2) == 0xffff0000, "contain top-left of image")
	testing.expect(t, px_at(r, 7, 2) == 0xffffffff, "contain top-right of image")
	testing.expect(t, px_at(r, 0, 5) == 0xffffff00, "contain bottom-left of image")
	testing.expect(t, px_at(r, 7, 5) == 0xff000000, "contain bottom-right of image")
	testing.expect(t, px_at(r, 4, 1) == u32(th.surface), "contain letterbox above")
	testing.expect(t, px_at(r, 4, 6) == u32(th.surface), "contain letterbox below")
	// Fill: full source stretched to the full rect.
	r2 := rig_make(t)
	defer rig_free(r2)
	opts.fit = .Fill
	img_frame(t, r2, view, opts)
	testing.expect(t, px_at(r2, 0, 0) == 0xffff0000, "fill top-left")
	testing.expect(t, px_at(r2, 7, 0) == 0xffffffff, "fill top-right")
	testing.expect(t, px_at(r2, 0, 7) == 0xffffff00, "fill bottom-left")
	testing.expect(t, px_at(r2, 7, 7) == 0xff000000, "fill bottom-right")
	testing.expect(t, px_at(r2, 4, 4) == 0xffff00ff, "fill centre maps to source (2,1)")
	// Cover: centre crop to columns 1..2, no letterbox.
	r3 := rig_make(t)
	defer rig_free(r3)
	opts.fit = .Cover
	img_frame(t, r3, view, opts)
	testing.expect(t, px_at(r3, 0, 0) == 0xff00ff00, "cover top-left is source (1,0)")
	testing.expect(t, px_at(r3, 7, 0) == 0xff0000ff, "cover top-right is source (2,0)")
	testing.expect(t, px_at(r3, 0, 7) == 0xff00ffff, "cover bottom-left is source (1,1)")
	testing.expect(t, px_at(r3, 7, 7) == 0xffff00ff, "cover bottom-right is source (2,1)")
	// None: natural 4x2 centred in the 8x8 rect at rows 3..4, cols 2..5.
	r4 := rig_make(t)
	defer rig_free(r4)
	opts.fit = .None
	img_frame(t, r4, view, opts)
	testing.expect(t, px_at(r4, 2, 3) == 0xffff0000, "none top-left of image")
	testing.expect(t, px_at(r4, 5, 4) == 0xff000000, "none bottom-right of image")
	testing.expect(t, px_at(r4, 0, 0) == u32(th.surface), "none empty corner stays backdrop")
	testing.expect(t, px_at(r4, 1, 3) == u32(th.surface), "none left of image stays backdrop")
	testing.expect(t, px_at(r4, 6, 3) == u32(th.surface), "none right of image stays backdrop")
	testing.expect(t, img_node(t, r4).c_img_fit == .None, "none fit committed")
	// None larger than the rect crops cleanly at the rect edge.
	r5 := rig_make(t)
	defer rig_free(r5)
	opts.width = 2
	opts.height = 2
	img_frame(t, r5, view, opts, 4)
	rect := img_node(t, r5).c_rect
	testing.expect(t, rect == canvas.Rect{4, 4, 2, 2}, "oversize none rect")
	testing.expect(t, px_at(r5, 4, 4) == 0xff00ff00, "oversize none shows source (1,0)")
	testing.expect(t, px_at(r5, 5, 5) == 0xffff00ff, "oversize none shows source (2,1)")
	testing.expect(t, px_at(r5, 3, 4) == u32(th.surface), "oversize none never bleeds left of rect")
	testing.expect(t, px_at(r5, 6, 4) == u32(th.surface), "oversize none never bleeds right of rect")
}

@(test)
test_image_sample_modes :: proc(t: ^testing.T) {
	view := Image_View{img_src_2x2[:], 2, 2, 0}
	r := rig_make(t)
	defer rig_free(r)
	img_frame(t, r, view, {width = 4, height = 4, fit = .Fill, sample = .Nearest, rounding = .Custom, align = .Start})
	testing.expect(t, px_at(r, 0, 0) == 0xffff0000 && px_at(r, 1, 1) == 0xffff0000, "nearest replicates top-left")
	testing.expect(t, px_at(r, 2, 2) == 0xffffffff && px_at(r, 3, 0) == 0xff00ff00, "nearest blocks at bottom-right/top-right")
	r2 := rig_make(t)
	defer rig_free(r2)
	img_frame(t, r2, view, {width = 4, height = 4, fit = .Fill, sample = .Bilinear, rounding = .Custom, align = .Start})
	testing.expect(t, px_at(r2, 0, 0) == 0xffff0000, "bilinear corners exact")
	testing.expect(t, px_at(r2, 1, 1) == 0xff9f4040, "bilinear centre blends")
	r3 := rig_make(t)
	defer rig_free(r3)
	img_frame(t, r3, view, {width = 4, height = 4, fit = .Fill, rounding = .Custom, align = .Start})
	testing.expect(t, px_at(r3, 1, 1) == 0xff9f4040, "default sample mode is bilinear")
}

@(test)
test_image_stride_padding :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	view := Image_View{img_padded[:], 2, 2, 4}
	img_frame(t, r, view, {width = 2, height = 2, fit = .Fill, sample = .Nearest, rounding = .Custom, align = .Start})
	testing.expect(t, px_at(r, 0, 0) == 0xffff0000 && px_at(r, 1, 0) == 0xff00ff00, "stride row 0")
	testing.expect(t, px_at(r, 0, 1) == 0xff0000ff && px_at(r, 1, 1) == 0xffffffff, "stride row 1")
	rect := img_node(t, r).c_rect
	testing.expect(t, count_color_in(r, rect, 0xff123456) == 0, "stride padding never sampled")
	testing.expect(t, image_view_valid(img_padded[:], 2, 2, 4), "padded stride valid")
	testing.expect(t, image_view_valid(img_padded[:], 2, 2, 0), "zero stride means width")
	testing.expect(t, !image_view_valid(img_padded[:], 2, 2, 1), "stride below width invalid")
	testing.expect(t, !image_view_valid(img_padded[:3], 2, 2, 2), "short buffer invalid")
}

@(test)
test_image_rounding_and_border :: proc(t: ^testing.T) {
	view := Image_View{img_red[:], 1, 1, 0}
	// Full on a square rect is a circle: corners cut, centre filled.
	r := rig_make(t)
	defer rig_free(r)
	th := r.theme
	img_frame(t, r, view, {width = 16, height = 16, fit = .Fill, rounding = .Full, align = .Start})
	testing.expect(t, px_at(r, 0, 0) == u32(th.surface), "full TL corner cut to backdrop")
	testing.expect(t, px_at(r, 15, 15) == u32(th.surface), "full BR corner cut to backdrop")
	testing.expect(t, px_at(r, 8, 8) == 0xffff0000, "full centre filled")
	testing.expect(t, px_at(r, 1, 8) == 0xffff0000, "full left edge inside circle")
	// Custom corners: only TL rounded away.
	r2 := rig_make(t)
	defer rig_free(r2)
	img_frame(t, r2, view, {width = 16, height = 16, fit = .Fill, rounding = .Custom, corners = {8, 0, 0, 0}, align = .Start})
	testing.expect(t, px_at(r2, 0, 0) == u32(th.surface), "custom TL corner cut")
	testing.expect(t, px_at(r2, 15, 0) == 0xffff0000, "custom TR corner sharp")
	testing.expect(t, px_at(r2, 0, 15) == 0xffff0000, "custom BL corner sharp")
	testing.expect(t, px_at(r2, 15, 15) == 0xffff0000, "custom BR corner sharp")
	// Bordered: crisp 1px theme.border over the image edge.
	r3 := rig_make(t)
	defer rig_free(r3)
	img_frame(t, r3, view, {width = 8, height = 8, fit = .Fill, rounding = .Custom, bordered = true, align = .Start})
	testing.expect(t, px_at(r3, 4, 0) == u32(th.border), "bordered top edge is theme.border")
	testing.expect(t, px_at(r3, 4, 7) == u32(th.border), "bordered bottom edge is theme.border")
	testing.expect(t, px_at(r3, 4, 4) == 0xffff0000, "bordered centre is image")
	r4 := rig_make(t)
	defer rig_free(r4)
	img_frame(t, r4, view, {width = 8, height = 8, fit = .Fill, rounding = .Custom, align = .Start})
	testing.expect(t, px_at(r4, 4, 0) == 0xffff0000, "unbordered top edge is image")
}

@(test)
test_image_placeholder_degenerate :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	th := r.theme
	views := [5]Image_View{
		{},
		{img_red[:], 0, 1, 0},
		{img_src_4x2[:3], 2, 2, 2},
		{img_src_4x2[:], 4, 2, 3},
		{img_red[:], -4, 2, 0},
	}
	for view in views {
		img_frame(t, r, view, {width = 12, height = 8, rounding = .Custom, align = .Start})
		rect := img_node(t, r).c_rect
		testing.expect(t, rect == canvas.Rect{0, 0, 12, 8}, "degenerate view keeps explicit rect")
		testing.expect(t, px_at(r, 6, 4) == u32(th.surface), "placeholder centre is surface")
		testing.expect(t, px_at(r, 6, 0) == u32(th.border), "placeholder top edge is border even unbordered")
		testing.expect(t, count_color_in(r, rect, 0xffff0000) == 0, "placeholder never shows source pixels")
	}
	img_frame(t, r, {}, {align = .Start})
	testing.expect(t, img_node(t, r).c_rect.w == 0 && img_node(t, r).c_rect.h == 0, "empty view zero size is safe")
}

@(test)
test_image_damage_and_rollback :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	th := r.theme
	red := Image_View{img_red[:], 1, 1, 0}
	green := Image_View{img_green[:], 1, 1, 0}
	base := Image_Opts{width = 8, height = 8, fit = .Fill, rounding = .Custom, align = .Start}
	img_frame(t, r, red, base)
	testing.expect(t, px_at(r, 4, 4) == 0xffff0000, "red fill painted")
	// Same metadata, different buffer identity: must repaint.
	img_frame(t, r, green, base)
	testing.expect(t, px_at(r, 4, 4) == 0xff00ff00, "buffer swap repaints without damage_all")
	n := img_node(t, r)
	testing.expect(t, len(n.c_img_pixels) == 1 && rawptr(&n.c_img_pixels[0]) == rawptr(&img_green[0]), "green buffer committed")
	// Fit-only change repaints: none 1x1 sits at (3,3).
	opts := base
	opts.fit = .None
	img_frame(t, r, green, opts)
	testing.expect(t, px_at(r, 3, 3) == 0xff00ff00, "fit change moves the image")
	testing.expect(t, px_at(r, 0, 0) == u32(th.surface), "fit change clears the old fill")
	// Explicit width change grows the rect and repaints.
	opts.width = 16
	img_frame(t, r, green, opts)
	testing.expect(t, img_node(t, r).c_rect.w == 16, "width change commits new rect")
	// Rolled-back frame: committed view/fit and canvas untouched.
	blue := Image_View{img_blue[:], 1, 1, 0}
	f_opts := base
	f_opts.fit = .Fill
	f_opts.width = 16
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil, "rollback frame_begin")
	_ = column(&r.ctx, "root", {gap = 0, pad = 0})
	testing.expect(t, image(&r.ctx, "img", blue, f_opts) == nil, "rollback frame stages blue")
	dup_err := image(&r.ctx, "img", blue, f_opts)
	testing.expect(t, dup_err == nil, "a repeated id is numbered")
	testing.expect(t, label(&r.ctx, "", "") == Ui_Error.Bad_Id, "an empty id fails the frame")
	_ = end(&r.ctx)
	committed, ferr := frame_end(&r.ctx)
	testing.expect(t, !committed && ferr == Ui_Error.Bad_Id, "failed frame rolls back")
	n2 := img_node(t, r)
	testing.expect(t, rawptr(&n2.c_img_pixels[0]) == rawptr(&img_green[0]), "rollback keeps committed buffer")
	testing.expect(t, n2.c_img_fit == .None, "rollback keeps committed fit")
	testing.expect(t, px_at(r, 7, 3) == 0xff00ff00, "rollback leaves canvas untouched")
	// Next good frame paints blue fill across the wider rect.
	img_frame(t, r, blue, f_opts)
	testing.expect(t, px_at(r, 15, 4) == 0xff0000ff, "blue fill after rollback")
}

img_parity_build :: proc(r: ^Rig) {
	_ = column(&r.ctx, "root", {gap = 0, pad = 0})
	switch r.step {
	case 0:
		_ = image(&r.ctx, "img", {img_red[:], 1, 1, 0}, {width = 16, height = 16, fit = .Fill, rounding = .Custom, align = .Start})
	case 1:
		_ = image(&r.ctx, "img", {img_src_4x2[:], 4, 2, 0}, {width = 16, height = 16, fit = .Cover, rounding = .Full, bordered = true, align = .Start})
	case 2:
		_ = image(&r.ctx, "img", {width = 0, height = 2}, {width = 16, height = 16, rounding = .Custom, align = .Start})
	case:
		_ = image(&r.ctx, "img", {img_red[:], 1, 1, 0}, {width = 16, height = 16, fit = .Fill, rounding = .Custom, align = .Start})
	}
	_ = end(&r.ctx)
}

@(test)
test_image_partial_vs_full_parity :: proc(t: ^testing.T) {
	a := rig_make(t)
	b := rig_make(t)
	defer rig_free(a)
	defer rig_free(b)
	for step in 0..<3 {
		a.step = step
		b.step = step
		testing.expect(t, frame_begin(&a.ctx, rig_canvas(a), 200, 200, 1000) == nil, "parity a begin")
		img_parity_build(a)
		ca, ea := frame_end(&a.ctx)
		testing.expect(t, ca && ea == nil, "parity a commits")
		if context_needs_ack(&a.ctx) {
			testing.expect(t, context_present_ack(&a.ctx, true) == nil, "parity a ack")
		}
		for i in 0..<len(b.pixels) {
			b.pixels[i] = 0xDEADBEEF
		}
		testing.expect(t, frame_begin(&b.ctx, rig_canvas(b), 200, 200, 1000) == nil, "parity b begin")
		testing.expect(t, context_damage_all(&b.ctx) == nil, "parity b damage_all")
		img_parity_build(b)
		cb, eb := frame_end(&b.ctx)
		testing.expect(t, cb && eb == nil, "parity b commits")
		if context_needs_ack(&b.ctx) {
			testing.expect(t, context_present_ack(&b.ctx, true) == nil, "parity b ack")
		}
		mismatch := 0
		for i in 0..<len(a.pixels) {
			if a.pixels[i] != b.pixels[i] {
				mismatch += 1
			}
		}
		testing.expect(t, mismatch == 0, "partial repaint equals forced full repaint")
	}
}

@(test)
test_image_focus_cursor :: proc(t: ^testing.T) {
	testing.expect(t, !focusable_kind(.Image), "image never focusable")
	testing.expect(t, cursor_for_kind(.Image) == .Default, "image default cursor kind")
	r := rig_make(t)
	defer rig_free(r)
	img_frame(t, r, {img_red[:], 1, 1, 0}, {width = 8, height = 8, rounding = .Custom, align = .Start})
	// Rebuild with a button after the image to prove Tab skips it.
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil, "focus tree begin")
	_ = column(&r.ctx, "root", {gap = 0, pad = 0})
	_ = image(&r.ctx, "img", {img_red[:], 1, 1, 0}, {width = 8, height = 8, rounding = .Custom, align = .Start})
	_, _ = button(&r.ctx, "btn", "B")
	_ = end(&r.ctx)
	committed, ferr := frame_end(&r.ctx)
	testing.expect(t, committed && ferr == nil, "focus tree commits")
	if context_needs_ack(&r.ctx) {
		testing.expect(t, context_present_ack(&r.ctx, true) == nil, "focus tree ack")
	}
	handled, _ := dispatch(&r.ctx, Event(Key{code = .Tab, down = true}))
	testing.expect(t, handled, "tab handled by button")
	testing.expect(t, r.ctx.focus_idx == find_id(&r.ctx, "btn"), "tab skips image to button")
	_, _ = dispatch(&r.ctx, Event(Pointer_Move{x = 4, y = 4}))
	testing.expect(t, cursor_kind(&r.ctx) == .Default, "image area pointer cursor is default")
	down, _ := dispatch(&r.ctx, Event(Pointer_Down{x = 4, y = 4, button = 1, serial = 3}))
	testing.expect(t, !down, "image press not consumed")
	testing.expect(t, r.ctx.focus_idx < 0, "image press clears focus like a label")
}

@(test)
test_image_no_allocations :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	opts := Image_Opts{width = 16, height = 16, fit = .Cover, rounding = .Full, bordered = true, align = .Start}
	img_frame(t, r, {img_src_4x2[:], 4, 2, 0}, opts)
	testing.expect(t, context_damage_all(&r.ctx) == nil, "force repaint")
	g: Counting_Guard
	ls_guard_install(&g)
	begin_err := frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000)
	_ = column(&r.ctx, "root", {gap = 0, pad = 0})
	_ = image(&r.ctx, "img", {img_src_4x2[:], 4, 2, 0}, opts)
	_ = end(&r.ctx)
	committed, ferr := frame_end(&r.ctx)
	if context_needs_ack(&r.ctx) {
		_ = context_present_ack(&r.ctx, true)
	}
	calls := ls_guard_done(&g)
	testing.expect(t, begin_err == nil && committed && ferr == nil, "guarded image frame commits")
	testing.expect(t, calls == 0, "image build/layout/paint made no allocations")
}
