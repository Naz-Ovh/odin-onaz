// Rich table cells (UIM M1): the row/cell callback may return
// a structured Table_Cell (icon, type tile or thumbnail,
// two-line text, progress) instead of one text run. Text-only
// Table_Cell_Fn callers keep working unchanged: rich painting
// runs only when a Table_Rich_Cell_Fn is staged (Table_Opts
// .rich_cell or table_rich). Strings and pixels in a cell are
// borrowed from the row model and are read during that row's
// paint only, like the old text callback's buffer views.
package ui

import "onaz:gfx/canvas"

// Table_Cell_Kind selects how one rich cell paints.
Table_Cell_Kind :: enum {
	Text,
	Icon_Text,
	Tile,
	Two_Line,
	Progress,
	Check,
}

// Check_State is a Check cell's tri-state value.
Check_State :: enum {
	Unchecked,
	Checked,
	Partial,
}

// Chevron_State is a Check cell's optional leading tree
// chevron: None paints no slot, Right is collapsed, Down is
// expanded.
Chevron_State :: enum {
	None,
	Right,
	Down,
	Up,
}

// Cell_Click_Part says which part of a clicked body cell the
// press landed on (Table_Result.cell_part): the cell body, a
// Check cell's box, or its leading chevron.
Cell_Click_Part :: enum {
	None,
	Cell,
	Check,
	Chevron,
}

// Table_Cell is one rich cell. For kind Check, check is the
// tri-state box value, chevron the optional leading tree
// chevron, and text an optional label right of the box.
// text is the main label (or the
// text right of a tile/icon); meta is the muted second line
// (Two_Line) or the trailing progress text (Progress, e.g.
// "1.2 MB/s"; empty formats the percent from frac). icon_ref
// is the leading glyph (Icon_Text). tile_color 0 uses the
// theme general tile tone; tile_label is the 2-3 letter type
// label (empty derives it from the text extension). img, when
// valid, paints as the tile thumbnail instead of the colour
// tile. frac is clamped 0..1 for Progress. tint 0 inherits the
// row ink; a set tint never applies on the selected row.
Table_Cell :: struct {
	kind:       Table_Cell_Kind,
	check:      Check_State,
	chevron:    Chevron_State,
	text:       string,
	meta:       string,
	icon_ref:   Icon_Ref,
	tile_color: canvas.Color,
	tile_label: string,
	img:        Image_View,
	frac:       f32,
	tint:       canvas.Color,
}

// Table_Rich_Cell_Fn fills up to len(buf) bytes for (row, col)
// and returns the structured cell for the visible row only.
Table_Rich_Cell_Fn :: proc(user: rawptr, row: int, col: int, buf: []u8) -> Table_Cell

// table_rich stages a rich-celled table; identical to table
// with Table_Opts.rich_cell set (get_cell is nil then).
@(require_results)
table_rich :: proc(ctx: ^Context, id: string, columns: []Table_Column, row_count: int, selected: int, user: rawptr, get_rich: Table_Rich_Cell_Fn, opts: Table_Opts = {}) -> (Table_Result, Error) {
	o := opts
	o.rich_cell = get_rich
	return table(ctx, id, columns, row_count, selected, user, nil, o)
}
