// Timed text and the non-overlapping timeline a text track needs,
// plus WebVTT and SRT readers (HLS, YouTube, page tracks).

package mux

subs_normalize :: proc(text: string, allocator := context.allocator) -> (normalized: [dynamic]byte, err: Error) {
	raw_bytes := transmute([]byte)text
	start_at := 0
	if len(raw_bytes) >= 3 && raw_bytes[0] == 0xef && raw_bytes[1] == 0xbb && raw_bytes[2] == 0xbf {
		start_at = 3
	}
	out_values, aerr := make([dynamic]byte, 0, len(raw_bytes), allocator)
	if aerr != nil {
		return {}, aerr
	}
	i := start_at
	for i < len(raw_bytes) {
		if raw_bytes[i] == '\r' {
			if aerr2 := safe_append(&out_values, byte('\n')); aerr2 != nil {
				delete(out_values)
				return {}, aerr2
			}
			if i + 1 < len(raw_bytes) && raw_bytes[i + 1] == '\n' {
				i += 2
			} else {
				i += 1
			}
			continue
		}
		if aerr2 := safe_append(&out_values, raw_bytes[i]); aerr2 != nil {
			delete(out_values)
			return {}, aerr2
		}
		i += 1
	}
	return out_values, nil
}

subs_timestamp_map_parse :: proc(line: string) -> (map_value: Subs_Timestamp_Map, ok: bool) {
	prefix := "X-TIMESTAMP-MAP="
	if len(line) < len(prefix) || line[:len(prefix)] != prefix {
		return {}, false
	}
	value_text := line[len(prefix):]
	var_local: Maybe(u64)
	var_mpegts: Maybe(u64)
	part_start := 0
	for part_index in 0 ..< len(value_text) + 1 {
		if part_index < len(value_text) && value_text[part_index] != ',' {
			continue
		}
		part := value_text[part_start:part_index]
		part_start = part_index + 1
		colon_at := -1
		for i in 0 ..< len(part) {
			if part[i] == ':' {
				colon_at = i
				break
			}
		}
		if colon_at < 0 {
			return {}, false
		}
		key_text := subs_trim_space(part[:colon_at])
		value_part := part[colon_at + 1:]
		if key_text == "LOCAL" {
			parsed_value, parsed_ok := subs_time(value_part)
			if parsed_ok {
				var_local = parsed_value
			} else {
				var_local = nil
			}
		} else if key_text == "MPEGTS" {
			parsed_value, parsed_ok := subs_parse_u64_strict(subs_trim_space(value_part))
			if parsed_ok {
				var_mpegts = parsed_value
			} else {
				var_mpegts = nil
			}
		}
		if part_index >= len(value_text) {
			break
		}
	}
	if var_local == nil || var_mpegts == nil {
		return {}, false
	}
	return Subs_Timestamp_Map{local = var_local.(u64), mpegts = var_mpegts.(u64)}, true
}

subs_split_lines :: proc(text: string, allocator := context.allocator) -> (lines: []string, err: Error) {
	count := 1
	for i in 0 ..< len(text) {
		if text[i] == '\n' {
			count += 1
		}
	}
	out_lines, aerr := make([]string, count, allocator)
	if aerr != nil {
		return nil, aerr
	}
	line_index := 0
	line_start := 0
	for i in 0 ..< len(text) + 1 {
		if i < len(text) && text[i] != '\n' {
			continue
		}
		out_lines[line_index] = text[line_start:i]
		line_index += 1
		line_start = i + 1
	}
	return out_lines, nil
}

// subs_parse_vtt reads WebVTT text into tidied cues with its
// X-TIMESTAMP-MAP if any. YouTube rolling captions lose repeats.
subs_parse_vtt :: proc(text: string, allocator := context.allocator) -> (subtitle: Subs_Subtitle, err: Error) {
	normalized, nerr := subs_normalize(text, allocator)
	if nerr != nil {
		return {}, nerr
	}
	defer destroy_dynamic(&normalized)
	normalized_text := string(normalized[:])
	// Blocks separated by blank lines, trimmed of surrounding \n.
	blocks, berr := make([dynamic]string, 0, 16, allocator)
	if berr != nil {
		return {}, berr
	}
	defer {
		if cap(blocks) > 0 {
			delete(blocks)
		}
	}
	block_start := 0
	block_index := 0
	for block_index <= len(normalized_text) {
		is_separator := false
		block_end := block_index
		if block_index + 1 < len(normalized_text) && normalized_text[block_index] == '\n' && normalized_text[block_index + 1] == '\n' {
			is_separator = true
			block_end = block_index
		}
		if block_index == len(normalized_text) {
			is_separator = true
			block_end = block_index
		}
		if !is_separator {
			block_index += 1
			continue
		}
		block_text := normalized_text[block_start:block_end]
		block_start = block_end + 2
		start_trim := 0
		end_trim := len(block_text)
		for start_trim < end_trim && block_text[start_trim] == '\n' {
			start_trim += 1
		}
		for end_trim > start_trim && block_text[end_trim - 1] == '\n' {
			end_trim -= 1
		}
		trimmed_block := block_text[start_trim:end_trim]
		if len(trimmed_block) > 0 {
			if aerr := safe_append(&blocks, trimmed_block); aerr != nil {
				return {}, aerr
			}
		}
		if block_index >= len(normalized_text) {
			break
		}
		block_index += 1
		block_index += 1
	}
	if len(blocks) == 0 {
		return {}, Mux_Error.Bad_Descriptor
	}
	header_block := blocks[0]
	if len(header_block) < 6 || header_block[:6] != "WEBVTT" {
		return {}, Mux_Error.Bad_Descriptor
	}
	result_value := Subs_Subtitle{}
	cues, cerr := make([dynamic]Subs_Cue, 0, 16, allocator)
	if cerr != nil {
		err = cerr
		return {}, err
	}
	result_value.cues = cues
	defer {
		if err != nil {
			subs_free_cues(&result_value.cues, allocator)
		}
	}
	// Timestamp map from the header lines.
	header_lines, herr := subs_split_lines(header_block, allocator)
	if herr != nil {
		err = herr
		return {}, err
	}
	for header_line in header_lines {
		if map_value, map_ok := subs_timestamp_map_parse(header_line); map_ok {
			result_value.timestamp_map = map_value
		}
	}
	delete(header_lines, allocator)
	rolling := subs_contains(normalized_text, "><c>") || subs_contains(normalized_text, "<c> ")
	previous_lines, perr := make([dynamic]string, 0, 4, allocator)
	if perr != nil {
		err = perr
		return {}, err
	}
	defer {
		for previous_line in previous_lines {
			if len(previous_line) > 0 {
				delete(previous_line, allocator)
			}
		}
		if cap(previous_lines) > 0 {
			delete(previous_lines)
		}
	}
	for block_pos in 1 ..< len(blocks) {
		block_text := blocks[block_pos]
		if subs_starts_with(block_text, "NOTE") || subs_starts_with(block_text, "STYLE") || subs_starts_with(block_text, "REGION") {
			continue
		}
		block_lines, lerr := subs_split_lines(block_text, allocator)
		if lerr != nil {
			err = lerr
			return {}, err
		}
		cue_start: u64 = 0
		cue_end: u64 = 0
		text_first_line := -1
		if timing_start, timing_end, timing_ok := subs_timing(block_lines[0]); timing_ok {
			cue_start = timing_start
			cue_end = timing_end
			text_first_line = 1
		} else if len(block_lines) > 1 {
			if timing_start2, timing_end2, timing_ok2 := subs_timing(block_lines[1]); timing_ok2 {
				cue_start = timing_start2
				cue_end = timing_end2
				text_first_line = 2
			}
		}
		if text_first_line < 0 {
			delete(block_lines, allocator)
			continue
		}
		// Join the remaining lines and clean markup.
		raw_joined, jerr := subs_join_lines(block_lines, text_first_line, allocator)
		delete(block_lines, allocator)
		if jerr != nil {
			err = jerr
			return {}, err
		}
		shown_text, serr := subs_plain(raw_joined, allocator)
		if len(raw_joined) > 0 {
			delete(raw_joined, allocator)
		}
		if serr != nil {
			err = serr
			return {}, err
		}
		if !rolling {
			cue_value := Subs_Cue{start = cue_start, end = cue_end, text = shown_text}
			if aerr := safe_append(&result_value.cues, cue_value); aerr != nil {
				if len(shown_text) > 0 {
					delete(shown_text, allocator)
				}
				err = aerr
				return {}, err
			}
			continue
		}
		if cue_end >= cue_start && cue_end - cue_start < 50 {
			if len(shown_text) > 0 {
				delete(shown_text, allocator)
			}
			continue
		}
		// Rolling: keep only lines not seen in the previous cue.
		shown_lines, sherr := subs_split_lines(shown_text, allocator)
		if sherr != nil {
			if len(shown_text) > 0 {
				delete(shown_text, allocator)
			}
			err = sherr
			return {}, err
		}
		fresh_text, ferr := subs_join_fresh_lines(shown_lines, previous_lines[:], allocator)
		if ferr != nil {
			delete(shown_lines, allocator)
			if len(shown_text) > 0 {
				delete(shown_text, allocator)
			}
			err = ferr
			return {}, err
		}
		if len(fresh_text) > 0 {
			cue_value := Subs_Cue{start = cue_start, end = cue_end, text = fresh_text}
			if aerr := safe_append(&result_value.cues, cue_value); aerr != nil {
				delete(fresh_text, allocator)
				delete(shown_lines, allocator)
				if len(shown_text) > 0 {
					delete(shown_text, allocator)
				}
				err = aerr
				return {}, err
			}
		}
		// previous = all lines of this cue (owned copies).
		for previous_line in previous_lines {
			if len(previous_line) > 0 {
				delete(previous_line, allocator)
			}
		}
		clear(&previous_lines)
		for shown_line in shown_lines {
			cloned_line, cerr := strings_clone_view(shown_line, allocator)
			if cerr != nil {
				delete(shown_lines, allocator)
				if len(shown_text) > 0 {
					delete(shown_text, allocator)
				}
				err = cerr
				return {}, err
			}
			if aerr := safe_append(&previous_lines, cloned_line); aerr != nil {
				if len(cloned_line) > 0 {
					delete(cloned_line, allocator)
				}
				delete(shown_lines, allocator)
				if len(shown_text) > 0 {
					delete(shown_text, allocator)
				}
				err = aerr
				return {}, err
			}
		}
		delete(shown_lines, allocator)
		if len(shown_text) > 0 {
			delete(shown_text, allocator)
		}
	}
	result_value = subs_tidy(result_value, allocator)
	return result_value, nil
}

subs_contains :: proc(text: string, needle: string) -> bool {
	if len(needle) == 0 {
		return true
	}
	if len(text) < len(needle) {
		return false
	}
	for i in 0 ..= len(text) - len(needle) {
		if text[i:i + len(needle)] == needle {
			return true
		}
	}
	return false
}

subs_starts_with :: proc(text: string, prefix: string) -> bool {
	return len(text) >= len(prefix) && text[:len(prefix)] == prefix
}

subs_join_lines :: proc(lines: []string, first: int, allocator := context.allocator) -> (joined: string, err: Error) {
	total_len := 0
	for i in first ..< len(lines) {
		if i > first {
			total_len += 1
		}
		total_len += len(lines[i])
	}
	out_values, aerr := make([]byte, total_len, allocator)
	if aerr != nil {
		return "", aerr
	}
	pos := 0
	for i in first ..< len(lines) {
		if i > first {
			out_values[pos] = '\n'
			pos += 1
		}
		copy(out_values[pos:], transmute([]byte)lines[i])
		pos += len(lines[i])
	}
	return string(out_values), nil
}

subs_join_fresh_lines :: proc(lines: []string, previous: []string, allocator := context.allocator) -> (joined: string, err: Error) {
	total_len := 0
	fresh_count := 0
	for line_text in lines {
		seen_before := false
		for previous_line in previous {
			if previous_line == line_text {
				seen_before = true
			}
		}
		if !seen_before {
			if fresh_count > 0 {
				total_len += 1
			}
			total_len += len(line_text)
			fresh_count += 1
		}
	}
	if fresh_count == 0 {
		return "", nil
	}
	out_values, aerr := make([]byte, total_len, allocator)
	if aerr != nil {
		return "", aerr
	}
	pos := 0
	for line_text in lines {
		seen_before := false
		for previous_line in previous {
			if previous_line == line_text {
				seen_before = true
			}
		}
		if seen_before {
			continue
		}
		if pos > 0 {
			out_values[pos] = '\n'
			pos += 1
		}
		copy(out_values[pos:], transmute([]byte)line_text)
		pos += len(line_text)
	}
	return string(out_values), nil
}

// subs_parse reads a subtitle file of either format, told apart by
// its first line (WebVTT when it starts with WEBVTT, else SRT).
subs_parse :: proc(text: string, allocator := context.allocator) -> (subtitle: Subs_Subtitle, err: Error) {
	body_text := subs_trim_space(subs_strip_bom(text))
	if subs_starts_with(body_text, "WEBVTT") {
		return subs_parse_vtt(text, allocator)
	}
	return subs_parse_srt(text, allocator)
}

subs_strip_bom :: proc(text: string) -> string {
	if len(text) >= 3 && text[0] == '\xef' && text[1] == '\xbb' && text[2] == '\xbf' {
		return text[3:]
	}
	return text
}

