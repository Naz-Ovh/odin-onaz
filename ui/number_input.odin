// Number input (U11): a single-line text field with numeric
// validation. Typing edits the buffer freely (digits, sign,
// dot and exponent chars only); Enter, arrow keys and the
// wheel commit a clamped stepped value. Out-of-range or
// unparseable text paints the danger border (c_invalid) and
// reports valid=false. Storage is kind-scoped like slider:
// lo/hi/step/value ride c_min_val/c_max_val/c_step_val/
// c_slider_val, the text rides the edit buffer shared with
// text_field, so Node stays 1088 bytes. Changed fires only
// on a commit gesture (Enter/arrows/wheel) whose parsed
// value differs from the passed value; adopt res.value after
// frame_end like slider. The last passed value is tracked in
// c_slider_val so re-passing it never clobbers typed text.
package ui

Number_Input_Opts :: struct {
	a11y_name: string,
	a11y_description: string,
	required:   bool,
	placeholder: string,
	min_val:    f32,
	max_val:    f32,
	step:       f32, // <= 0 (or non-finite) means 1
	invalid:    bool,
	read_only:  bool,
	disabled:   bool,
	hidden:     bool,
	name:       string,
	grow:       i32,
	align:      Align,
	style:      Style,
}

Number_Result :: struct {
	value:   f32,
	text:    string, // staged buffer view (valid this frame)
	changed: bool,   // a commit gesture landed a new value
	valid:   bool,   // staged text parses and is in range
	invalid: bool,   // danger border shown this frame
}

number_norm :: proc(opts: Number_Input_Opts) -> (lo: f32, hi: f32, step: f32) {
	lo = opts.min_val if finite_f32(opts.min_val) else 0
	hi = opts.max_val if finite_f32(opts.max_val) else lo + 1
	if hi < lo {
		lo, hi = hi, lo
	}
	step = opts.step if finite_f32(opts.step) && opts.step > 0 else 1
	return lo, hi, step
}

// number_parse accepts optional '-', digits with an optional
// fraction, and an optional exponent. At least one digit is
// required; a trailing dot is accepted ("1."). No spaces.
number_parse :: proc(s: string) -> (f32, bool) {
	if len(s) == 0 {
		return 0, false
	}
	i := 0
	neg := false
	if s[i] == '-' {
		neg = true
		i += 1
		if i >= len(s) {
			return 0, false
		}
	}
	val: f64 = 0
	digits := 0
	for i < len(s) && s[i] >= '0' && s[i] <= '9' {
		val = val * 10 + f64(s[i] - '0')
		i += 1
		digits += 1
	}
	if i < len(s) && s[i] == '.' {
		i += 1
		scale: f64 = 0.1
		for i < len(s) && s[i] >= '0' && s[i] <= '9' {
			val += f64(s[i] - '0') * scale
			scale *= 0.1
			i += 1
			digits += 1
		}
	}
	if digits == 0 {
		return 0, false
	}
	exp: i32 = 0
	if i < len(s) && (s[i] == 'e' || s[i] == 'E') {
		i += 1
		eneg := false
		if i < len(s) && (s[i] == '-' || s[i] == '+') {
			eneg = s[i] == '-'
			i += 1
		}
		edigits := 0
		for i < len(s) && s[i] >= '0' && s[i] <= '9' {
			if exp < 10000 {
				exp = exp * 10 + i32(s[i] - '0')
			}
			i += 1
			edigits += 1
		}
		if edigits == 0 {
			return 0, false
		}
		if eneg {
			exp = -exp
		}
	}
	if i != len(s) {
		return 0, false
	}
	for exp > 0 {
		val *= 10
		exp -= 1
		if val > 3.4e38 {
			return 0, false
		}
	}
	for exp < 0 {
		val *= 0.1
		exp += 1
	}
	if neg {
		val = -val
	}
	f := f32(val)
	if !finite_f32(f) {
		return 0, false
	}
	return f, true
}

// number_text_allowed gates typed input to numeric chars.
number_text_allowed :: proc(s: string) -> bool {
	if len(s) == 0 {
		return false
	}
	for i in 0..<len(s) {
		c := s[i]
		if !(c >= '0' && c <= '9') && c != '-' && c != '.' && c != 'e' && c != 'E' && c != '+' {
			return false
		}
	}
	return true
}

// number_format writes v (up to 6 fraction digits, trimmed)
// into buf and returns the view. Negative zero prints "0".
number_format :: proc(buf: []u8, v: f32) -> string {
	if !finite_f32(v) || v == 0 {
		return copy_str(buf, "0")
	}
	neg := v < 0
	av: f64 = f64(v) if !neg else -f64(v)
	if av > 9.0e15 {
		// Huge magnitudes: integer digits by repeated f64
		// division (fraction is below f32 precision here).
		return number_format_huge(buf, neg, av)
	}
	scaled: f64 = av * 1e6 + 0.5
	int_part := u64(scaled / 1e6)
	frac_part := u64(scaled - f64(int_part) * 1e6)
	w := 0
	if neg {
		buf[w] = '-'
		w += 1
	}
	digits: [20]u8
	nd := 0
	u := int_part
	if u == 0 {
		buf[w] = '0'
		w += 1
	}
	for u > 0 {
		digits[nd] = u8('0' + u % 10)
		nd += 1
		u /= 10
	}
	for nd > 0 {
		nd -= 1
		if w < len(buf) {
			buf[w] = digits[nd]
			w += 1
		}
	}
	if frac_part > 0 && w < len(buf) {
		buf[w] = '.'
		w += 1
		frac := [6]u8{'0', '0', '0', '0', '0', '0'}
		fu := frac_part
		for i := 5; i >= 0; i -= 1 {
			frac[i] = u8('0' + fu % 10)
			fu /= 10
		}
		last := 6
		for last > 0 && frac[last - 1] == '0' {
			last -= 1
		}
		for i in 0..<last {
			if w < len(buf) {
				buf[w] = frac[i]
				w += 1
			}
		}
	}
	return string(buf[:w])
}

// number_format_huge formats |av| > 9e15 as integer digits.
number_format_huge :: proc(buf: []u8, neg: bool, av: f64) -> string {
	w := 0
	if neg && w < len(buf) {
		buf[w] = '-'
		w += 1
	}
	digits: [40]u8
	nd := 0
	x := av
	for x >= 1 && nd < len(digits) {
		q := trunc_f64(x / 10)
		d := i32(x - q * 10 + 0.5)
		if d < 0 {
			d = 0
		}
		if d > 9 {
			d = 9
		}
		digits[nd] = u8('0' + d)
		nd += 1
		x = q
	}
	for nd > 0 {
		nd -= 1
		if w < len(buf) {
			buf[w] = digits[nd]
			w += 1
		}
	}
	return string(buf[:w])
}

trunc_f64 :: proc(v: f64) -> f64 {
	if v < 0 {
		return -f64(u64(-v))
	}
	return f64(u64(v))
}

copy_str :: proc(buf: []u8, s: string) -> string {
	n := copy(buf, transmute([]u8)s)
	return string(buf[:n])
}

// number_replace_buffer replaces the whole committed buffer
// with text through the real edit path (pending_text lands).
number_replace_buffer :: proc(ctx: ^Context, n: ^Node, text: string) -> bool {
	n.anchor = 0
	n.caret = i32(n.edit_len)
	ok := edit_insert(ctx, n, text)
	if ok {
		n.caret = i32(n.edit_len)
		n.anchor = n.caret
	}
	return ok
}

// number_commit_value parses the buffer, clamps and
// reformats it in place, and marks the frame as a commit.
number_commit_value :: proc(ctx: ^Context, n: ^Node, target: f32) -> bool {
	buf: [32]u8
	text := number_format(buf[:], target)
	n.pending_act = true
	set_pending_click(n, 0, 1)
	if committed_text(ctx, n) == text {
		add_damage(ctx, n.c_rect)
		return true
	}
	ok := number_replace_buffer(ctx, n, text)
	if ok {
		add_damage(ctx, n.c_rect)
	}
	return ok
}

// number_step is the committed step size (never zero).
number_step_of :: proc(n: ^Node) -> f32 {
	if finite_f32(n.c_step_val) && n.c_step_val > 0 {
		return n.c_step_val
	}
	return 1
}

// number_current returns the parseable buffer value, else the
// last passed (committed slider slot) value.
number_current :: proc(ctx: ^Context, n: ^Node) -> f32 {
	if v, ok := number_parse(committed_text(ctx, n)); ok {
		return v
	}
	return n.c_slider_val
}

// number_step_by commits current +/- dir*step (clamped).
number_step_by :: proc(ctx: ^Context, n: ^Node, dir: f32) {
	cur := number_current(ctx, n)
	target := clamp(cur + dir * number_step_of(n), n.c_min_val, n.c_max_val)
	number_commit_value(ctx, n, target)
}

// number_key handles Enter (commit/clamp) and Up/Down (+step)
// for a focused number input. PageUp/PageDown step by 10x.
number_key :: proc(ctx: ^Context, n: ^Node, e: Key) -> bool {
	if !e.down || n.c_disabled || n.c_read_only {
		return false
	}
	ime_cancel_for(ctx, n)
	#partial switch e.code {
	case .Enter:
		if v, ok := number_parse(committed_text(ctx, n)); ok {
			number_commit_value(ctx, n, clamp(v, n.c_min_val, n.c_max_val))
		} else {
			add_damage(ctx, n.c_rect)
		}
		return true
	case .Up:
		number_step_by(ctx, n, 1)
		return true
	case .Down:
		number_step_by(ctx, n, -1)
		return true
	case .Page_Up:
		cur := number_current(ctx, n)
		number_commit_value(ctx, n, clamp(cur + 10 * number_step_of(n), n.c_min_val, n.c_max_val))
		return true
	case .Page_Down:
		cur := number_current(ctx, n)
		number_commit_value(ctx, n, clamp(cur - 10 * number_step_of(n), n.c_min_val, n.c_max_val))
		return true
	}
	return false
}

// number_wheel steps on wheel over the widget (hovered).
number_wheel :: proc(ctx: ^Context, n: ^Node, dy: i32) -> bool {
	if dy == 0 || n.c_disabled || n.c_read_only {
		return false
	}
	number_step_by(ctx, n, 1 if dy < 0 else -1)
	return true
}

// number_input stages the field. See the file header for the
// commit/changed contract.
@(require_results)
number_input :: proc(ctx: ^Context, id: string, value: f32, opts: Number_Input_Opts = {}) -> (Number_Result, Error) {
	idx, err := resolve(ctx, id, .Number_Input)
	if err != nil {
		return {}, err
	}
	n := &ctx.nodes[idx]
	a11y_stage_override(ctx, idx, opts.a11y_name, opts.a11y_description, opts.required)
	verr := set_props(ctx, n, "", opts.name, opts.disabled, !opts.hidden, opts.grow, opts.align)
	if verr != nil {
		return {}, verr
	}
	set_node_style(ctx, n, opts.style)
	lo, hi, step := number_norm(opts)
	passed := value if finite_f32(value) else lo
	passed = clamp(passed, lo, hi)
	if lo != n.c_min_val || hi != n.c_max_val || step != n.c_step_val {
		n.prop_changed = true
	}
	n.s_min_val, n.s_max_val, n.s_step_val = lo, hi, step
	n.s_slider_val = passed
	ph, perr := pack_string(ctx, opts.placeholder)
	if perr != nil {
		return {}, latch(ctx, perr)
	}
	if ph != n.c_ph || opts.invalid != n.c_invalid {
		n.prop_changed = true
	}
	n.s_ph = ph
	n.s_password = false
	n.s_read_only = opts.read_only
	committed_buf := committed_text(ctx, n)
	if !n.staged_new && n.pending_text {
		n.ext_set = false
		if berr := pack_buffer(ctx, n, committed_buf); berr != nil {
			return {}, berr
		}
	} else if n.staged_new || passed != n.c_slider_val {
		// External value move (including the first frame):
		// reformats the buffer. While typing with the old
		// passed value this branch never fires (see header).
		n.ext_set = !n.staged_new
		buf: [32]u8
		if berr := pack_buffer(ctx, n, number_format(buf[:], passed)); berr != nil {
			return {}, berr
		}
	} else {
		n.ext_set = false
		if berr := pack_buffer(ctx, n, committed_buf); berr != nil {
			return {}, berr
		}
	}
	staged := staged_text(ctx, n)
	res := Number_Result{text = staged}
	parsed, pok := number_parse(staged)
	res.valid = pok && parsed >= lo && parsed <= hi
	bad := opts.invalid || (len(staged) > 0 && !res.valid)
	if bad != n.c_invalid {
		n.prop_changed = true
	}
	n.s_invalid = bad
	res.invalid = bad
	commit_wins := n.pending_act && !n.staged_new && !opts.disabled && !opts.hidden
	if commit_wins && pok {
		res.value = clamp(parsed, lo, hi)
		res.changed = res.value != passed
	} else {
		res.value = passed
	}
	return res, nil
}
