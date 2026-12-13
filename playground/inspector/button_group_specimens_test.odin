// Headless tests for the button rounding controls and the
// button-group specimen: selector/corner pending flow, group
// overlap/selection, orientation, disabled and reset.
package inspector

import "core:testing"
import "onaz:gfx/canvas"
import ui "onaz:ui"

@(test)
test_button_rounding_specimen :: proc(t: ^testing.T) {
	r := rig_make(t, "button")
	defer rig_free(r)
	pump(t, r)
	testing.expect(t, r.s.btn_rounding == .Default, "button rounding defaults to Default")
	idx := find_node(r.s, "spec-btn")
	testing.expect(t, idx >= 0 && r.s.ctx.nodes[idx].c_rounding == .Default, "specimen commits Default rounding")
	testing.expect(t, find_node(r.s, "prop-btn-corner-tl-inc") < 0, "corner rows hidden unless Custom")
	click_id(t, r, "prop-btn-round-full")
	testing.expect(t, r.s.btn_rounding == .Full, "Full selector lands")
	idx = find_node(r.s, "spec-btn")
	testing.expect(t, idx >= 0 && r.s.ctx.nodes[idx].c_rounding == .Full, "Full rounding committed to specimen")
	testing.expect(t, event_has(r.s, "Button rounding: Full"), "full rounding event")
	// Pill corner pixels: cut TL shows the preview surface, fill inside arc.
	spec, sok := rect_of(r.s, "spec-btn")
	testing.expect(t, sok, "button specimen rect exists")
	testing.expect(t, pixel_at(r, spec.x, spec.y) == u32(r.s.th.surface), "pill TL corner shows preview surface")
	testing.expect(t, pixel_at(r, spec.x + spec.w / 2, spec.y) == u32(r.s.th.accent), "pill top middle is primary fill")
	click_id(t, r, "prop-btn-round-custom")
	testing.expect(t, r.s.btn_rounding == .Custom, "Custom selector lands")
	testing.expect(t, find_node(r.s, "prop-btn-corner-tl-inc") >= 0, "corner rows appear for Custom")
	testing.expect(t, find_node(r.s, "prop-btn-corner-tr-inc") >= 0 && find_node(r.s, "prop-btn-corner-br-dec") >= 0 && find_node(r.s, "prop-btn-corner-bl-inc") >= 0, "all button corner steppers render for Custom")
	testing.expect(t, r.s.btn_corners == canvas.Corner_Radii{10, 2, 10, 2}, "custom corner defaults")
	click_id(t, r, "prop-btn-corner-tl-inc")
	testing.expect(t, r.s.btn_corners.tl == 11, "TL increment lands")
	idx = find_node(r.s, "spec-btn")
	testing.expect(t, idx >= 0 && r.s.ctx.nodes[idx].c_corners.tl == 11, "TL increment committed")
	testing.expect(t, event_has(r.s, "Button corners changed"), "corner event")
	click_id(t, r, "prop-btn-corner-tr-dec")
	testing.expect(t, r.s.btn_corners.tr == 1, "TR decrement lands")
	click_id(t, r, "prop-btn-corner-br-inc")
	click_id(t, r, "prop-btn-corner-br-inc")
	testing.expect(t, r.s.btn_corners.br == 12, "BR increments land")
	idx = find_node(r.s, "spec-btn")
	testing.expect(t, idx >= 0 && r.s.ctx.nodes[idx].c_corners.br == 12 && r.s.ctx.nodes[idx].c_corners.tr == 1, "asymmetric corners committed")
	// Custom TL=11 cuts the corner; TR=1 stays effectively sharp.
	testing.expect(t, pixel_at(r, spec.x, spec.y) == u32(r.s.th.surface), "custom TL corner cut")
	testing.expect(t, pixel_at(r, spec.x + spec.w - 1, spec.y + 2) == u32(r.s.th.accent), "custom TR corner sharp")
}

@(test)
test_button_group_specimen :: proc(t: ^testing.T) {
	r := rig_make(t, "button-group")
	defer rig_free(r)
	pump(t, r)
	testing.expect(t, COMPONENT_COUNT == 37 && len(component_names) == 37, "37 components")
	testing.expect(t, valid_component("button-group"), "button-group is a valid component")
	gidx := find_node(r.s, "spec-btn-group")
	testing.expect(t, gidx >= 0 && r.s.ctx.nodes[gidx].kind == .Button_Group, "group container committed")
	testing.expect(t, r.s.grp_selected == 1, "center selected by default")
	cidx := find_node(r.s, "spec-grp-center")
	testing.expect(t, cidx >= 0 && r.s.ctx.nodes[cidx].c_primary, "selected segment paints primary")
	lidx := find_node(r.s, "spec-grp-left")
	testing.expect(t, lidx >= 0 && !r.s.ctx.nodes[lidx].c_primary, "unselected segment paints default")
	left, lok := rect_of(r.s, "spec-grp-left")
	center, cok := rect_of(r.s, "spec-grp-center")
	right, rok := rect_of(r.s, "spec-grp-right")
	testing.expect(t, lok && cok && rok, "group segment rects exist")
	testing.expect(t, center.x == left.x + left.w - 1, "segments overlap by 1px (left/center)")
	testing.expect(t, right.x == center.x + center.w - 1, "segments overlap by 1px (center/right)")
	click_id(t, r, "spec-grp-right")
	testing.expect(t, r.s.grp_selected == 2, "right segment selects")
	ridx := find_node(r.s, "spec-grp-right")
	testing.expect(t, ridx >= 0 && r.s.ctx.nodes[ridx].c_primary, "right segment becomes primary")
	testing.expect(t, event_has(r.s, "Button group: Right"), "group selection event")
	click_id(t, r, "prop-grp-vertical")
	testing.expect(t, r.s.grp_vertical, "vertical toggle lands")
	gidx = find_node(r.s, "spec-btn-group")
	testing.expect(t, gidx >= 0 && r.s.ctx.nodes[gidx].c_vertical, "vertical orientation committed")
	left2, _ := rect_of(r.s, "spec-grp-left")
	center2, _ := rect_of(r.s, "spec-grp-center")
	testing.expect(t, center2.y == left2.y + left2.h - 1, "vertical segments overlap by 1px")
	testing.expect(t, center2.x == left2.x, "vertical segments share one column")
	testing.expect(t, event_has(r.s, "Button group: Vertical"), "vertical event")
	click_id(t, r, "prop-grp-horizontal")
	testing.expect(t, !r.s.grp_vertical, "horizontal toggle lands back")
	click_id(t, r, "prop-grp-round-full")
	testing.expect(t, r.s.grp_rounding == .Full, "group Full rounding lands")
	gidx = find_node(r.s, "spec-btn-group")
	testing.expect(t, gidx >= 0 && r.s.ctx.nodes[gidx].c_rounding == .Full, "group rounding committed")
	testing.expect(t, event_has(r.s, "Button group rounding: Full"), "group rounding event")
	testing.expect(t, find_node(r.s, "prop-grp-corner-tl-inc") < 0, "group corner steppers hidden unless Custom")
	click_id(t, r, "prop-grp-round-custom")
	testing.expect(t, r.s.grp_rounding == .Custom, "group Custom rounding lands")
	testing.expect(t, find_node(r.s, "prop-grp-corner-tr-inc") >= 0 && find_node(r.s, "prop-grp-corner-br-dec") >= 0 && find_node(r.s, "prop-grp-corner-bl-inc") >= 0, "group corner steppers render for Custom")
	click_id(t, r, "prop-grp-corner-tl-inc")
	testing.expect(t, r.s.grp_corners.tl == 9, "group TL increment lands")
	gidx = find_node(r.s, "spec-btn-group")
	testing.expect(t, gidx >= 0 && r.s.ctx.nodes[gidx].c_corners.tl == 9, "group TL corner committed")
	click_id(t, r, "prop-grp-corner-bl-dec")
	testing.expect(t, r.s.grp_corners.bl == 7, "group BL decrement lands")
	testing.expect(t, event_has(r.s, "Button group corners changed"), "group corner event")
	click_id(t, r, "prop-disabled")
	testing.expect(t, r.s.grp_disabled, "group disabled lands")
	lidx = find_node(r.s, "spec-grp-left")
	testing.expect(t, lidx >= 0 && r.s.ctx.nodes[lidx].c_disabled, "group segments disabled")
	before := r.s.grp_selected
	click_id(t, r, "spec-grp-left")
	testing.expect(t, r.s.grp_selected == before, "disabled group does not select")
	click_id(t, r, "reset")
	testing.expect(t, !r.s.grp_vertical && r.s.grp_rounding == .Default && r.s.grp_selected == 1, "reset restores group defaults")
	testing.expect(t, r.s.grp_corners == canvas.Corner_Radii{8, 8, 8, 8}, "reset restores group corners")
	testing.expect(t, !r.s.grp_disabled && r.s.btn_rounding == .Default, "reset restores rounding/disabled defaults")
}

@(test)
test_button_group_kind_and_button_overlap :: proc(t: ^testing.T) {
	r := rig_make(t, "button-group")
	defer rig_free(r)
	pump(t, r)
	// The group container is not focusable; its buttons are.
	gidx := find_node(r.s, "spec-btn-group")
	testing.expect(t, gidx >= 0 && !ui_focusable_for_test(r.s.ctx.nodes[gidx].kind), "group itself takes no focus")
	aidx := find_node(r.s, "spec-grp-left")
	bidx := find_node(r.s, "spec-grp-center")
	testing.expect(t, aidx >= 0 && bidx >= 0, "group segments exist")
	ar := r.s.ctx.nodes[aidx].c_rect
	br := r.s.ctx.nodes[bidx].c_rect
	testing.expect(t, ar.x + ar.w == br.x + 1, "adjacent segments share exactly the seam column")
}

ui_focusable_for_test :: proc(kind: ui.Kind) -> bool {
	return kind == .Button
}
