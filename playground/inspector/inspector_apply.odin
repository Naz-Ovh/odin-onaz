// What a committed frame still has to do (review split of
// inspector.odin). Widgets write specimen state as they are built;
// only work that would change the frame being built waits here.
package inspector

import dialog "onaz:ui/dialog"
import ui "onaz:ui"

// apply_pending runs after a committed frame. It is true when one
// more frame is needed to paint a change.
apply_pending :: proc(s: ^State) -> bool {
	again := s.redraw_due || s.pend_fb_len > 0
	if s.theme_toggle {
		set_dark(s, !s.dark)
	}
	if s.data.dlg_open_pending {
		// Trap Tab inside the page tree while the modal dialog
		// is open; closing it restores the pre-dialog focus.
		// (This specimen paints text lines in the content rect,
		// so the page root is the honest subtree here.)
		dialog.bind_context(&s.data.dialog, &s.ctx, ui.handle_of_id(&s.ctx, "root"))
		dialog.open(&s.data.dialog, data_dialog_config(s))
	}
	if s.pend_fb_len > 0 {
		commit_event(s)
	}
	clear_pending(s)
	return again
}

// clear_pending drops the work and event line of one frame.
clear_pending :: proc(s: ^State) {
	s.theme_toggle = false
	s.redraw_due = false
	s.data.dlg_open_pending = false
	s.pend_fb_len = 0
}
