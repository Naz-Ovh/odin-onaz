// The opening of overlay panels: each submenu level and its transition.
package overlay

import "onaz:gfx/canvas"
import "onaz:ui/motion"

// OPEN_RISE is how far above its place a panel starts, in logical px.
OPEN_RISE :: 4

// Sub_Frame is one open submenu level (U9): its items, keyboard
// highlight, scroll window, last-drawn geometry, and press arm.
Sub_Frame :: struct {
	items:      []Menu_Item,
	parent_idx: int, // highlighted index in the parent frame
	highlight:  int,
	hover:      int,
	scroll_off: int,
	visible_n:  int,
	bounds:     canvas.Rect,
	row0:       canvas.Rect,
	geom_valid: bool,
	row_h:      i32,
	sep_h:      i32,
	armed:      bool,
	arm_idx:    int,
	arm_button: i32,
	arm_clicks: i32,
	appear:     motion.Appear,
}

// opening reports that the last record was not the final one, so the
// host must draw another frame.
opening :: proc(s: ^State) -> bool {
	if s == nil || !s.open {
		return false
	}
	if s.appear.phase == .Running {
		return true
	}
	for &f in s.subs[:s.sub_depth] {
		if f.appear.phase == .Running {
			return true
		}
	}
	return false
}

// open_submenu_at truncates to depth, highlights idx there, and
// opens its submenu.
open_submenu_at :: proc(s: ^State, depth: int, idx: int) {
	// A submenu that is already open does not fade in again.
	kept: Maybe(motion.Appear)
	if frame_is_open_for(s, depth, idx) {
		kept = s.subs[depth].appear
	}
	truncate_submenus(s, depth)
	frame_set_highlight(s, depth, idx)
	open_submenu(s)
	if appear, ok := kept.?; ok {
		s.subs[depth].appear = appear
	}
}
