// Sans-I/O interactive prompt state machines: text, confirm, select and multi-select.
package widget

import "core:unicode/utf8"
import "onaz:term"

// Prompt_Status is the lifecycle state of every prompt.
Prompt_Status :: enum u8 {
	Active,
	Submitted,
	Cancelled,
}

// TEXT_PROMPT_CAP bounds the inline UTF-8 value buffer of Text_Prompt.
TEXT_PROMPT_CAP :: 256
// SELECT_FILTER_CAP bounds the inline UTF-8 filter buffer of Select_Prompt.
SELECT_FILTER_CAP :: 128

@(private)
insert_rune_bytes :: proc(buf: []u8, length: ^int, cursor: ^int, r: rune) -> bool {
	if r < 0x20 || r == 0x7F {
		return false
	}
	enc, n := utf8.encode_rune(r)
	if n <= 0 || length^+n > len(buf) {
		return false
	}
	c := clamp(cursor^, 0, length^)
	for i := length^; i > c; i -= 1 {
		buf[i+n-1] = buf[i-1]
	}
	copy(buf[c:], enc[:n])
	length^ += n
	cursor^ = c + n
	return true
}

@(private)
delete_before_cursor :: proc(buf: []u8, length: ^int, cursor: ^int) -> bool {
	if length^ <= 0 || cursor^ <= 0 {
		return false
	}
	c := min(cursor^, length^)
	_, size := utf8.decode_last_rune_in_bytes(buf[:c])
	if size <= 0 || size > c {
		size = 1
	}
	prev := c - size
	for i := c; i < length^; i += 1 {
		buf[i-size] = buf[i]
	}
	length^ -= size
	cursor^ = prev
	return true
}

@(private)
delete_at_cursor :: proc(buf: []u8, length: ^int, cursor: ^int) -> bool {
	if cursor^ < 0 || cursor^ >= length^ {
		return false
	}
	_, size := utf8.decode_rune_in_bytes(buf[cursor^:length^])
	if size <= 0 {
		size = 1
	}
	size = min(size, length^-cursor^)
	for i := cursor^ + size; i < length^; i += 1 {
		buf[i-size] = buf[i]
	}
	length^ -= size
	return true
}

@(private)
move_cursor_left :: proc(buf: []u8, cursor: ^int) {
	if cursor^ <= 0 {
		cursor^ = 0
		return
	}
	c := min(cursor^, len(buf))
	_, size := utf8.decode_last_rune_in_bytes(buf[:c])
	if size <= 0 {
		size = 1
	}
	cursor^ = c - size
}

@(private)
move_cursor_right :: proc(buf: []u8, length: int, cursor: ^int) {
	if cursor^ >= length {
		cursor^ = length
		return
	}
	c := max(0, cursor^)
	_, size := utf8.decode_rune_in_bytes(buf[c:length])
	if size <= 0 {
		size = 1
	}
	cursor^ = min(length, c+size)
}

@(private)
insert_paste_bytes :: proc(buf: []u8, length: ^int, cursor: ^int, data: []u8) {
	pos := 0
	for pos < len(data) {
		r, size := utf8.decode_rune_in_bytes(data[pos:])
		if size <= 0 {
			pos += 1
			continue
		}
		pos += size
		if r < 0x20 || r == 0x7F {
			continue
		}
		if !insert_rune_bytes(buf, length, cursor, r) {
			break
		}
	}
}

// Text_Prompt is a single-line text or password input state machine.
Text_Prompt :: struct {
	prompt:    string,
	value:     [TEXT_PROMPT_CAP]u8,
	len:       int,
	cursor:    int,
	password:  bool,
	status:    Prompt_Status,
	invalid:   bool,
	validator: proc(value: string) -> bool,
	style:     term.Style,
}

// text_prompt_init resets p with a prompt label, masking and optional validator.
text_prompt_init :: proc(p: ^Text_Prompt, prompt := "", password := false, validator: proc(value: string) -> bool = nil) {
	if p == nil {
		return
	}
	p^ = {}
	p.prompt = prompt
	p.password = password
	p.validator = validator
}

// text_prompt_value returns the current input bytes as a string view.
@(require_results)
text_prompt_value :: proc(p: ^Text_Prompt) -> string {
	if p == nil {
		return ""
	}
	n := clamp(p.len, 0, len(p.value))
	return string(p.value[:n])
}

// text_prompt_handle_event feeds one terminal event and returns the new status.
text_prompt_handle_event :: proc(p: ^Text_Prompt, ev: term.Event) -> Prompt_Status {
	if p == nil {
		return .Cancelled
	}
	if p.status != .Active {
		return p.status
	}
	p.len = clamp(p.len, 0, TEXT_PROMPT_CAP)
	p.cursor = clamp(p.cursor, 0, p.len)
	switch e in ev {
	case term.Key_Event:
		if e.release {
			return p.status
		}
		buf := p.value[:]
		#partial switch e.code {
		case .Char:
			if .Ctrl in e.mods || .Alt in e.mods {
				return p.status
			}
			if insert_rune_bytes(buf, &p.len, &p.cursor, e.r) {
				p.invalid = false
			}
		case .Backspace:
			if delete_before_cursor(buf, &p.len, &p.cursor) {
				p.invalid = false
			}
		case .Delete:
			if delete_at_cursor(buf, &p.len, &p.cursor) {
				p.invalid = false
			}
		case .Left:
			move_cursor_left(buf[:p.cursor], &p.cursor)
		case .Right:
			move_cursor_right(buf, p.len, &p.cursor)
		case .Home:
			p.cursor = 0
		case .End:
			p.cursor = p.len
		case .Escape:
			p.status = .Cancelled
		case .Enter:
			ok := true
			if p.validator != nil {
				ok = p.validator(string(buf[:p.len]))
			}
			if ok {
				p.invalid = false
				p.status = .Submitted
			} else {
				p.invalid = true
			}
		case:
		}
	case term.Paste_Event:
		if len(e.data) > 0 {
			insert_paste_bytes(p.value[:], &p.len, &p.cursor, e.data)
			p.invalid = false
		}
	case term.Mouse_Event, term.Resize_Event:
	}
	return p.status
}

// text_prompt_render draws the prompt, value or mask, and positions the cursor.
text_prompt_render :: proc(s: ^term.Screen, area: Rect, p: ^Text_Prompt) {
	if s == nil || p == nil {
		return
	}
	clear(s, area, p.style)
	clip := screen_clip(s, area)
	if rect_empty(clip) {
		return
	}
	row_clip := Rect{x = clip.x, y = clip.y, w = clip.w, h = 1}
	used := draw_text(s, clip.x, clip.y, row_clip, p.prompt, p.style)
	start_x := clip.x + used
	n := clamp(p.len, 0, TEXT_PROMPT_CAP)
	value := string(p.value[:n])
	cx := start_x
	cursor_col := start_x
	off := 0
	it := utf8.decode_grapheme_iterator_make(value)
	for {
		glyph, g, ok := utf8.decode_grapheme_iterate(&it)
		if !ok {
			break
		}
		disp := glyph
		disp_w := g.width
		if p.password {
			disp = "*"
			disp_w = 1
		}
		if disp_w <= 0 {
			off += len(glyph)
			continue
		}
		if disp_w > 2 {
			disp_w = 2
		}
		if off < p.cursor {
			cursor_col = cx + disp_w
		}
		put_glyph_raw(s, cx, clip.y, row_clip, disp, disp_w, p.style)
		cx += disp_w
		off += len(glyph)
	}
	if p.cursor < 0 {
		cursor_col = start_x
	}
	s.cursor_visible = true
	if clip.w > 0 {
		s.cursor_x = clamp(cursor_col, clip.x, clip.x+clip.w-1)
		s.cursor_y = clip.y
	}
}

// Confirm_Prompt toggles and submits a yes/no choice.
Confirm_Prompt :: struct {
	prompt:         string,
	value:          bool,
	yes_label:      string,
	no_label:       string,
	status:         Prompt_Status,
	style:          term.Style,
	selected_style: term.Style,
}

// confirm_prompt_init resets p with a prompt label; value false selects No.
confirm_prompt_init :: proc(p: ^Confirm_Prompt, prompt := "") {
	if p == nil {
		return
	}
	p^ = {}
	p.prompt = prompt
}

// confirm_prompt_handle_event feeds one terminal event and returns the new status.
confirm_prompt_handle_event :: proc(p: ^Confirm_Prompt, ev: term.Event) -> Prompt_Status {
	if p == nil {
		return .Cancelled
	}
	if p.status != .Active {
		return p.status
	}
	switch e in ev {
	case term.Key_Event:
		if e.release {
			return p.status
		}
		#partial switch e.code {
		case .Escape:
			p.status = .Cancelled
		case .Enter:
			p.status = .Submitted
		case .Left, .Right, .Up, .Down, .Tab:
			p.value = !p.value
		case .Char:
			if .Ctrl in e.mods || .Alt in e.mods {
				return p.status
			}
			switch e.r {
			case 'y', 'Y':
				p.value = true
				p.status = .Submitted
			case 'n', 'N':
				p.value = false
				p.status = .Submitted
			case ' ':
				p.value = !p.value
			}
		case:
		}
	case term.Paste_Event, term.Mouse_Event, term.Resize_Event:
	}
	return p.status
}

@(private)
highlight_style_or :: proc(primary, fallback: term.Style) -> term.Style {
	if primary != (term.Style{}) {
		return primary
	}
	out := fallback
	out.flags |= {.Reverse}
	return out
}

// confirm_prompt_render draws the prompt and yes/no labels.
confirm_prompt_render :: proc(s: ^term.Screen, area: Rect, p: ^Confirm_Prompt) {
	if s == nil || p == nil {
		return
	}
	clear(s, area, p.style)
	clip := screen_clip(s, area)
	if rect_empty(clip) {
		return
	}
	row_clip := Rect{x = clip.x, y = clip.y, w = clip.w, h = 1}
	selected := highlight_style_or(p.selected_style, p.style)
	yes := p.yes_label
	if yes == "" {
		yes = "Yes"
	}
	no := p.no_label
	if no == "" {
		no = "No"
	}
	used := draw_text(s, clip.x, clip.y, row_clip, p.prompt, p.style)
	x := clip.x + used
	if used > 0 && used < clip.w {
		used += draw_text(s, x, clip.y, row_clip, " ", p.style, 1)
		x = clip.x + used
	}
	yes_style := p.style
	if p.value {
		yes_style = selected
	}
	x += draw_text(s, x, clip.y, row_clip, yes, yes_style)
	x += draw_text(s, x, clip.y, row_clip, "/", p.style)
	no_style := p.style
	if !p.value {
		no_style = selected
	}
	draw_text(s, x, clip.y, row_clip, no, no_style)
}

// Select_Prompt picks one option with a substring filter and Up/Down navigation.
Select_Prompt :: struct {
	prompt:          string,
	options:         []string,
	selected:        int,
	filter:          [SELECT_FILTER_CAP]u8,
	filter_len:      int,
	status:          Prompt_Status,
	style:           term.Style,
	highlight_style: term.Style,
}

// select_prompt_init resets p with a prompt label and options.
select_prompt_init :: proc(p: ^Select_Prompt, prompt := "", options: []string = nil) {
	if p == nil {
		return
	}
	p^ = {}
	p.prompt = prompt
	p.options = options
}

@(private)
ascii_lower :: proc(b: u8) -> u8 {
	if b >= 'A' && b <= 'Z' {
		return b + 32
	}
	return b
}

@(private)
contains_filter :: proc(text: string, filter: []u8) -> bool {
	if len(filter) == 0 {
		return true
	}
	if len(filter) > len(text) {
		return false
	}
	for i in 0 ..= len(text)-len(filter) {
		match := true
		for j in 0 ..< len(filter) {
			if ascii_lower(text[i+j]) != ascii_lower(filter[j]) {
				match = false
				break
			}
		}
		if match {
			return true
		}
	}
	return false
}

@(private)
select_option_matches :: proc(p: ^Select_Prompt, idx: int) -> bool {
	if idx < 0 || idx >= len(p.options) {
		return false
	}
	return contains_filter(p.options[idx], p.filter[:p.filter_len])
}

@(private)
select_find_from :: proc(p: ^Select_Prompt, start, step: int) -> int {
	idx := start
	for idx >= 0 && idx < len(p.options) {
		if select_option_matches(p, idx) {
			return idx
		}
		idx += step
	}
	return -1
}

@(private)
select_ensure_valid :: proc(p: ^Select_Prompt) {
	if !select_option_matches(p, p.selected) {
		p.selected = select_find_from(p, 0, 1)
	}
}

// select_prompt_handle_event feeds one terminal event and returns the new status.
select_prompt_handle_event :: proc(p: ^Select_Prompt, ev: term.Event) -> Prompt_Status {
	if p == nil {
		return .Cancelled
	}
	if p.status != .Active {
		return p.status
	}
	p.filter_len = clamp(p.filter_len, 0, SELECT_FILTER_CAP)
	switch e in ev {
	case term.Key_Event:
		if e.release {
			return p.status
		}
		#partial switch e.code {
		case .Escape:
			p.status = .Cancelled
		case .Enter:
			if select_option_matches(p, p.selected) {
				p.status = .Submitted
			}
		case .Up:
			select_ensure_valid(p)
			if p.selected >= 0 {
				prev := select_find_from(p, p.selected-1, -1)
				if prev >= 0 {
					p.selected = prev
				}
			}
		case .Down:
			select_ensure_valid(p)
			if p.selected >= 0 {
				next := select_find_from(p, p.selected+1, 1)
				if next >= 0 {
					p.selected = next
				}
			} else {
				p.selected = select_find_from(p, 0, 1)
			}
		case .Backspace:
			cur := p.filter_len
			if delete_before_cursor(p.filter[:], &p.filter_len, &cur) {
				select_ensure_valid(p)
			}
		case .Char:
			if .Ctrl in e.mods || .Alt in e.mods {
				return p.status
			}
			cur := p.filter_len
			if insert_rune_bytes(p.filter[:], &p.filter_len, &cur, e.r) {
				select_ensure_valid(p)
			}
		case:
		}
	case term.Paste_Event:
		if len(e.data) > 0 {
			cur := p.filter_len
			insert_paste_bytes(p.filter[:], &p.filter_len, &cur, e.data)
			select_ensure_valid(p)
		}
	case term.Mouse_Event, term.Resize_Event:
	}
	return p.status
}

// select_prompt_render draws the prompt, filter and matching option rows.
select_prompt_render :: proc(s: ^term.Screen, area: Rect, p: ^Select_Prompt) {
	if s == nil || p == nil {
		return
	}
	clear(s, area, p.style)
	clip := screen_clip(s, area)
	if rect_empty(clip) {
		return
	}
	row_clip := Rect{x = clip.x, y = clip.y, w = clip.w, h = 1}
	used := draw_text(s, clip.x, clip.y, row_clip, p.prompt, p.style)
	if p.filter_len > 0 && used < clip.w {
		x := clip.x + used
		filter_style := p.style
		draw_text(s, x, clip.y, row_clip, " ", filter_style, 1)
		draw_text(s, x+1, clip.y, row_clip, string(p.filter[:p.filter_len]), filter_style)
	}
	rows_avail := clip.h - 1
	if rows_avail <= 0 || len(p.options) == 0 {
		return
	}
	selected := p.selected
	selected_valid := select_option_matches(p, selected)
	selected_rank := 0
	total_matches := 0
	for opt, i in p.options {
		if !contains_filter(opt, p.filter[:p.filter_len]) {
			continue
		}
		if i == selected {
			selected_rank = total_matches
		}
		total_matches += 1
	}
	start_rank := 0
	if selected_valid && selected_rank >= rows_avail {
		start_rank = selected_rank - rows_avail + 1
	}
	highlight := highlight_style_or(p.highlight_style, p.style)
	rank := 0
	drawn := 0
	for opt, i in p.options {
		if !contains_filter(opt, p.filter[:p.filter_len]) {
			continue
		}
		if rank >= start_rank && drawn < rows_avail {
			y := clip.y + 1 + drawn
			row := Rect{x = clip.x, y = y, w = clip.w, h = 1}
			style := p.style
			prefix := "  "
			if i == selected && selected_valid {
				style = highlight
				prefix = "> "
			}
			draw_text(s, clip.x, y, row, prefix, style, 2)
			if clip.w > 2 {
				text_clip := Rect{x = clip.x+2, y = y, w = clip.w-2, h = 1}
				draw_text(s, clip.x+2, y, text_clip, opt, style, clip.w-2)
			}
			drawn += 1
		}
		rank += 1
	}
}

// Multi_Select_Prompt toggles caller-owned booleans with Space and Up/Down.
Multi_Select_Prompt :: struct {
	prompt:          string,
	options:         []string,
	selected:        []bool,
	cursor:          int,
	status:          Prompt_Status,
	style:           term.Style,
	highlight_style: term.Style,
}

// multi_select_prompt_init resets p with a prompt label, options and selected flags.
multi_select_prompt_init :: proc(p: ^Multi_Select_Prompt, prompt := "", options: []string = nil, selected: []bool = nil) {
	if p == nil {
		return
	}
	p^ = {}
	p.prompt = prompt
	p.options = options
	p.selected = selected
}

@(private)
multi_toggle :: proc(p: ^Multi_Select_Prompt) {
	if p.cursor >= 0 && p.cursor < len(p.options) && p.cursor < len(p.selected) {
		p.selected[p.cursor] = !p.selected[p.cursor]
	}
}

// multi_select_prompt_handle_event feeds one terminal event and returns the new status.
multi_select_prompt_handle_event :: proc(p: ^Multi_Select_Prompt, ev: term.Event) -> Prompt_Status {
	if p == nil {
		return .Cancelled
	}
	if p.status != .Active {
		return p.status
	}
	if len(p.options) > 0 {
		p.cursor = clamp(p.cursor, 0, len(p.options)-1)
	}
	switch e in ev {
	case term.Key_Event:
		if e.release {
			return p.status
		}
		#partial switch e.code {
		case .Escape:
			p.status = .Cancelled
		case .Enter:
			p.status = .Submitted
		case .Up:
			p.cursor = max(0, p.cursor-1)
		case .Down:
			if len(p.options) > 0 {
				p.cursor = min(len(p.options)-1, p.cursor+1)
			}
		case .Char:
			if .Ctrl in e.mods || .Alt in e.mods {
				return p.status
			}
			if e.r == ' ' {
				multi_toggle(p)
			}
		case:
		}
	case term.Paste_Event, term.Mouse_Event, term.Resize_Event:
	}
	return p.status
}

// multi_select_prompt_render draws the prompt and checkbox rows.
multi_select_prompt_render :: proc(s: ^term.Screen, area: Rect, p: ^Multi_Select_Prompt) {
	if s == nil || p == nil {
		return
	}
	clear(s, area, p.style)
	clip := screen_clip(s, area)
	if rect_empty(clip) {
		return
	}
	row_clip := Rect{x = clip.x, y = clip.y, w = clip.w, h = 1}
	draw_text(s, clip.x, clip.y, row_clip, p.prompt, p.style)
	rows_avail := clip.h - 1
	if rows_avail <= 0 || len(p.options) == 0 {
		return
	}
	cursor := clamp(p.cursor, 0, len(p.options)-1)
	start := 0
	if cursor >= rows_avail {
		start = cursor - rows_avail + 1
	}
	highlight := highlight_style_or(p.highlight_style, p.style)
	visible := min(rows_avail, len(p.options)-start)
	for r in 0 ..< visible {
		idx := start + r
		y := clip.y + 1 + r
		row := Rect{x = clip.x, y = y, w = clip.w, h = 1}
		style := p.style
		if idx == cursor {
			style = highlight
		}
		checked := idx < len(p.selected) && p.selected[idx]
		prefix := "[ ] "
		if checked {
			prefix = "[x] "
		}
		draw_text(s, clip.x, y, row, prefix, style, 4)
		if clip.w > 4 {
			text_clip := Rect{x = clip.x+4, y = y, w = clip.w-4, h = 1}
			draw_text(s, clip.x+4, y, text_clip, p.options[idx], style, clip.w-4)
		}
	}
}
