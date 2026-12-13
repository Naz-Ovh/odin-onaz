// Tabs, split-pane, icon-button and image specimens
// over onaz:ui v1. Like the other specimen files, builds
// only record provisional results into s.pend; state
// lands after a committed frame via apply_wave2_pending.
// The image is procedural: a fixed 96x64 ARGB32 array on
// State, regenerated deterministically at reset, so the
// specimen needs no external asset and allocates nothing.
package inspector

import "onaz:gfx/canvas"
import ui "onaz:ui"

// --- defaults and pending application ---

WAVE2_IMAGE_W :: 96
WAVE2_IMAGE_H :: 64

reset_wave2_specimens :: proc(s: ^State) {
	s.w2_tabs_active = 0
	s.w2_tabs_disabled = false
	s.w2_split_ratio = 0.5
	s.w2_split_vertical = false
	s.w2_icon_idx = 0
	s.w2_icon_kind = .Default
	s.w2_icon_pressed = false
	s.w2_icon_disabled = false
	s.w2_icon_rounding = .Default
	s.w2.icon_corners = w2_custom_corners()
	s.w2_img_fit = .Contain
	s.w2_img_rounding = .Default
	s.w2.img_corners = w2_custom_corners()
	s.w2_img_bordered = true
	s.w2_img_empty = false
	generate_wave2_image(s.w2_img_pixels^[:])
}

apply_wave2_pending :: proc(s: ^State, p: Pending) -> bool {
	again := false
	if p.w2_tabs_active_set {
		s.w2_tabs_active = clamp(p.w2_tabs_active, 0, 2)
		again = true
	}
	if p.w2_split_ratio_set {
		s.w2_split_ratio = clamp(p.w2_split_ratio, 0.05, 0.95)
		again = true
	}
	if p.w2_split_vertical_set {
		s.w2_split_vertical = p.w2_split_vertical
		again = true
	}
	if p.w2_icon_idx_set {
		s.w2_icon_idx = clamp(p.w2_icon_idx, 0, 4)
		again = true
	}
	if p.w2_icon_kind_set {
		s.w2_icon_kind = p.w2_icon_kind
		again = true
	}
	if p.w2_icon_pressed_set {
		s.w2_icon_pressed = p.w2_icon_pressed
		again = true
	}
	if p.w2_icon_rounding_set {
		s.w2_icon_rounding = p.w2_icon_rounding
		again = true
	}
	if p.w2.icon_corners_set {
		s.w2.icon_corners = clamp_corners(p.w2.icon_corners)
		again = true
	}
	if p.w2_img_fit_set {
		s.w2_img_fit = p.w2_img_fit
		again = true
	}
	if p.w2_img_rounding_set {
		s.w2_img_rounding = p.w2_img_rounding
		again = true
	}
	if p.w2.img_corners_set {
		s.w2.img_corners = clamp_corners(p.w2.img_corners)
		again = true
	}
	if p.w2_img_bordered_set {
		s.w2_img_bordered = p.w2_img_bordered
		again = true
	}
	if p.w2_img_empty_set {
		s.w2_img_empty = p.w2_img_empty
		again = true
	}
	return again
}

// --- tabs ---

tabs_labels := [3]string{"General", "Network", "Limits"}
tabs_bodies := [3]string{
	"General settings live here.",
	"Network settings live here.",
	"Download limits live here.",
}

specimen_tabs :: proc(s: ^State) {
	new_active, changed, _ := ui.tabs(&s.ctx, "spec-tabs", tabs_labels[:], s.w2_tabs_active, {disabled = s.w2_tabs_disabled, align = .Start})
	active := s.w2_tabs_active
	if changed {
		active = clamp(new_active, 0, 2)
		s.pend.w2_tabs_active_set = true
		s.pend.w2_tabs_active = active
		fb_clear(s)
		fb_add(s, "Tab changed: ")
		fb_add(s, tabs_labels[active])
	}
	w_label(s, "spec-tabs-body", tabs_bodies[clamp(active, 0, 2)], {align = .Start})
}

props_tabs :: proc(s: ^State) {
	prop_disabled(s, s.w2_tabs_disabled)
}

// --- split-pane ---

// ratio_text formats "Ratio: 50%" into the State scratch
// buffer, valid until the next scratch call (builds copy
// it into staging immediately, like corner_text).
ratio_text :: proc(s: ^State, ratio: f32) -> string {
	prefix := "Ratio: "
	n := 0
	for i in 0..<len(prefix) {
		if n < len(s.scratch) {
			s.scratch[n] = prefix[i]
			n += 1
		}
	}
	pct := clamp(i32(ratio * 100 + 0.5), 0, 100)
	rev: [4]u8
	rn := 0
	u := u64(pct)
	if u == 0 {
		rev[0] = '0'
		rn = 1
	}
	for u > 0 {
		rev[rn] = u8('0' + u % 10)
		rn += 1
		u /= 10
	}
	for i := rn - 1; i >= 0; i -= 1 {
		if n < len(s.scratch) {
			s.scratch[n] = rev[i]
			n += 1
		}
	}
	if n < len(s.scratch) {
		s.scratch[n] = '%'
		n += 1
	}
	s.scratch_len = n
	return string(s.scratch[:n])
}

specimen_split_pane :: proc(s: ^State) {
	new_ratio, changed, _ := ui.split_pane(&s.ctx, "spec-split", s.w2_split_ratio, {
		vertical = s.w2_split_vertical, min_first = 48, min_second = 48, align = .Stretch,
	})
	if changed {
		s.pend.w2_split_ratio_set = true
		s.pend.w2_split_ratio = new_ratio
		fb_clear(s)
		fb_add(s, "Split ratio: ")
		fb_add_int(s, i32(new_ratio * 100 + 0.5))
		fb_add(s, "%")
	}
	w_open_col(s, "spec-split-first", {gap = 6, pad = 8})
	w_label(s, "spec-split-first-label", "First pane", {align = .Start})
	if w_button(s, "spec-split-first-btn", "First", {align = .Start}) {
		fb_clear(s)
		fb_add(s, "First pane button activated")
	}
	w_close(s)
	w_open_col(s, "spec-split-second", {gap = 6, pad = 8})
	w_label(s, "spec-split-second-label", "Second pane", {align = .Start})
	if w_button(s, "spec-split-second-btn", "Second", {align = .Start}) {
		fb_clear(s)
		fb_add(s, "Second pane button activated")
	}
	w_close(s)
	w_close(s) // spec-split
	w_label(s, "spec-split-ratio", ratio_text(s, new_ratio), {align = .Start})
}

props_split_pane :: proc(s: ^State) {
	v := w_checkbox(s, "prop-split-vertical", "Vertical", s.w2_split_vertical, {align = .Start})
	if v != s.w2_split_vertical {
		s.pend.w2_split_vertical_set = true
		s.pend.w2_split_vertical = v
		fb_clear(s)
		fb_add(s, "Split pane vertical: ")
		fb_add(s, fb_bool(v))
	}
}

// --- icon-button ---

icon_names := [5]string{"Search", "Settings", "Trash", "Pin", "Play"}
icon_values := [5]canvas.Icon{.Search, .Settings, .Trash, .Pin, .Play}
icon_prop_ids := [5]string{"prop-icon-search", "prop-icon-settings", "prop-icon-trash", "prop-icon-pin", "prop-icon-play"}
icon_kind_ids := [4]string{"prop-icon-kind-primary", "prop-icon-kind-default", "prop-icon-kind-ghost", "prop-icon-kind-danger"}
icon_rounding_ids := [3]string{"prop-icon-round-default", "prop-icon-round-full", "prop-icon-round-custom"}
icon_corner_row_ids := [2]string{"prop-icon-corner-top-row", "prop-icon-corner-bottom-row"}
icon_corner_cap_ids := [4]string{"prop-icon-corner-tl-cap", "prop-icon-corner-tr-cap", "prop-icon-corner-br-cap", "prop-icon-corner-bl-cap"}
icon_corner_dec_ids := [4]string{"prop-icon-corner-tl-dec", "prop-icon-corner-tr-dec", "prop-icon-corner-br-dec", "prop-icon-corner-bl-dec"}
icon_corner_inc_ids := [4]string{"prop-icon-corner-tl-inc", "prop-icon-corner-tr-inc", "prop-icon-corner-br-inc", "prop-icon-corner-bl-inc"}

specimen_icon_button :: proc(s: ^State) {
	idx := clamp(s.w2_icon_idx, 0, 4)
	w_open_row(s, "spec-icon-row", {gap = 8, pad = 0})
	clicked, _ := ui.icon_button(&s.ctx, "spec-icon-btn", icon_values[idx], icon_names[idx], {
		kind = s.w2_icon_kind, rounding = s.w2_icon_rounding,
		corners = s.w2.icon_corners, pressed = s.w2_icon_pressed,
		disabled = s.w2_icon_disabled, align = .Start,
	})
	if clicked {
		fb_clear(s)
		fb_add(s, "Icon button activated: ")
		fb_add(s, icon_names[idx])
	}
	w_label(s, "spec-icon-value", icon_names[idx])
	w_close(s)
}

props_icon_button :: proc(s: ^State) {
	w_open_row(s, "prop-icon-row", {gap = 8, pad = 0})
	w_label(s, "prop-icon-cap", "Icon")
	for i in 0..<5 {
		kind: ui.Button_Kind = .Primary if i == s.w2_icon_idx else .Default
		if w_button(s, icon_prop_ids[i], icon_names[i], {kind = kind, align = .Start}) {
			s.pend.w2_icon_idx_set = true
			s.pend.w2_icon_idx = i
			fb_clear(s)
			fb_add(s, "Icon: ")
			fb_add(s, icon_names[i])
		}
	}
	w_close(s)
	w_open_row(s, "prop-icon-kind-row", {gap = 8, pad = 0})
	w_label(s, "prop-icon-kind-cap", "Kind")
	for i in 0..<len(icon_kind_ids) {
		kind: ui.Button_Kind = .Primary if kind_values[i] == s.w2_icon_kind else .Default
		if w_button(s, icon_kind_ids[i], kind_names[i], {kind = kind, align = .Start}) {
			s.pend.w2_icon_kind_set = true
			s.pend.w2_icon_kind = kind_values[i]
			fb_clear(s)
			fb_add(s, "Icon button kind: ")
			fb_add(s, kind_names[i])
		}
	}
	w_close(s)
	chosen, changed := props_rounding_row(s, "prop-icon-round-row", "prop-icon-round-cap", icon_rounding_ids, s.w2_icon_rounding)
	if changed {
		s.pend.w2_icon_rounding_set = true
		s.pend.w2_icon_rounding = chosen
		fb_clear(s)
		fb_add(s, "Icon button rounding: ")
		fb_add(s, rounding_name(chosen))
	}
	if s.w2_icon_rounding == .Custom {
		corners, cchanged := props_corner_steppers(s, icon_corner_row_ids, icon_corner_cap_ids, icon_corner_dec_ids, icon_corner_inc_ids, s.w2.icon_corners)
		if cchanged {
			s.pend.w2.icon_corners_set = true
			s.pend.w2.icon_corners = corners
			fb_clear(s)
			fb_add(s, "Icon button corners changed")
		}
	}
	v := w_checkbox(s, "prop-icon-pressed", "Pressed", s.w2_icon_pressed, {align = .Start})
	if v != s.w2_icon_pressed {
		s.pend.w2_icon_pressed_set = true
		s.pend.w2_icon_pressed = v
		fb_clear(s)
		fb_add(s, "Icon button pressed: ")
		fb_add(s, fb_bool(v))
	}
	prop_disabled(s, s.w2_icon_disabled)
}

// --- image ---

// generate_wave2_image fills pixels with a crisp
// procedural test picture: a red/green gradient with a
// blue base, an 8px checker modulation, a gold disc, a
// green rectangle and a dark frame. Pure integer math,
// deterministic, no allocation.
generate_wave2_image :: proc(pixels: []u32) {
	for y in 0..<WAVE2_IMAGE_H {
		for x in 0..<WAVE2_IMAGE_W {
			r := x * 255 / (WAVE2_IMAGE_W - 1)
			g := y * 255 / (WAVE2_IMAGE_H - 1)
			b := 160
			if ((x / 8) + (y / 8)) % 2 == 0 {
				r = r * 3 / 4
				g = g * 3 / 4
				b = b * 3 / 4
			}
			dx := x - 28
			dy := y - 32
			if dx * dx + dy * dy <= 196 {
				r, g, b = 255, 200, 0
			}
			if x >= 60 && x < 88 && y >= 10 && y < 26 {
				r, g, b = 0, 200, 80
			}
			if x == 0 || y == 0 || x == WAVE2_IMAGE_W - 1 || y == WAVE2_IMAGE_H - 1 {
				r, g, b = 20, 20, 20
			}
			pixels[y * WAVE2_IMAGE_W + x] = u32(canvas.rgba(u8(r), u8(g), u8(b), 255))
		}
	}
}

specimen_image :: proc(s: ^State) {
	view: ui.Image_View
	if !s.w2_img_empty {
		view = {pixels = s.w2_img_pixels^[:], width = WAVE2_IMAGE_W, height = WAVE2_IMAGE_H, stride = WAVE2_IMAGE_W}
	}
	_ = ui.image(&s.ctx, "spec-image", view, {
		width = 192, height = 80, fit = s.w2_img_fit,
		rounding = s.w2_img_rounding, corners = s.w2.img_corners,
		bordered = s.w2_img_bordered, alt = "Procedural gradient test image", align = .Start,
	})
}

img_fit_ids := [4]string{"prop-img-fit-contain", "prop-img-fit-cover", "prop-img-fit-fill", "prop-img-fit-none"}
img_fit_names := [4]string{"Contain", "Cover", "Fill", "None"}
img_fit_values := [4]ui.Image_Fit{.Contain, .Cover, .Fill, .None}
img_rounding_ids := [3]string{"prop-img-round-default", "prop-img-round-full", "prop-img-round-custom"}
img_corner_row_ids := [2]string{"prop-img-corner-top-row", "prop-img-corner-bottom-row"}
img_corner_cap_ids := [4]string{"prop-img-corner-tl-cap", "prop-img-corner-tr-cap", "prop-img-corner-br-cap", "prop-img-corner-bl-cap"}
img_corner_dec_ids := [4]string{"prop-img-corner-tl-dec", "prop-img-corner-tr-dec", "prop-img-corner-br-dec", "prop-img-corner-bl-dec"}
img_corner_inc_ids := [4]string{"prop-img-corner-tl-inc", "prop-img-corner-tr-inc", "prop-img-corner-br-inc", "prop-img-corner-bl-inc"}

props_image :: proc(s: ^State) {
	w_open_row(s, "prop-img-fit-row", {gap = 8, pad = 0})
	w_label(s, "prop-img-fit-cap", "Fit")
	for i in 0..<4 {
		kind: ui.Button_Kind = .Primary if img_fit_values[i] == s.w2_img_fit else .Default
		if w_button(s, img_fit_ids[i], img_fit_names[i], {kind = kind, align = .Start}) {
			s.pend.w2_img_fit_set = true
			s.pend.w2_img_fit = img_fit_values[i]
			fb_clear(s)
			fb_add(s, "Image fit: ")
			fb_add(s, img_fit_names[i])
		}
	}
	w_close(s)
	chosen, changed := props_rounding_row(s, "prop-img-round-row", "prop-img-round-cap", img_rounding_ids, s.w2_img_rounding)
	if changed {
		s.pend.w2_img_rounding_set = true
		s.pend.w2_img_rounding = chosen
		fb_clear(s)
		fb_add(s, "Image rounding: ")
		fb_add(s, rounding_name(chosen))
	}
	if s.w2_img_rounding == .Custom {
		corners, cchanged := props_corner_steppers(s, img_corner_row_ids, img_corner_cap_ids, img_corner_dec_ids, img_corner_inc_ids, s.w2.img_corners)
		if cchanged {
			s.pend.w2.img_corners_set = true
			s.pend.w2.img_corners = corners
			fb_clear(s)
			fb_add(s, "Image corners changed")
		}
	}
	w_open_row(s, "prop-img-toggles-row", {gap = 8, pad = 0})
	v := w_checkbox(s, "prop-img-bordered", "Bordered", s.w2_img_bordered, {align = .Start})
	if v != s.w2_img_bordered {
		s.pend.w2_img_bordered_set = true
		s.pend.w2_img_bordered = v
		fb_clear(s)
		fb_add(s, "Image bordered: ")
		fb_add(s, fb_bool(v))
	}
	e := w_checkbox(s, "prop-img-empty", "Empty placeholder", s.w2_img_empty, {align = .Start})
	if e != s.w2_img_empty {
		s.pend.w2_img_empty_set = true
		s.pend.w2_img_empty = e
		fb_clear(s)
		fb_add(s, "Image empty placeholder: ")
		fb_add(s, fb_bool(e))
	}
	w_close(s)
}
