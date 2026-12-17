package glob

@(private)
fold_ascii :: #force_inline proc(c: u8, ci: bool) -> u8 {
	if ci && c >= 'A' && c <= 'Z' {
		return c + 32
	}
	return c
}

@(private)
class_next_char :: #force_inline proc(v: ^Pattern_View, i, end: int) -> (ch: u8, next: int) {
	c := pv_at(v, i)
	if c == '\\' && i + 1 < end {
		return pv_at(v, i + 1), i + 2
	}
	return c, i + 1
}

@(private)
match_class :: proc(v: ^Pattern_View, open, end: int, ch: u8, opts: Options) -> (matched: bool, next: int, ok: bool) {
	i := open + 1
	neg := false
	if i < end && (pv_at(v, i) == '!' || pv_at(v, i) == '^') {
		neg = true
		i += 1
	}
	hit := false
	first := true
	fch := fold_ascii(ch, opts.case_insensitive)
	for i < end {
		c := pv_at(v, i)
		if c == ']' && !first {
			if neg {
				return !hit, i + 1, true
			}
			return hit, i + 1, true
		}
		first = false
		lo, ni := class_next_char(v, i, end)
		i = ni
		if i < end && pv_at(v, i) == '-' && i + 1 < end && pv_at(v, i + 1) != ']' {
			hi, hi_next := class_next_char(v, i + 1, end)
			i = hi_next
			flo := fold_ascii(lo, opts.case_insensitive)
			fhi := fold_ascii(hi, opts.case_insensitive)
			if flo <= fch && fch <= fhi {
				hit = true
			}
			continue
		}
		if fold_ascii(lo, opts.case_insensitive) == fch {
			hit = true
		}
	}
	return false, end, false
}

@(private)
match_class_str :: proc(pat: string, open: int, ch: u8, opts: Options) -> (matched: bool, next: int, ok: bool) {
	i := open + 1
	n := len(pat)
	neg := false
	if i < n && (pat[i] == '!' || pat[i] == '^') {
		neg = true
		i += 1
	}
	hit := false
	first := true
	fch := fold_ascii(ch, opts.case_insensitive)
	ci := opts.case_insensitive
	for i < n {
		c := pat[i]
		if c == ']' && !first {
			if neg {
				return !hit, i + 1, true
			}
			return hit, i + 1, true
		}
		first = false
		lo := c
		i += 1
		if c == '\\' && i < n {
			lo = pat[i]
			i += 1
		}
		if i < n && pat[i] == '-' && i + 1 < n && pat[i + 1] != ']' {
			i += 1
			hi := pat[i]
			i += 1
			if hi == '\\' && i < n {
				hi = pat[i]
				i += 1
			}
			flo := fold_ascii(lo, ci)
			fhi := fold_ascii(hi, ci)
			if flo <= fch && fch <= fhi {
				hit = true
			}
			continue
		}
		if fold_ascii(lo, ci) == fch {
			hit = true
		}
	}
	return false, n, false
}

@(private)
match_segment_str :: proc(pat, seg: string, opts: Options) -> bool {
	pi := 0
	si := 0
	plen := len(pat)
	slen := len(seg)
	star_pi := -1
	star_si := 0
	ci := opts.case_insensitive
	for si < slen {
		if pi < plen {
			c := pat[pi]
			if c == '*' {
				for pi < plen && pat[pi] == '*' {
					pi += 1
				}
				star_pi = pi
				star_si = si
				continue
			}
			matched := false
			next_pi := pi + 1
			switch c {
			case '?':
				matched = true
			case '[':
				m, np, ok := match_class_str(pat, pi, seg[si], opts)
				matched = ok && m
				next_pi = np
			case '\\':
				if pi + 1 < plen {
					matched = fold_ascii(pat[pi + 1], ci) == fold_ascii(seg[si], ci)
					next_pi = pi + 2
				}
			case:
				matched = fold_ascii(c, ci) == fold_ascii(seg[si], ci)
			}
			if matched {
				pi = next_pi
				si += 1
				continue
			}
		}
		if star_pi >= 0 {
			star_si += 1
			si = star_si
			pi = star_pi
			continue
		}
		return false
	}
	for pi < plen && pat[pi] == '*' {
		pi += 1
	}
	return pi == plen
}

@(private)
match_segment :: proc(v: ^Pattern_View, pstart, pend: int, seg: string, opts: Options) -> bool {
	if v.count == 1 {
		return match_segment_str(v.parts[0][pstart:pend], seg, opts)
	}
	pi := pstart
	si := 0
	star_pi := -1
	star_si := 0
	for si < len(seg) {
		if pi < pend {
			c := pv_at(v, pi)
			if c == '*' {
				for pi < pend && pv_at(v, pi) == '*' {
					pi += 1
				}
				star_pi = pi
				star_si = si
				continue
			}
			matched := false
			next_pi := pi + 1
			switch c {
			case '?':
				matched = true
			case '[':
				m, np, ok := match_class(v, pi, pend, seg[si], opts)
				matched = ok && m
				next_pi = np
			case '\\':
				if pi + 1 < pend {
					matched = fold_ascii(pv_at(v, pi + 1), opts.case_insensitive) == fold_ascii(seg[si], opts.case_insensitive)
					next_pi = pi + 2
				}
			case:
				matched = fold_ascii(c, opts.case_insensitive) == fold_ascii(seg[si], opts.case_insensitive)
			}
			if matched {
				pi = next_pi
				si += 1
				continue
			}
		}
		if star_pi >= 0 {
			star_si += 1
			si = star_si
			pi = star_pi
			continue
		}
		return false
	}
	for pi < pend && pv_at(v, pi) == '*' {
		pi += 1
	}
	return pi == pend
}

@(private)
pv_is_double_star :: #force_inline proc(v: ^Pattern_View, start, end: int) -> bool {
	return end - start == 2 && pv_at(v, start) == '*' && pv_at(v, start + 1) == '*'
}

@(private)
match_segments :: proc(v: ^Pattern_View, path: string, opts: Options) -> bool {
	p_cur := 0
	s_cur := 0
	has_star := false
	star_p := -1
	star_s := -1
	for {
		p_has := p_cur >= 0
		pseg: Seg
		if p_has {
			pseg = pv_next_seg(v, p_cur)
		}
		s_has := s_cur >= 0
		sseg: Seg
		if s_has {
			sseg = path_next_seg(path, s_cur, opts)
		}

		if s_has && p_has {
			if pv_is_double_star(v, pseg.start, pseg.end) {
				has_star = true
				star_p = pseg.next
				star_s = s_cur
				p_cur = pseg.next
				continue
			}
			if match_segment(v, pseg.start, pseg.end, path[sseg.start:sseg.end], opts) {
				p_cur = pseg.next
				s_cur = sseg.next
				continue
			}
		} else if !s_has {
			if !p_has {
				return true
			}
			if pv_is_double_star(v, pseg.start, pseg.end) {
				if pseg.next < 0 {
					return false
				}
				p_cur = pseg.next
				continue
			}
			return false
		}

		if has_star && star_s >= 0 {
			consumed := path_next_seg(path, star_s, opts)
			if consumed.ok {
				if consumed.next < 0 {
					star_s = -1
					s_cur = -1
				} else {
					star_s = consumed.next
					s_cur = consumed.next
				}
				p_cur = star_p
				continue
			}
		}
		return false
	}
}

@(private)
find_brace_open :: proc(v: ^Pattern_View, opts: Options) -> int {
	if !opts.allow_braces {
		return -1
	}
	if v.count == 1 {
		s := v.parts[0]
		i := 0
		for i < len(s) {
			c := s[i]
			switch c {
			case '\\':
				i += 2
			case '[':
				i += 1
				if i < len(s) && (s[i] == '!' || s[i] == '^') {
					i += 1
				}
				first := true
				for i < len(s) {
					if s[i] == '\\' {
						i += 2
						continue
					}
					if s[i] == ']' && !first {
						i += 1
						break
					}
					first = false
					i += 1
				}
			case '{':
				return i
			case:
				i += 1
			}
		}
		return -1
	}
	i := 0
	for i < v.total {
		c := pv_at(v, i)
		switch c {
		case '\\':
			i += 2
		case '[':
			i = pv_skip_class(v, i, v.total)
		case '{':
			return i
		case:
			i += 1
		}
	}
	return -1
}

@(private)
find_brace_close :: proc(v: ^Pattern_View, open: int) -> int {
	depth := 1
	i := open + 1
	for i < v.total {
		c := pv_at(v, i)
		switch c {
		case '\\':
			i += 2
		case '[':
			i = pv_skip_class(v, i, v.total)
		case '{':
			depth += 1
			i += 1
		case '}':
			depth -= 1
			if depth == 0 {
				return i
			}
			i += 1
		case:
			i += 1
		}
	}
	return -1
}

@(private)
match_brace_alt :: proc(v: ^Pattern_View, open, close, alt_start, alt_end: int, path: string, opts: Options) -> (bool, Error) {
	child: Pattern_View = ---
	child.count = 0
	child.total = 0
	if !pv_append_range(&child, v, 0, open) {
		return false, .Too_Many_Braces
	}
	if !pv_append_range(&child, v, alt_start, alt_end) {
		return false, .Too_Many_Braces
	}
	if !pv_append_range(&child, v, close + 1, v.total) {
		return false, .Too_Many_Braces
	}
	return match_expanded(&child, path, opts)
}

@(private)
match_expanded :: proc(v: ^Pattern_View, path: string, opts: Options) -> (bool, Error) {
	open := find_brace_open(v, opts)
	if open < 0 {
		return match_segments(v, path, opts), .None
	}
	close := find_brace_close(v, open)
	if close < 0 {
		return false, .Unclosed_Brace
	}
	alt_start := open + 1
	nest := 0
	i := open + 1
	for {
		if i >= close {
			matched, err := match_brace_alt(v, open, close, alt_start, close, path, opts)
			if err != .None || matched {
				return matched, err
			}
			return false, .None
		}
		c := pv_at(v, i)
		if c == '\\' {
			i += 2
			continue
		}
		if c == '[' {
			i = pv_skip_class(v, i, close)
			continue
		}
		if c == '{' {
			nest += 1
			i += 1
			continue
		}
		if c == '}' {
			if nest > 0 {
				nest -= 1
			}
			i += 1
			continue
		}
		if c == ',' && nest == 0 {
			matched, err := match_brace_alt(v, open, close, alt_start, i, path, opts)
			if err != .None || matched {
				return matched, err
			}
			alt_start = i + 1
		}
		i += 1
	}
}

@(private)
match_validated :: proc(pattern, path: string, opts: Options) -> (bool, Error) {
	view := pv_make(pattern)
	return match_expanded(&view, path, opts)
}

// match reports whether path matches pattern in linear time without allocating.
match :: proc(pattern, path: string, opts := DEFAULT_OPTIONS) -> (matched: bool, err: Error) {
	err = validate(pattern, opts)
	if err != .None {
		return false, err
	}
	temp: Pattern = ---
	temp.pattern = pattern
	temp.opts = opts
	temp.literal = ""
	temp.pre_prefix = ""
	temp.pre_suffix = ""
	classify_pattern(&temp)
	return pattern_match(&temp, path), .None
}
