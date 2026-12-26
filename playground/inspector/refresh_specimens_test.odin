#+build !js
package inspector

import "core:testing"
import "onaz:gfx/canvas"
import overlay "onaz:ui/overlay"
import ui "onaz:ui"

@(test)
test_refresh_component_mapping :: proc(t: ^testing.T) {
	c, ok := component_from_name("refresh")
	testing.expect(t, ok && c == .Refresh, "refresh maps by name")
	testing.expect(t, valid_component("refresh"), "refresh is a valid CLI component")
	testing.expect(t, COMPONENT_COUNT == 40, "sidebar count stays frozen at forty")
	testing.expect(t, comp_title(.Refresh) == "UI refresh", "refresh title")
}

@(test)
test_refresh_specimen_mounts :: proc(t: ^testing.T) {
	r := rig_make(t, "refresh")
	defer rig_free(r)
	pump(t, r)
	for id in ([5]string{"r-add", "r-seg", "r-chip-all", "r-card", "r-sw1"}) {
		testing.expect(t, find_node(r.s, id) >= 0, "refresh specimen node mounted")
	}
	testing.expect(t, r.s.refresh.switch_on, "switch starts on")
	testing.expect(t, r.s.refresh.seg_active == 0, "segment starts at first")
}

@(test)
test_refresh_specimen_interactions :: proc(t: ^testing.T) {
	r := rig_make(t, "refresh")
	defer rig_free(r)
	pump(t, r)
	click_id(t, r, "r-chip-video")
	testing.expect(t, r.s.refresh.chip_sel == 2, "chip selection applied")
	testing.expect(t, event_has(r.s, "chip Video"), "chip event reported")
	click_id(t, r, "r-nav-fin")
	testing.expect(t, r.s.refresh.nav_sel == 2, "nav selection applied")
	click_id(t, r, "r-sw1")
	testing.expect(t, !r.s.refresh.switch_on, "switch flipped off")
	idx := find_node(r.s, "r-seg")
	if idx >= 0 {
		rect := r.s.ctx.nodes[idx].c_rect
		click_at(t, r, rect.x + rect.w - 6, rect.y + rect.h / 2)
	}
	testing.expect(t, r.s.refresh.seg_active == 2, "segment selection applied")
}

@(test)
test_refresh_uim_pieces :: proc(t: ^testing.T) {
	r := rig_make(t, "refresh")
	defer rig_free(r)
	pump(t, r)
	for id in ([4]string{"r-step", "r-search", "r-rich", "r-nav-app"}) {
		testing.expect(t, find_node(r.s, id) >= 0, "UIM specimen node mounted")
	}
	// Stepper plus zone increments (starts at 3).
	idx := find_node(r.s, "r-step")
	if idx >= 0 {
		rect := r.s.ctx.nodes[idx].c_rect
		click_at(t, r, rect.x + rect.w - 4, rect.y + rect.h / 2)
	}
	testing.expect(t, r.s.refresh.step_val == 4, "stepper increment applied")
	// Select button opens the list; Down+Enter picks Desktop.
	click_id(t, r, "r-sel2")
	pump(t, r)
	testing.expect(t, overlay.select_dropdown_is_open(&r.s.refresh.sel_dd), "select list opened from button")
	send(t, r, ui.Event(ui.Key{code = .Down, down = true}))
	send(t, r, ui.Event(ui.Key{code = .Enter, down = true}))
	pump(t, r)
	testing.expect(t, r.s.refresh.sel_idx == 1, "select choice applied")
	testing.expect(t, !overlay.select_dropdown_is_open(&r.s.refresh.sel_dd), "select list closed after pick")
}
@(test)
test_refresh_uif_pieces :: proc(t: ^testing.T) {
	r := rig_make(t, "refresh")
	defer rig_free(r)
	pump(t, r)
	name_idx := find_node(r.s, "r-name")
	testing.expect(t, name_idx >= 0, "UIF icon text field mounted")
	if name_idx >= 0 {
		nn := &r.s.ctx.nodes[name_idx]
		testing.expect(t, nn.c_icon_ref == canvas.Icon.Folder, "leading icon staged")
		// Nominal 28px field height at this density (the plain
		// select/button parity is asserted in ui/uif_test.odin;
		// r-sel carries a pad_x style, so it sizes taller).
		testing.expect_value(t, nn.c_rect.h, i32(28))
	}
	rich_idx := find_node(r.s, "r-rich")
	testing.expect(t, rich_idx >= 0, "UIF styled rich table mounted")
	if rich_idx >= 0 {
		rn := &r.s.ctx.nodes[rich_idx]
		testing.expect(t, u32(rn.c_style.bg) != 0, "selection wash staged")
		testing.expect(t, u32(rn.c_style.border) != 0, "selection marker staged")
		testing.expect_value(t, rn.c_mark_w, i32(3))
	}
	testing.expect(t, COMPONENT_COUNT == 40, "sidebar count stays frozen at forty")
}

@(test)
test_refresh_uip_pieces :: proc(t: ^testing.T) {
	r := rig_make(t, "refresh")
	defer rig_free(r)
	pump(t, r)
	// No-hint settings row: empty name slot, switch centred.
	row4 := find_node(r.s, "r-row3")
	testing.expect(t, row4 >= 0, "no-hint settings row mounted")
	if row4 >= 0 {
		rn := &r.s.ctx.nodes[row4]
		testing.expect(t, rn.c_name == "", "no-hint row carries no hint")
		testing.expect(t, rn.c_text == "Compact rows", "no-hint row title")
	}
	// Segmented none state: starts at -1, click activates.
	seg_idx := find_node(r.s, "r-seg-none")
	testing.expect(t, seg_idx >= 0, "segmented-none specimen mounted")
	if seg_idx >= 0 {
		testing.expect_value(t, r.s.ctx.nodes[seg_idx].c_active, i32(-1))

	}
	// Progress thickness: default vs 12px committed.
	pd := find_node(r.s, "r-prog-def")
	pt := find_node(r.s, "r-prog-thick")
	testing.expect(t, pd >= 0 && pt >= 0, "progress specimens mounted")
	if pt >= 0 {
		testing.expect_value(t, r.s.ctx.nodes[pt].c_cols, i32(12))
	}
	// Buttons are 24px; fields and dropdowns share 28px.
	btn := find_node(r.s, "r-h-btn")
	testing.expect(t, btn >= 0, "height specimen mounted")
	if btn >= 0 {
		testing.expect_value(t, r.s.ctx.nodes[btn].c_rect.h, i32(24))
	}
	ids := [4]string{"r-h-sel", "r-h-txt", "r-h-step", "r-h-search"}
	h0: i32 = -1
	for id in ids {
		idx := find_node(r.s, id)
		testing.expect(t, idx >= 0, "height specimen mounted")
		if idx >= 0 {
			h := r.s.ctx.nodes[idx].c_rect.h
			if h0 < 0 {
				h0 = h
			}
			testing.expect_value(t, h, h0)
		}
	}
	testing.expect_value(t, h0, i32(28))
}

@(test)
test_refresh_tree_check_specimen :: proc(t: ^testing.T) {
	r := rig_make(t, "refresh")
	defer rig_free(r)
	pump(t, r)
	tree_idx := find_node(r.s, "r-tree")
	testing.expect(t, tree_idx >= 0, "tree-check specimen mounted")
	testing.expect(t, r.s.refresh.tree_check[0] == .Partial, "Music row starts Partial")
	testing.expect(t, r.s.refresh.tree_check[2] == .Unchecked, "Jazz row starts Unchecked")
	testing.expect(t, r.s.refresh.tree_expanded[0], "Music row starts expanded")
	testing.expect(t, !r.s.refresh.tree_expanded[3], "Photos row starts collapsed")
	// Click toggling itself is covered end-to-end in the ui
	// package (list_table_check_test); this specimen sits
	// below the rich table, outside the rig's 480px viewport.
}
