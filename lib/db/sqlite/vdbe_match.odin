// SQLite LIKE and GLOB pattern matchers.
package sqlite

@(private, require_results)
like_match :: proc(value, pattern: []u8, escape: u8, use_escape: bool) -> bool {
	si := 0
	pi := 0
	star_pi := -1
	star_si := 0
	for {
		if pi >= len(pattern) {
			if si >= len(value) {
				return true
			}
			if star_pi < 0 {
				return false
			}
			star_si += 1
			if star_si > len(value) {
				return false
			}
			si = star_si
			pi = star_pi
			continue
		}
		is_escaped := use_escape && pattern[pi] == escape
		if is_escaped {
			if pi + 1 >= len(pattern) {
				return false
			}
			ch := pattern[pi + 1]
			if si < len(value) && fold_ascii_byte(value[si]) == fold_ascii_byte(ch) {
				si += 1
				pi += 2
				continue
			}
			if star_pi < 0 {
				return false
			}
			star_si += 1
			if star_si > len(value) {
				return false
			}
			si = star_si
			pi = star_pi
			continue
		}
		pc := pattern[pi]
		if pc == '%' {
			pi += 1
			star_pi = pi
			star_si = si
			continue
		}
		if pc == '_' {
			if si < len(value) {
				si += 1
				pi += 1
				continue
			}
			if star_pi < 0 {
				return false
			}
			star_si += 1
			if star_si > len(value) {
				return false
			}
			si = star_si
			pi = star_pi
			continue
		}
		if si < len(value) && fold_ascii_byte(value[si]) == fold_ascii_byte(pc) {
			si += 1
			pi += 1
			continue
		}
		if star_pi < 0 {
			return false
		}
		star_si += 1
		if star_si > len(value) {
			return false
		}
		si = star_si
		pi = star_pi
	}
}

@(private, require_results)
glob_class_match :: proc(pattern: []u8, pi: int, ch: u8) -> (matched: bool, next_pi: int, ok: bool) {
	j := pi + 1
	if j >= len(pattern) {
		return false, pi, false
	}
	negate := false
	if pattern[j] == '^' {
		negate = true
		j += 1
	}
	found := false
	first := true
	for j < len(pattern) {
		if pattern[j] == ']' && !first {
			if negate {
				found = !found
			}
			return found, j + 1, true
		}
		first = false
		if j + 2 < len(pattern) && pattern[j + 1] == '-' && pattern[j + 2] != ']' {
			lo := pattern[j]
			hi := pattern[j + 2]
			if ch >= lo && ch <= hi {
				found = true
			}
			j += 3
		} else {
			if ch == pattern[j] {
				found = true
			}
			j += 1
		}
	}
	return false, pi, false
}

@(private, require_results)
glob_match :: proc(value, pattern: []u8) -> bool {
	si := 0
	pi := 0
	star_pi := -1
	star_si := 0
	for {
		if pi >= len(pattern) {
			if si >= len(value) {
				return true
			}
			if star_pi < 0 {
				return false
			}
			star_si += 1
			if star_si > len(value) {
				return false
			}
			si = star_si
			pi = star_pi
			continue
		}
		pc := pattern[pi]
		if pc == '*' {
			pi += 1
			star_pi = pi
			star_si = si
			continue
		}
		if pc == '?' {
			if si < len(value) {
				si += 1
				pi += 1
				continue
			}
		} else if pc == '[' {
			matched, next_pi, ok := glob_class_match(pattern, pi, value[si] if si < len(value) else 0)
			if ok && si < len(value) && matched {
				si += 1
				pi = next_pi
				continue
			}
		} else if si < len(value) && value[si] == pc {
			si += 1
			pi += 1
			continue
		}
		if star_pi < 0 {
			return false
		}
		star_si += 1
		if star_si > len(value) {
			return false
		}
		si = star_si
		pi = star_pi
	}
}
