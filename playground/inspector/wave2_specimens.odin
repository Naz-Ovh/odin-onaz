// Tabs, split-pane, icon-button and image specimens
// over onaz:ui v1.
// The image is procedural: a fixed 96x64 ARGB32 array on
// State, regenerated deterministically at reset, so the
// specimen needs no external asset and allocates nothing.
package inspector

import "onaz:gfx/canvas"
import ui "onaz:ui"

// --- defaults ---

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

// --- tabs ---

tabs_labels := [3]string{"General", "Network", "Limits"}
tabs_bodies := [3]string{
	"General settings live here.",
	"Network settings live here.",
	"Download limits live here.",
}

specimen_tabs :: proc(s: ^State) {
	if ui.tabs(&s.ctx, tabs_labels[:], &s.w2_tabs_active, {id = "spec-tabs", disabled = s.w2_tabs_disabled, align = .Start}) {
		note(s, "Tab changed: ", tabs_labels[s.w2_tabs_active])
	}
	ui.label(&s.ctx, tabs_bodies[clamp(s.w2_tabs_active, 0, 2)], {id = "spec-tabs-body", align = .Start})
}

props_tabs :: proc(s: ^State) {
	prop_disabled(s, &s.w2_tabs_disabled)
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
	if ui.split_pane(&s.ctx, &s.w2_split_ratio, {
		id = "spec-split", vertical = s.w2_split_vertical, min_first = 48, min_second = 48, align = .Stretch,
	}) {
		s.w2_split_ratio = clamp(s.w2_split_ratio, 0.05, 0.95)
		note(s, "Split ratio: ", pct_text(s, i32(s.w2_split_ratio * 100 + 0.5)))
	}
	ui.column(&s.ctx, {id = "spec-split-first", gap = 6, pad = 8})
	ui.label(&s.ctx, "First pane", {align = .Start})
	if ui.button(&s.ctx, "First", {id = "spec-split-first-btn", align = .Start}) {
		note(s, "First pane button activated")
	}
	ui.end(&s.ctx)
	ui.column(&s.ctx, {id = "spec-split-second", gap = 6, pad = 8})
	ui.label(&s.ctx, "Second pane", {align = .Start})
	if ui.button(&s.ctx, "Second", {align = .Start}) {
		note(s, "Second pane button activated")
	}
	ui.end(&s.ctx)
	ui.end(&s.ctx) // spec-split
	ui.label(&s.ctx, ratio_text(s, s.w2_split_ratio), {id = "spec-split-ratio", align = .Start})
}

props_split_pane :: proc(s: ^State) {
	prop_toggle(s, "prop-split-vertical", "Vertical", &s.w2_split_vertical, "Split pane vertical: ")
}

// --- icon-button ---

icon_names := [5]string{"Search", "Settings", "Trash", "Pin", "Play"}
icon_values := [5]canvas.Icon{.Search, .Settings, .Trash, .Pin, .Play}
icon_indexes := [5]int{0, 1, 2, 3, 4}
icon_prop_ids := [5]string{"prop-icon-search", "prop-icon-settings", "prop-icon-trash", "prop-icon-pin", "prop-icon-play"}
icon_kind_ids := [4]string{"prop-icon-kind-primary", "prop-icon-kind-default", "prop-icon-kind-ghost", "prop-icon-kind-danger"}
specimen_icon_button :: proc(s: ^State) {
	idx := clamp(s.w2_icon_idx, 0, 4)
	ui.row(&s.ctx, {gap = 8, pad = 0})
	if ui.icon_button(&s.ctx, icon_values[idx], icon_names[idx], {
		id = "spec-icon-btn", kind = s.w2_icon_kind, rounding = s.w2_icon_rounding,
		corners = s.w2.icon_corners, pressed = s.w2_icon_pressed,
		disabled = s.w2_icon_disabled, align = .Start,
	}) {
		note(s, "Icon button activated: ", icon_names[idx])
	}
	ui.label(&s.ctx, icon_names[idx])
	ui.end(&s.ctx)
}

props_icon_button :: proc(s: ^State) {
	ui.row(&s.ctx, {gap = 8, pad = 0})
	ui.label(&s.ctx, "Icon")
	if prop_choice(s, icon_prop_ids[:], icon_names[:], icon_indexes[:], &s.w2_icon_idx) {
		note(s, "Icon: ", icon_names[s.w2_icon_idx])
	}
	ui.end(&s.ctx)
	ui.row(&s.ctx, {gap = 8, pad = 0})
	ui.label(&s.ctx, "Kind")
	if prop_choice(s, icon_kind_ids[:], kind_names[:], kind_values[:], &s.w2_icon_kind) {
		note(s, "Icon button kind: ", kind_name(s.w2_icon_kind))
	}
	ui.end(&s.ctx)
	if props_rounding_row(s, "icon", &s.w2_icon_rounding) {
		note(s, "Icon button rounding: ", rounding_name(s.w2_icon_rounding))
	}
	if s.w2_icon_rounding == .Custom && props_corner_steppers(s, "icon", &s.w2.icon_corners) {
		note(s, "Icon button corners changed")
	}
	prop_toggle(s, "prop-icon-pressed", "Pressed", &s.w2_icon_pressed, "Icon button pressed: ")
	prop_disabled(s, &s.w2_icon_disabled)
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

wave2_image_view :: proc(s: ^State) -> ui.Image_View {
	if s.w2_img_empty {
		return {}
	}
	return {pixels = s.w2_img_pixels^[:], width = WAVE2_IMAGE_W, height = WAVE2_IMAGE_H, stride = WAVE2_IMAGE_W}
}

specimen_image :: proc(s: ^State) {
	ui.image(&s.ctx, wave2_image_view(s), {
		id = "spec-image", width = 192, height = 80, fit = s.w2_img_fit,
		rounding = s.w2_img_rounding, corners = s.w2.img_corners,
		bordered = s.w2_img_bordered, name = "Procedural gradient test image", align = .Start,
	})
}

img_fit_ids := [4]string{"prop-img-fit-contain", "prop-img-fit-cover", "prop-img-fit-fill", "prop-img-fit-none"}
img_fit_names := [4]string{"Contain", "Cover", "Fill", "None"}
img_fit_values := [4]ui.Image_Fit{.Contain, .Cover, .Fill, .None}

props_image :: proc(s: ^State) {
	ui.row(&s.ctx, {gap = 8, pad = 0})
	ui.label(&s.ctx, "Fit")
	if prop_choice(s, img_fit_ids[:], img_fit_names[:], img_fit_values[:], &s.w2_img_fit) {
		for value, i in img_fit_values {
			if value == s.w2_img_fit {
				note(s, "Image fit: ", img_fit_names[i])
			}
		}
	}
	ui.end(&s.ctx)
	if props_rounding_row(s, "img", &s.w2_img_rounding) {
		note(s, "Image rounding: ", rounding_name(s.w2_img_rounding))
	}
	if s.w2_img_rounding == .Custom && props_corner_steppers(s, "img", &s.w2.img_corners) {
		note(s, "Image corners changed")
	}
	ui.row(&s.ctx, {gap = 8, pad = 0})
	prop_toggle(s, "prop-img-bordered", "Bordered", &s.w2_img_bordered, "Image bordered: ")
	prop_toggle(s, "prop-img-empty", "Empty placeholder", &s.w2_img_empty, "Image empty placeholder: ")
	ui.end(&s.ctx)
}
