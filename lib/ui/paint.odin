// Painting committed nodes into the host canvas, clipped per damage
// rect. Partial repaint requires the backing buffer to still hold
// the previous frame, or an explicit context_damage_all (see README).
package ui

import "onaz:gfx/canvas"
import dl "onaz:gfx/display_list"
import theme "onaz:ui/theme"

cpad_px :: proc(ctx: ^Context, n: ^Node) -> i32 {
	v := n.c_pad
	if v < 0 {
		v = ctx.theme.pad
	}
	return scale_px(ctx, v)
}

// border_bottom_of is the slightly darker bottom-edge tone;
// themes built before the field existed fall back to border.
border_bottom_of :: proc(ctx: ^Context) -> canvas.Color {
	if u32(ctx.theme.border_bottom) != 0 {
		return ctx.theme.border_bottom
	}
	return ctx.theme.border
}

// disabled_bg_of is the disabled fill; unset falls back to surface
// (the disabled token itself is the readable disabled text tone).
disabled_bg_of :: proc(ctx: ^Context) -> canvas.Color {
	if u32(ctx.theme.disabled_bg) != 0 {
		return ctx.theme.disabled_bg
	}
	return ctx.theme.surface
}

// danger_bg_of / danger_text_of / danger_border_of are the Danger
// fill, ink and border tones; unset falls back to surface / text /
// border so themes built before them still paint a sane button.
danger_bg_of :: proc(ctx: ^Context) -> canvas.Color {
	if u32(ctx.theme.danger_bg) != 0 {
		return ctx.theme.danger_bg
	}
	return ctx.theme.surface
}

danger_text_of :: proc(ctx: ^Context) -> canvas.Color {
	if u32(ctx.theme.danger_text) != 0 {
		return ctx.theme.danger_text
	}
	return ctx.theme.text
}

danger_border_of :: proc(ctx: ^Context) -> canvas.Color {
	if u32(ctx.theme.danger_border) != 0 {
		return ctx.theme.danger_border
	}
	return ctx.theme.border
}

// shade scales the colour channels of c by num/den (alpha kept),
// deriving darker tones (pressed primary, checked border) from
// the theme accent so caller overrides carry through.
shade :: proc(c: canvas.Color, num: u32, den: u32) -> canvas.Color {
	v := u32(c)
	scale_ch :: proc(ch: u32, num: u32, den: u32) -> u32 {
		return (ch * num + den / 2) / den
	}
	a := v >> 24
	r := scale_ch((v >> 16) & 0xff, num, den)
	g := scale_ch((v >> 8) & 0xff, num, den)
	b := scale_ch(v & 0xff, num, den)
	return canvas.Color(a << 24 | r << 16 | g << 8 | b)
}

// tint mixes an opaque colour toward white by pct percent,
// deriving the subtle primary hover fill from the theme accent
// (host accent overrides carry through; translucent accents are
// returned unchanged so premultiplication is never broken).
tint :: proc(c: canvas.Color, pct: u32) -> canvas.Color {
	v := u32(c)
	if v >> 24 != 0xff {
		return c
	}
	mix_ch :: proc(ch: u32, pct: u32) -> u32 {
		return ch + (255 - ch) * pct / 100
	}
	r := mix_ch((v >> 16) & 0xff, pct)
	g := mix_ch((v >> 8) & 0xff, pct)
	b := mix_ch(v & 0xff, pct)
	return canvas.Color(0xff00_0000 | r << 16 | g << 8 | b)
}

// colors_close reports whether two colours are within 32 per
// channel (alpha included) — too close to tell apart side by
// side, e.g. the default focus tone on the primary accent fill.
colors_close :: proc(a: canvas.Color, b: canvas.Color) -> bool {
	x, y := u32(a), u32(b)
	for shift in ([3]i32{16, 8, 0}) {
		d := i32((x >> uint(shift)) & 0xff) - i32((y >> uint(shift)) & 0xff)
		if d < 0 {
			d = -d
		}
		if d > 32 {
			return false
		}
	}
	da := i32(x >> 24) - i32(y >> 24)
	if da < 0 {
		da = -da
	}
	return da <= 32
}

// paint_border draws a crisp continuous 1px border inside rect,
// then a bottom edge segment in the darker bottom tone along
// the bottom pixel row between the corner centres. Flat: no
// raised/inner/shadow lines. All drawing is clip-aware via canvas.
paint_border :: proc(ctx: ^Context, rect: canvas.Rect, radius: i32, main: canvas.Color, bottom: canvas.Color) {
	if rect.w <= 0 || rect.h <= 0 {
		return
	}
	bw := max(1, scale_px(ctx, 1))
	dl.stroke_rounded_rect(ctx.dl, rect, radius, bw, main)
	if bottom != main && rect.w > 2 * radius {
		y := f32(rect.y + rect.h) - 0.5
		dl.stroke_line(
			ctx.dl,
			f32(rect.x + radius), y,
			f32(rect.x + rect.w - 1 - radius), y,
			f32(bw), bottom,
		)
	}
}

record_failed :: proc(ctx: ^Context, r: canvas.Rect) {
	if ctx.failed_n < FAILED_RECTS_MAX {
		ctx.failed[ctx.failed_n] = r
		ctx.failed_n += 1
	} else {
		ctx.failed_over = true
	}
}

Ui_Dl_Text_State :: struct {
	ctx: ^Context,
	err: Error,
}

ui_dl_text_proc :: proc(
	user: rawptr,
	c: ^canvas.Canvas,
	x, baseline: i32,
	str: string,
	color: canvas.Color,
	max_w: i32,
	font: u64,
) {
	st := cast(^Ui_Dl_Text_State)user
	if st == nil || st.ctx == nil {
		return
	}
	style := unpack_text_style(font)
	_, err := st.ctx.text.draw(st.ctx.text.ctx, c, x, baseline, str, style, color, max_w)
	if err != nil && st.err == nil {
		st.err = Ui_Error.Text_Failed
	}
}

// paint_frame records the committed tree into ctx.dl, computes
// changed rects via dl.changed, and repaints only those rects.
paint_frame :: proc(ctx: ^Context) -> Error {
	if ctx.dl == nil {
		return Ui_Error.Bad_Config
	}
	if ctx.overlay_record == nil && !ctx.ui_dirty && !ctx.dl_force_full && ctx.dl.has_previous && len(canvas.damage_rects(&ctx.damage)) == 0 {
		ctx.dl_paint_ok = true
		ctx.needs_ack = false
		return nil
	}
	ctx.ui_dirty = false
	dl.begin(ctx.dl, ctx.dmg_w, ctx.dmg_h)
	dl.clear(ctx.dl, ctx.theme.bg)
	first := paint_node(ctx, 0)
	paint_focus_outline(ctx)
	paint_combo_popups(ctx)
	if ctx.overlay_record != nil {
		ctx.overlay_record(ctx.overlay_user, ctx.dl, ctx.dmg_w, ctx.dmg_h)
	}
	force_full := ctx.dl_force_full || ctx.stale_overflow
	if ctx.dl_force_full {
		add_damage(ctx, {0, 0, ctx.dmg_w, ctx.dmg_h})
		ctx.dl_force_full = false
	}
	cerr := dl.changed(ctx.dl, &ctx.damage)
	if cerr != .None {
		add_damage(ctx, {0, 0, ctx.dmg_w, ctx.dmg_h})
		force_full = true
	}
	rects := canvas.damage_rects(&ctx.damage)
	if len(rects) == 0 {
		if cerr == .None && first == nil {
			dl.commit(ctx.dl)
		}
		if ctx.has_prev_surface || ctx.stale_count > 0 || ctx.stale_overflow {
			ctx.stale_count = 0
			ctx.stale_overflow = false
			ctx.prev_pixels = nil
			ctx.has_prev_surface = false
		}
		ctx.dl_paint_ok = (cerr == .None && first == nil)
		ctx.needs_ack = false
		return first
	}
	ctx.failed_n = 0
	ctx.failed_over = false
	text_cb_state := Ui_Dl_Text_State{ctx = ctx}
	prev_surf: canvas.Canvas
	prev_ptr: ^canvas.Canvas = nil
	if ctx.has_prev_surface && ctx.prev_width > 0 && ctx.prev_height > 0 &&
	   ctx.prev_stride >= ctx.prev_width && i64(len(ctx.prev_pixels)) >= i64(ctx.prev_stride) * i64(ctx.prev_height) {
		prev_surf = canvas.canvas_make(ctx.prev_pixels, ctx.prev_width, ctx.prev_height, ctx.prev_stride)
		prev_ptr = &prev_surf
	}
	extra_stale: []canvas.Rect = nil
	if ctx.stale_count > 0 && !ctx.stale_overflow {
		extra_stale = ctx.stale_rects[:ctx.stale_count]
	}
	ctx.painting = true
	perr := dl.paint_with_prev(ctx.dl, &ctx.surface, prev_ptr, rects, ui_dl_text_proc, &text_cb_state, extra_stale, force_full)
	ctx.painting = false
	if ctx.has_prev_surface || ctx.stale_count > 0 || ctx.stale_overflow {
		ctx.stale_count = 0
		ctx.stale_overflow = false
		ctx.prev_pixels = nil
		ctx.has_prev_surface = false
	}
	paint_err: Error = first
	if text_cb_state.err != nil && paint_err == nil {
		paint_err = text_cb_state.err
	}
	if (cerr != .None || perr != .None) && paint_err == nil {
		paint_err = Ui_Error.Bad_Input
	}
	ctx.dl_paint_ok = (cerr == .None && perr == .None && text_cb_state.err == nil && first == nil)
	ctx.needs_ack = true
	return paint_err
}

// focus_ring_geom returns the 1-logical-px border width (bw),
// the total focus stroke width (ring), and how far it extends
// outside the rect (outer), all in device px. The stroke is
// centred on the existing 1px control border: outer/bw device
// px outside the rect, bw inside replacing the border pixel —
// never further inward, at any scale. Total width is at least
// the compact 2px (2*bw); a host focus_ring_w larger than that
// grows only outward.
focus_ring_geom :: proc(ctx: ^Context) -> (bw: i32, ring: i32, outer: i32) {
	bw = max(1, scale_px(ctx, 1))
	ring = max(2 * bw, scale_px(ctx, ctx.theme.focus_ring_w))
	outer = ring - bw
	return
}

// focus_outset_rect expands rect by the focus stroke's outer
// extent (saturating, like inset_rect). Commits damage this
// rect for the previous and current focus (frame.odin) so the
// outer pixel row repaints on every focus transition.
focus_outset_rect :: proc(ctx: ^Context, rect: canvas.Rect) -> canvas.Rect {
	_, _, outer := focus_ring_geom(ctx)
	return {
		sat_i32(i64(rect.x) - i64(outer)),
		sat_i32(i64(rect.y) - i64(outer)),
		sat_add(rect.w, sat_add(outer, outer)),
		sat_add(rect.h, sat_add(outer, outer)),
	}
}

paint_node :: proc(ctx: ^Context, idx: i32) -> Error {
	n := &ctx.nodes[idx]
	if !n.c_visible && idx != 0 {
		return nil
	}
	pushed := false
	if idx != 0 {
		// Prune subtrees entirely outside the viewport before recording.
		vis := canvas.intersect(n.c_clip, {0, 0, ctx.dmg_w, ctx.dmg_h})
		if vis.w <= 0 || vis.h <= 0 {
			return nil
		}
		if n.c_first < 0 {
			r := n.c_rect
			if r.x + r.w <= vis.x || r.x >= vis.x + vis.w ||
			   r.y + r.h + 32 <= vis.y || r.y - 32 >= vis.y + vis.h {
				return nil
			}
		}
		if ctx.nodes[n.c_parent].c_clip != n.c_clip {
			pushed = dl.push_clip(ctx.dl, n.c_clip)
			if !pushed {
				return Ui_Error.Bad_Input
			}
		}
	}
	defer {
		if pushed {
			_ = dl.pop_clip(ctx.dl)
		}
	}
	rect := n.c_rect
	bg := widget_bg(ctx, n)
	if rect_area(rect) && u32(bg) >> 24 != 0 && !bg_covered_by_child(ctx, n) {
		if n.kind == .Button {
			// Per-corner fill matches the per-corner border, so
			// no square background corners poke out past it.
			dl.fill_rounded_rect_corners(ctx.dl, rect, effective_button_corners(ctx, n), bg)
		} else if n.kind == .Container || n.kind == .Card || n.kind == .Icon_Button || n.kind == .Chip || n.kind == .Segmented || n.kind == .Select_Button || n.kind == .Nav_Row || n.kind == .Settings_Card {
			dl.fill_rounded_rect_corners(ctx.dl, rect, container_corners(ctx, n, rect), bg)
		} else if n.kind == .Text_Field {
			dl.fill_rounded_rect(ctx.dl, rect, text_field_radius(ctx, n), bg)
		} else if n.kind == .Text_Area || n.kind == .File_Picker {
			dl.fill_rounded_rect(ctx.dl, rect, scale_px(ctx, ctx.theme.radius), bg)
		} else if n.c_style.has_radius {
			dl.fill_rounded_rect(ctx.dl, rect, scale_px(ctx, max(0, n.c_style.radius)), bg)
		} else {
			dl.fill_rect(ctx.dl, rect, bg)
		}
	}
	first := paint_widget(ctx, idx)
	scroll_layer := false
	if n.kind == .Scroll_Area && (n.content_h > n.c_rect.h || n.content_w > n.c_rect.w) && rect_area(n.c_rect) {
		layer_rect := n.c_rect
		if g, ok := scrollbar_geom(ctx, idx); ok {
			layer_rect.w = max(0, layer_rect.w - g.lane.w)
		}
		if rect_area(layer_rect) {
			scroll_layer = dl.push_layer_screen(ctx.dl, scroll_layer_key(idx, n.generation), layer_rect, {-n.scroll_x, -n.scroll_y})
		}
	}
	for ch := n.c_first; ch >= 0; ch = ctx.nodes[ch].c_next {
		if e := paint_node(ctx, ch); e != nil && first == nil {
			first = e
		}
	}
	if scroll_layer {
		_ = dl.pop_layer(ctx.dl)
	}
	if n.kind == .Button_Group {
		// Hovered/pressed/focused children repaint on top, so
		// an adjacent sibling cannot overwrite their border
		// (or the fill under the focus ring) at the 1px seam.
		for ch := n.c_first; ch >= 0; ch = ctx.nodes[ch].c_next {
			cn := &ctx.nodes[ch]
			focused := ch == ctx.focus_idx && cn.generation == ctx.focus_gen
			if cn.kind == .Button && cn.c_visible && (cn.hovered || cn.pressed || focused) {
				if e := paint_node(ctx, ch); e != nil && first == nil {
					first = e
				}
			}
		}
	}
	if n.kind == .Scroll_Area {
		paint_h_scrollbar(ctx, idx)
		if e := paint_scrollbar(ctx, idx); e != nil && first == nil {
			first = e
		}
	}
	return first
}

scroll_layer_key :: #force_inline proc(idx: i32, gen: u32) -> u64 {
	return (u64(gen) << 32) | u64(u32(idx))
}

// paint_focus_outline draws the centred focus stroke for the
// committed focus node after the whole tree painted (topmost,
// so following siblings cannot overpaint its outer row). The
// stroke is one border-width outside the rect plus the border
// pixel row itself (replaced by the band colour), nothing
// further inward — text, caret and padding keep their usual
// interior. No stacked inner band, no bevel. It paints against
// the ancestor clip chain only (root..parent c_clips over the
// damage clip), never the node's own c_clip, which may equal
// its own bounds (pad-0 stretched parent) and would clip the
// outer row; ancestor and scroll clips still apply.
// ancestor_clip_of intersects the committed c_clips on the
// root..parent chain of idx (the clip the focus outline paints
// against, before the damage clip). Used by the focus painter
// and by damage accounting so a clip-only change (scroll,
// ancestor resize) counts as an outline change.
ancestor_clip_of :: proc(ctx: ^Context, idx: i32) -> canvas.Rect {
	clip := ctx.nodes[0].c_clip
	depth := 0
	for p := ctx.nodes[idx].c_parent; p >= 0 && depth < MAX_DEPTH; p = ctx.nodes[p].c_parent {
		clip = rect_inter(clip, ctx.nodes[p].c_clip)
		depth += 1
		if p == 0 {
			break
		}
	}
	return clip
}

paint_focus_outline :: proc(ctx: ^Context) {
	idx := ctx.focus_idx
	if idx < 0 || int(idx) >= len(ctx.nodes) {
		return
	}
	n := &ctx.nodes[idx]
	if !n.used || n.staged_new || !n.c_visible || n.generation != ctx.focus_gen || !focusable_kind(n.kind) || !focus_outline_visible(ctx, n) {
		return
	}
	rect := n.c_rect
	if !rect_area(rect) {
		return
	}
	_, ring, outer := focus_ring_geom(ctx)
	corners := canvas.corners_all(scale_px(ctx, ctx.theme.radius))
	if n.kind == .Button {
		corners = effective_button_corners(ctx, n)
	} else if n.kind == .Icon_Button {
		corners = own_button_corners(ctx, n.c_rounding, n.c_corners, n.c_rect)
	} else if n.kind == .Chip {
		corners = canvas.corners_all(max(0, n.c_rect.h / 2))
	}
	band := ctx.theme.focus
	if n.c_style.has_radius {
		corners = canvas.corners_all(scale_px(ctx, max(0, n.c_style.radius)))
	}
	bg := widget_bg(ctx, n)
	if u32(bg) >> 24 != 0 && colors_close(band, bg) {
		// Focus tone would vanish against this fill (the
		// default green focus on a green primary): switch
		// to the contrasting ink directly against the fill.
		// A host focus colour far from the fill is kept.
		if (n.kind == .Button || n.kind == .Icon_Button) && n.c_primary && !n.c_disabled {
			band = primary_ink(ctx, primary_fill_ref(ctx, n))
		} else if (n.kind == .Button || n.kind == .Icon_Button) && n.c_danger && !n.c_disabled {
			band = danger_text_of(ctx)
		} else {
			band = ctx.theme.text
		}
	}
	if ft := anim_focus_t(ctx, idx); ft < 1 {
		backdrop := bg
		if u32(backdrop) >> 24 == 0 {
			backdrop = ctx.theme.bg
		}
		band = blend_color(backdrop, band, ft)
	}
	if !dl.push_clip(ctx.dl, ancestor_clip_of(ctx, idx)) {
		return
	}
	orect := focus_outset_rect(ctx, rect)
	dl.stroke_rounded_rect_corners(ctx.dl, orect, canvas.Corner_Radii{corners.tl + outer, corners.tr + outer, corners.br + outer, corners.bl + outer}, ring, band)
	_ = dl.pop_clip(ctx.dl)
}

widget_bg :: proc(ctx: ^Context, n: ^Node) -> canvas.Color {
	// List/Table repurpose style.bg as the cursor-row fill (see
	// lt_sel_fill), so the generic full-widget fill must not
	// consume it there.
	if n.kind != .Root && n.kind != .List && n.kind != .Table && u32(n.c_style.bg) != 0 {
		return n.c_style.bg // explicit per-widget fill wins
	}
	switch n.kind {
	case .Root:
		return ctx.theme.bg
	case .Label, .Progress, .Toggle, .Radio, .Slider, .Separator, .Spacer, .Button_Group, .Group_Box, .Grid, .Tabs, .Split_Pane, .Image, .Center, .Stack, .Spinner, .Menu_Bar, .Canvas_View:
		// Transparent: the container surface (or bg) beneath
		// shows through. canvas fill with alpha 0 is a no-op,
		// so this never paints black over a previous frame;
		// damage rects are cleared to bg before every paint.
		return canvas.Color(0)
	case .Button:
		if n.c_disabled {
			return canvas.Color(0) if n.c_ghost else disabled_bg_of(ctx)
		}
		if n.c_primary {
			return anim_state_color(ctx, n, ctx.theme.accent, tint(ctx.theme.accent, 10), shade(ctx.theme.accent, 85, 100))
		}
		if n.c_danger {
			base := danger_bg_of(ctx)
			return anim_state_color(ctx, n, base, tint(base, 10), shade(base, 85, 100))
		}
		base := ctx.theme.surface
		if n.c_ghost {
			base = canvas.Color(0) // transparent ghost; see Label
		}
		return anim_state_color(ctx, n, base, ctx.theme.hover, ctx.theme.pressed)
	case .Container:
		if u32(n.c_bg) != 0 {
			return n.c_bg
		}
		if n.c_bordered {
			return ctx.theme.surface
		}
		return canvas.Color(0)
	case .Card:
		return ctx.theme.surface
	case .Icon_Button:
		return icon_button_bg(ctx, n)
	case .Chip:
		if n.c_disabled {
			return disabled_bg_of(ctx)
		}
		if n.c_value {
			return theme.accent_weak_of(ctx.theme)
		}
		return anim_state_color(ctx, n, ctx.theme.surface, ctx.theme.hover, ctx.theme.pressed)
	case .Segmented:
		return theme.surface_2_of(ctx.theme)
	case .Select_Button:
		if n.c_disabled {
			return disabled_bg_of(ctx)
		}
		return anim_state_color(ctx, n, ctx.theme.surface, ctx.theme.hover, ctx.theme.pressed)
	case .Nav_Row:
		if n.c_disabled {
			return canvas.Color(0)
		}
		if n.c_value && !n.pressed {
			return theme.accent_weak_of(ctx.theme)
		}
		base := canvas.Color(0)
		if n.c_value {
			base = theme.accent_weak_of(ctx.theme)
		}
		return anim_state_color(ctx, n, base, ctx.theme.hover, ctx.theme.pressed)
	case .Settings_Card:
		return ctx.theme.surface
	case .Toggle_Switch, .Settings_Row, .Stepper, .Search_Field, .Combo_Box, .Tree_View, .Collapsing_Header:
		return canvas.Color(0) // paint their own rounded fill
	case .Column, .Row:
		return canvas.Color(0) if n.c_ghost else ctx.theme.surface
	case .Checkbox, .Text_Field, .Text_Area, .Scroll_Area, .List, .Table, .File_Picker, .Number_Input:
		return ctx.theme.surface
	}
	return ctx.theme.bg
}

