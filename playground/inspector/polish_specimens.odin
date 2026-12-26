// v1 polish specimens and support: center, stack and toast
// previews, the indeterminate checkbox/progress toggles, the
// password/read-only/invalid text-field toggles, the in-memory
// clipboard wired into ui.Config.clipboard, and the toast
// timing/paint/input glue. Split out of inspector.odin and
// build.odin (both near the line cap). The toast clock is
// the shared specimen clock (tooltip_now_ms): tests advance
// tt_now_ms by hand, the host uses the monotonic core:time tick.
package inspector

import "onaz:gfx/canvas"
import dl "onaz:gfx/display_list"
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

// --- defaults ---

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
// the canvas, for a partial present. Call between draw and ack.
painted_damage :: proc(s: ^State) -> []canvas.Rect {
	if s == nil || !s.initialized {
		return nil
	}
	return ui.context_damage_rects(&s.ctx)
}

// prop_phase_step is the indeterminate-progress phase stepper:
// each click advances the phase by a quarter turn (wrapping),
// so the sliding segment visibly steps with no timer polling.
prop_phase_step :: proc(s: ^State) {
	if ui.button(&s.ctx, "Advance phase", {id = "prop-prog-phase", align = .Start}) {
		s.polish.progress_phase += 0.25
		if s.polish.progress_phase >= 1 {
			s.polish.progress_phase -= 1
		}
		note(s, "Progress phase stepped")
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

// update_toast_before_frame ticks toast expiry against the specimen clock.
update_toast_before_frame :: proc(s: ^State) -> bool {
	return toast.tick(&s.polish.toast, tooltip_now_ms(s))
}

// record_toast_stamp records the live toast stack into l.
record_toast_stamp :: proc(s: ^State, l: ^dl.List, width, height: i32) {
	s.polish.toast.scale = ui.scale_of(&s.ctx)
	_ = toast.record(&s.polish.toast, l, width, height, s.ctx.text, s.th, ui.motion_clock(&s.ctx))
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
	ui.container(&s.ctx, {id = "spec-center-box", gap = 8, pad = 8, bordered = true, align = .Start})
	ui.center(&s.ctx, {id = "spec-center", pad = 16, grow = 1})
	if s.polish.center_card {
		ui.card(&s.ctx, {id = "spec-center-card", title = "Centered", gap = 8, pad = 10, align = .Start})
		ui.label(&s.ctx, "A card, centered.", {align = .Start})
		if ui.button(&s.ctx, "Centered button", {id = "spec-center-btn", align = .Start}) {
			note(s, "Center button activated")
		}
		ui.end(&s.ctx)
	} else {
		ui.label(&s.ctx, "Centered text", {id = "spec-center-label", align = .Start})
	}
	ui.end(&s.ctx) // center
	ui.end(&s.ctx) // container
}

props_center :: proc(s: ^State) {
	prop_toggle(s, "prop-center-card", "Centered card", &s.polish.center_card, "Center card: ")
}

// --- stack specimen ---

specimen_stack :: proc(s: ^State) {
	ui.stack(&s.ctx, {id = "spec-stack", pad = 0})
	ui.image(&s.ctx, wave2_image_view(s), {
		id = "spec-stack-image", width = 192, height = 80, fit = s.w2_img_fit,
		rounding = s.w2_img_rounding, corners = s.w2.img_corners,
		bordered = s.w2_img_bordered, name = "Stack base image", align = .Start,
	})
	if s.polish.stack_badge {
		if ui.button(&s.ctx, "Badge", {id = "spec-stack-badge", align = .Start}) {
			note(s, "Stack badge activated")
		}
	}
	ui.end(&s.ctx) // stack
}

props_stack :: proc(s: ^State) {
	prop_toggle(s, "prop-stack-badge", "Show badge", &s.polish.stack_badge, "Stack badge: ")
}

// --- toast specimen ---

specimen_toast :: proc(s: ^State) {
	ui.row(&s.ctx, {gap = 8, pad = 0})
	for text, i in toast_kind_names {
		if ui.button(&s.ctx, text, {id = toast_kind_ids[i], align = .Start}) {
			push_toast(s, toast_kind_values[i])
			note(s, "Toast pushed: ", text)
		}
	}
	ui.end(&s.ctx)
	ui.row(&s.ctx, {gap = 8, pad = 0})
	ui.label(&s.ctx, "Live toasts")
	ui.label(&s.ctx, int_text(s, i32(toast.count(&s.polish.toast))))
	ui.end(&s.ctx)
}

toast_corner_ids := [4]string{"prop-toast-corner-br", "prop-toast-corner-bl", "prop-toast-corner-tr", "prop-toast-corner-tl"}
toast_corner_names := [4]string{"Bottom right", "Bottom left", "Top right", "Top left"}
toast_corner_values := [4]toast.Corner{.Bottom_Right, .Bottom_Left, .Top_Right, .Top_Left}

props_toast :: proc(s: ^State) {
	ui.row(&s.ctx, {gap = 8, pad = 0})
	ui.label(&s.ctx, "Corner")
	if prop_choice(s, toast_corner_ids[:], toast_corner_names[:], toast_corner_values[:], &s.polish.toast.corner) {
		for value, i in toast_corner_values {
			if value == s.polish.toast.corner {
				note(s, "Toast corner: ", toast_corner_names[i])
			}
		}
	}
	ui.end(&s.ctx)
	if ui.button(&s.ctx, "Clear", {id = "prop-toast-clear", align = .Start}) {
		toast.clear(&s.polish.toast)
		note(s, "Toasts cleared")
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
