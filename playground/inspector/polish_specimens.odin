// v1 polish specimens and support: center, stack and toast
// previews, the indeterminate checkbox/progress toggles, the
// password/read-only/invalid text-field toggles, the in-memory
// clipboard wired into ui.Config.clipboard, and the toast
// timing/paint/input glue. Split out of inspector.odin and
// build.odin (both near the line cap): builds record only
// provisional results into s.pend.polish; state lands after a
// committed frame via apply_polish_pending. The toast clock is
// the shared specimen clock (tooltip_now_ms): tests advance
// tt_now_ms by hand, the host uses the monotonic core:time tick.
package inspector

import "onaz:gfx/canvas"
import toast "onaz:ui/toast"
import ui "onaz:ui"

// Polish_State holds every T22 specimen flag plus the toast
// stack and the 1024-byte in-memory clipboard buffer. Kept out
// of inspector.odin (near the line cap): State embeds it as the
// single field s.polish, like Wave2_State.
Polish_State :: struct {
	chk_indet:         bool,
	progress_indet:    bool,
	progress_phase:    f32,
	text_password:     bool,
	text_read_only:    bool,
	text_invalid:      bool,
	clip_buf:          [1024]u8,
	clip_len:          int,
	toast:             toast.State,
	center_card:       bool,
	stack_badge:       bool,
}

// Polish_Pending is the provisional counterpart, embedded in
// Pending as pend.polish.
Polish_Pending :: struct {
	chk_indet_set:        bool,
	chk_indet:            bool,
	progress_indet_set:   bool,
	progress_indet:       bool,
	progress_phase_set:   bool,
	progress_phase:       f32,
	text_password_set:    bool,
	text_password:      bool,
	text_read_only_set:   bool,
	text_read_only:     bool,
	text_invalid_set:     bool,
	text_invalid:       bool,
	toast_push_set:       bool,
	toast_kind:           toast.Kind,
	toast_corner_set:     bool,
	toast_corner:         toast.Corner,
	toast_clear_set:      bool,
	center_card_set:      bool,
	center_card:          bool,
	stack_badge_set:      bool,
	stack_badge:          bool,
}

// --- defaults and pending application ---

reset_polish_specimens :: proc(s: ^State) {
	s.polish.chk_indet = false
	s.polish.progress_indet = false
	s.polish.progress_phase = 0
	s.polish.text_password = false
	s.polish.text_read_only = false
	s.polish.text_invalid = false
	s.polish.clip_len = 0
	s.polish.toast = {}
	s.polish.center_card = true
	s.polish.stack_badge = true
}

apply_polish_pending :: proc(s: ^State, p: Pending) -> bool {
	again := false
	if p.polish.chk_indet_set {
		s.polish.chk_indet = p.polish.chk_indet
		again = true
	}
	if p.polish.progress_indet_set {
		s.polish.progress_indet = p.polish.progress_indet
		again = true
	}
	if p.polish.progress_phase_set {
		s.polish.progress_phase = p.polish.progress_phase
		again = true
	}
	if p.polish.text_password_set {
		s.polish.text_password = p.polish.text_password
		again = true
	}
	if p.polish.text_read_only_set {
		s.polish.text_read_only = p.polish.text_read_only
		again = true
	}
	if p.polish.text_invalid_set {
		s.polish.text_invalid = p.polish.text_invalid
		again = true
	}
	if p.polish.center_card_set {
		s.polish.center_card = p.polish.center_card
		again = true
	}
	if p.polish.stack_badge_set {
		s.polish.stack_badge = p.polish.stack_badge
		again = true
	}
	if p.polish.toast_corner_set {
		s.polish.toast.corner = p.polish.toast_corner
		again = true
	}
	if p.polish.toast_clear_set {
		toast.clear(&s.polish.toast)
		again = true
	}
	if p.polish.toast_push_set {
		push_toast(s, p.polish.toast_kind)
		again = true
	}
	return again
}

// --- in-memory clipboard (ui.Config.clipboard) ---

polish_clip_get :: proc(ctx: rawptr, buf: []u8) -> (int, bool) {
	p := cast(^Polish_State)ctx
	n := min(p.clip_len, len(buf))
	copy(buf, p.clip_buf[:n])
	return n, true
}

polish_clip_set :: proc(ctx: rawptr, text: string) -> bool {
	p := cast(^Polish_State)ctx
	p.clip_len = min(len(text), len(p.clip_buf))
	copy(p.clip_buf[:p.clip_len], transmute([]u8)text)
	return true
}

// attach_clipboard replaces the in-memory clipboard with a
// host-supplied one (the playground host wires the real
// platform clipboard this way; headless snapshots and tests
// keep the in-memory buffer above). Safe on an uninitialised
// State (a no-op). The iface ctx must outlive the State.
attach_clipboard :: proc(s: ^State, clip: ui.Clipboard_Iface) {
	if s == nil || !s.initialized {
		return
	}
	s.ctx.clipboard = clip
}

// painted_damage returns the rects the last draw changed in
// the canvas, for a partial present: the painted ui damage,
// or one full-surface rect when a post-frame stamp was active
// (toast, overlay, dialog, color popover or tooltip — those
// stamps paint after the ui damage is settled, and their
// frames already repaint in full). Call between draw and ack;
// after ack the ui damage is cleared and the result is empty
// (callers treat empty as full damage).
painted_damage :: proc(s: ^State) -> []canvas.Rect {
	if s == nil || !s.initialized {
		return nil
	}
	if s.stamp_full {
		s.full_dmg[0] = {0, 0, s.last_w, s.last_h}
		return s.full_dmg[:]
	}
	return ui.context_damage_rects(&s.ctx)
}

// --- shared property toggle helper ---

// prop_toggle is one checkbox property row whose value lives in
// a Polish_State bool staged through a Polish_Pending bool. The
// pointers are used only during this build call.
prop_toggle :: proc(s: ^State, id: string, caption: string, value: ^bool,
	set_flag: ^bool, pend_value: ^bool, fb_prefix: string) {
	v := w_checkbox(s, id, caption, value^, {align = .Start})
	if v != value^ {
		set_flag^ = true
		pend_value^ = v
		fb_clear(s)
		fb_add(s, fb_prefix)
		fb_add(s, fb_bool(v))
	}
}

// prop_phase_step is the indeterminate-progress phase stepper:
// each click advances the phase by a quarter turn (wrapping),
// so the sliding segment visibly steps with no timer polling.
prop_phase_step :: proc(s: ^State) {
	if w_button(s, "prop-prog-phase", "Advance phase", {align = .Start}) {
		phase := s.polish.progress_phase + 0.25
		if phase >= 1 {
			phase -= 1
		}
		s.pend.polish.progress_phase_set = true
		s.pend.polish.progress_phase = phase
		fb_clear(s)
		fb_add(s, "Progress phase stepped")
	}
}

// --- toast glue (timing, paint, input results) ---

toast_kind_ids := [4]string{"spec-toast-info", "spec-toast-success", "spec-toast-warning", "spec-toast-error"}
toast_kind_names := [4]string{"Info", "Success", "Warning", "Error"}
toast_kind_values := [4]toast.Kind{.Info, .Success, .Warning, .Error}
toast_messages := [4]string{
	"Download started",
	"Download complete",
	"Disk space almost full",
	"Download failed",
}

push_toast :: proc(s: ^State, kind: toast.Kind) {
	idx := int(kind)
	msg := toast_messages[idx]
	_ = toast.push(&s.polish.toast, kind, msg, tooltip_now_ms(s), 0, "Open")
}

// update_toast_before_frame ticks toast expiry against the
// specimen clock before a frame (mirrors the tooltip pass): it
// forces full damage while any toast is live (the base must
// repaint under the stamp, and again where an expired toast
// was) and reports an expiry so draw can repaint readouts.
update_toast_before_frame :: proc(s: ^State) -> bool {
	changed := toast.tick(&s.polish.toast, tooltip_now_ms(s))
	if changed || toast.count(&s.polish.toast) > 0 {
		_ = ui.context_damage_all(&s.ctx)
	}
	return changed
}

// paint_toast_stamp draws the live toast stack over the base
// UI but below any open modal overlay (inspector.draw calls
// this before the overlay stamp, after the chrome).
paint_toast_stamp :: proc(s: ^State, c: ^canvas.Canvas) {
	_ = toast.draw(&s.polish.toast, c^, s.ctx.text, s.th)
}

// on_toast_result reports a handled toast-button activation
// (dismiss or action) in the event line, from input().
on_toast_result :: proc(s: ^State, res: toast.Result) {
	fb_clear(s)
	if res.dismissed_id != 0 {
		fb_add(s, "Toast dismissed")
	} else if res.action_id != 0 {
		fb_add(s, "Toast action activated")
	}
	commit_event(s)
}

// --- center specimen ---

specimen_center :: proc(s: ^State) {
	_ = ui.container(&s.ctx, "spec-center-box", {
		gap = 8, pad = 8, bordered = true, align = .Start,
	})
	_ = ui.center(&s.ctx, "spec-center", {pad = 16, grow = 1})
	if s.polish.center_card {
		_ = ui.card(&s.ctx, "spec-center-card", {
			title = "Centered", gap = 8, pad = 10, align = .Start,
		})
		w_label(s, "spec-center-card-body", "A card, centered.", {align = .Start})
		if w_button(s, "spec-center-btn", "Centered button", {align = .Start}) {
			fb_clear(s)
			fb_add(s, "Center button activated")
		}
		w_close(s)
	} else {
		w_label(s, "spec-center-label", "Centered text", {align = .Start})
	}
	w_close(s) // center
	w_close(s) // container
}

props_center :: proc(s: ^State) {
	prop_toggle(s, "prop-center-card", "Centered card", &s.polish.center_card,
		&s.pend.polish.center_card_set, &s.pend.polish.center_card, "Center card: ")
}

// --- stack specimen ---

specimen_stack :: proc(s: ^State) {
	_ = ui.stack(&s.ctx, "spec-stack", {pad = 0})
	view: ui.Image_View
	if !s.w2_img_empty {
		view = {pixels = s.w2_img_pixels^[:], width = WAVE2_IMAGE_W, height = WAVE2_IMAGE_H, stride = WAVE2_IMAGE_W}
	}
	_ = ui.image(&s.ctx, "spec-stack-image", view, {
		width = 192, height = 80, fit = s.w2_img_fit,
		rounding = s.w2_img_rounding, corners = s.w2.img_corners,
		bordered = s.w2_img_bordered, alt = "Stack base image", align = .Start,
	})
	if s.polish.stack_badge {
		if w_button(s, "spec-stack-badge", "Badge", {align = .Start}) {
			fb_clear(s)
			fb_add(s, "Stack badge activated")
		}
	}
	w_close(s) // stack
}

props_stack :: proc(s: ^State) {
	prop_toggle(s, "prop-stack-badge", "Show badge", &s.polish.stack_badge,
		&s.pend.polish.stack_badge_set, &s.pend.polish.stack_badge, "Stack badge: ")
}

// --- toast specimen ---

specimen_toast :: proc(s: ^State) {
	w_open_row(s, "spec-toast-row", {gap = 8, pad = 0})
	for i in 0..<4 {
		if w_button(s, toast_kind_ids[i], toast_kind_names[i], {align = .Start}) {
			s.pend.polish.toast_push_set = true
			s.pend.polish.toast_kind = toast_kind_values[i]
			fb_clear(s)
			fb_add(s, "Toast pushed: ")
			fb_add(s, toast_kind_names[i])
		}
	}
	w_close(s)
	w_open_row(s, "spec-toast-count-row", {gap = 8, pad = 0})
	w_label(s, "spec-toast-count-cap", "Live toasts")
	w_label(s, "spec-toast-count", int_text(s, i32(toast.count(&s.polish.toast))))
	w_close(s)
}

toast_corner_ids := [4]string{"prop-toast-corner-br", "prop-toast-corner-bl", "prop-toast-corner-tr", "prop-toast-corner-tl"}
toast_corner_names := [4]string{"Bottom right", "Bottom left", "Top right", "Top left"}
toast_corner_values := [4]toast.Corner{.Bottom_Right, .Bottom_Left, .Top_Right, .Top_Left}

props_toast :: proc(s: ^State) {
	w_open_row(s, "prop-toast-corner-row", {gap = 8, pad = 0})
	w_label(s, "prop-toast-corner-cap", "Corner")
	for i in 0..<4 {
		kind: ui.Button_Kind = .Primary if toast_corner_values[i] == s.polish.toast.corner else .Default
		if w_button(s, toast_corner_ids[i], toast_corner_names[i], {kind = kind, align = .Start}) {
			s.pend.polish.toast_corner_set = true
			s.pend.polish.toast_corner = toast_corner_values[i]
			fb_clear(s)
			fb_add(s, "Toast corner: ")
			fb_add(s, toast_corner_names[i])
		}
	}
	w_close(s)
	if w_button(s, "prop-toast-clear", "Clear", {align = .Start}) {
		s.pend.polish.toast_clear_set = true
		fb_clear(s)
		fb_add(s, "Toasts cleared")
	}
}

// --- dispatch (one call from build.odin per switch) ---

specimen_polish :: proc(s: ^State) {
	#partial switch s.comp {
	case .Center:
		specimen_center(s)
	case .Stack:
		specimen_stack(s)
	case .Toast:
		specimen_toast(s)
	case:
	}
}

props_polish :: proc(s: ^State) {
	#partial switch s.comp {
	case .Center:
		props_center(s)
	case .Stack:
		props_stack(s)
	case .Toast:
		props_toast(s)
	case:
	}
}
