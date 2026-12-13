// Committed table geometry (UIM split of list_table.odin): column
// widths (with stretch distribution), divider/header/row hit
// tests and the visible row range. Shared by paint, dispatch
// and cursor; pure functions of the committed node.
package ui

// ---- committed geometry (shared by paint, dispatch, cursor) ----

lt_header_h :: proc(ctx: ^Context) -> i32 {
	return scale_px(ctx, LT_HEADER_H)
}

lt_row_h_dev :: proc(ctx: ^Context, n: ^Node) -> i32 {
	return scale_px(ctx, lt_norm_row_h(n.c_min_first))
}

lt_body_top :: proc(ctx: ^Context, n: ^Node) -> i32 {
	if n.kind == .Table {
		return sat_add(n.c_rect.y, lt_header_h(ctx))
	}
	return n.c_rect.y
}

lt_body_h :: proc(ctx: ^Context, n: ^Node) -> i32 {
	top := lt_body_top(ctx, n)
	body := max(0, sat_i32(i64(n.c_rect.y) + i64(n.c_rect.h) - i64(top)))
	if h_has_lane(ctx, n) {
		body = max(0, sat_i32(i64(body) - i64(h_lane_h(ctx))))
	}
	return body
}

lt_max_scroll :: proc(ctx: ^Context, n: ^Node) -> i32 {
	rows_px := lt_rows_px(ctx, n.c_cols, n.c_min_first)
	return max(0, sat_i32(i64(rows_px) - i64(lt_body_h(ctx, n))))
}

lt_eff_scroll :: proc(ctx: ^Context, n: ^Node) -> i32 {
	return clamp(n.scroll_y, 0, lt_max_scroll(ctx, n))
}

lt_col_count_c :: proc(n: ^Node) -> i32 {
	return lt_cols_count(n.c_table_cols)
}

lt_col_base_dev :: proc(ctx: ^Context, n: ^Node, col: i32) -> i32 {
	return scale_px(ctx, lt_col_w_logical(n.c_table_cols, col, n.c_gap_y, n.c_size))
}

// lt_vlane_w_direct is the vertical scrollbar lane width from
// row content alone (no h_content_w walk, so stretch widths
// can call it without recursing through the h-lane geometry).
lt_vlane_w_direct :: proc(ctx: ^Context, n: ^Node) -> i32 {
	body := max(0, sat_i32(i64(n.c_rect.h) - i64(lt_header_h(ctx))))
	if lt_rows_px(ctx, n.c_cols, n.c_min_first) <= body {
		return 0
	}
	sw := scale_px(ctx, ctx.theme.scrollbar_w)
	if sw <= 0 || n.c_rect.w <= sw {
		return 0
	}
	return sw
}

lt_col_weight :: proc(c: Table_Column) -> i64 {
	if c.grow <= 0 {
		return 1
	}
	return i64(c.grow)
}

// lt_stretch_extra is the device-px leftover the viewport has
// after every column's base width, plus the total stretch
// weight and the last stretch column (remainder owner).
lt_stretch_extra :: proc(ctx: ^Context, n: ^Node) -> (extra: i64, weight: i64, last: i32) {
	last = -1
	sum: i64 = 0
	for i in 0..<len(n.c_table_cols) {
		sum += i64(lt_col_base_dev(ctx, n, i32(i)))
		if n.c_table_cols[i].stretch {
			weight += lt_col_weight(n.c_table_cols[i])
			last = i32(i)
		}
	}
	view := i64(max(0, sat_i32(i64(n.c_rect.w) - i64(lt_vlane_w_direct(ctx, n)))))
	extra = view - sum
	if extra < 0 {
		extra = 0
	}
	return extra, weight, last
}

// lt_col_w_dev is a column's effective device width: the base
// width, plus its grow share of the leftover when it stretches
// (the last stretch column takes the rounding remainder).
lt_col_w_dev :: proc(ctx: ^Context, n: ^Node, col: i32) -> i32 {
	base := lt_col_base_dev(ctx, n, col)
	if col < 0 || int(col) >= len(n.c_table_cols) || !n.c_table_cols[col].stretch {
		return base
	}
	extra, weight, last := lt_stretch_extra(ctx, n)
	if extra <= 0 || weight <= 0 || last < 0 {
		return base
	}
	if col != last {
		return sat_add(base, sat_i32(grow_share(extra, lt_col_weight(n.c_table_cols[col]), weight)))
	}
	used: i64 = 0
	for i: i32 = 0; i < col; i += 1 {
		if n.c_table_cols[i].stretch {
			used += grow_share(extra, lt_col_weight(n.c_table_cols[i]), weight)
		}
	}
	return sat_add(base, sat_i32(extra - used))
}

lt_col_rect :: proc(ctx: ^Context, n: ^Node, col: i32) -> (x: i32, w: i32, ok: bool) {
	count := lt_col_count_c(n)
	if col < 0 || col >= count {
		return 0, 0, false
	}
	x = sat_i32(i64(n.c_rect.x) - i64(h_eff_scroll(ctx, n)))
	for i: i32 = 0; i < col; i += 1 {
		x = sat_add(x, lt_col_w_dev(ctx, n, i))
	}
	return x, lt_col_w_dev(ctx, n, col), true
}

lt_divider_px :: proc(ctx: ^Context) -> i32 {
	return max(1, scale_px(ctx, LT_DIVIDER))
}

lt_divider_at :: proc(ctx: ^Context, n: ^Node, x: i32, y: i32) -> i32 {
	if n.kind != .Table || n.c_disabled || !n.c_visible {
		return -1
	}
	hh := lt_header_h(ctx)
	if y < n.c_rect.y || y >= sat_add(n.c_rect.y, hh) {
		return -1
	}
	div := lt_divider_px(ctx)
	half := div / 2
	count := lt_col_count_c(n)
	for c: i32 = 0; c + 1 < count; c += 1 {
		cx, cw, ok := lt_col_rect(ctx, n, c)
		if !ok {
			continue
		}
		boundary := sat_add(cx, cw)
		if x >= boundary - half && x < boundary + (div - half) {
			return c
		}
	}
	return -1
}

lt_header_col_at :: proc(ctx: ^Context, n: ^Node, x: i32, y: i32) -> i32 {
	if n.kind != .Table {
		return -1
	}
	hh := lt_header_h(ctx)
	if y < n.c_rect.y || y >= sat_add(n.c_rect.y, hh) {
		return -1
	}
	count := lt_col_count_c(n)
	for c: i32 = 0; c < count; c += 1 {
		cx, cw, ok := lt_col_rect(ctx, n, c)
		if ok && x >= cx && x < sat_add(cx, cw) {
			return c
		}
	}
	return -1
}

lt_row_at :: proc(ctx: ^Context, n: ^Node, x: i32, y: i32) -> i32 {
	if n.c_disabled || !n.c_visible || n.c_cols <= 0 {
		return -1
	}
	if !rect_contains(rect_inter(n.c_rect, n.c_clip), x, y) {
		return -1
	}
	if g, ok := lt_scrollbar_geom(ctx, lt_index_of(ctx, n)); ok && rect_contains(g.hit_lane, x, y) {
		return -1
	}
	row_h := lt_row_h_dev(ctx, n)
	if row_h <= 0 {
		return -1
	}
	top := lt_body_top(ctx, n)
	if y < top || y >= sat_add(top, lt_body_h(ctx, n)) {
		return -1
	}
	rel := i64(y) - i64(top) + i64(lt_eff_scroll(ctx, n))
	row := i32(rel / i64(row_h))
	if row < 0 || row >= n.c_cols {
		return -1
	}
	return row
}

lt_index_of :: proc(ctx: ^Context, n: ^Node) -> i32 {
	for i in 0..<len(ctx.nodes) {
		if &ctx.nodes[i] == n {
			return i32(i)
		}
	}
	return -1
}

lt_visible_range :: proc(ctx: ^Context, n: ^Node) -> (first: i32, last: i32) {
	rows := n.c_cols
	if rows <= 0 {
		return 0, 0
	}
	row_h := lt_row_h_dev(ctx, n)
	body := lt_body_h(ctx, n)
	if row_h <= 0 || body <= 0 {
		return 0, 0
	}
	scroll := i64(lt_eff_scroll(ctx, n))
	first = i32(scroll / i64(row_h))
	count := i32((i64(body) + i64(row_h) - 1) / i64(row_h))
	last = min(rows, sat_add(first, count))
	return first, last
}

lt_ensure_visible :: proc(ctx: ^Context, n: ^Node, row: i32) {
	anim_scroll_cancel(ctx, n)
	row_h := lt_row_h_dev(ctx, n)
	body := lt_body_h(ctx, n)
	if row_h <= 0 || body <= 0 || row < 0 {
		return
	}
	top_px := i64(row) * i64(row_h)
	if top_px < i64(n.scroll_y) {
		n.scroll_y = i32(top_px)
	} else if top_px + i64(row_h) > i64(n.scroll_y) + i64(body) {
		n.scroll_y = sat_i32(top_px + i64(row_h) - i64(body))
	}
	n.scroll_y = clamp(n.scroll_y, 0, lt_max_scroll(ctx, n))
}

