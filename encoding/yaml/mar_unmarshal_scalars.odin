// Fast paths for plain untagged scalar parsing in YAML unmarshal.
package yaml

import "core:strconv"

@(private, require_results)
mar_is_plain_scalar :: proc(u: ^Mar_Unmarshal_Ctx, node: Node_Id) -> (^Node, bool) {
	n := node_ptr(u.tree, node)
	if n.kind != .Scalar || len(n.tag) != 0 || (n.style_bits & 0x7) != 0 {
		return n, false
	}
	return n, true
}

@(private, require_results)
mar_parse_plain_i64 :: proc(s: string) -> (val: i64, pure: bool, overflow: bool) {
	if len(s) == 0 {
		return 0, false, false
	}
	i := 0
	neg := false
	if s[0] == '+' || s[0] == '-' {
		neg = s[0] == '-'
		i = 1
		if i >= len(s) {
			return 0, false, false
		}
	}
	if !is_digit(s[i]) {
		return 0, false, false
	}
	acc := u64(0)
	for i < len(s) {
		c := s[i]
		if !is_digit(c) {
			return 0, false, false
		}
		d := u64(c - '0')
		if acc > (max(u64) - d) / 10 {
			overflow = true
			acc = max(u64)
		} else {
			acc = acc * 10 + d
		}
		i += 1
	}
	if overflow {
		return 0, true, true
	}
	if neg {
		limit := u64(max(i64)) + 1
		if acc > limit {
			return 0, true, true
		}
		if acc == limit {
			return min(i64), true, false
		}
		return -i64(acc), true, false
	}
	if acc > u64(max(i64)) {
		return 0, true, true
	}
	return i64(acc), true, false
}

@(private, require_results)
mar_parse_plain_u64 :: proc(s: string) -> (val: u64, pure: bool, overflow: bool) {
	if len(s) == 0 || !is_digit(s[0]) {
		return 0, false, false
	}
	acc := u64(0)
	for i in 0 ..< len(s) {
		c := s[i]
		if !is_digit(c) {
			return 0, false, false
		}
		d := u64(c - '0')
		if acc > (max(u64) - d) / 10 {
			overflow = true
			acc = max(u64)
		} else {
			acc = acc * 10 + d
		}
	}
	return acc, true, overflow
}

@(private, require_results)
mar_parse_plain_f64 :: proc(s: string) -> (val: f64, pure: bool) {
	if len(s) == 0 {
		return 0, false
	}
	i := 0
	if s[0] == '+' || s[0] == '-' {
		i = 1
	}
	digits := 0
	dot := false
	exp := false
	for i < len(s) {
		c := s[i]
		if is_digit(c) {
			digits += 1
			i += 1
		} else if c == '.' && !dot && !exp {
			dot = true
			i += 1
		} else if (c == 'e' || c == 'E') && !exp && digits > 0 {
			exp = true
			i += 1
			if i < len(s) && (s[i] == '+' || s[i] == '-') {
				i += 1
			}
			if i >= len(s) || !is_digit(s[i]) {
				return 0, false
			}
		} else {
			return 0, false
		}
	}
	if digits == 0 {
		return 0, false
	}
	v, ok := strconv.parse_f64(s)
	if !ok {
		return 0, false
	}
	return v, true
}

