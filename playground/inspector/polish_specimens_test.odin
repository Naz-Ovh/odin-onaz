// Headless tests for the v1 polish specimens: center, stack
// and toast previews, the indeterminate checkbox/progress
// toggles, the password/read-only/invalid text-field toggles,
// and the in-memory clipboard behind Ctrl+C/X/V. Shared rig
// and helpers come from inspector_test.odin; the toast clock
// is the hand-advanced specimen clock (tt_clock_set/tt_now_ms).
package inspector

import "core:strings"
import "core:testing"
import toast "onaz:ui/toast"
import ui "onaz:ui"

key_ctrl :: proc(t: ^testing.T, r: ^Rig, code: ui.Key_Code) {
	send(t, r, ui.Event(ui.Key{code = code, down = true, ctrl = true}))
	pump(t, r)
}

text_value_of :: proc(s: ^State) -> string {
	return strings.to_string(s.text_value)
}

@(test)
test_polish_catalog :: proc(t: ^testing.T) {
	testing.expect(t, COMPONENT_COUNT == 40 && len(component_names) == 40, "40 components")
	testing.expect(t, len(nav_ids) == 40 && len(component_titles) == 40, "40 nav ids and titles")
	for bad in ([]string{"centre", "stacks", "toasts"}) {
		testing.expect(t, !valid_component(bad), "near-miss name invalid")
	}
	comp, ok := component_from_name("center")
	testing.expect(t, ok && comp == .Center, "center maps")
	comp2, ok2 := component_from_name("stack")
	testing.expect(t, ok2 && comp2 == .Stack, "stack maps")
	comp3, ok3 := component_from_name("toast")
	testing.expect(t, ok3 && comp3 == .Toast, "toast maps")
}

@(test)
test_center_specimen :: proc(t: ^testing.T) {
	r := rig_make(t, "center")
	defer rig_free(r)
	pump(t, r)
	testing.expect(t, find_node(r.s, "spec-center-box") >= 0, "bordered container mounted")
	testing.expect(t, find_node(r.s, "spec-center") >= 0, "center mounted")
	testing.expect(t, find_node(r.s, "spec-center-card") >= 0, "card mounted inside center")
	box, bok := rect_of(r.s, "spec-center")
	card, cok := rect_of(r.s, "spec-center-card")
	testing.expect(t, bok && cok, "center and card rects exist")
	if bok && cok {
		testing.expect(t, card.x > box.x && card.x + card.w < box.x + box.w, "card centered inside with margin")
		testing.expect(t, card.y > box.y && card.y + card.h < box.y + box.h, "card centered vertically with pad")
	}
	click_id(t, r, "spec-center-btn")
	testing.expect(t, event_has(r.s, "Center button activated"), "center button event")
	click_id(t, r, "prop-center-card")
	testing.expect(t, !r.s.polish.center_card, "card toggle applies")
	testing.expect(t, find_node(r.s, "spec-center-card") < 0, "card unmounted when off")
	testing.expect(t, find_node(r.s, "spec-center-label") >= 0, "label mounted when card off")
	click_id(t, r, "reset")
	testing.expect(t, r.s.polish.center_card, "reset restores card default")
	testing.expect(t, find_node(r.s, "spec-center-card") >= 0, "card back after reset")
}

@(test)
test_stack_specimen :: proc(t: ^testing.T) {
	r := rig_make(t, "stack")
	defer rig_free(r)
	pump(t, r)
	testing.expect(t, find_node(r.s, "spec-stack") >= 0, "stack mounted")
	testing.expect(t, find_node(r.s, "spec-stack-image") >= 0, "base image mounted")
	testing.expect(t, find_node(r.s, "spec-stack-badge") >= 0, "badge mounted")
	srect, sok := rect_of(r.s, "spec-stack")
	brect, bok := rect_of(r.s, "spec-stack-badge")
	testing.expect(t, sok && bok, "stack and badge rects exist")
	if sok && bok {
		testing.expect(t, brect.x >= srect.x && brect.y >= srect.y, "badge layered inside stack")
		testing.expect(t, brect.x + brect.w <= srect.x + srect.w + 1, "badge width within stack")
	}
	irect, iok := rect_of(r.s, "spec-stack-image")
	testing.expect(t, iok && irect.w > 0 && irect.h > 0, "base image sized")
	click_id(t, r, "spec-stack-badge")
	testing.expect(t, event_has(r.s, "Stack badge activated"), "badge event")
	click_id(t, r, "prop-stack-badge")
	testing.expect(t, !r.s.polish.stack_badge, "badge toggle applies")
	testing.expect(t, find_node(r.s, "spec-stack-badge") < 0, "badge unmounted when off")
	testing.expect(t, find_node(r.s, "spec-stack-image") >= 0, "base image stays when badge off")
	click_id(t, r, "reset")
	testing.expect(t, r.s.polish.stack_badge, "reset restores badge default")
}

@(test)
test_toast_push_wake_and_tick :: proc(t: ^testing.T) {
	r := rig_make(t, "toast")
	defer rig_free(r)
	r.s.tt_clock_set = true
	r.s.tt_now_ms = 10000
	pump(t, r)
	testing.expect(t, toast.count(&r.s.polish.toast) == 0, "no toasts at start")
	_, armed0 := next_wake_ms(r.s)
	testing.expect(t, !armed0, "no wake armed with an empty stack")
	click_id(t, r, "spec-toast-success")
	testing.expect(t, toast.count(&r.s.polish.toast) == 1, "success toast pushed")
	testing.expect(t, event_has(r.s, "Toast pushed: Success"), "push event")
	item, iok := toast.item_at(&r.s.polish.toast, 0)
	testing.expect(t, iok && item.kind == .Success, "toast kind is Success")
	testing.expect(t, item.message == "Download complete", "toast message copied")
	ms, armed := next_wake_ms(r.s)
	testing.expect(t, armed && ms == i32(toast.DEFAULT_DURATION_MS), "wake armed for the toast deadline")
	testing.expect(t, !tick_timers(r.s), "tick before deadline changes nothing")
	r.s.tt_now_ms = 13499
	testing.expect(t, !tick_timers(r.s), "tick 1ms early changes nothing")
	ms2, armed2 := next_wake_ms(r.s)
	testing.expect(t, armed2 && ms2 == 1, "wake reports the last millisecond")
	r.s.tt_now_ms = 13500
	testing.expect(t, tick_timers(r.s), "tick at the deadline expires the toast")
	testing.expect(t, toast.count(&r.s.polish.toast) == 0, "toast expired")
	_, armed3 := next_wake_ms(r.s)
	testing.expect(t, !armed3, "wake disarmed after expiry")
	testing.expect(t, !tick_timers(r.s), "second tick is a no-op")
}

@(test)
test_toast_expiry_in_draw :: proc(t: ^testing.T) {
	r := rig_make(t, "toast")
	defer rig_free(r)
	r.s.tt_clock_set = true
	r.s.tt_now_ms = 5000
	pump(t, r)
	click_id(t, r, "spec-toast-info")
	testing.expect(t, toast.count(&r.s.polish.toast) == 1, "info toast pushed")
	r.s.tt_now_ms = 5000 + u64(toast.DEFAULT_DURATION_MS) + 10
	pump(t, r)
	testing.expect(t, toast.count(&r.s.polish.toast) == 0, "draw tick expires the toast")
}

@(test)
test_toast_corner_and_clear :: proc(t: ^testing.T) {
	r := rig_make(t, "toast")
	defer rig_free(r)
	pump(t, r)
	click_id(t, r, "spec-toast-info")
	click_id(t, r, "spec-toast-error")
	testing.expect(t, toast.count(&r.s.polish.toast) == 2, "two toasts live")
	click_id(t, r, "prop-toast-corner-tl")
	testing.expect(t, r.s.polish.toast.corner == .Top_Left, "corner applies")
	testing.expect(t, event_has(r.s, "Toast corner: Top left"), "corner event")
	click_id(t, r, "prop-toast-clear")
	testing.expect(t, toast.count(&r.s.polish.toast) == 0, "clear empties the stack")
	testing.expect(t, event_has(r.s, "Toasts cleared"), "clear event")
	testing.expect(t, r.s.polish.toast.corner == .Top_Left, "clear keeps the corner")
	click_id(t, r, "reset")
	testing.expect(t, r.s.polish.toast.corner == .Bottom_Right, "reset restores the default corner")
}

@(test)
test_toast_dismiss_and_action_clicks :: proc(t: ^testing.T) {
	r := rig_make(t, "toast")
	defer rig_free(r)
	pump(t, r)
	click_id(t, r, "spec-toast-success")
	testing.expect(t, toast.count(&r.s.polish.toast) == 1, "toast live for dismiss")
	drect := r.s.polish.toast.slots[0].dismiss_rect
	testing.expect(t, drect.w > 0 && drect.h > 0, "dismiss geometry stored by draw")
	click_at(t, r, drect.x + drect.w / 2, drect.y + drect.h / 2)
	testing.expect(t, toast.count(&r.s.polish.toast) == 0, "dismiss click removes the toast")
	testing.expect(t, event_has(r.s, "Toast dismissed"), "dismiss event")
	click_id(t, r, "spec-toast-warning")
	testing.expect(t, toast.count(&r.s.polish.toast) == 1, "toast live for action")
	arect := r.s.polish.toast.slots[0].action_rect
	testing.expect(t, arect.w > 0 && arect.h > 0, "action geometry stored by draw")
	click_at(t, r, arect.x + arect.w / 2, arect.y + arect.h / 2)
	testing.expect(t, toast.count(&r.s.polish.toast) == 0, "action click removes the toast")
	testing.expect(t, event_has(r.s, "Toast action activated"), "action event")
}

@(test)
test_toast_outside_click_still_works :: proc(t: ^testing.T) {
	r := rig_make(t, "toast")
	defer rig_free(r)
	pump(t, r)
	click_id(t, r, "spec-toast-info")
	testing.expect(t, toast.count(&r.s.polish.toast) == 1, "toast live")
	click_id(t, r, "reset")
	testing.expect(t, event_has(r.s, "Reset to defaults"), "outside click reaches the base UI")
	testing.expect(t, toast.count(&r.s.polish.toast) == 0, "reset clears the toast stack")
}

@(test)
test_checkbox_indeterminate_toggle :: proc(t: ^testing.T) {
	r := rig_make(t, "checkbox")
	defer rig_free(r)
	pump(t, r)
	idx := find_node(r.s, "spec-checkbox")
	testing.expect(t, idx >= 0 && !r.s.ctx.nodes[idx].c_indet, "checkbox starts determinate")
	click_id(t, r, "prop-chk-indet")
	testing.expect(t, r.s.polish.chk_indet, "indeterminate toggle applies")
	idx = find_node(r.s, "spec-checkbox")
	testing.expect(t, idx >= 0 && r.s.ctx.nodes[idx].c_indet, "indeterminate commits to the node")
	testing.expect(t, event_has(r.s, "Checkbox indeterminate: On"), "indeterminate event")
	click_id(t, r, "reset")
	testing.expect(t, !r.s.polish.chk_indet, "reset clears indeterminate")
	idx = find_node(r.s, "spec-checkbox")
	testing.expect(t, idx >= 0 && !r.s.ctx.nodes[idx].c_indet, "reset commits determinate")
}

@(test)
test_progress_indeterminate_toggle :: proc(t: ^testing.T) {
	r := rig_make(t, "progress")
	defer rig_free(r)
	pump(t, r)
	idx := find_node(r.s, "spec-progress")
	testing.expect(t, idx >= 0 && !r.s.ctx.nodes[idx].c_prog_indet, "progress starts determinate")
	click_id(t, r, "prop-prog-indet")
	testing.expect(t, r.s.polish.progress_indet, "indeterminate toggle applies")
	idx = find_node(r.s, "spec-progress")
	testing.expect(t, idx >= 0 && r.s.ctx.nodes[idx].c_prog_indet, "indeterminate commits to the node")
	testing.expect(t, event_has(r.s, "Progress indeterminate: On"), "indeterminate event")
	click_id(t, r, "prop-prog-phase")
	testing.expect(t, r.s.polish.progress_phase == 0.25, "phase step advances a quarter turn")
	idx = find_node(r.s, "spec-progress")
	testing.expect(t, idx >= 0 && r.s.ctx.nodes[idx].c_phase == 0.25, "phase commits to the node")
	click_id(t, r, "prop-prog-phase")
	click_id(t, r, "prop-prog-phase")
	click_id(t, r, "prop-prog-phase")
	testing.expect(t, r.s.polish.progress_phase == 0, "phase wraps after four steps")
	click_id(t, r, "reset")
	testing.expect(t, !r.s.polish.progress_indet && r.s.polish.progress_phase == 0, "reset clears indeterminate progress")
}

@(test)
test_text_field_clipboard_copy_cut_paste :: proc(t: ^testing.T) {
	r := rig_make(t, "text-field")
	defer rig_free(r)
	pump(t, r)
	original := text_value_of(r.s)
	testing.expect(t, len(original) > 0, "field starts with text")
	click_id(t, r, "spec-text")
	key_ctrl(t, r, .A)
	key_ctrl(t, r, .C)
	testing.expect(t, r.s.polish.clip_len == len(original), "copy fills the clipboard")
	testing.expect(t, string(r.s.polish.clip_buf[:r.s.polish.clip_len]) == original, "clipboard holds the field text")
	key_ctrl(t, r, .X)
	testing.expect(t, text_value_of(r.s) == "", "cut empties the field")
	testing.expect(t, string(r.s.polish.clip_buf[:r.s.polish.clip_len]) == original, "cut fills the clipboard")
	key_ctrl(t, r, .V)
	testing.expect(t, text_value_of(r.s) == original, "paste restores the text")
}

@(test)
test_text_field_password_read_only_invalid :: proc(t: ^testing.T) {
	r := rig_make(t, "text-field")
	defer rig_free(r)
	pump(t, r)
	original := text_value_of(r.s)
	click_id(t, r, "spec-text")
	key_ctrl(t, r, .A)
	key_ctrl(t, r, .C)
	testing.expect(t, r.s.polish.clip_len == len(original), "baseline copy fills the clipboard")
	click_id(t, r, "prop-text-password")
	idx := find_node(r.s, "spec-text")
	testing.expect(t, idx >= 0 && r.s.ctx.nodes[idx].c_password, "password flag commits")
	click_id(t, r, "spec-text")
	key_ctrl(t, r, .A)
	key_ctrl(t, r, .C)
	testing.expect(t, string(r.s.polish.clip_buf[:r.s.polish.clip_len]) == original, "password copy leaves the clipboard untouched")
	key_ctrl(t, r, .X)
	testing.expect(t, text_value_of(r.s) == original, "password cut blocked")
	click_id(t, r, "prop-text-readonly")
	idx = find_node(r.s, "spec-text")
	testing.expect(t, idx >= 0 && r.s.ctx.nodes[idx].c_read_only, "read-only flag commits")
	before := text_value_of(r.s)
	ztext := "Z"
	send(t, r, ui.Event(ui.Text_Input{bytes = transmute([]u8)ztext}))
	pump(t, r)
	testing.expect(t, text_value_of(r.s) == before, "typing blocked in read-only")
	key_ctrl(t, r, .V)
	testing.expect(t, text_value_of(r.s) == before, "paste blocked in read-only")
	click_id(t, r, "prop-text-invalid")
	idx = find_node(r.s, "spec-text")
	testing.expect(t, idx >= 0 && r.s.ctx.nodes[idx].c_invalid, "invalid flag commits")
	click_id(t, r, "reset")
	testing.expect(t, !r.s.polish.text_password && !r.s.polish.text_read_only && !r.s.polish.text_invalid, "reset clears the text toggles")
	idx = find_node(r.s, "spec-text")
	testing.expect(t, idx >= 0 && !r.s.ctx.nodes[idx].c_password && !r.s.ctx.nodes[idx].c_read_only && !r.s.ctx.nodes[idx].c_invalid, "reset commits the cleared flags")
}
