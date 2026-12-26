// Text-field editing on the committed segment: insert/delete,
// caret clamping and keys (words: text_words.odin, mouse: text_drag.odin).
package ui

// clamp_caret forces caret/anchor inside text on
// cluster boundaries (called at commit against the
// staged text after an external set).
clamp_caret :: proc(ctx: ^Context, n: ^Node, text: string) {
	if !is_text_edit_kind(n.kind) && n.kind != .Text_Area {
		return
	}
	n.caret = snap_boundary(ctx, text, n.caret)
	n.anchor = snap_boundary(ctx, text, n.anchor)
}

// ---- Text editing on the committed segment ----

edit_insert :: proc(ctx: ^Context, n: ^Node, input: string) -> bool {
	if n.c_read_only {
		return false
	}
	if len(input) == 0 || !valid_utf8(input) {
		return false
	}
	buf := committed_text(ctx, n)
	lo := clamp(min(n.caret, n.anchor), 0, i32(n.edit_len))
	hi := clamp(max(n.caret, n.anchor), lo, i32(n.edit_len))
	// A fixed builder takes only the whole characters that fit.
	bytes := whole_prefix(input, text_room(n) - (len(buf) - int(hi - lo)))
	if len(bytes) == 0 {
		return false
	}
	undo_snapshot(ctx, n, undo_insert_kind(ctx, bytes, 0))
	new_len := len(buf) - int(hi - lo) + len(bytes)
	half := committed_half(ctx)
	if new_len <= int(n.edit_cap) {
		seg := half[n.edit_start:n.edit_start + n.edit_cap]
		copy(seg[lo + i32(len(bytes)):new_len], seg[hi:len(buf)])
		copy(seg[lo:], transmute([]u8)bytes)
	} else {
		new_start := ctx.commit_high
		if new_start + new_len > len(half) {
			return false
		}
		dst := half[new_start:new_start + new_len]
		copy(dst, transmute([]u8)buf[:lo])
		copy(dst[lo:], transmute([]u8)bytes)
		copy(dst[lo + i32(len(bytes)):], transmute([]u8)buf[hi:])
		n.edit_start = i32(new_start)
		n.edit_cap = i32(new_len)
		ctx.commit_high = new_start + new_len
	}
	n.edit_len = i32(new_len)
	n.caret = lo + i32(len(bytes))
	n.anchor = n.caret
	n.pending_text = true
	return true
}

edit_delete_range :: proc(ctx: ^Context, n: ^Node, lo_in: i32, hi_in: i32) -> bool {
	if n.c_read_only {
		return false
	}
	lo := clamp(lo_in, 0, i32(n.edit_len))
	hi := clamp(hi_in, lo, i32(n.edit_len))
	if lo == hi {
		return false
	}
	undo_snapshot(ctx, n, .Delete_Back if hi <= n.caret else .Delete_Fwd)
	half := committed_half(ctx)
	seg := half[n.edit_start:n.edit_start + n.edit_cap]
	copy(seg[lo:], seg[hi:n.edit_len])
	n.edit_len -= hi - lo
	n.caret = lo
	n.anchor = lo
	n.pending_text = true
	return true
}

// text_key applies one key to a focused text field. Plain
// Backspace/Delete remove one cluster; with Ctrl they remove a
// word (see word_start_left / word_end_right); an active
// selection is always deleted instead. Ctrl+A selects all.
// Shift extends the selection; a non-shift move collapses it.
text_key :: proc(ctx: ^Context, n: ^Node, e: Key) -> bool {
	lo := min(n.caret, n.anchor)
	hi := max(n.caret, n.anchor)
	has_sel := lo != hi
	text := committed_text(ctx, n)
	code := e.code
	// In right-to-left text the arrows follow the eye, not the bytes.
	if (code == .Left || code == .Right) && !n.c_password && text_is_rtl(text) {
		code = .Right if code == .Left else .Left
	}
	if !e.down {
		switch e.code {
		case .Left, .Right, .Up, .Down, .Home, .End:
			return true
		case .A:
			return e.ctrl
		case .Z, .Y:
			return e.ctrl
		case .C, .X, .V:
			return e.ctrl
		case .Tab, .Escape, .Enter, .Space, .Backspace, .Delete, .None, .Unknown, .Insert, .Page_Up, .Page_Down, .Shift, .Ctrl, .Alt, .Meta, .Caps_Lock, .Num_Lock, .Print_Screen, .Scroll_Lock, .Pause, .Menu, .F1, .F2, .F3, .F4, .F5, .F6, .F7, .F8, .F9, .F10, .F11, .F12, .B, .D, .E, .F, .G, .H, .I, .J, .K, .L, .M, .N, .O, .P, .Q, .R, .S, .T, .U, .W, .Digit_0, .Digit_1, .Digit_2, .Digit_3, .Digit_4, .Digit_5, .Digit_6, .Digit_7, .Digit_8, .Digit_9, .Comma, .Period, .Slash, .Backslash, .Semicolon, .Apostrophe, .Bracket_Left, .Bracket_Right, .Minus, .Equal, .Grave:
			return false
		}
	}
	if e.code == .Z || e.code == .Y {
		if undo_key(ctx, n, e) {
			return true
		}
		return false
	}
	switch code {
	case .A:
		if !e.ctrl || e.alt {
			return false
		}
		n.anchor = 0
		n.caret = i32(len(text))
	case .C:
		if !e.ctrl || e.alt {
			return false
		}
		return clipboard_copy(ctx, n)
	case .X:
		if !e.ctrl || e.alt {
			return false
		}
		return clipboard_cut(ctx, n)
	case .V:
		if !e.ctrl || e.alt {
			return false
		}
		return clipboard_paste(ctx, n)
	case .Backspace:
		if has_sel {
			return edit_delete_range(ctx, n, lo, hi)
		}
		if e.ctrl {
			return edit_delete_range(ctx, n, word_left(ctx, n, text, n.caret), n.caret)
		}
		return edit_delete_range(ctx, n, prev_boundary(ctx, text, n.caret), n.caret)
	case .Delete:
		if has_sel {
			return edit_delete_range(ctx, n, lo, hi)
		}
		if e.ctrl {
			return edit_delete_range(ctx, n, n.caret, word_right_end(ctx, n, text, n.caret))
		}
		return edit_delete_range(ctx, n, n.caret, next_boundary(ctx, text, n.caret))
	case .Left:
		if e.shift {
			n.caret = word_left(ctx, n, text, n.caret) if e.ctrl else prev_boundary(ctx, text, n.caret)
		} else if e.ctrl {
			n.caret = word_left(ctx, n, text, n.caret)
			n.anchor = n.caret
		} else if has_sel {
			n.caret = lo
			n.anchor = lo
		} else {
			n.caret = prev_boundary(ctx, text, n.caret)
			n.anchor = n.caret
		}
	case .Right:
		if e.shift {
			n.caret = word_right(ctx, n, text, n.caret) if e.ctrl else next_boundary(ctx, text, n.caret)
		} else if e.ctrl {
			n.caret = word_right(ctx, n, text, n.caret)
			n.anchor = n.caret
		} else if has_sel {
			n.caret = hi
			n.anchor = hi
		} else {
			n.caret = next_boundary(ctx, text, n.caret)
			n.anchor = n.caret
		}
	case .Home, .Up:
		n.caret = 0
		if !e.shift {
			n.anchor = 0
		}
	case .End, .Down:
		n.caret = i32(len(text))
		if !e.shift {
			n.anchor = i32(len(text))
		}
	case .Tab, .Escape, .Enter, .Space, .None, .Unknown, .Insert, .Page_Up, .Page_Down, .Shift, .Ctrl, .Alt, .Meta, .Caps_Lock, .Num_Lock, .Print_Screen, .Scroll_Lock, .Pause, .Menu, .F1, .F2, .F3, .F4, .F5, .F6, .F7, .F8, .F9, .F10, .F11, .F12, .B, .D, .E, .F, .G, .H, .I, .J, .K, .L, .M, .N, .O, .P, .Q, .R, .S, .T, .U, .W, .Y, .Z, .Digit_0, .Digit_1, .Digit_2, .Digit_3, .Digit_4, .Digit_5, .Digit_6, .Digit_7, .Digit_8, .Digit_9, .Comma, .Period, .Slash, .Backslash, .Semicolon, .Apostrophe, .Bracket_Left, .Bracket_Right, .Minus, .Equal, .Grave:
		return false
	}
	return true
}
