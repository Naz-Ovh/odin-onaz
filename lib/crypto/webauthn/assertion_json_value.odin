package webauthn

// Bounded strict JSON value skipping for unknown clientDataJSON fields.

@(private, require_results)
assertion_json_skip_string :: proc(src: []u8, start: int) -> (next: int, err: Assertion_Error) {
	if start < 0 || start >= len(src) || src[start] != '"' {
		return start, .Invalid_Client_Data
	}
	pos := start + 1
	for pos < len(src) {
		c := src[pos]
		if c == '"' {
			return pos + 1, .None
		}
		if c < 0x20 {
			return pos, .Invalid_Client_Data
		}
		if c != '\\' {
			pos += 1
			continue
		}
		pos += 1
		if pos >= len(src) {
			return pos, .Invalid_Client_Data
		}
		esc := src[pos]
		pos += 1
		switch esc {
		case '"', '\\', '/', 'b', 'f', 'n', 'r', 't':
		case 'u':
			unit, ok := assertion_json_hex4(src, pos)
			if !ok {
				return pos, .Invalid_Client_Data
			}
			pos += 4
			if unit >= 0xd800 && unit <= 0xdbff {
				if pos > len(src) || len(src) - pos < 6 ||
					src[pos] != '\\' || src[pos + 1] != 'u' {
					return pos, .Invalid_Client_Data
				}
				low, low_ok := assertion_json_hex4(src, pos + 2)
				if !low_ok || low < 0xdc00 || low > 0xdfff {
					return pos, .Invalid_Client_Data
				}
				pos += 6
			} else if unit >= 0xdc00 && unit <= 0xdfff {
				return pos, .Invalid_Client_Data
			}
		case:
			return pos, .Invalid_Client_Data
		}
	}
	return len(src), .Invalid_Client_Data
}

@(private, require_results)
assertion_json_skip_number :: proc(src: []u8, start: int) -> (next: int, err: Assertion_Error) {
	pos := start
	if pos < len(src) && src[pos] == '-' {
		pos += 1
	}
	if pos >= len(src) {
		return pos, .Invalid_Client_Data
	}
	if src[pos] == '0' {
		pos += 1
		if pos < len(src) && src[pos] >= '0' && src[pos] <= '9' {
			return pos, .Invalid_Client_Data
		}
	} else if src[pos] >= '1' && src[pos] <= '9' {
		pos += 1
		for pos < len(src) && src[pos] >= '0' && src[pos] <= '9' {
			pos += 1
		}
	} else {
		return pos, .Invalid_Client_Data
	}
	if pos < len(src) && src[pos] == '.' {
		pos += 1
		if pos >= len(src) || src[pos] < '0' || src[pos] > '9' {
			return pos, .Invalid_Client_Data
		}
		for pos < len(src) && src[pos] >= '0' && src[pos] <= '9' {
			pos += 1
		}
	}
	if pos < len(src) && (src[pos] == 'e' || src[pos] == 'E') {
		pos += 1
		if pos < len(src) && (src[pos] == '+' || src[pos] == '-') {
			pos += 1
		}
		if pos >= len(src) || src[pos] < '0' || src[pos] > '9' {
			return pos, .Invalid_Client_Data
		}
		for pos < len(src) && src[pos] >= '0' && src[pos] <= '9' {
			pos += 1
		}
	}
	return pos, .None
}

@(private, require_results)
assertion_json_skip_value :: proc(
	src: []u8,
	start: int,
	depth: int,
) -> (next: int, err: Assertion_Error) {
	if depth > ASSERTION_JSON_MAX_DEPTH {
		return start, .Invalid_Client_Data
	}
	pos := assertion_json_skip_ws(src, start)
	if pos >= len(src) {
		return pos, .Invalid_Client_Data
	}
	switch src[pos] {
	case '"':
		return assertion_json_skip_string(src, pos)
	case '{':
		pos = assertion_json_skip_ws(src, pos + 1)
		if pos < len(src) && src[pos] == '}' {
			return pos + 1, .None
		}
		for {
			pos = assertion_json_skip_ws(src, pos)
			if pos >= len(src) || src[pos] != '"' {
				return pos, .Invalid_Client_Data
			}
			pos, err = assertion_json_skip_string(src, pos)
			if err != .None {
				return pos, err
			}
			pos = assertion_json_skip_ws(src, pos)
			if pos >= len(src) || src[pos] != ':' {
				return pos, .Invalid_Client_Data
			}
			pos, err = assertion_json_skip_value(src, pos + 1, depth + 1)
			if err != .None {
				return pos, err
			}
			pos = assertion_json_skip_ws(src, pos)
			if pos >= len(src) {
				return pos, .Invalid_Client_Data
			}
			if src[pos] == ',' {
				pos += 1
				pos = assertion_json_skip_ws(src, pos)
				if pos < len(src) && src[pos] == '}' {
					return pos, .Invalid_Client_Data
				}
				continue
			}
			if src[pos] == '}' {
				return pos + 1, .None
			}
			return pos, .Invalid_Client_Data
		}
	case '[':
		pos = assertion_json_skip_ws(src, pos + 1)
		if pos < len(src) && src[pos] == ']' {
			return pos + 1, .None
		}
		for {
			pos, err = assertion_json_skip_value(src, pos, depth + 1)
			if err != .None {
				return pos, err
			}
			pos = assertion_json_skip_ws(src, pos)
			if pos >= len(src) {
				return pos, .Invalid_Client_Data
			}
			if src[pos] == ',' {
				pos += 1
				pos = assertion_json_skip_ws(src, pos)
				if pos < len(src) && src[pos] == ']' {
					return pos, .Invalid_Client_Data
				}
				continue
			}
			if src[pos] == ']' {
				return pos + 1, .None
			}
			return pos, .Invalid_Client_Data
		}
	case 't':
		if assertion_json_literal(src, pos, "true") {
			return pos + 4, .None
		}
	case 'f':
		if assertion_json_literal(src, pos, "false") {
			return pos + 5, .None
		}
	case 'n':
		if assertion_json_literal(src, pos, "null") {
			return pos + 4, .None
		}
	case '-', '0' ..= '9':
		return assertion_json_skip_number(src, pos)
	}
	return pos, .Invalid_Client_Data
}
