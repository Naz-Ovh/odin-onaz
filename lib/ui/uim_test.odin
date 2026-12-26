#+build !js
// UIM tests: app icons (M3), stretch columns (M2), rich cells
// (M1), stepper (M8) and search field (M10). Rig from ui_test.
package ui

import "core:strings"
import "core:testing"
import "onaz:gfx/canvas"

// uim_square_icon is a 24-grid square outline in design coords.
uim_square_points := [4][2]f32{{4, 4}, {20, 4}, {20, 20}, {4, 20}}
uim_square_subs := []canvas.Path_Subpath{{points = uim_square_points[:], closed = true}}

@(test)
test_uim_app_icon_draw :: proc(t: ^testing.T) {
	pixels := make([]u32, 48 * 48)
	defer delete(pixels)
	c := canvas.canvas_make(pixels, 48, 48, 48)
	icon := App_Icon{subpaths = uim_square_subs}
	red := canvas.Color(0xffff0000)
	draw_app_icon(&c, &icon, 0, 0, 24, red)
	// Top edge of the square (design y=4 at size 24) carries ink.
	got := pixels[4*48+12]
	testing.expect(t, got != 0 && (got >> 16) & 0xff > 100, "app icon strokes its top edge")
	// Empty ref draws nothing; built-in ref wins over nothing.
	before := pixels[30*48+30]
	draw_icon_ref(&c, {}, 24, 24, 24, red)
	testing.expect(t, pixels[30*48+30] == before, "empty icon ref is a no-op")
	// One Icon_Ref holds either a built-in or an app icon.
	ref: Icon_Ref = canvas.Icon.Search
	testing.expect(t, ref == canvas.Icon.Search, "builtin ref")
	ref = &icon
	testing.expect(t, ref == Icon_Ref(&icon), "app ref")
}

@(test)
test_uim_stretch_column :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	cols := [3]Table_Column{
		{title = "Fixed", width = 60, min_width = 48, align = .Left, sortable = false},
		{title = "Name", width = 48, min_width = 48, align = .Left, sortable = true, stretch = true},
		{title = "Size", width = 40, min_width = 48, align = .Right, sortable = false},
	}
	// Size column min (48) exceeds its width (40): base clamps to 48.
	st: LT_App
	lt_reset_app(&st)
	err := frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000)
	testing.expect(t, err == nil, "stretch begin")
	column(&r.ctx, {id = "root", gap = 0, pad = 0})
	sel := 0
	_ = table(&r.ctx, cols[:], 3, &sel, &st, lt_get_cell, {id = "table", grow = 1})
	end(&r.ctx)
	committed, ferr := frame_end(&r.ctx)
	testing.expect(t, committed && ferr == nil, "stretch commits")
	_ = context_present_ack(&r.ctx, true)
	idx := find_id(&r.ctx, "table")
	n := &r.ctx.nodes[idx]
	_, w0, _ := lt_col_rect(&r.ctx, n, 0)
	_, w1, _ := lt_col_rect(&r.ctx, n, 1)
	_, w2, _ := lt_col_rect(&r.ctx, n, 2)
	testing.expect(t, w0 == 60 && w2 == 48, "fixed columns keep clamped widths")
	testing.expect(t, w1 == 200 - 60 - 48, "stretch column fills the leftover")
	testing.expect(t, w0 + w1 + w2 == n.c_rect.w, "columns sum to the viewport width")
}

Uim_Rich_App :: struct {
	calls: int,
}

uim_rich_cell :: proc(user: rawptr, row: int, col: int, buf: []u8) -> Table_Cell {
	st := cast(^Uim_Rich_App)user
	st.calls += 1
	_ = buf
	switch col {
	case 0:
		return {kind = .Tile, text = "movie.mp4", tile_color = canvas.Color(0xff203040), tile_label = "MP4"}
	case 1:
		return {kind = .Two_Line, text = "Name", meta = "3 MB"}
	case 2:
		return {kind = .Progress, frac = 0.5, meta = "12 MB/s"}
	}
	return {kind = .Icon_Text, text = "find", icon = canvas.Icon.Search}
}

@(test)
test_uim_rich_cells_visible_only :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	st: Uim_Rich_App
	cols := [4]Table_Column{
		{title = "File", width = 70, min_width = 48, align = .Left},
		{title = "Name", width = 70, min_width = 48, align = .Left},
		{title = "Speed", width = 70, min_width = 48, align = .Left},
		{title = "Find", width = 70, min_width = 48, align = .Left},
	}
	err := frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000)
	testing.expect(t, err == nil, "rich begin")
	column(&r.ctx, {id = "root", gap = 0, pad = 0})
	sel := 0
	_ = table(&r.ctx, cols[:], 10000, &sel, &st, nil, {id = "table", grow = 1, row_height = 40, rich_cell = uim_rich_cell})
	end(&r.ctx)
	committed, ferr := frame_end(&r.ctx)
	testing.expect(t, committed && ferr == nil, "rich commits")
	_ = context_present_ack(&r.ctx, true)
	testing.expect(t, st.calls > 0 && st.calls <= 40, "rich cells queried for visible rows only")
	// The tile colour paints somewhere in the first row band.
	found := false
	for y in 0..<60 {
		for x in 0..<70 {
			if r.pixels[y*200+x] == u32(canvas.Color(0xff203040)) {
				found = true
			}
		}
	}
	testing.expect(t, found, "tile colour fills the tile box")
}

@(test)
test_uim_stepper_pointer_and_keys :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	value := 1
	res_changed := false
	frame :: proc(t: ^testing.T, r: ^Rig, value: ^int, out_changed: ^bool) {
		testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil, "stepper begin")
		column(&r.ctx, {id = "root", pad = 8})
		out_changed^ = stepper(&r.ctx, value, {id = "step", min = 0, max = 2, step = 1, align = .Start})
		end(&r.ctx)
		committed, ferr := frame_end(&r.ctx)
		testing.expect(t, committed && ferr == nil, "stepper commits")
		_ = context_present_ack(&r.ctx, true)
	}
	frame(t, r, &value, &res_changed)
	testing.expect(t, value == 1 && !res_changed, "stepper starts at passed value")
	rect := r.ctx.nodes[find_id(&r.ctx, "step")].c_rect
	cx, cy := center_of(rect)
	click(t, r, rect.x + rect.w - 4, cy) // increment zone
	frame(t, r, &value, &res_changed)
	testing.expect(t, value == 2 && res_changed, "plus zone increments")
	// At max the plus zone clamps and reports no change.
	click(t, r, rect.x + rect.w - 4, cy)
	frame(t, r, &value, &res_changed)
	testing.expect(t, value == 2 && !res_changed, "stepper clamps at max")
	// Arrow keys step from the committed value.
	_, kerr := dispatch(&r.ctx, Event(Key{code = .Left, down = true}))
	testing.expect(t, kerr == nil, "stepper key dispatch")
	frame(t, r, &value, &res_changed)
	testing.expect(t, value == 1 && res_changed, "Left arrow decrements")
	_ = cx
}

@(test)
test_uim_search_field_hint_and_clear :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	_ = rig_text(r, "")
	changed := false
	frame :: proc(t: ^testing.T, r: ^Rig, out: ^bool) {
		testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil, "search begin")
		column(&r.ctx, {id = "root", pad = 8})
		out^ = search_field(&r.ctx, &r.field, {id = "search", placeholder = "Search files", hint = "Ctrl K", grow = 1})
		end(&r.ctx)
		committed, ferr := frame_end(&r.ctx)
		testing.expect(t, committed && ferr == nil, "search commits")
		_ = context_present_ack(&r.ctx, true)
	}
	frame(t, r, &changed)
	idx := find_id(&r.ctx, "search")
	n := &r.ctx.nodes[idx]
	_, hint_ok := search_hint_rect(&r.ctx, n)
	testing.expect(t, hint_ok, "hint chip rect exists while empty")
	_, clear_ok := search_clear_rect(&r.ctx, n)
	testing.expect(t, !clear_ok, "no clear button while empty")
	// Non-empty value shows the clear button; clicking it clears.
	_ = rig_text(r, "hello")
	frame(t, r, &changed)
	crect, cok := search_clear_rect(&r.ctx, n)
	testing.expect(t, cok, "clear rect exists while non-empty")
	cx, cy := center_of(crect)
	click(t, r, cx, cy)
	frame(t, r, &changed)
	testing.expect(t, changed && strings.builder_len(r.field) == 0, "clear click empties the field")
}

@(test)
test_uim_app_icon_in_nav_and_button :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	icon := App_Icon{subpaths = uim_square_subs}
	ref: Icon_Ref = &icon
	draw :: proc(r: ^Rig, icon: ^App_Icon, ref: Icon_Ref) {
		column(&r.ctx, {id = "root", pad = 8})
		_ = nav_row(&r.ctx, "Files", ref, false, {id = "nav-app"})
		_ = nav_row(&r.ctx, "Files", .Search, false, {id = "nav-plain"})
		_ = button(&r.ctx, "Open", {id = "btn-app", icon = ref, align = .Start})
		end(&r.ctx)
	}
	rig_frame_ex(t, r, draw, &icon, ref)
	nav := &r.ctx.nodes[find_id(&r.ctx, "nav-app")]
	plain := &r.ctx.nodes[find_id(&r.ctx, "nav-plain")]
	testing.expect(t, nav.c_icon_ref == ref, "nav row stages the app icon")
	testing.expect(t, nav.c_rect.w == plain.c_rect.w, "app icon slot sizes like the builtin slot")
	btn := &r.ctx.nodes[find_id(&r.ctx, "btn-app")]
	testing.expect(t, btn.c_icon_ref == ref && btn.c_indet, "button stages the app icon")
}

// rig_frame_ex is rig_frame with a two-argument draw closure.
rig_frame_ex :: proc(t: ^testing.T, r: ^Rig, draw: proc(r: ^Rig, icon: ^App_Icon, ref: Icon_Ref), icon: ^App_Icon, ref: Icon_Ref) {
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil, "frame_ex begin")
	draw(r, icon, ref)
	committed, ferr := frame_end(&r.ctx)
	testing.expect(t, committed && ferr == nil, "frame_ex commits")
	testing.expect(t, context_present_ack(&r.ctx, true) == nil, "frame_ex ack")
}