// Inline combo box (U11): an editable single-line field
// (the text_field edit buffer) with a chevron toggle and a
// dropdown list of filtered suggestions painted below the
// field. Items come from a List_Row_Fn-shaped callback over
// item_count entries (the list/table borrowed-data contract:
// user/get_item must stay valid until frame_end paints).
// Filtering is a case-insensitive substring match over the
// current text, recomputed per paint/input over a stack
// index buffer, so lists stay screen-sized. Typing opens
// the list; Down opens/moves, Up moves, Enter accepts the
// highlighted suggestion (or closes accepting free text),
// Escape closes. Storage is kind-scoped: open=c_value,
// highlight filtered position=c_active, item count=c_cols,
// accepted item rides pending_tab/pending_tab_set. The
// committed rect never includes the dropdown; hit-testing
// extends into the painted panel (see hit_test).
package ui

import "onaz:gfx/canvas"

COMBO_FILTER_CAP :: 256
COMBO_DEFAULT_MAX_VISIBLE :: 6

Combo_Item_Fn :: proc(user: rawptr, row: int, buf: []u8) -> string

Combo_Box_Opts :: struct {
	a11y_name: string,
	a11y_description: string,
	required:    bool,
	placeholder: string,
	max_visible: i32, // <= 0 means 6
	open:        bool, // seeds a NEW node's list open (ignored after)
	disabled:    bool,
	hidden:      bool,
	name:        string,
	grow:        i32,
	align:       Align,
	style:       Style,
}

Combo_Result :: struct {
	text:     string, // staged buffer view (valid this frame)
	changed:  bool,   // pending text edit this frame
	selected: int,   // exact-match item index of text, -1 none
	accepted: bool,  // Enter/click accepted a suggestion (or free text)
	accepted_index: int, // accepted item index, -1 for free text
	open:     bool,
}

// combo_match is a case-insensitive substring test (ASCII
// fold; non-ASCII bytes compare exactly).
combo_match :: proc(item: string, query: string) -> bool {
	if len(query) == 0 {
		return true
	}
	if len(query) > len(item) {
		return false
	}
	max_start := len(item) - len(query) + 1
	for i in 0..<max_start {
		ok := true
		for j in 0..<len(query) {
			a := item[i + j]
			b := query[j]
			if a >= 'A' && a <= 'Z' {
				a += 32
			}
			if b >= 'A' && b <= 'Z' {
				b += 32
			}
			if a != b {
				ok = false
				break
			}
		}
		if ok {
			return true
		}
	}
	return false
}

// combo_filter_with fills out with matching item indices and
// returns the count (capped at len(out)).
combo_filter_with :: proc(get: Combo_Item_Fn, user: rawptr, count: i32, query: string, out: []i32) -> i32 {
	if get == nil || count <= 0 {
		return 0
	}
	n: i32 = 0
	buf: [256]u8
	for i: i32 = 0; i < count; i += 1 {
		item := get(user, int(i), buf[:])
		if combo_match(item, query) {
			if n < i32(len(out)) {
				out[n] = i
			}
			n += 1
		}
	}
	if out == nil {
		return n // count-only query
	}
	if n > i32(len(out)) {
		return i32(len(out))
	}
	return n
}

combo_filter_committed :: proc(ctx: ^Context, n: ^Node, query: string, out: []i32) -> i32 {
	return combo_filter_with(Combo_Item_Fn(n.c_get_row), n.c_user, n.c_cols, query, out)
}

// combo_exact_index returns the item whose text equals query.
combo_exact_index :: proc(get: Combo_Item_Fn, user: rawptr, count: i32, query: string) -> i32 {
	if get == nil {
		return -1
	}
	buf: [256]u8
	for i: i32 = 0; i < count; i += 1 {
		if get(user, int(i), buf[:]) == query {
			return i
		}
	}
	return -1
}

combo_max_visible :: proc(n: ^Node) -> i32 {
	mv := n.c_min_second
	if mv <= 0 {
		return COMBO_DEFAULT_MAX_VISIBLE
	}
	return mv
}

combo_row_h :: proc(ctx: ^Context, n: ^Node) -> i32 {
	h := scale_px(ctx, CONTROL_H)
	if h <= 0 {
		h = scale_px(ctx, 24)
	}
	return h
}

// combo_dropdown_rect is the painted panel for shown rows
// (device px): below the field, flipping above it when the
// window has no room below (clamped inside the window).
combo_dropdown_rect :: proc(ctx: ^Context, n: ^Node, shown: i32) -> canvas.Rect {
	if shown <= 0 || n.c_rect.w <= 0 {
		return {}
	}
	rh := combo_row_h(ctx, n)
	h := sat_add(sat_i32(i64(shown) * i64(rh)), scale_px(ctx, 2))
	gap := scale_px(ctx, 2)
	below_y := sat_add(sat_add(n.c_rect.y, n.c_rect.h), gap)
	win_h := ctx.dmg_h
	if win_h > 0 && sat_add(below_y, h) > win_h {
		above_y := sat_i32(i64(n.c_rect.y) - i64(h) - i64(gap))
		if above_y >= 0 {
			return {n.c_rect.x, above_y, n.c_rect.w, h}
		}
		return {n.c_rect.x, max(0, sat_i32(i64(win_h) - i64(h))), n.c_rect.w, h}
	}
	return {n.c_rect.x, below_y, n.c_rect.w, h}
}

// combo_damage_panels damages both possible panel sides (used
// on open/close transitions, before the flip side is known
// to the next layout).
combo_damage_panels :: proc(ctx: ^Context, n: ^Node) {
	shown := combo_max_visible(n)
	rh := combo_row_h(ctx, n)
	h := sat_add(sat_i32(i64(shown) * i64(rh)), scale_px(ctx, 2))
	gap := scale_px(ctx, 2)
	below := sat_add(sat_add(n.c_rect.y, n.c_rect.h), gap)
	above := sat_i32(i64(n.c_rect.y) - i64(h) - i64(gap))
	add_damage(ctx, {n.c_rect.x, below, n.c_rect.w, h})
	add_damage(ctx, {n.c_rect.x, above, n.c_rect.w, h})
	add_damage(ctx, n.c_rect)
}

// combo_shown_count caps the filtered count at max_visible.
combo_shown_count :: proc(ctx: ^Context, n: ^Node, filtered: i32) -> i32 {
	return min(filtered, combo_max_visible(n))
}

// combo_window_base is the first painted filtered position
// keeping highlight visible.
combo_window_base :: proc(highlight: i32, shown: i32, filtered: i32) -> i32 {
	if shown <= 0 || highlight < shown {
		return 0
	}
	base := highlight - shown + 1
	if base + shown > filtered {
		base = max(0, filtered - shown)
	}
	return base
}

// combo_chevron_rect is the toggle zone at the field's right.
combo_chevron_rect :: proc(ctx: ^Context, n: ^Node) -> canvas.Rect {
	rect := n.c_rect
	side := min(rect.h, scale_px(ctx, 28))
	if side <= 0 {
		return {}
	}
	x := sat_add(sat_add(rect.x, rect.w), -side)
	return {x, rect.y, side, rect.h}
}

combo_open_set :: proc(ctx: ^Context, n: ^Node, open: bool) {
	if n.c_value == open {
		return
	}
	n.c_value = open
	if !open {
		n.c_active = -1
	}
	combo_damage_panels(ctx, n)
}

// combo_after_text_edit opens the list after typed input and
// highlights the first match (dispatch-side, committed text).
combo_after_text_edit :: proc(ctx: ^Context, n: ^Node) {
	if n.c_disabled || n.c_read_only {
		return
	}
	query := committed_text(ctx, n)
	buf: [COMBO_FILTER_CAP]i32
	count := combo_filter_committed(ctx, n, query, buf[:])
	n.c_value = true
	if count > 0 {
		n.c_active = 0
	} else {
		n.c_active = -1
	}
	add_damage(ctx, n.c_rect)
	// The dropdown rows repaint too (they live below the
	// field rect, outside its own damage).
	add_damage(ctx, combo_dropdown_rect(ctx, n, combo_max_visible(n)))
}

// combo_accept_item replaces the buffer with items[idx],
// closes, and records the accepted index in pending_tab.
combo_accept_item :: proc(ctx: ^Context, n: ^Node, idx: i32) {
	buf: [256]u8
	text := Combo_Item_Fn(n.c_get_row)(n.c_user, int(idx), buf[:])
	n.pending_tab = idx
	n.pending_tab_set = true
	set_pending_click(n, 0, 1)
	combo_open_set(ctx, n, false)
	if committed_text(ctx, n) != text {
		number_replace_buffer(ctx, n, text)
	} else {
		add_damage(ctx, n.c_rect)
	}
}

// combo_accept_free closes accepting the typed text as-is.
combo_accept_free :: proc(ctx: ^Context, n: ^Node) {
	n.pending_tab = -1
	n.pending_tab_set = true
	set_pending_click(n, 0, 1)
	combo_open_set(ctx, n, false)
}

// combo_key handles Enter/Escape/Up/Down for a focused combo
// box. Returns false when the key is not combo business.
combo_key :: proc(ctx: ^Context, n: ^Node, e: Key) -> bool {
	if !e.down || n.c_disabled {
		return false
	}
	#partial switch e.code {
	case .Down:
		ime_cancel_for(ctx, n)
		query := committed_text(ctx, n)
		buf: [COMBO_FILTER_CAP]i32
		count := combo_filter_committed(ctx, n, query, buf[:])
		if !n.c_value {
			n.c_value = true
			exact := combo_exact_index(Combo_Item_Fn(n.c_get_row), n.c_user, n.c_cols, query)
			hl: i32 = 0
			if exact >= 0 {
				for i: i32 = 0; i < count; i += 1 {
					if buf[i] == exact {
						hl = i
						break
					}
				}
			}
			n.c_active = hl if count > 0 else -1
		} else if count > 0 {
			next := n.c_active + 1
			if next >= count {
				next = 0
			}
			n.c_active = next
		}
		add_damage(ctx, n.c_rect)
		add_damage(ctx, combo_dropdown_rect(ctx, n, combo_shown_count(ctx, n, count)))
		return true
	case .Up:
		if !n.c_value {
			return combo_key_down_open(ctx, n)
		}
		ime_cancel_for(ctx, n)
		query := committed_text(ctx, n)
		buf: [COMBO_FILTER_CAP]i32
		count := combo_filter_committed(ctx, n, query, buf[:])
		if count > 0 {
			prev := n.c_active - 1
			if prev < 0 {
				prev = count - 1
			}
			n.c_active = prev
		}
		add_damage(ctx, n.c_rect)
		add_damage(ctx, combo_dropdown_rect(ctx, n, combo_shown_count(ctx, n, count)))
		return true
	case .Enter:
		if !n.c_value {
			return false
		}
		ime_cancel_for(ctx, n)
		query := committed_text(ctx, n)
		buf: [COMBO_FILTER_CAP]i32
		count := combo_filter_committed(ctx, n, query, buf[:])
		hl := n.c_active
		if hl >= 0 && hl < count {
			combo_accept_item(ctx, n, buf[hl])
		} else {
			combo_accept_free(ctx, n)
		}
		return true
	case .Escape:
		if !n.c_value {
			return false
		}
		ime_cancel_for(ctx, n)
		combo_open_set(ctx, n, false)
		return true
	}
	return false
}

combo_key_down_open :: proc(ctx: ^Context, n: ^Node) -> bool {
	// Up on a closed combo opens with the last row highlighted.
	query := committed_text(ctx, n)
	buf: [COMBO_FILTER_CAP]i32
	count := combo_filter_committed(ctx, n, query, buf[:])
	n.c_value = true
	n.c_active = count - 1 if count > 0 else -1
	add_damage(ctx, n.c_rect)
	return true
}

// combo_row_at maps a device point in the dropdown panel to
// a filtered position, or -1 outside.
combo_row_at :: proc(ctx: ^Context, n: ^Node, x: i32, y: i32) -> i32 {
	if !n.c_value {
		return -1
	}
	query := committed_text(ctx, n)
	buf: [COMBO_FILTER_CAP]i32
	count := combo_filter_committed(ctx, n, query, buf[:])
	shown := combo_shown_count(ctx, n, count)
	panel := combo_dropdown_rect(ctx, n, shown)
	if !rect_contains(panel, x, y) {
		return -1
	}
	rh := combo_row_h(ctx, n)
	if rh <= 0 {
		return -1
	}
	rel := i64(y) - i64(panel.y) - i64(max(1, scale_px(ctx, 1)))
	if rel < 0 {
		return -1
	}
	pos := combo_window_base(n.c_active, shown, count) + i32(rel / i64(rh))
	if pos < 0 || pos >= count {
		return -1
	}
	return pos
}

// combo_box stages the editable field. changed mirrors
// text_field (any pending edit); accepted/accepted_index
// report an Enter/click acceptance this frame.
@(require_results)
combo_box :: proc(ctx: ^Context, id: string, value: string, item_count: int, user: rawptr, get_item: Combo_Item_Fn, opts: Combo_Box_Opts = {}) -> (Combo_Result, Error) {
	idx, err := resolve(ctx, id, .Combo_Box)
	if err != nil {
		return {}, err
	}
	n := &ctx.nodes[idx]
	a11y_stage_override(ctx, idx, opts.a11y_name, opts.a11y_description, opts.required)
	verr := set_props(ctx, n, value, opts.name, opts.disabled, !opts.hidden, opts.grow, opts.align)
	if verr != nil {
		return {}, verr
	}
	set_node_style(ctx, n, opts.style)
	ph, perr := pack_string(ctx, opts.placeholder)
	if perr != nil {
		return {}, latch(ctx, perr)
	}
	count := lt_clamp_rows(item_count)
	mv := opts.max_visible if opts.max_visible > 0 else COMBO_DEFAULT_MAX_VISIBLE
	if ph != n.c_ph || count != n.c_cols || mv != n.c_min_second ||
	   user != n.c_user || get_item != Combo_Item_Fn(n.c_get_row) {
		n.prop_changed = true
	}
	n.s_ph = ph
	n.s_cols = count
	n.s_min_second = mv
	n.s_user = user
	n.s_get_row = List_Row_Fn(get_item)
	n.s_password = false
	n.s_read_only = false
	n.s_invalid = false
	committed_buf := committed_text(ctx, n)
	if !n.staged_new && n.pending_text {
		n.ext_set = false
		if berr := pack_buffer(ctx, n, committed_buf); berr != nil {
			return {}, berr
		}
	} else if n.staged_new || value != committed_buf {
		n.ext_set = !n.staged_new
		if berr := pack_buffer(ctx, n, value); berr != nil {
			return {}, berr
		}
	} else {
		n.ext_set = false
		if berr := pack_buffer(ctx, n, committed_buf); berr != nil {
			return {}, berr
		}
	}
	staged := staged_text(ctx, n)
	res := Combo_Result{text = staged, selected = int(combo_exact_index(get_item, user, count, staged)), accepted_index = -1}
	res.changed = n.pending_text && !n.staged_new
	accepted_wins := n.pending_tab_set && !n.staged_new && !opts.disabled && !opts.hidden
	if accepted_wins {
		res.accepted = true
		res.accepted_index = int(n.pending_tab)
	}
	open := n.c_value && !opts.disabled && !opts.hidden
	if n.staged_new && opts.open && !opts.disabled {
		open = true
	}
	if n.pending_text && !accepted_wins && !n.staged_new {
		// Typing (re)opens; highlight was reset at dispatch.
		open = true
	}
	hl := n.c_active
	if open && n.pending_text && !accepted_wins {
		hl = 0
		if combo_filter_with(get_item, user, count, staged, nil) > 0 {
			hl = 0
		} else {
			hl = -1
		}
	}
	n.s_value = open
	n.s_active = hl
	res.open = open
	return res, nil
}

// measure_combo_box sizes like a text field plus the chevron.
measure_combo_box :: proc(ctx: ^Context, n: ^Node) -> Error {
	if err := measure_text_field_node(ctx, n); err != nil {
		return err
	}
	extra := scale_px(ctx, 28)
	n.pref_w = sat_add(n.pref_w, extra)
	n.min_w = sat_add(n.min_w, extra)
	return nil
}
