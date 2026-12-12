// SubRip (SRT) subtitles: lenient reading, strict writing with CRLF.

package mux

// subs_parse_srt reads SubRip text into tidied cues.
subs_parse_srt :: proc(text: string, allocator := context.allocator) -> (subtitle: Subs_Subtitle, err: Error) {
	normalized, nerr := subs_normalize(text, allocator)
	if nerr != nil {
		return {}, nerr
	}
	defer destroy_dynamic(&normalized)
	normalized_text := string(normalized[:])
	lines, lerr := subs_split_lines(normalized_text, allocator)
	if lerr != nil {
		return {}, lerr
	}
	defer delete(lines, allocator)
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
	cursor := 0
	for cursor < len(lines) {
		line_text := lines[cursor]
		cursor += 1
		cue_start, cue_end, timing_ok := subs_timing(line_text)
		if !timing_ok {
			continue
		}
		raw_lines, rerr := make([dynamic]string, 0, 4, allocator)
		if rerr != nil {
			err = rerr
			return {}, err
		}
		for cursor < len(lines) {
			next_line := lines[cursor]
			_, _, next_is_timing := subs_timing(next_line)
			if len(subs_trim_space(next_line)) == 0 || next_is_timing {
				break
			}
			if aerr := safe_append(&raw_lines, next_line); aerr != nil {
				delete(raw_lines)
				err = aerr
				return {}, err
			}
			cursor += 1
		}
		// A cue number right before the next timing line is not text.
		if len(raw_lines) > 0 && cursor < len(lines) {
			last_line := raw_lines[len(raw_lines) - 1]
			if _, number_ok := subs_parse_u64_strict(subs_trim_space(last_line)); number_ok {
				_, _, following_is_timing := subs_timing(lines[cursor])
				if following_is_timing {
					if rerr2 := resize(&raw_lines, len(raw_lines) - 1); rerr2 != nil {
						delete(raw_lines)
						err = rerr2
						return {}, err
					}
				}
			}
		}
		joined_raw, jerr := subs_join_lines(raw_lines[:], 0, allocator)
		delete(raw_lines)
		if jerr != nil {
			err = jerr
			return {}, err
		}
		cue_text, serr := subs_plain(joined_raw, allocator)
		if len(joined_raw) > 0 {
			delete(joined_raw, allocator)
		}
		if serr != nil {
			err = serr
			return {}, err
		}
		cue_value := Subs_Cue{start = cue_start, end = cue_end, text = cue_text}
		if aerr := safe_append(&result_value.cues, cue_value); aerr != nil {
			if len(cue_text) > 0 {
				delete(cue_text, allocator)
			}
			err = aerr
			return {}, err
		}
	}
	if len(result_value.cues) == 0 && len(subs_trim_space(normalized_text)) > 0 {
		err = Mux_Error.Bad_Descriptor
		return {}, err
	}
	result_value = subs_tidy(result_value, allocator)
	return result_value, nil
}

subs_append_padded :: proc(out: ^[dynamic]byte, value: u64, width: int) -> Error {
	digits: [20]byte
	digit_count := 0
	v := value
	if v == 0 {
		digits[0] = '0'
		digit_count = 1
	}
	for v > 0 {
		digits[digit_count] = byte('0' + int(v % 10))
		digit_count += 1
		v /= 10
	}
	for _ in digit_count ..< width {
		if err := safe_append(out, byte('0')); err != nil {
			return err
		}
	}
	for digit_offset in 0 ..< digit_count {
		if err := safe_append(out, digits[digit_count - 1 - digit_offset]); err != nil {
			return err
		}
	}
	return nil
}

subs_stamp :: proc(out: ^[dynamic]byte, ms_value: u64) -> Error {
	if err := subs_append_padded(out, ms_value / 3_600_000, 2); err != nil {
		return err
	}
	if err := safe_append(out, byte(':')); err != nil {
		return err
	}
	if err := subs_append_padded(out, ms_value / 60_000 % 60, 2); err != nil {
		return err
	}
	if err := safe_append(out, byte(':')); err != nil {
		return err
	}
	if err := subs_append_padded(out, ms_value / 1000 % 60, 2); err != nil {
		return err
	}
	if err := safe_append(out, byte(',')); err != nil {
		return err
	}
	return subs_append_padded(out, ms_value % 1000, 3)
}

// subs_to_srt writes SRT text with CRLF line ends.
subs_to_srt :: proc(cues: []Subs_Cue, allocator := context.allocator) -> (text: string, err: Error) {
	out_values, aerr := make([dynamic]byte, 0, 256, allocator)
	if aerr != nil {
		return "", aerr
	}
	for cue_value, i in cues {
		if write_err := subs_append_padded(&out_values, u64(i) + 1, 1); write_err != nil {
			delete(out_values)
			return "", write_err
		}
		if write_err := safe_append_slice(&out_values, []byte{'\r', '\n'}); write_err != nil {
			delete(out_values)
			return "", write_err
		}
		if write_err := subs_stamp(&out_values, cue_value.start); write_err != nil {
			delete(out_values)
			return "", write_err
		}
		if write_err := safe_append_slice(&out_values, []byte{' ', '-', '-', '>', ' '}); write_err != nil {
			delete(out_values)
			return "", write_err
		}
		if write_err := subs_stamp(&out_values, cue_value.end); write_err != nil {
			delete(out_values)
			return "", write_err
		}
		if write_err := safe_append_slice(&out_values, []byte{'\r', '\n'}); write_err != nil {
			delete(out_values)
			return "", write_err
		}
		for text_byte in transmute([]byte)cue_value.text {
			out_byte := text_byte
			if out_byte == '\n' {
				if aerr2 := safe_append(&out_values, byte('\r')); aerr2 != nil {
					delete(out_values)
					return "", aerr2
				}
			}
			if aerr2 := safe_append(&out_values, out_byte); aerr2 != nil {
				delete(out_values)
				return "", aerr2
			}
		}
		if write_err := safe_append_slice(&out_values, []byte{'\r', '\n', '\r', '\n'}); write_err != nil {
			delete(out_values)
			return "", write_err
		}
	}
	return string(out_values[:]), nil
}