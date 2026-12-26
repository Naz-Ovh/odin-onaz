// Opacity groups: pop_opacity rewrites the colours and hashes of the
// records added since push_opacity, so recording needs no extra branch.
package display_list

// push_opacity starts a group whose commands are drawn at opacity (255 =
// unchanged). Groups nest and multiply. Clear, Image and Custom commands
// inside a group keep their own opacity.
@(require_results)
push_opacity :: proc(l: ^List, opacity: u8) -> bool {
	if l == nil || !l.active {
		return false
	}
	if l.stack_depth >= MAX_DEPTH {
		l.frame_error = true
		return false
	}
	if !ensure_stack(l) {
		return false
	}
	l.stack[l.stack_depth] = Stack_Entry{
		kind    = .Opacity,
		index   = i32(frame_count(&l.current)),
		opacity = opacity,
	}
	l.stack_depth += 1
	return true
}

// pop_opacity ends the group of the matching push_opacity and fades it.
@(require_results)
pop_opacity :: proc(l: ^List) -> bool {
	if l == nil || !l.active {
		return false
	}
	if l.stack_depth <= 0 || l.stack[l.stack_depth - 1].kind != .Opacity {
		l.frame_error = true
		return false
	}
	l.stack_depth -= 1
	group := l.stack[l.stack_depth]
	// A failed record can leave the frame arrays uneven; such a frame is
	// never painted, so it is left as it is.
	if group.opacity != 255 && !l.record_failed {
		fade_records(&l.current, int(group.index), u32(group.opacity))
	}
	return true
}

// color_offset is the byte position of a record's colour, or 0 when the
// command keeps its own opacity. It mirrors the writers in record_*.odin.
@(private)
color_offset :: proc(kind: Kind) -> int {
	switch kind {
	case .Fill_Rect:
		return 33
	case .Fill_RRect:
		return 37
	case .Shadow:
		return 49
	case .Fill_RRect_Corners:
		return 49
	case .Stroke_RRect:
		return 41
	case .Stroke_RRect_Corners:
		return 53
	case .Fill_Circle:
		return 29
	case .Stroke_Circle:
		return 33
	case .Stroke_Line:
		return 37
	case .Stroke_Polyline:
		return 21
	case .Fill_Triangle:
		return 41
	case .Icon:
		return 30
	case .Line_Icon:
		return 53
	case .Text:
		return 41
	case .Clear, .Image, .Custom:
		return 0
	}
	return 0
}

// scale_color multiplies the four premultiplied channels by opacity/255,
// rounded like canvas; each 16-bit lane holds at most 65407, so no carry.
@(private)
scale_color :: #force_inline proc(color, opacity: u32) -> u32 {
	rb := (color & 0x00ff00ff) * opacity + 0x00800080
	ag := ((color >> 8) & 0x00ff00ff) * opacity + 0x00800080
	rb = ((rb + ((rb >> 8) & 0x00ff00ff)) >> 8) & 0x00ff00ff
	ag = (ag + ((ag >> 8) & 0x00ff00ff)) & 0xff00ff00
	return rb | ag
}

// fade_records scales the colour of every record from first on and renews
// its hash, as if it had been recorded with that colour.
@(private)
fade_records :: proc(f: ^Frame, first: int, opacity: u32) {
	for i in max(first, 0) ..< min(len(f.offsets), len(f.hashes)) {
		rec := frame_record(f, i)
		if len(rec) == 0 {
			continue
		}
		at := color_offset(kind_of(rec))
		if at == 0 || at + 4 > len(rec) {
			continue
		}
		r := rec_reader(rec[at:at + 4])
		w := rec_writer_slice(rec[at:at + 4])
		w_u32(&w, scale_color(r_u32(&r), opacity))
		if opacity == 0 {
			// An empty clip skips the command; colour glyphs ignore the colour.
			clip := rec_writer_slice(rec[1:17])
			w_rect(&clip, {})
		}
		f.hashes[i] = hash_record_prefix(rec[:prefix_len_of(rec)], record_data_slice(f, rec))
	}
}
