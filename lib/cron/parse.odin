package cron

// Zero-allocation parser for 5/6-field cron expressions, names, ranges,
// lists, steps and @macros. Field masks are built directly into a
// Schedule value; no slices are allocated.

@(private)
Field_Kind :: enum u8 {
	Second,
	Minute,
	Hour,
	Dom,
	Month,
	Dow,
}

@(private)
Field_Bounds :: struct {
	min_v:     int,
	max_v:     int,
	sweep_max: int,
}

@(private)
MONTH_NAMES := [12]string{"JAN", "FEB", "MAR", "APR", "MAY", "JUN", "JUL", "AUG", "SEP", "OCT", "NOV", "DEC"}

@(private)
DOW_NAMES := [7]string{"SUN", "MON", "TUE", "WED", "THU", "FRI", "SAT"}

@(private)
is_space :: proc(c: u8) -> bool {
	return c == ' ' || c == '\t' || c == '\n' || c == '\r'
}

@(private)
trim_space :: proc(s: string) -> string {
	a := 0
	b := len(s)
	for a < b && is_space(s[a]) {
		a += 1
	}
	for b > a && is_space(s[b - 1]) {
		b -= 1
	}
	return s[a:b]
}

@(private)
ascii_eqi :: proc(a, b: string) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i := 0; i < len(a); i += 1 {
		ca := a[i]
		cb := b[i]
		if ca >= 'A' && ca <= 'Z' {
			ca += 'a' - 'A'
		}
		if cb >= 'A' && cb <= 'Z' {
			cb += 'a' - 'A'
		}
		if ca != cb {
			return false
		}
	}
	return true
}

@(private)
bounds_for :: proc(kind: Field_Kind) -> Field_Bounds {
	switch kind {
	case .Second, .Minute:
		return Field_Bounds{min_v = 0, max_v = 59, sweep_max = 59}
	case .Hour:
		return Field_Bounds{min_v = 0, max_v = 23, sweep_max = 23}
	case .Dom:
		return Field_Bounds{min_v = 1, max_v = 31, sweep_max = 31}
	case .Month:
		return Field_Bounds{min_v = 1, max_v = 12, sweep_max = 12}
	case .Dow:
		return Field_Bounds{min_v = 0, max_v = 7, sweep_max = 6}
	}
	return Field_Bounds{}
}

@(private)
parse_number :: proc(tok: string) -> (int, Error) {
	if len(tok) == 0 {
		return 0, .Invalid_Number
	}
	val := 0
	for i := 0; i < len(tok); i += 1 {
		c := tok[i]
		if c < '0' || c > '9' {
			return 0, .Invalid_Number
		}
		if val > 100_000_000 {
			return 0, .Invalid_Number
		}
		val = val * 10 + int(c - '0')
	}
	return val, .None
}

@(private)
parse_name :: proc(tok: string, names: []string) -> (int, bool) {
	for name, idx in names {
		if ascii_eqi(tok, name) {
			return idx, true
		}
	}
	return 0, false
}

@(private)
parse_value :: proc(kind: Field_Kind, tok: string, b: Field_Bounds) -> (int, Error) {
	if len(tok) == 0 {
		return 0, .Invalid_Number
	}
	val := 0
	if tok[0] >= '0' && tok[0] <= '9' {
		n, err := parse_number(tok)
		if err != .None {
			return 0, err
		}
		val = n
	} else {
		switch kind {
		case .Month:
			idx, ok := parse_name(tok, MONTH_NAMES[:])
			if !ok {
				return 0, .Invalid_Number
			}
			val = idx + 1
		case .Dow:
			idx, ok := parse_name(tok, DOW_NAMES[:])
			if !ok {
				return 0, .Invalid_Number
			}
			val = idx
		case .Second, .Minute, .Hour, .Dom:
			return 0, .Invalid_Number
		}
	}
	if val < b.min_v || val > b.max_v {
		return 0, .Out_Of_Range
	}
	return val, .None
}

@(private)
parse_field_item :: proc(item: string, kind: Field_Kind, mask: ^u64) -> Error {
	b := bounds_for(kind)
	base := item
	step := 1
	has_step := false
	slash := -1
	for i := 0; i < len(item); i += 1 {
		if item[i] == '/' {
			if slash >= 0 {
				return .Invalid_Step
			}
			slash = i
		}
	}
	if slash >= 0 {
		has_step = true
		base = item[:slash]
		step_text := item[slash + 1:]
		if len(step_text) == 0 {
			return .Invalid_Step
		}
		s, err := parse_number(step_text)
		if err != .None || s <= 0 {
			return .Invalid_Step
		}
		step = s
	}
	if len(base) == 0 {
		return .Invalid_Number
	}
	lo, hi: int
	if base == "*" {
		lo = b.min_v
		hi = b.sweep_max
	} else {
		dash := -1
		for i := 0; i < len(base); i += 1 {
			if base[i] == '-' {
				if dash >= 0 {
					return .Invalid_Range
				}
				dash = i
			}
		}
		if dash >= 0 {
			if dash == 0 || dash == len(base) - 1 {
				return .Invalid_Range
			}
			l, lerr := parse_value(kind, base[:dash], b)
			if lerr != .None {
				return lerr
			}
			r, rerr := parse_value(kind, base[dash + 1:], b)
			if rerr != .None {
				return rerr
			}
			if l > r {
				return .Invalid_Range
			}
			lo = l
			hi = r
		} else {
			v, verr := parse_value(kind, base, b)
			if verr != .None {
				return verr
			}
			lo = v
			hi = v
			if has_step {
				hi = b.sweep_max
				if hi < lo {
					hi = lo
				}
			}
		}
	}
	for v := lo; v <= hi; v += step {
		idx := v
		if kind == .Dow {
			idx = v % 7
		}
		mask^ |= u64(1) << uint(idx)
	}
	return .None
}

@(private)
parse_field :: proc(text: string, kind: Field_Kind) -> (mask: u64, star: bool, err: Error) {
	if len(text) == 0 {
		return 0, false, .Invalid_Number
	}
	star = text[0] == '*'
	start := 0
	for i := 0; i <= len(text); i += 1 {
		if i == len(text) || text[i] == ',' {
			item := text[start:i]
			if err = parse_field_item(item, kind, &mask); err != .None {
				return 0, false, err
			}
			start = i + 1
		}
	}
	return mask, star, .None
}

@(private)
macro_expr :: proc(name: string) -> (string, bool) {
	if ascii_eqi(name, "@yearly") || ascii_eqi(name, "@annually") {
		return "0 0 1 1 *", true
	}
	if ascii_eqi(name, "@monthly") {
		return "0 0 1 * *", true
	}
	if ascii_eqi(name, "@weekly") {
		return "0 0 * * 0", true
	}
	if ascii_eqi(name, "@daily") || ascii_eqi(name, "@midnight") {
		return "0 0 * * *", true
	}
	if ascii_eqi(name, "@hourly") {
		return "0 * * * *", true
	}
	return "", false
}

@(private)
parse_internal :: proc(expr: string, with_seconds: bool) -> (Schedule, Error) {
	text := trim_space(expr)
	if len(text) == 0 {
		return {}, .Empty
	}
	if text[0] == '@' {
		body, ok := macro_expr(text)
		if !ok {
			return {}, .Invalid_Macro
		}
		return parse_internal(body, false)
	}
	tokens: [6]string
	count := 0
	i := 0
	for i < len(text) {
		for i < len(text) && is_space(text[i]) {
			i += 1
		}
		if i >= len(text) {
			break
		}
		start := i
		for i < len(text) && !is_space(text[i]) {
			i += 1
		}
		if count == 6 {
			return {}, .Invalid_Field_Count
		}
		tokens[count] = text[start:i]
		count += 1
	}
	expected := 5
	if with_seconds {
		expected = 6
	}
	if count != expected {
		return {}, .Invalid_Field_Count
	}
	out: Schedule
	offset := 0
	if with_seconds {
		sec, _, serr := parse_field(tokens[0], .Second)
		if serr != .None {
			return {}, serr
		}
		out.seconds = sec
		offset = 1
	} else {
		out.seconds = 1
	}
	minute, _, merr := parse_field(tokens[offset], .Minute)
	if merr != .None {
		return {}, merr
	}
	out.minutes = minute
	hour, _, herr := parse_field(tokens[offset + 1], .Hour)
	if herr != .None {
		return {}, herr
	}
	out.hours = u32(hour)
	dom, dom_star, derr := parse_field(tokens[offset + 2], .Dom)
	if derr != .None {
		return {}, derr
	}
	out.dom = u32(dom)
	month, _, moerr := parse_field(tokens[offset + 3], .Month)
	if moerr != .None {
		return {}, moerr
	}
	out.months = u16(month)
	dow, dow_star, dowerr := parse_field(tokens[offset + 4], .Dow)
	if dowerr != .None {
		return {}, dowerr
	}
	out.dow = u8(dow)
	out.dom_star = dom_star
	out.dow_star = dow_star
	return out, .None
}

// parse parses a 5-field cron expression or @macro.
@(require_results)
parse :: proc(expr: string) -> (Schedule, Error) {
	return parse_internal(expr, false)
}

// parse_with_seconds parses a 6-field (sec min hour dom month dow)
// expression or @macro.
@(require_results)
parse_with_seconds :: proc(expr: string) -> (Schedule, Error) {
	return parse_internal(expr, true)
}
