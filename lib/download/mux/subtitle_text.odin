// Cue text without markup and subtitle timestamps: WebVTT tags
// (<b>, <c.yellow>, <v Name>, karaoke times), SRT HTML-like tags and
// {\an8} overrides go; entities are decoded. Times are
// hh:mm:ss.ttt or mm:ss.ttt (also comma millis), strictly checked.

package mux

import "core:unicode/utf8"

// subs_plain strips markup from raw cue text and returns the cleaned
// lines joined by \n (trimmed, empty lines dropped). Owned result.
subs_plain :: proc(raw: string, allocator := context.allocator) -> (text: string, err: Error) {
	raw_bytes := transmute([]byte)raw
	stripped, serr := make([dynamic]byte, 0, len(raw_bytes), allocator)
	if serr != nil {
		return "", serr
	}
	defer destroy_dynamic(&stripped)
	index_at := 0
	for index_at < len(raw_bytes) {
		next_at := -1
		for i in index_at ..< len(raw_bytes) {
			if raw_bytes[i] == '<' || raw_bytes[i] == '{' {
				next_at = i
				break
			}
		}
		if next_at < 0 {
			if aerr := safe_append_slice(&stripped, raw_bytes[index_at:]); aerr != nil {
				return "", aerr
			}
			break
		}
		if aerr := safe_append_slice(&stripped, raw_bytes[index_at:next_at]); aerr != nil {
			return "", aerr
		}
		close_byte: byte = '}'
		if raw_bytes[next_at] == '<' {
			close_byte = '>'
		}
		// `{` only opens an override when it is `{\...}`; a lone
		// `<` similarly only counts when its close exists below.
		is_tag := raw_bytes[next_at] == '<' || (next_at + 1 < len(raw_bytes) && raw_bytes[next_at + 1] == '\\')
		close_at := -1
		for i in next_at ..< len(raw_bytes) {
			if raw_bytes[i] == close_byte {
				close_at = i
				break
			}
		}
		if is_tag && close_at >= 0 {
			index_at = close_at + 1
		} else {
			if aerr := safe_append(&stripped, raw_bytes[next_at]); aerr != nil {
				return "", aerr
			}
			index_at = next_at + 1
		}
	}
	decoded, derr := subs_decode_entities(string(stripped[:]), allocator)
	if derr != nil {
		return "", derr
	}
	defer if len(decoded) > 0 {
		delete(decoded, allocator)
	}
	// Trim each line, drop empties, join with \n.
	out_values, aerr2 := make([dynamic]byte, 0, len(decoded), allocator)
	if aerr2 != nil {
		return "", aerr2
	}
	line_start := 0
	first_line := true
	for line_index in 0 ..< len(decoded) + 1 {
		if line_index < len(decoded) && decoded[line_index] != '\n' {
			continue
		}
		line_text := decoded[line_start:line_index]
		line_start = line_index + 1
		trimmed := subs_trim_space(line_text)
		if len(trimmed) == 0 {
			continue
		}
		if !first_line {
			if aerr := safe_append(&out_values, byte('\n')); aerr != nil {
				delete(out_values)
				return "", aerr
			}
		}
		first_line = false
		if aerr := safe_append_slice(&out_values, transmute([]byte)trimmed); aerr != nil {
			delete(out_values)
			return "", aerr
		}
		if line_index >= len(decoded) {
			break
		}
	}
	return string(out_values[:]), nil
}

subs_trim_space :: proc(text: string) -> string {
	start := 0
	end := len(text)
	for start < end && subs_is_space(text[start]) {
		start += 1
	}
	for end > start && subs_is_space(text[end - 1]) {
		end -= 1
	}
	return text[start:end]
}

subs_is_space :: proc "contextless" (c: byte) -> bool {
	return c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\v' || c == '\f'
}

subs_decode_entities :: proc(text: string, allocator := context.allocator) -> (decoded: string, err: Error) {
	raw_bytes := transmute([]byte)text
	out_values, aerr := make([dynamic]byte, 0, len(raw_bytes), allocator)
	if aerr != nil {
		return "", aerr
	}
	index_at := 0
	for index_at < len(raw_bytes) {
		next_at := -1
		for i in index_at ..< len(raw_bytes) {
			if raw_bytes[i] == '&' {
				next_at = i
				break
			}
		}
		if next_at < 0 {
			if aerr2 := safe_append_slice(&out_values, raw_bytes[index_at:]); aerr2 != nil {
				delete(out_values)
				return "", aerr2
			}
			break
		}
		if aerr2 := safe_append_slice(&out_values, raw_bytes[index_at:next_at]); aerr2 != nil {
			delete(out_values)
			return "", aerr2
		}
		// Entity name up to ';' within 10 bytes after '&'.
		semi_at := -1
		for i in next_at + 1 ..< min(len(raw_bytes), next_at + 12) {
			if raw_bytes[i] == ';' {
				semi_at = i
				break
			}
		}
		decoded_rune, decoded_silent, entity_ok := rune(0), false, false
		if semi_at >= 0 {
			name := text[next_at + 1:semi_at]
			decoded_rune, decoded_silent, entity_ok = subs_entity_decode(name)
		}
		if entity_ok {
			if !decoded_silent {
				encoded, encoded_len := utf8.encode_rune(decoded_rune)
				if aerr2 := safe_append_slice(&out_values, encoded[:encoded_len]); aerr2 != nil {
					delete(out_values)
					return "", aerr2
				}
			}
			index_at = semi_at + 1
		} else {
			if aerr2 := safe_append(&out_values, byte('&')); aerr2 != nil {
				delete(out_values)
				return "", aerr2
			}
			index_at = next_at + 1
		}
	}
	return string(out_values[:]), nil
}

// subs_entity_decode decodes one named/numeric entity: (rune, silent, ok).
subs_entity_decode :: proc(name: string) -> (decoded: rune, silent: bool, ok: bool) {
	switch name {
	case "amp":
		return '&', false, true
	case "lt":
		return '<', false, true
	case "gt":
		return '>', false, true
	case "quot":
		return '"', false, true
	case "apos":
		return '\'', false, true
	case "lrm", "rlm":
		return 0, true, true
	}
	code_value: u64 = 0
	is_code := false
	if len(name) > 2 && name[0] == '#' && (name[1] == 'x' || name[1] == 'X') {
		for i in 2 ..< len(name) {
			c := name[i]
			digit: u64 = 0
			if c >= '0' && c <= '9' {
				digit = u64(c - '0')
			} else if c >= 'a' && c <= 'f' {
				digit = u64(c - 'a') + 10
			} else if c >= 'A' && c <= 'F' {
				digit = u64(c - 'A') + 10
			} else {
				return 0, false, false
			}
			next_value, mul_ok := checked_mul_u64(code_value, 16)
			if !mul_ok {
				return 0, false, false
			}
			next_value2, add_ok := checked_add_u64(next_value, digit)
			if !add_ok {
				return 0, false, false
			}
			code_value = next_value2
		}
		is_code = true
	} else if len(name) > 1 && name[0] == '#' {
		for i in 1 ..< len(name) {
			c := name[i]
			if c < '0' || c > '9' {
				return 0, false, false
			}
			next_value, mul_ok := checked_mul_u64(code_value, 10)
			if !mul_ok {
				return 0, false, false
			}
			next_value2, add_ok := checked_add_u64(next_value, u64(c - '0'))
			if !add_ok {
				return 0, false, false
			}
			code_value = next_value2
		}
		is_code = true
	}
	if !is_code || code_value > 0x10ffff || (code_value >= 0xd800 && code_value <= 0xdfff) {
		return 0, false, false
	}
	return rune(code_value), false, true
}

subs_parse_u64_strict :: proc(text: string) -> (value: u64, ok: bool) {
	if len(text) == 0 {
		return 0, false
	}
	result: u64 = 0
	for i in 0 ..< len(text) {
		c := text[i]
		if c < '0' || c > '9' {
			return 0, false
		}
		next_value, mul_ok := checked_mul_u64(result, 10)
		if !mul_ok {
			return 0, false
		}
		next_value2, add_ok := checked_add_u64(next_value, u64(c - '0'))
		if !add_ok {
			return 0, false
		}
		result = next_value2
	}
	return result, true
}

// subs_time parses hh:mm:ss.ttt or mm:ss.ttt (also comma millis) to ms.
// Hours are unbounded in the file; an overflow is not a time.
subs_time :: proc(text: string) -> (ms: u64, ok: bool) {
	trimmed := subs_trim_space(text)
	split_at := -1
	for i in 0 ..< len(trimmed) {
		if trimmed[i] == '.' || trimmed[i] == ',' {
			split_at = i
		}
	}
	if split_at < 0 {
		return 0, false
	}
	clock_text := trimmed[:split_at]
	millis_text := trimmed[split_at + 1:]
	if len(millis_text) != 3 {
		return 0, false
	}
	millis_value, millis_ok := subs_parse_u64_strict(millis_text)
	if !millis_ok {
		return 0, false
	}
	parts: [3]string
	part_count := 0
	part_start := 0
	for i in 0 ..< len(clock_text) + 1 {
		if i < len(clock_text) && clock_text[i] != ':' {
			continue
		}
		if part_count >= 3 {
			return 0, false
		}
		parts[part_count] = clock_text[part_start:i]
		part_count += 1
		part_start = i + 1
	}
	hours_value: u64 = 0
	minutes_text := ""
	seconds_text := ""
	if part_count == 3 {
		hours_parsed, hours_ok := subs_parse_u64_strict(parts[0])
		if !hours_ok {
			return 0, false
		}
		hours_value = hours_parsed
		minutes_text = parts[1]
		seconds_text = parts[2]
	} else if part_count == 2 {
		minutes_text = parts[0]
		seconds_text = parts[1]
	} else {
		return 0, false
	}
	minutes_value, minutes_ok := subs_parse_u64_strict(minutes_text)
	seconds_value, seconds_ok := subs_parse_u64_strict(seconds_text)
	if !minutes_ok || !seconds_ok || minutes_value > 59 || seconds_value > 59 {
		return 0, false
	}
	step1, ok1 := checked_mul_u64(hours_value, 60)
	if !ok1 {
		return 0, false
	}
	step2, ok2 := checked_add_u64(step1, minutes_value)
	if !ok2 {
		return 0, false
	}
	step3, ok3 := checked_mul_u64(step2, 60)
	if !ok3 {
		return 0, false
	}
	step4, ok4 := checked_add_u64(step3, seconds_value)
	if !ok4 {
		return 0, false
	}
	step5, ok5 := checked_mul_u64(step4, 1000)
	if !ok5 {
		return 0, false
	}
	step6, ok6 := checked_add_u64(step5, millis_value)
	if !ok6 {
		return 0, false
	}
	return step6, true
}

// subs_timing parses `start --> end [settings]`.
subs_timing :: proc(line: string) -> (start: u64, end: u64, ok: bool) {
	arrow_at := -1
	for i in 0 ..< len(line) - 2 {
		if line[i] == '-' && line[i + 1] == '-' && line[i + 2] == '>' {
			arrow_at = i
			break
		}
	}
	if arrow_at < 0 {
		return 0, 0, false
	}
	start_text := line[:arrow_at]
	rest := line[arrow_at + 3:]
	rest = subs_trim_space(rest)
	end_end := 0
	for end_end < len(rest) && !subs_is_space(rest[end_end]) {
		end_end += 1
	}
	if end_end == 0 {
		return 0, 0, false
	}
	start_value, start_ok := subs_time(start_text)
	end_value, end_ok := subs_time(rest[:end_end])
	if !start_ok || !end_ok {
		return 0, 0, false
	}
	return start_value, end_value, true
}