// Helpers that decode CSI, SS3, kitty keyboard and SGR mouse sequences.
package term

// scan_simple_ints extracts numeric fields from a CSI/SS3 parameter suffix.
@(private)
scan_simple_ints :: proc(seq: []u8, out: []int) -> int {
	pos := 0
	if len(seq) > 0 {
		switch seq[0] {
		case '<', '?', '>', '=':
			pos = 1
		}
	}
	count := 0
	for pos <= len(seq) && count < len(out) {
		value, ok := parse_uint_token(seq, &pos)
		if ok {
			out[count] = value
			count += 1
		} else {
			out[count] = 0
			count += 1
		}
		for pos < len(seq) && seq[pos] != ';' {
			pos += 1
		}
		if pos >= len(seq) || seq[pos] != ';' {
			break
		}
		pos += 1
		if pos >= len(seq) {
			break
		}
	}
	return count
}

// kitty_params splits the CSI u fields for codepoint, modifiers and event type.
@(private)
kitty_params :: proc(seq: []u8) -> (code: int, mods_param: int, event_type: int, ok: bool) {
	pos := 0
	code, ok = parse_uint_token(seq, &pos)
	if !ok {
		return 0, 1, 1, false
	}
	mods_param = 1
	event_type = 1
	for pos < len(seq) {
		b := seq[pos]
		if b == ':' {
			for pos < len(seq) && seq[pos] != ';' {
				pos += 1
			}
			if pos < len(seq) && seq[pos] == ';' {
				pos += 1
			}
			break
		}
		if b == ';' {
			pos += 1
			break
		}
		pos += 1
	}
	if pos < len(seq) {
		m, mok := parse_uint_token(seq, &pos)
		if mok {
			mods_param = m
		}
		if pos < len(seq) && seq[pos] == ':' {
			pos += 1
			e, eok := parse_uint_token(seq, &pos)
			if eok {
				event_type = e
			}
		}
	}
	return code, mods_param, event_type, true
}

// key_from_kitty_code maps a kitty unicode/functional key code to Key_Event.
@(private)
key_from_kitty_code :: proc(code: int, mods_param, event_type: int) -> (ev: Key_Event, ok: bool) {
	mods := modifiers_from_param(mods_param)
	ev.mods = mods
	ev.repeat = event_type == 2
	ev.release = event_type == 3
	switch code {
	case 27:
		ev.code = .Escape
		return ev, true
	case 13:
		ev.code = .Enter
		return ev, true
	case 9:
		ev.code = .Tab
		return ev, true
	case 8, 127:
		ev.code = .Backspace
		return ev, true
	case 57344:
		ev.code = .Escape
		return ev, true
	case 57345:
		ev.code = .Enter
		return ev, true
	case 57346:
		ev.code = .Tab
		return ev, true
	case 57347:
		ev.code = .Backspace
		return ev, true
	case 57348:
		ev.code = .Insert
		return ev, true
	case 57349:
		ev.code = .Delete
		return ev, true
	case 57350:
		ev.code = .Left
		return ev, true
	case 57351:
		ev.code = .Right
		return ev, true
	case 57352:
		ev.code = .Up
		return ev, true
	case 57353:
		ev.code = .Down
		return ev, true
	case 57354:
		ev.code = .Page_Up
		return ev, true
	case 57355:
		ev.code = .Page_Down
		return ev, true
	case 57356:
		ev.code = .Home
		return ev, true
	case 57357:
		ev.code = .End
		return ev, true
	case 57364 ..= 57375:
		ev.code = Key_Code(int(Key_Code.F1) + (code - 57364))
		return ev, true
	}
	if code >= 32 && code <= 0x10FFFF {
		ev.code = .Char
		ev.r = rune(code)
		return ev, true
	}
	if code >= 1 && code <= 26 {
		ev.code = .Char
		ev.r = rune('a' + code - 1)
		ev.mods |= {.Ctrl}
		return ev, true
	}
	return ev, false
}

// tile_key_for_tilde maps CSI number~ keys to Key_Code.
@(private)
key_code_for_tilde :: proc(num: int) -> (Key_Code, bool) {
	switch num {
	case 1, 7:
		return .Home, true
	case 2:
		return .Insert, true
	case 3:
		return .Delete, true
	case 4, 8:
		return .End, true
	case 5:
		return .Page_Up, true
	case 6:
		return .Page_Down, true
	case 11:
		return .F1, true
	case 12:
		return .F2, true
	case 13:
		return .F3, true
	case 14:
		return .F4, true
	case 15:
		return .F5, true
	case 17:
		return .F6, true
	case 18:
		return .F7, true
	case 19:
		return .F8, true
	case 20:
		return .F9, true
	case 21:
		return .F10, true
	case 23:
		return .F11, true
	case 24:
		return .F12, true
	}
	return .None, false
}

// decode_csi_mouse parses SGR mouse parameters.
@(private)
decode_csi_mouse :: proc(seq: []u8, final: u8) -> (ev: Mouse_Event, ok: bool) {
	vals: [4]int
	n := scan_simple_ints(seq, vals[:])
	if n < 3 {
		return ev, false
	}
	code := vals[0]
	x := max(vals[1] - 1, 0)
	y := max(vals[2] - 1, 0)
	base := code & 3
	ev.x = x
	ev.y = y
	ev.button = u8(base)
	if code & 4 != 0 {
		ev.mods |= {.Shift}
	}
	if code & 8 != 0 {
		ev.mods |= {.Alt}
	}
	if code & 16 != 0 {
		ev.mods |= {.Ctrl}
	}
	if code & 64 != 0 {
		if base == 0 {
			ev.kind = .Scroll_Up
		} else if base == 1 {
			ev.kind = .Scroll_Down
		} else {
			ev.kind = .Move
		}
		return ev, true
	}
	if final == 'm' {
		ev.kind = .Release
		return ev, true
	}
	if code & 32 != 0 {
		if base == 3 {
			ev.kind = .Move
		} else {
			ev.kind = .Drag
		}
		return ev, true
	}
	ev.kind = .Press
	return ev, true
}

// CSI_Result is the outcome of finishing one CSI sequence.
@(private)
CSI_Result :: struct {
	event:   Event,
	has:     bool,
	paste:   bool,
}

// decode_csi handles one completed CSI sequence.
@(private)
decode_csi :: proc(seq: []u8, final: u8) -> (res: CSI_Result) {
	vals: [4]int
	n := scan_simple_ints(seq, vals[:])
	mods: Modifiers
	if n >= 2 {
		mods = modifiers_from_param(vals[1])
	}
	switch final {
	case 'A':
		res.event = Event(Key_Event{code = .Up, mods = mods})
		res.has = true
	case 'B':
		res.event = Event(Key_Event{code = .Down, mods = mods})
		res.has = true
	case 'C':
		res.event = Event(Key_Event{code = .Right, mods = mods})
		res.has = true
	case 'D':
		res.event = Event(Key_Event{code = .Left, mods = mods})
		res.has = true
	case 'H':
		res.event = Event(Key_Event{code = .Home, mods = mods})
		res.has = true
	case 'F':
		res.event = Event(Key_Event{code = .End, mods = mods})
		res.has = true
	case 'Z':
		res.event = Event(Key_Event{code = .Tab, mods = mods | {.Shift}})
		res.has = true
	case 'P':
		res.event = Event(Key_Event{code = .F1, mods = mods})
		res.has = true
	case 'Q':
		res.event = Event(Key_Event{code = .F2, mods = mods})
		res.has = true
	case 'R':
		if len(seq) == 0 {
			res.event = Event(Key_Event{code = .F3, mods = mods})
			res.has = true
		}
	case 'S':
		res.event = Event(Key_Event{code = .F4, mods = mods})
		res.has = true
	case '~':
		if n <= 0 {
			return res
		}
		num := vals[0]
		if num == 200 {
			res.paste = true
			return res
		}
		if num == 201 {
			return res
		}
		if num == 27 && n >= 3 {
			code := vals[2]
			m := mods
			if n >= 2 && vals[1] > 1 {
				m = modifiers_from_param(vals[1])
			}
			if code >= 0 && code <= 0x10FFFF {
				res.event = Event(Key_Event{code = .Char, r = rune(code), mods = m})
				res.has = true
			}
			return res
		}
		if code, ok := key_code_for_tilde(num); ok {
			res.event = Event(Key_Event{code = code, mods = mods})
			res.has = true
		}
	case 'u':
		code, mp, et, ok := kitty_params(seq)
		if ok {
			if kev, k := key_from_kitty_code(code, mp, et); k {
				res.event = Event(kev)
				res.has = true
			}
		}
	case 'M', 'm':
		if len(seq) > 0 && seq[0] == '<' {
			if mev, ok := decode_csi_mouse(seq, final); ok {
				res.event = Event(mev)
				res.has = true
			}
		}
	case 'I', 'O':
		// Focus in/out reports are consumed and ignored.
	}
	return res
}

// decode_ss3 handles one completed SS3 sequence.
@(private)
decode_ss3 :: proc(seq: []u8, final: u8) -> (ev: Event, ok: bool) {
	vals: [4]int
	n := scan_simple_ints(seq, vals[:])
	mods: Modifiers
	if n >= 2 {
		mods = modifiers_from_param(vals[1])
	}
	kcode: Key_Code
	switch final {
	case 'A':
		kcode = .Up
	case 'B':
		kcode = .Down
	case 'C':
		kcode = .Right
	case 'D':
		kcode = .Left
	case 'H':
		kcode = .Home
	case 'F':
		kcode = .End
	case 'P':
		kcode = .F1
	case 'Q':
		kcode = .F2
	case 'R':
		kcode = .F3
	case 'S':
		kcode = .F4
	case:
		return ev, false
	}
	return Event(Key_Event{code = kcode, mods = mods}), true
}

// find_terminator finds the bracketed-paste end marker in data.
@(private)
find_paste_end :: proc(data: []u8) -> int {
	end := PASTE_END_SEQ
	if len(data) < len(end) {
		return -1
	}
	for i in 0 ..= len(data) - len(end) {
		match := true
		for j in 0 ..< len(end) {
			if data[i + j] != end[j] {
				match = false
				break
			}
		}
		if match {
			return i
		}
	}
	return -1
}

// paste_suffix_match returns the longest suffix matching the end marker prefix.
@(private)
paste_suffix_match :: proc(data: []u8) -> int {
	end := PASTE_END_SEQ
	max_k := min(len(data), len(end) - 1)
	for k := max_k; k > 0; k -= 1 {
		match := true
		for j in 0 ..< k {
			if data[len(data) - k + j] != end[j] {
				match = false
				break
			}
		}
		if match {
			return k
		}
	}
	return 0
}

// parser_buffer_paste stores cross-chunk paste bytes and suffix match state.
@(private)
parser_buffer_paste :: proc(p: ^Parser, data: []u8) {
	room := PASTE_BUFFER_CAP - p.paste_len
	if room > 0 {
		take := min(room, len(data))
		copy(p.paste_buf[p.paste_len:p.paste_len + take], data[:take])
		p.paste_len += take
	}
	p.paste_term_match = paste_suffix_match(data)
	p.paste_term_bytes = min(p.paste_term_match, p.paste_len)
}

