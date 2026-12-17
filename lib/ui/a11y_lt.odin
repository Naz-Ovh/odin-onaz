// Visible list/table rows for the accessibility snapshot
// (UIF): only rows in the visible range are materialized
// (lt_visible_range, the same range paint queries), each as
// a .Row entry under the list/table parent with one .Cell
// entry per column under it (tables only). Names come from
// the row callbacks, invoked here at commit time while the
// borrowed user data still holds (a11y_build runs between
// commit and paint in frame_end). Callback texts may alias
// the scratch buffer, so every retained name is copied past
// the committed strings (a11y_lt_copy); its lifetime ends
// when that half is reused as staging, like every other
// snapshot string. Row identity rides value_num (row index,
// min 0, max row_count-1); ids pack the table parent index
// via a11y_synthetic_id with a tagged sub-index space that
// leaves the shipped column-header subs (0..cols-1) intact:
// rows use 0x8000 | (row & 0x3fff), cells use
// 0xc000 | ((row & 0x1ff) << 6) | (col & 0x3f). Beyond those
// ranges (16k rows / 512-row phases / 64 columns) ids wrap:
// never simultaneously visible, so a snapshot stays unique.
package ui

A11Y_LT_ROW_TAG :: 0x8000
A11Y_LT_CELL_TAG :: 0xc000
A11Y_LT_MAX_COLS :: 64

a11y_lt_row_sub :: proc(row: i32) -> i32 {
	return A11Y_LT_ROW_TAG | (row & 0x3fff)
}

a11y_lt_cell_sub :: proc(row: i32, col: i32) -> i32 {
	return A11Y_LT_CELL_TAG | ((row & 0x1ff) << 6) | (col & 0x3f)
}

// a11y_lt_copy copies one callback text past the committed
// strings so it survives the scratch buffer it may alias.
// Appending to the committed half (not staging) keeps the
// previous snapshot readable through the next build: the
// build packs the other half, and the diff runs before that
// half becomes staging again.
a11y_lt_copy :: proc(ctx: ^Context, text: string) -> string {
	if len(text) == 0 {
		return ""
	}
	half := committed_half(ctx)
	if ctx.commit_high + len(text) > len(half) {
		ctx.a11y_overflow = true
		return ""
	}
	start := ctx.commit_high
	copy(half[start:], text)
	ctx.commit_high += len(text)
	return string(half[start:start + len(text)])
}

// a11y_lt_joined packs parts with ", " separators.
a11y_lt_joined :: proc(ctx: ^Context, parts: []string) -> string {
	buf: [512]u8
	n := 0
	for p in parts {
		if len(p) == 0 {
			continue
		}
		if n > 0 && n + 2 <= len(buf) {
			buf[n] = ','
			buf[n + 1] = ' '
			n += 2
		}
		take := min(len(p), len(buf) - n)
		if take > 0 {
			copy(buf[n:n + take], p)
			n += take
		}
	}
	return a11y_lt_copy(ctx, string(buf[:n]))
}

// a11y_lt_cell_text queries one cell's display text plus,
// for rich Check cells, its tri-state/chevron info. The
// result may alias buf; callers copy before the next query.
a11y_lt_cell_text :: proc(ctx: ^Context, n: ^Node, row: i32, col: i32, buf: []u8) -> (text: string, check: Check_State, has_check: bool, chevron: Chevron_State) {
	if n.c_get_rich != nil {
		cell := n.c_get_rich(n.c_user, int(row), int(col), buf)
		if cell.kind == .Check {
			return cell.text, cell.check, true, cell.chevron
		}
		switch cell.kind {
		case .Progress:
			return lt_progress_text(ctx, cell, buf), .Unchecked, false, .None
		case .Two_Line:
			if len(cell.meta) > 0 && len(cell.text) > 0 {
				// Join "text, meta" into the scratch buffer.
				nn := copy(buf, cell.text)
				if nn + 2 < len(buf) {
					buf[nn] = ','
					buf[nn + 1] = ' '
					nn += 2
					nn += copy(buf[nn:], cell.meta)
				}
				return string(buf[:nn]), .Unchecked, false, .None
			}
			return cell.text, .Unchecked, false, .None
		case .Text, .Icon_Text, .Tile, .Check:
			return cell.text, .Unchecked, false, .None
		}
		return cell.text, .Unchecked, false, .None
	}
	if n.c_get_cell != nil {
		return n.c_get_cell(n.c_user, int(row), int(col), buf), .Unchecked, false, .None
	}
	return "", .Unchecked, false, .None
}

// a11y_check_word is the fallback accessible name for a
// Check cell with no label text.
a11y_check_word :: proc(st: Check_State) -> string {
	switch st {
	case .Checked:
		return "Checked"
	case .Partial:
		return "Partially checked"
	case .Unchecked:
		return "Unchecked"
	}
	return "Unchecked"
}

// a11y_walk_lt_rows emits the visible rows (and table cells)
// of the committed list/table node idx under parent.
a11y_walk_lt_rows :: proc(ctx: ^Context, idx: i32, parent: A11y_Id, parent_entry: int, hidden_eff: bool) {
	n := &ctx.nodes[idx]
	if n.c_cols <= 0 {
		return
	}
	first, last := lt_visible_range(ctx, n)
	if last <= first {
		return
	}
	buf: [256]u8
	for row in first..<last {
		rrect := lt_row_rect(ctx, n, row)
		texts: [A11Y_LT_MAX_COLS]string
		checks: [A11Y_LT_MAX_COLS]Check_State
		chevs: [A11Y_LT_MAX_COLS]Chevron_State
		has_checks: [A11Y_LT_MAX_COLS]bool
		count := 0
		if n.kind == .Table {
			cols := lt_col_count_c(n)
			for col: i32 = 0; col < cols && count < A11Y_LT_MAX_COLS; col += 1 {
				ctext, ccheck, chas, cchev := a11y_lt_cell_text(ctx, n, row, col, buf[:])
				texts[count] = a11y_lt_copy(ctx, ctext)
				checks[count] = ccheck
				chevs[count] = cchev
				has_checks[count] = chas
				count += 1
			}
		} else if n.c_get_row != nil {
			texts[0] = a11y_lt_copy(ctx, n.c_get_row(n.c_user, int(row), buf[:]))
			count = 1
		}
		name := a11y_lt_joined(ctx, texts[:count])
		re := A11y_Node{
			id = a11y_synthetic_id(parent, a11y_lt_row_sub(row)),
			parent = parent,
			kind = n.kind,
			sub_index = row,
			role = .Row,
			widget_id = n.c_id,
			name = name,
			value_num = f32(row),
			min_val = 0,
			max_val = f32(n.c_cols - 1),
			has_value_num = true,
			bounds = rrect,
		}
		selected := row == n.c_active || sel_contains(n.c_sel, int(row))
		if selected {
			re.states += {.Selected}
		}
		if n.c_disabled {
			re.states += {.Disabled}
		}
		if hidden_eff {
			re.states += {.Hidden}
		}
		if !hidden_eff && !n.c_disabled {
			re.actions += {.Press}
		}
		row_entry := a11y_emit(ctx, re, parent_entry)
		if n.kind != .Table {
			continue
		}
		cols := lt_col_count_c(n)
		shown := min(count, int(cols))
		for col: i32 = 0; col < i32(shown); col += 1 {
			cx, cw, ok := lt_col_rect(ctx, n, col)
			if !ok || cw <= 0 {
				continue
			}
			ce := A11y_Node{
				id = a11y_synthetic_id(parent, a11y_lt_cell_sub(row, col)),
				parent = re.id,
				kind = n.kind,
				sub_index = col,
				role = .Cell,
				widget_id = n.c_id,
				name = texts[col],
				value_num = f32(col),
				min_val = 0,
				max_val = f32(max(0, cols - 1)),
				has_value_num = true,
				bounds = {cx, rrect.y, cw, rrect.h},
			}
			if has_checks[col] {
				// Rich Check cell: a checkbox entry carrying
				// the tri-state (Checked/Mixed, mirroring the
				// checkbox widget) plus tree expansion.
				ce.role = .Checkbox
				switch checks[col] {
				case .Checked:
					ce.states += {.Checked}
				case .Partial:
					ce.states += {.Mixed}
				case .Unchecked:
				}
				if chevs[col] == .Down {
					ce.states += {.Expanded}
				}
				if len(ce.name) == 0 {
					ce.name = a11y_lt_copy(ctx, a11y_check_word(checks[col]))
				}
				if !hidden_eff && !n.c_disabled {
					ce.actions += {.Toggle}
				}
			}
			if n.c_disabled {
				ce.states += {.Disabled}
			}
			if hidden_eff {
				ce.states += {.Hidden}
			}
			_ = a11y_emit(ctx, ce, row_entry)
		}
	}
}
