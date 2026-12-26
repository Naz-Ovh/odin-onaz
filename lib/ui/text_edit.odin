// Text-field editing on the committed segment: insert/delete,
// caret clamping, pointer-to-caret mapping and word motion.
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


caret_from_x :: proc(ctx: ^Context, n: ^Node, x: i32) -> i32 {
	text := committed_text(ctx, n)
	style := text_style(ctx, false)
	pad := cpad_px(ctx, n) + icon_slot_w(ctx, n.c_icon_ref, 16)
	target := x - (n.c_rect.x + pad)
	// Bounded search: collect byte boundaries once (cheap rune or
	// host cluster steps), then binary-search with O(log n) measure
	// calls instead of measuring every prefix.
	bounds: [dynamic]i32 = make([dynamic]i32, context.temp_allocator) // temp-owned
	append(&bounds, 0)
	for off: i32 = 0; off < i32(len(text)); {
		off = next_boundary(ctx, text, off)
		append(&bounds, off)
	}
	measure_w :: proc(ctx: ^Context, n: ^Node, text: string, off: i32, style: Text_Style) -> i32 {
		src := text[:off]
		if n.c_password {
			mask_buf: [1024]u8
			src = mask_into(mask_buf[:], src)
		}
		w, err := measure_w_cached(ctx, src, style)
		if err != nil {
			return -1
		}
		return w
	}
	lo, hi := 0, len(bounds) - 1
	for lo < hi {
		mid := (lo + hi + 1) / 2
		w := measure_w(ctx, n, text, bounds[mid], style)
		if w < 0 {
			return n.caret
		}
		if w <= target {
			lo = mid
		} else {
			hi = mid - 1
		}
	}
	best := bounds[lo]
	best_w := measure_w(ctx, n, text, best, style)
	if best_w < 0 {
		return n.caret
	}
	if lo + 1 < len(bounds) {
		nw := measure_w(ctx, n, text, bounds[lo + 1], style)
		if nw >= 0 {
			d0 := best_w - target
			if d0 < 0 { d0 = -d0 }
			d1 := nw - target
			if d1 < 0 { d1 = -d1 }
			if d1 < d0 {
				best = bounds[lo + 1]
			}
		}
	}
	return best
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

// ---- Word boundaries (browser-style Ctrl+arrows / word deletion) ----

Char_Class :: enum {
	Space,
	Word,
	Punct,
}

// decode_rune_at decodes one UTF-8 rune at off; invalid bytes
// decode as their own byte value with size 1.
decode_rune_at :: proc(s: string, off: i32) -> (cp: rune, size: i32) {
	if off < 0 || off >= i32(len(s)) {
		return 0, 0
	}
	b := s[off]
	if b < 0x80 {
		return rune(b), 1
	}
	sz, ok := rune_len_at(s, off)
	if !ok {
		return rune(b), 1
	}
	cp = rune(b & u8(0xff >> uint(sz + 1)))
	for i: i32 = 1; i < sz; i += 1 {
		cp = (cp << 6) | rune(s[off + i] & 0x3f)
	}
	return cp, sz
}

// classify_rune buckets a code point for word motion: ASCII
// alphanumerics and underscore are word characters, as are all
// non-ASCII letters (any code point >= 0x80 outside the space
// ranges below); everything else printable is punctuation.
classify_rune :: proc(cp: rune) -> Char_Class {
	switch cp {
	case ' ', '\t', '\n', '\r', 0x0b, 0x0c, 0xa0, 0x1680, 0x202f, 0x205f, 0x3000, 0xfeff:
		return .Space
	case:
	}
	if cp >= 0x2000 && cp <= 0x200a {
		return .Space
	}
	if cp == '_' || (cp >= '0' && cp <= '9') || (cp >= 'a' && cp <= 'z') ||
	   (cp >= 'A' && cp <= 'Z') || cp >= 0x80 {
		return .Word
	}
	return .Punct
}

// class_at returns the class of the rune/cluster starting at off
// (Space past the end, so callers never spin on a boundary).
class_at :: proc(text: string, off: i32) -> Char_Class {
	if off < 0 || off >= i32(len(text)) {
		return .Space
	}
	cp, _ := decode_rune_at(text, off)
	return classify_rune(cp)
}

// class_before returns the class of the rune/cluster ending at off.
class_before :: proc(ctx: ^Context, text: string, off: i32) -> Char_Class {
	off_c := clamp(off, 0, i32(len(text)))
	if off_c <= 0 {
		return .Space
	}
	return class_at(text, prev_boundary(ctx, text, off_c))
}

// word_start_left is the Ctrl+Backspace / Ctrl+Left target: skip
// whitespace left of the caret, then the word or punctuation run
// left of it (the skipped whitespace is inside the deleted /
// jumped-over range, matching browser behaviour).
word_start_left :: proc(ctx: ^Context, text: string, off_in: i32) -> i32 {
	pos := clamp(off_in, 0, i32(len(text)))
	for pos > 0 && class_before(ctx, text, pos) == .Space {
		prev := prev_boundary(ctx, text, pos)
		if prev >= pos {
			break
		}
		pos = prev
	}
	if pos <= 0 {
		return 0
	}
	cls := class_before(ctx, text, pos)
	for pos > 0 && class_before(ctx, text, pos) == cls {
		prev := prev_boundary(ctx, text, pos)
		if prev >= pos {
			break
		}
		pos = prev
	}
	return pos
}

// word_end_right is the Ctrl+Delete target: skip whitespace right
// of the caret, then the following word or punctuation run.
word_end_right :: proc(ctx: ^Context, text: string, off_in: i32) -> i32 {
	pos := clamp(off_in, 0, i32(len(text)))
	for pos < i32(len(text)) && class_at(text, pos) == .Space {
		next := next_boundary(ctx, text, pos)
		if next <= pos {
			break
		}
		pos = next
	}
	if pos >= i32(len(text)) {
		return pos
	}
	cls := class_at(text, pos)
	for pos < i32(len(text)) && class_at(text, pos) == cls {
		next := next_boundary(ctx, text, pos)
		if next <= pos {
			break
		}
		pos = next
	}
	return pos
}

// prev_word_offset is the Ctrl+Left landing spot (start of the
// previous word / punctuation run).
prev_word_offset :: proc(ctx: ^Context, text: string, off_in: i32) -> i32 {
	return word_start_left(ctx, text, off_in)
}

// next_word_offset is the Ctrl+Right landing spot: start of the
// next word / punctuation run (the current run plus any following
// whitespace is skipped over).
next_word_offset :: proc(ctx: ^Context, text: string, off_in: i32) -> i32 {
	pos := clamp(off_in, 0, i32(len(text)))
	if pos >= i32(len(text)) {
		return pos
	}
	if class_at(text, pos) == .Space {
		for pos < i32(len(text)) && class_at(text, pos) == .Space {
			next := next_boundary(ctx, text, pos)
			if next <= pos {
				break
			}
			pos = next
		}
		return pos
	}
	cls := class_at(text, pos)
	for pos < i32(len(text)) && class_at(text, pos) == cls {
		next := next_boundary(ctx, text, pos)
		if next <= pos {
			break
		}
		pos = next
	}
	for pos < i32(len(text)) && class_at(text, pos) == .Space {
		next := next_boundary(ctx, text, pos)
		if next <= pos {
			break
		}
		pos = next
	}
	return pos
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
	switch e.code {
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
			return edit_delete_range(ctx, n, word_start_left(ctx, text, n.caret), n.caret)
		}
		return edit_delete_range(ctx, n, prev_boundary(ctx, text, n.caret), n.caret)
	case .Delete:
		if has_sel {
			return edit_delete_range(ctx, n, lo, hi)
		}
		if e.ctrl {
			return edit_delete_range(ctx, n, n.caret, word_end_right(ctx, text, n.caret))
		}
		return edit_delete_range(ctx, n, n.caret, next_boundary(ctx, text, n.caret))
	case .Left:
		if e.shift {
			n.caret = prev_word_offset(ctx, text, n.caret) if e.ctrl else prev_boundary(ctx, text, n.caret)
		} else if e.ctrl {
			n.caret = prev_word_offset(ctx, text, n.caret)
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
			n.caret = next_word_offset(ctx, text, n.caret) if e.ctrl else next_boundary(ctx, text, n.caret)
		} else if e.ctrl {
			n.caret = next_word_offset(ctx, text, n.caret)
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
