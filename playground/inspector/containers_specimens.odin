// Container, card, group-box and grid specimens over
// onaz:ui v1 containers. Like the other specimen files,
// builds only record provisional results into s.pend;
// state lands after a committed frame via
// apply_containers_pending. Custom rounding reuses one
// fixed asymmetric corner set (12/4/12/4): the wave-2
// panels expose the Rounded mode only, not per-corner
// steppers, keeping Properties compact at 640x420.
package inspector

import "onaz:canvas"
import ui "onaz:ui"

// --- defaults and pending application ---

reset_containers_specimens :: proc(s: ^State) {
	s.w2_cont_horizontal = true
	s.w2_cont_bordered = true
	s.w2_cont_rounding = .Default
	s.w2_card_title = true
	s.w2_card_rounding = .Default
	s.w2_gb_resume = true
	s.w2_gb_verify = false
	s.w2_grid_cols = 3
}

apply_containers_pending :: proc(s: ^State, p: Pending) -> bool {
	again := false
	if p.w2_cont_h_set {
		s.w2_cont_horizontal = p.w2_cont_horizontal
		again = true
	}
	if p.w2_cont_bordered_set {
		s.w2_cont_bordered = p.w2_cont_bordered
		again = true
	}
	if p.w2_cont_rounding_set {
		s.w2_cont_rounding = p.w2_cont_rounding
		again = true
	}
	if p.w2_card_title_set {
		s.w2_card_title = p.w2_card_title
		again = true
	}
	if p.w2_card_rounding_set {
		s.w2_card_rounding = p.w2_card_rounding
		again = true
	}
	if p.w2_gb_resume_set {
		s.w2_gb_resume = p.w2_gb_resume
		again = true
	}
	if p.w2_gb_verify_set {
		s.w2_gb_verify = p.w2_gb_verify
		again = true
	}
	if p.w2_grid_cols_set {
		s.w2_grid_cols = 2 if p.w2_grid_cols == 2 else 3
		again = true
	}
	return again
}

// w2_custom_corners is the fixed Custom corner set shared
// by every wave-2 specimen that offers Rounded=Custom.
w2_custom_corners :: proc() -> canvas.Corner_Radii {
	return {12, 4, 12, 4}
}

// --- container ---

specimen_container :: proc(s: ^State) {
	_ = ui.container(&s.ctx, "spec-container", {
		horizontal = s.w2_cont_horizontal, gap = 8, pad = 8,
		bordered = s.w2_cont_bordered, rounding = s.w2_cont_rounding,
		corners = w2_custom_corners(), align = .Start,
	})
	w_label(s, "spec-container-label", "Inside the container", {align = .Start})
	if w_button(s, "spec-container-btn", "Container button", {align = .Start}) {
		fb_clear(s)
		fb_add(s, "Container button activated")
	}
	w_close(s)
}

cont_rounding_ids := [3]string{"prop-cont-round-default", "prop-cont-round-full", "prop-cont-round-custom"}

props_container :: proc(s: ^State) {
	v := w_checkbox(s, "prop-cont-horizontal", "Horizontal", s.w2_cont_horizontal, {align = .Start})
	if v != s.w2_cont_horizontal {
		s.pend.w2_cont_h_set = true
		s.pend.w2_cont_horizontal = v
		fb_clear(s)
		fb_add(s, "Container horizontal: ")
		fb_add(s, fb_bool(v))
	}
	b := w_checkbox(s, "prop-cont-bordered", "Bordered", s.w2_cont_bordered, {align = .Start})
	if b != s.w2_cont_bordered {
		s.pend.w2_cont_bordered_set = true
		s.pend.w2_cont_bordered = b
		fb_clear(s)
		fb_add(s, "Container bordered: ")
		fb_add(s, fb_bool(b))
	}
	chosen, changed := props_rounding_row(s, "prop-cont-round-row", "prop-cont-round-cap", cont_rounding_ids, s.w2_cont_rounding)
	if changed {
		s.pend.w2_cont_rounding_set = true
		s.pend.w2_cont_rounding = chosen
		fb_clear(s)
		fb_add(s, "Container rounding: ")
		fb_add(s, rounding_name(chosen))
	}
}

// --- card ---

specimen_card :: proc(s: ^State) {
	title := "Download ready" if s.w2_card_title else ""
	_ = ui.card(&s.ctx, "spec-card", {
		title = title, gap = 8, pad = 10, rounding = s.w2_card_rounding,
		corners = w2_custom_corners(), align = .Start,
	})
	w_label(s, "spec-card-body", "Your file is ready to save.", {align = .Start})
	if w_button(s, "spec-card-action", "Save now", {kind = .Primary, align = .Start}) {
		fb_clear(s)
		fb_add(s, "Card action activated")
	}
	w_close(s)
}

card_rounding_ids := [3]string{"prop-card-round-default", "prop-card-round-full", "prop-card-round-custom"}

props_card :: proc(s: ^State) {
	v := w_checkbox(s, "prop-card-title", "Show title", s.w2_card_title, {align = .Start})
	if v != s.w2_card_title {
		s.pend.w2_card_title_set = true
		s.pend.w2_card_title = v
		fb_clear(s)
		fb_add(s, "Card title: ")
		fb_add(s, fb_bool(v))
	}
	chosen, changed := props_rounding_row(s, "prop-card-round-row", "prop-card-round-cap", card_rounding_ids, s.w2_card_rounding)
	if changed {
		s.pend.w2_card_rounding_set = true
		s.pend.w2_card_rounding = chosen
		fb_clear(s)
		fb_add(s, "Card rounding: ")
		fb_add(s, rounding_name(chosen))
	}
}

// --- group-box ---

specimen_group_box :: proc(s: ^State) {
	_ = ui.group_box(&s.ctx, "spec-groupbox", "Download options", {gap = 6, pad = 8, align = .Start})
	v := w_checkbox(s, "spec-gb-resume", "Auto-resume downloads", s.w2_gb_resume, {align = .Start})
	if v != s.w2_gb_resume {
		s.pend.w2_gb_resume_set = true
		s.pend.w2_gb_resume = v
		fb_clear(s)
		fb_add(s, "Auto-resume downloads: ")
		fb_add(s, fb_bool(v))
	}
	w := w_checkbox(s, "spec-gb-verify", "Verify checksums", s.w2_gb_verify, {align = .Start})
	if w != s.w2_gb_verify {
		s.pend.w2_gb_verify_set = true
		s.pend.w2_gb_verify = w
		fb_clear(s)
		fb_add(s, "Verify checksums: ")
		fb_add(s, fb_bool(w))
	}
	w_close(s)
}

props_group_box :: proc(s: ^State) {
	w_open_row(s, "prop-gb-row", {gap = 8, pad = 0})
	w_label(s, "prop-gb-cap", "Options")
	w_label(s, "prop-gb-hint", "Edited in the preview above.", {muted = true, grow = 1})
	if w_button(s, "prop-gb-reset", "Reset options", {align = .Start}) {
		s.pend.w2_gb_resume_set = true
		s.pend.w2_gb_resume = true
		s.pend.w2_gb_verify_set = true
		s.pend.w2_gb_verify = false
		fb_clear(s)
		fb_add(s, "Download options reset")
	}
	w_close(s)
}

// --- grid ---

grid_tile_ids := [6]string{
	"spec-grid-tile-0", "spec-grid-tile-1", "spec-grid-tile-2",
	"spec-grid-tile-3", "spec-grid-tile-4", "spec-grid-tile-5",
}
grid_tile_labels := [6]string{"Tile 1", "Tile 2", "Tile 3", "Tile 4", "Tile 5", "Tile 6"}

specimen_grid :: proc(s: ^State) {
	_ = ui.grid(&s.ctx, "spec-grid", {
		cols = i32(s.w2_grid_cols), gap_x = 8, gap_y = 8, pad = 8, align = .Stretch,
	})
	for i in 0..<6 {
		if w_button(s, grid_tile_ids[i], grid_tile_labels[i], {align = .Stretch}) {
			fb_clear(s)
			fb_add(s, "Grid tile: ")
			fb_add(s, grid_tile_labels[i])
		}
	}
	w_close(s)
}

props_grid :: proc(s: ^State) {
	w_open_row(s, "prop-grid-cols-row", {gap = 8, pad = 0})
	w_label(s, "prop-grid-cols-cap", "Cols")
	kind2: ui.Button_Kind = .Primary if s.w2_grid_cols == 2 else .Default
	if w_button(s, "prop-grid-cols-2", "2", {kind = kind2, align = .Start}) && s.w2_grid_cols != 2 {
		s.pend.w2_grid_cols_set = true
		s.pend.w2_grid_cols = 2
		fb_clear(s)
		fb_add(s, "Grid cols: 2")
	}
	kind3: ui.Button_Kind = .Primary if s.w2_grid_cols == 3 else .Default
	if w_button(s, "prop-grid-cols-3", "3", {kind = kind3, align = .Start}) && s.w2_grid_cols != 3 {
		s.pend.w2_grid_cols_set = true
		s.pend.w2_grid_cols = 3
		fb_clear(s)
		fb_add(s, "Grid cols: 3")
	}
	w_close(s)
}
