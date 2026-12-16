// Sans-I/O terminal input parser: keys, kitty keyboard, SGR mouse and paste.
package term

import "core:unicode/utf8"

// Key_Code identifies non-character keys.
Key_Code :: enum u16 {
	None,
	Char,
	Enter,
	Tab,
	Backspace,
	Escape,
	Up,
	Down,
	Left,
	Right,
	Home,
	End,
	Page_Up,
	Page_Down,
	Insert,
	Delete,
	F1,
	F2,
	F3,
	F4,
	F5,
	F6,
	F7,
	F8,
	F9,
	F10,
	F11,
	F12,
}

// Modifier is one keyboard modifier bit.
Modifier :: enum u8 {
	Shift,
	Alt,
	Ctrl,
	Super,
}

// Modifiers is the set of active keyboard modifiers.
Modifiers :: bit_set[Modifier; u8]

// Key_Event is a decoded key press, repeat or release.
Key_Event :: struct {
	code:    Key_Code,
	r:       rune,
	mods:    Modifiers,
	release: bool,
	repeat:  bool,
}

// Mouse_Kind identifies mouse action kinds.
Mouse_Kind :: enum u8 {
	Press,
	Release,
	Drag,
	Move,
	Scroll_Up,
	Scroll_Down,
}

// Mouse_Event is a decoded SGR mouse event with zero-based screen coordinates.
Mouse_Event :: struct {
	x:      int,
	y:      int,
	button: u8,
	mods:   Modifiers,
	kind:   Mouse_Kind,
}

// Paste_Event borrows pasted bytes from the caller feed buffer or parser buffer.
Paste_Event :: struct {
	data: []u8,
}

// Resize_Event reports a terminal size change from the driver.
Resize_Event :: struct {
	width:  int,
	height: int,
}

// Event is one decoded terminal event.
Event :: union {
	Key_Event,
	Mouse_Event,
	Paste_Event,
	Resize_Event,
}

// Parser_State is the incremental byte parser state.
@(private)
Parser_State :: enum u8 {
	Ground,
	Escape,
	CSI,
	SS3,
	UTF8,
	OSC,
	OSC_Esc,
	Skip_One,
	Paste,
}

// PARSER_SEQ_CAP bounds CSI/SS3 parameter bytes kept while parsing.
PARSER_SEQ_CAP :: 64

// PASTE_BUFFER_CAP bounds paste data buffered across separate feed calls.
PASTE_BUFFER_CAP :: 4096

// Parser holds zero-allocation incremental input parsing state.
Parser :: struct {
	state:            Parser_State,
	seq:              [PARSER_SEQ_CAP]u8,
	seq_len:          int,
	seq_overflow:     bool,
	utf8_buf:         [4]u8,
	utf8_len:         int,
	utf8_need:        int,
	utf8_alt:         bool,
	paste_buf:        [PASTE_BUFFER_CAP]u8,
	paste_len:        int,
	paste_term_match: int,
	paste_term_bytes: int,
}

@(private)
PASTE_END_SEQ :: "\x1b[201~"

// parser_init resets a parser to its ground state.
parser_init :: proc(p: ^Parser) {
	if p == nil {
		return
	}
	p.state = .Ground
	p.seq_len = 0
	p.seq_overflow = false
	p.utf8_len = 0
	p.utf8_need = 0
	p.utf8_alt = false
	p.paste_len = 0
	p.paste_term_match = 0
	p.paste_term_bytes = 0
}

// utf8_lead_need returns the UTF-8 byte count for a lead byte, or 0 if invalid.
@(private)
utf8_lead_need :: proc(b: u8) -> int {
	if b >= 0xC2 && b <= 0xDF {
		return 2
	}
	if b >= 0xE0 && b <= 0xEF {
		return 3
	}
	if b >= 0xF0 && b <= 0xF4 {
		return 4
	}
	return 0
}

// modifiers_from_param decodes xterm/kitty 1-based modifier parameters.
@(private)
modifiers_from_param :: proc(param: int) -> Modifiers {
	mods: Modifiers
	if param <= 1 {
		return mods
	}
	mask := param - 1
	if mask & 1 != 0 {
		mods |= {.Shift}
	}
	if mask & 2 != 0 {
		mods |= {.Alt}
	}
	if mask & 4 != 0 {
		mods |= {.Ctrl}
	}
	if mask & 8 != 0 {
		mods |= {.Super}
	}
	return mods
}

// event_from_control maps C0 control bytes to key events.
@(private)
event_from_control :: proc(b: u8, mods: Modifiers) -> (ev: Key_Event, ok: bool) {
	switch b {
	case 0x00:
		ev = Key_Event{code = .Char, r = ' ', mods = mods | {.Ctrl}}
		return ev, true
	case '\r', '\n':
		ev = Key_Event{code = .Enter, mods = mods}
		return ev, true
	case '\t':
		ev = Key_Event{code = .Tab, mods = mods}
		return ev, true
	case 0x08, 0x7F:
		ev = Key_Event{code = .Backspace, mods = mods}
		return ev, true
	}
	if b >= 1 && b <= 26 {
		ev = Key_Event{code = .Char, r = rune('a' + b - 1), mods = mods | {.Ctrl}}
		return ev, true
	}
	switch b {
	case 0x1C:
		ev = Key_Event{code = .Char, r = '\\', mods = mods | {.Ctrl}}
		return ev, true
	case 0x1D:
		ev = Key_Event{code = .Char, r = ']', mods = mods | {.Ctrl}}
		return ev, true
	case 0x1E:
		ev = Key_Event{code = .Char, r = '^', mods = mods | {.Ctrl}}
		return ev, true
	case 0x1F:
		ev = Key_Event{code = .Char, r = '_', mods = mods | {.Ctrl}}
		return ev, true
	}
	return ev, false
}

// parse_uint_token parses one decimal number, stopping at a separator or end.
@(private)
parse_uint_token :: proc(seq: []u8, pos: ^int) -> (value: int, ok: bool) {
	for pos^ < len(seq) {
		b := seq[pos^]
		if b < '0' || b > '9' {
			break
		}
		if value < 1_000_000 {
			value = value * 10 + int(b - '0')
		}
		pos^ += 1
		ok = true
	}
	return value, ok
}

// parser_next takes one event from input, consuming bytes into parser state.
//
// An incomplete trailing sequence is retained in Parser and reported with
// ok == false and consumed == len(input). Bracketed paste data is borrowed
// from input when the whole paste is in this call, otherwise from Parser.
parser_next :: proc(p: ^Parser, input: []u8) -> (ev: Event, consumed: int, ok: bool) {
	if p == nil {
		return Event{}, 0, false
	}
	pos := 0
	for pos < len(input) || p.state == .Escape {
		if pos >= len(input) {
			if p.state == .Escape {
				p.state = .Ground
				return Event(Key_Event{code = .Escape}), pos, true
			}
			break
		}
		b := input[pos]
		switch p.state {
		case .Ground:
			if b == 0x1b {
				p.state = .Escape
				pos += 1
				continue
			}
			if b < 0x80 {
				pos += 1
				if b >= 0x20 && b != 0x7F {
					return Event(Key_Event{code = .Char, r = rune(b)}), pos, true
				}
				if kev, found := event_from_control(b, {}); found {
					return Event(kev), pos, true
				}
				continue
			}
			need := utf8_lead_need(b)
			if need == 0 {
				pos += 1
				return Event(Key_Event{code = .Char, r = rune(0xFFFD)}), pos, true
			}
			p.utf8_buf[0] = b
			p.utf8_len = 1
			p.utf8_need = need
			p.utf8_alt = false
			p.state = .UTF8
			pos += 1
			continue
		case .Escape:
			pos += 1
			switch b {
			case '[':
				p.state = .CSI
				p.seq_len = 0
				p.seq_overflow = false
			case 'O':
				p.state = .SS3
				p.seq_len = 0
				p.seq_overflow = false
			case ']', 'P':
				p.state = .OSC
			case '(', ')', '*', '+', '-', '.', '/':
				p.state = .Skip_One
			case 0x1b:
				p.state = .Ground
				return Event(Key_Event{code = .Escape}), pos, true
			case:
				if b < 0x80 {
					if b >= 0x20 && b != 0x7F {
						p.state = .Ground
						return Event(Key_Event{code = .Char, r = rune(b), mods = {.Alt}}), pos, true
					}
					if kev, found := event_from_control(b, {.Alt}); found {
						p.state = .Ground
						return Event(kev), pos, true
					}
					p.state = .Ground
				} else {
					need := utf8_lead_need(b)
					if need == 0 {
						p.state = .Ground
						return Event(Key_Event{code = .Char, r = rune(0xFFFD), mods = {.Alt}}), pos, true
					}
					p.utf8_buf[0] = b
					p.utf8_len = 1
					p.utf8_need = need
					p.utf8_alt = true
					p.state = .UTF8
				}
			}
		case .CSI, .SS3:
			pos += 1
			if p.state == .CSI && b == 0x1b {
				p.state = .Escape
				p.seq_len = 0
				continue
			}
			if b >= 0x20 && b <= 0x3F {
				if p.seq_len < PARSER_SEQ_CAP {
					p.seq[p.seq_len] = b
					p.seq_len += 1
				} else {
					p.seq_overflow = true
				}
				continue
			}
			if b >= 0x40 && b <= 0x7E {
				seq := p.seq[:p.seq_len]
				was_csi := p.state == .CSI
				overflow := p.seq_overflow
				p.state = .Ground
				p.seq_len = 0
				p.seq_overflow = false
				if overflow {
					continue
				}
				if was_csi {
					res := decode_csi(seq, b)
					if res.paste {
						p.state = .Paste
						p.paste_len = 0
						p.paste_term_match = 0
						p.paste_term_bytes = 0
						continue
					}
					if res.has {
						return res.event, pos, true
					}
				} else {
					if sev, found := decode_ss3(seq, b); found {
						return sev, pos, true
					}
				}
				continue
			}
			// Malformed byte inside a sequence: abandon and reprocess as ground.
			p.state = .Ground
			p.seq_len = 0
			pos -= 1
		case .UTF8:
			pos += 1
			if p.utf8_len >= 4 {
				p.state = .Ground
				continue
			}
			p.utf8_buf[p.utf8_len] = b
			p.utf8_len += 1
			if p.utf8_len < p.utf8_need {
				continue
			}
			r, size := utf8.decode_rune_in_bytes(p.utf8_buf[:p.utf8_len])
			alt := p.utf8_alt
			p.state = .Ground
			p.utf8_len = 0
			p.utf8_need = 0
			p.utf8_alt = false
			if size == 0 || r < 0 {
				r = rune(0xFFFD)
			}
			mods: Modifiers
			if alt {
				mods |= {.Alt}
			}
			return Event(Key_Event{code = .Char, r = r, mods = mods}), pos, true
		case .OSC:
			pos += 1
			if b == 0x07 {
				p.state = .Ground
			} else if b == 0x1b {
				p.state = .OSC_Esc
			}
		case .OSC_Esc:
			pos += 1
			if b == '\\' {
				p.state = .Ground
			} else if b != 0x1b {
				p.state = .OSC
			}
		case .Skip_One:
			pos += 1
			p.state = .Ground
		case .Paste:
			if p.paste_len == 0 {
				rel := find_paste_end(input[pos:])
				if rel >= 0 {
					end := pos + rel
					data := input[pos:end]
					pos = end + len(PASTE_END_SEQ)
					p.state = .Ground
					return Event(Paste_Event{data = data}), pos, true
				}
				data := input[pos:]
				parser_buffer_paste(p, data)
				pos = len(input)
				return Event{}, pos, false
			}
			end_seq := PASTE_END_SEQ
			for pos < len(input) {
				pb := input[pos]
				pos += 1
				appended := false
				if p.paste_len < PASTE_BUFFER_CAP {
					p.paste_buf[p.paste_len] = pb
					p.paste_len += 1
					appended = true
				}
				if pb == end_seq[p.paste_term_match] {
					p.paste_term_match += 1
					if appended {
						p.paste_term_bytes += 1
					}
				} else {
					p.paste_term_match = 0
					p.paste_term_bytes = 0
					if pb == end_seq[0] {
						p.paste_term_match = 1
						if appended {
							p.paste_term_bytes = 1
						}
					}
				}
				if p.paste_term_match == len(end_seq) {
					drop := min(p.paste_term_bytes, p.paste_len)
					p.paste_len -= drop
					data := p.paste_buf[:p.paste_len]
					p.paste_len = 0
					p.paste_term_match = 0
					p.paste_term_bytes = 0
					p.state = .Ground
					return Event(Paste_Event{data = data}), pos, true
				}
			}
			return Event{}, pos, false
		}
	}
	return Event{}, pos, false
}
