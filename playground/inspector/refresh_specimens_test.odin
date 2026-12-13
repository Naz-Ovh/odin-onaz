#+build !js
package inspector

import "core:testing"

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
