// Cursor intent for the host window, delegated to the ui core's
// single committed hit-test. See README.md host contract.
package inspector

import overlay "onaz:ui/overlay"
import toast "onaz:ui/toast"
import ui "onaz:ui"

// cursor_kind reports the cursor the host should show now: hand
// over buttons/checkboxes, I-beam over text fields, default arrow
// elsewhere, during capture drags, and after the pointer leaves,
// the window loses focus, or a grab is cancelled. Safe for nil /
// uninitialised State. Pure query: call after an input/draw batch
// (the runner does, per event), never poll it.
cursor_kind :: proc(s: ^State) -> ui.Cursor_Kind {
	if s == nil || !s.initialized {
		return .Default
	}
	if overlay.is_open(&s.ov) {
		return overlay.cursor_kind(&s.ov)
	}
	if ck, handled := data_cursor_kind(s); handled {
		return ck
	}
	if ck, handled := wave3_cursor_kind(s); handled {
		return ck
	}
	if toast.cursor_kind(&s.polish.toast) == .Pointer {
		return .Pointer
	}
	return ui.cursor_kind(&s.ctx)
}
