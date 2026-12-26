// Container, card, group-box and grid specimens over
// onaz:ui v1 containers. Custom rounding edits a
// per-specimen corner set (default 12/4/12/4) through
// the shared props_corner_steppers, laid out compactly
// on two rows so Properties fit at 640x420.
package inspector

import "onaz:gfx/canvas"
import ui "onaz:ui"

// Wave2_State holds the per-specimen Custom corner sets
// for the container/card/icon-button/image specimens.
// Kept out of inspector.odin (near the line cap): State
// embeds it as the single field s.w2.
Wave2_State :: struct {
	cont_corners: canvas.Corner_Radii,
	card_corners: canvas.Corner_Radii,
	icon_corners: canvas.Corner_Radii,
	img_corners:  canvas.Corner_Radii,
}

// --- defaults ---

reset_containers_specimens :: proc(s: ^State) {
	s.w2_cont_horizontal = true
	s.w2_cont_bordered = true
	s.w2_cont_rounding = .Default
	s.w2.cont_corners = w2_custom_corners()
	s.w2_card_title = true
	s.w2_card_rounding = .Default
	s.w2.card_corners = w2_custom_corners()
	s.w2_gb_resume = true
	s.w2_gb_verify = false
	s.w2_grid_cols = 3
}

// w2_custom_corners is the shared default Custom corner
// set: every wave-2 specimen copies it at reset, then
// edits its own copy via props_corner_steppers.
w2_custom_corners :: proc() -> canvas.Corner_Radii {
	return {12, 4, 12, 4}
}

// --- container ---

specimen_container :: proc(s: ^State) {
	ui.container(&s.ctx, {
		id = "spec-container", horizontal = s.w2_cont_horizontal, gap = 8, pad = 8,
		bordered = s.w2_cont_bordered, rounding = s.w2_cont_rounding,
		corners = s.w2.cont_corners, align = .Start,
	})
	ui.label(&s.ctx, "Inside the container", {align = .Start})
	if ui.button(&s.ctx, "Container button", {id = "spec-container-btn", align = .Start}) {
		note(s, "Container button activated")
	}
	ui.end(&s.ctx)
}

props_container :: proc(s: ^State) {
	prop_toggle(s, "prop-cont-horizontal", "Horizontal", &s.w2_cont_horizontal, "Container horizontal: ")
	prop_toggle(s, "prop-cont-bordered", "Bordered", &s.w2_cont_bordered, "Container bordered: ")
	if props_rounding_row(s, "cont", &s.w2_cont_rounding) {
		note(s, "Container rounding: ", rounding_name(s.w2_cont_rounding))
	}
	if s.w2_cont_rounding == .Custom && props_corner_steppers(s, "cont", &s.w2.cont_corners) {
		note(s, "Container corners changed")
	}
}

// --- card ---

specimen_card :: proc(s: ^State) {
	title := "Download ready" if s.w2_card_title else ""
	ui.card(&s.ctx, {
		id = "spec-card", title = title, gap = 8, pad = 10, rounding = s.w2_card_rounding,
		corners = s.w2.card_corners, align = .Start,
	})
	ui.label(&s.ctx, "Your file is ready to save.", {align = .Start})
	if ui.button(&s.ctx, "Save now", {id = "spec-card-action", kind = .Primary, align = .Start}) {
		note(s, "Card action activated")
	}
	ui.end(&s.ctx)
}

props_card :: proc(s: ^State) {
	prop_toggle(s, "prop-card-title", "Show title", &s.w2_card_title, "Card title: ")
	if props_rounding_row(s, "card", &s.w2_card_rounding) {
		note(s, "Card rounding: ", rounding_name(s.w2_card_rounding))
	}
	if s.w2_card_rounding == .Custom && props_corner_steppers(s, "card", &s.w2.card_corners) {
		note(s, "Card corners changed")
	}
}

// --- group-box ---

specimen_group_box :: proc(s: ^State) {
	ui.group_box(&s.ctx, "Download options", {id = "spec-groupbox", gap = 6, pad = 8, align = .Start})
	prop_toggle(s, "spec-gb-resume", "Auto-resume downloads", &s.w2_gb_resume, "Auto-resume downloads: ")
	prop_toggle(s, "spec-gb-verify", "Verify checksums", &s.w2_gb_verify, "Verify checksums: ")
	ui.end(&s.ctx)
}

props_group_box :: proc(s: ^State) {
	ui.row(&s.ctx, {gap = 8, pad = 0})
	ui.label(&s.ctx, "Options")
	ui.label(&s.ctx, "Edited in the preview above.", {muted = true, grow = 1})
	if ui.button(&s.ctx, "Reset options", {id = "prop-gb-reset", align = .Start}) {
		s.w2_gb_resume = true
		s.w2_gb_verify = false
		note(s, "Download options reset")
	}
	ui.end(&s.ctx)
}

// --- grid ---

grid_tile_ids := [6]string{
	"spec-grid-tile-0", "spec-grid-tile-1", "spec-grid-tile-2",
	"spec-grid-tile-3", "spec-grid-tile-4", "spec-grid-tile-5",
}
grid_tile_labels := [6]string{"Tile 1", "Tile 2", "Tile 3", "Tile 4", "Tile 5", "Tile 6"}

specimen_grid :: proc(s: ^State) {
	ui.grid(&s.ctx, {
		id = "spec-grid", cols = i32(s.w2_grid_cols), gap_x = 8, gap_y = 8, pad = 8, align = .Stretch,
	})
	for text, i in grid_tile_labels {
		if ui.button(&s.ctx, text, {id = grid_tile_ids[i], align = .Stretch}) {
			note(s, "Grid tile: ", text)
		}
	}
	ui.end(&s.ctx)
}

grid_col_ids := [2]string{"prop-grid-cols-2", "prop-grid-cols-3"}
grid_col_names := [2]string{"2", "3"}
grid_col_values := [2]int{2, 3}

props_grid :: proc(s: ^State) {
	ui.row(&s.ctx, {gap = 8, pad = 0})
	ui.label(&s.ctx, "Cols")
	before := s.w2_grid_cols
	if prop_choice(s, grid_col_ids[:], grid_col_names[:], grid_col_values[:], &s.w2_grid_cols) && s.w2_grid_cols != before {
		note(s, "Grid cols: ", int_text(s, i32(s.w2_grid_cols)))
	}
	ui.end(&s.ctx)
}
