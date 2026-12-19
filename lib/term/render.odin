// Sans-I/O cell-diff renderer with minimal SGR deltas and mode 2026 sync.
package term

// Render_Options controls cursor behavior and synchronized-output wrapping.
Render_Options :: struct {
	sync_output:    bool,
	cursor_visible: bool,
	cursor_x:       int,
	cursor_y:       int,
}

// Render_Writer is a bounds-checked writer over the caller-owned output slice.
Render_Writer :: struct {
	out:    []u8,
	pos:    int,
	failed: bool,
}

// writer_bytes appends bytes or marks the writer failed without truncating.
@(private)
writer_bytes :: proc(w: ^Render_Writer, data: []u8) {
	if w.failed {
		return
	}
	if len(data) > len(w.out) - w.pos {
		w.failed = true
		return
	}
	copy(w.out[w.pos:], data)
	w.pos += len(data)
}

// writer_str appends a string view to the output slice.
@(private)
writer_str :: proc(w: ^Render_Writer, text: string) {
	bytes := transmute([]u8)text
	writer_bytes(w, bytes)
}

// writer_byte appends one byte to the output slice.
@(private)
writer_byte :: proc(w: ^Render_Writer, value: u8) {
	if w.failed {
		return
	}
	if w.pos >= len(w.out) {
		w.failed = true
		return
	}
	w.out[w.pos] = value
	w.pos += 1
}

// append_uint formats a non-negative decimal integer into dst.
@(private)
append_uint :: proc(dst: []u8, n: int) -> int {
	if len(dst) == 0 {
		return 0
	}
	if n <= 0 {
		dst[0] = '0'
		return 1
	}
	tmp: [24]u8
	count := 0
	value := n
	for value > 0 && count < len(tmp) {
		tmp[count] = u8('0' + (value % 10))
		value /= 10
		count += 1
	}
	if count > len(dst) {
		return 0
	}
	for i in 0 ..< count {
		dst[i] = tmp[count - 1 - i]
	}
	return count
}

// writer_uint appends a decimal integer to the writer.
@(private)
writer_uint :: proc(w: ^Render_Writer, n: int) {
	if w.failed {
		return
	}
	tmp: [24]u8
	count := append_uint(tmp[:], n)
	writer_bytes(w, tmp[:count])
}

// writer_csi writes a CSI sequence with decimal parameters.
@(private)
writer_csi_move :: proc(w: ^Render_Writer, x, y: int) {
	if w.failed {
		return
	}
	writer_str(w, "\x1b[")
	writer_uint(w, y + 1)
	writer_str(w, ";")
	writer_uint(w, x + 1)
	writer_str(w, "H")
}

// writer_cursor_toggle writes show or hide cursor mode sequence.
@(private)
writer_cursor_visible :: proc(w: ^Render_Writer, visible: bool) {
	if visible {
		writer_str(w, "\x1b[?25h")
	} else {
		writer_str(w, "\x1b[?25l")
	}
}

// Param_Buffer accumulates SGR parameters in one stack buffer.
@(private)
Param_Buffer :: struct {
	buf: [160]u8,
	len: int,
}

// params_add appends one semicolon-separated integer parameter.
@(private)
params_add :: proc(p: ^Param_Buffer, value: int) {
	if p.len >= len(p.buf) {
		return
	}
	if p.len > 0 {
		p.buf[p.len] = ';'
		p.len += 1
	}
	n := append_uint(p.buf[p.len:], value)
	p.len += n
}

// params_color appends foreground or background SGR parameters for a color.
@(private)
params_color :: proc(p: ^Param_Buffer, color: Color, foreground: bool) {
	switch color.kind {
	case .Default:
		params_add(p, 39 if foreground else 49)
	case .Index:
		idx := int(color.r)
		if idx < 8 {
			params_add(p, (30 if foreground else 40) + idx)
		} else if idx < 16 {
			params_add(p, (90 if foreground else 100) + (idx - 8))
		} else {
			params_add(p, 38 if foreground else 48)
			params_add(p, 5)
			params_add(p, idx)
		}
	case .RGB:
		params_add(p, 38 if foreground else 48)
		params_add(p, 2)
		params_add(p, int(color.r))
		params_add(p, int(color.g))
		params_add(p, int(color.b))
	}
}

// emit_style_delta writes only the SGR changes from one style to another.
@(private)
writer_style_delta :: proc(w: ^Render_Writer, from, to: Style) {
	if from == to {
		return
	}
	p: Param_Buffer
	old := from.flags
	newf := to.flags

	old_bold := Style_Flag.Bold in old
	old_dim := Style_Flag.Dim in old
	new_bold := Style_Flag.Bold in newf
	new_dim := Style_Flag.Dim in newf
	bd_removed := (old_bold && !new_bold) || (old_dim && !new_dim)
	if bd_removed {
		params_add(&p, 22)
		if new_bold {
			params_add(&p, 1)
		}
		if new_dim {
			params_add(&p, 2)
		}
	} else {
		if new_bold && !old_bold {
			params_add(&p, 1)
		}
		if new_dim && !old_dim {
			params_add(&p, 2)
		}
	}

	flag_on :: struct {
		flag: Style_Flag,
		on:   int,
		off:  int,
	}
	flags := [?]flag_on{
		{.Italic, 3, 23},
		{.Underline, 4, 24},
		{.Blink, 5, 25},
		{.Reverse, 7, 27},
		{.Hidden, 8, 28},
		{.Strikethrough, 9, 29},
	}
	for entry in flags {
		was := entry.flag in old
		is := entry.flag in newf
		if was && !is {
			params_add(&p, entry.off)
		} else if !was && is {
			params_add(&p, entry.on)
		}
	}

	if from.fg != to.fg {
		params_color(&p, to.fg, true)
	}
	if from.bg != to.bg {
		params_color(&p, to.bg, false)
	}
	if p.len == 0 {
		return
	}
	writer_str(w, "\x1b[")
	writer_bytes(w, p.buf[:p.len])
	writer_str(w, "m")
}

// render_cells_differ reports whether any back cell differs from front.
@(private)
render_cells_differ :: proc(s: ^Screen) -> bool {
	if s.invalidate {
		return len(s.back) > 0
	}
	if len(s.front) != len(s.back) {
		return true
	}
	for i in 0 ..< len(s.back) {
		if !cell_equal(&s.front[i], &s.back[i]) {
			return true
		}
	}
	return false
}

// render_cursor_target clamps the requested cursor position to the screen.
@(private)
render_cursor_target :: proc(s: ^Screen, opts: Render_Options) -> (int, int) {
	tx := clamp(opts.cursor_x, 0, max(s.width - 1, 0))
	ty := clamp(opts.cursor_y, 0, max(s.height - 1, 0))
	return tx, ty
}

// render_has_work detects cell, cursor visibility, or visible cursor movement work.
@(private)
render_has_work :: proc(s: ^Screen, opts: Render_Options) -> bool {
	if render_cells_differ(s) {
		return true
	}
	if opts.cursor_visible != s.cursor_visible {
		// Defer hiding the cursor until the first non-empty frame so a fresh
		// blank screen is a true zero-byte no-op.
		if !opts.cursor_visible && !s.cursor_known {
			return false
		}
		return true
	}
	if opts.cursor_visible {
		tx, ty := render_cursor_target(s, opts)
		if !s.cursor_known || tx != s.cursor_x || ty != s.cursor_y {
			return true
		}
		if s.term_cx != tx || s.term_cy != ty {
			return true
		}
	}
	return false
}

// render_diff emits the minimal frame diff into out, then commits back to front.
@(require_results)
render_diff :: proc(s: ^Screen, out: []u8, opts := Render_Options{}) -> (written: int, err: Error) {
	if s == nil {
		return 0, .Invalid_Argument
	}
	count, dims_ok := screen_dimensions_ok(s.width, s.height)
	if !dims_ok || len(s.front) != count || len(s.back) != count {
		return 0, .Invalid_Argument
	}
	if !render_has_work(s, opts) {
		return 0, .None
	}

	w := Render_Writer{out = out}
	if opts.sync_output {
		writer_str(&w, "\x1b[?2026h")
	}
	if opts.cursor_visible != s.cursor_visible {
		writer_cursor_visible(&w, opts.cursor_visible)
	}

	term_style := s.term_style
	term_cx := s.term_cx
	term_cy := s.term_cy

	y := 0
	for y < s.height && !w.failed {
		x := 0
		for x < s.width && !w.failed {
			idx := y * s.width + x
			back := &s.back[idx]
			if back.width == 0 {
				x += 1
				continue
			}
			changed := s.invalidate || !cell_equal(&s.front[idx], back)
			cell_w := int(back.width)
			if cell_w < 1 {
				cell_w = 1
			}
			if cell_w > 2 {
				cell_w = 2
			}
			if cell_w == 2 && x + 1 >= s.width {
				cell_w = 1
			}
			if cell_w == 2 && !changed {
				if !cell_equal(&s.front[idx + 1], &s.back[idx + 1]) {
					changed = true
				}
			}
			if changed {
				if term_cx != x || term_cy != y {
					writer_csi_move(&w, x, y)
					term_cx = x
					term_cy = y
				}
				if term_style != back.style {
					writer_style_delta(&w, term_style, back.style)
					term_style = back.style
				}
				if int(back.len) == 0 || int(back.len) > CELL_TEXT_CAP {
					writer_byte(&w, ' ')
				} else if back.len == 1 {
					writer_byte(&w, back.text[0])
				} else {
					n := int(back.len)
					writer_bytes(&w, back.text[:n])
				}
				term_cx = x + cell_w
				term_cy = y
				x += cell_w
				continue
			}
			x += 1
		}
		y += 1
	}

	if !w.failed && opts.cursor_visible {
		tx, ty := render_cursor_target(s, opts)
		if term_cx != tx || term_cy != ty || !s.cursor_known {
			writer_csi_move(&w, tx, ty)
			term_cx = tx
			term_cy = ty
		}
	}

	if !w.failed && opts.sync_output {
		writer_str(&w, "\x1b[?2026l")
	}
	if w.failed {
		return 0, .Output_Too_Small
	}

	tx, ty := render_cursor_target(s, opts)
	s.front, s.back = s.back, s.front
	copy(s.back, s.front)
	s.term_style = term_style
	s.term_cx = term_cx
	s.term_cy = term_cy
	s.cursor_visible = opts.cursor_visible
	s.cursor_x = tx
	s.cursor_y = ty
	s.cursor_known = true
	s.invalidate = false
	return w.pos, .None
}
