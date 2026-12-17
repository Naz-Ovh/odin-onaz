// Timed text and the non-overlapping timeline a text track needs.

package mux

// Subs_Cue is one subtitle: shown start..end (ms), plain text with
// \n between lines (markup already removed). text is owned.
Subs_Cue :: struct {
	start: u64,
	end:   u64,
	text:  string,
}

// Subs_Timestamp_Map is X-TIMESTAMP-MAP: the cue time `local` is
// shown when the MPEG-TS clock reads `mpegts` (90 kHz ticks).
Subs_Timestamp_Map :: struct {
	local:  u64,
	mpegts: u64,
}

// subs_timestamp_offset is ms to add to cue times for the TS clock.
subs_timestamp_offset :: proc(ts_map: ^Subs_Timestamp_Map) -> i64 {
	ms_value := i128(ts_map.mpegts / 90) - i128(ts_map.local)
	if ms_value > i128(max(i64)) {
		return max(i64)
	}
	if ms_value < i128(min(i64)) {
		return min(i64)
	}
	return i64(ms_value)
}

// Subs_Subtitle is a parsed subtitle file.
Subs_Subtitle :: struct {
	cues:          [dynamic]Subs_Cue,
	timestamp_map: Maybe(Subs_Timestamp_Map),
}

subs_free_cues :: proc(cues: ^[dynamic]Subs_Cue, allocator := context.allocator) {
	for cue in cues^ {
		if len(cue.text) > 0 {
			delete(cue.text, allocator)
		}
	}
	destroy_dynamic(cues)
}

subs_free_subtitle :: proc(subtitle: ^Subs_Subtitle, allocator := context.allocator) {
	subs_free_cues(&subtitle.cues, allocator)
}

subs_cue_less :: proc(a: Subs_Cue, b: Subs_Cue) -> bool {
	if a.start != b.start {
		return a.start < b.start
	}
	return a.end < b.end
}

// subs_tidy returns cues in time order, empty and zero-length dropped.
// Takes ownership of the input cues dynamic.
subs_tidy :: proc(subtitle_value: Subs_Subtitle, allocator := context.allocator) -> Subs_Subtitle {
	owned_subtitle := subtitle_value
	write_index := 0
	for read_index in 0 ..< len(owned_subtitle.cues) {
		cue_value := owned_subtitle.cues[read_index]
		if cue_value.end <= cue_value.start || len(subs_trim_space(cue_value.text)) == 0 {
			if len(cue_value.text) > 0 {
				delete(cue_value.text, allocator)
			}
			continue
		}
		owned_subtitle.cues[write_index] = cue_value
		write_index += 1
	}
	// Shrinking to the kept prefix cannot fail (capacity is kept).
	_ = resize(&owned_subtitle.cues, write_index)
	// Stable insertion sort by (start, end); cue counts are small here
	// and stability keeps same-time order as in Rust sort_by_key.
	for i in 1 ..< len(owned_subtitle.cues) {
		j := i
		for j > 0 && subs_cue_less(owned_subtitle.cues[j], owned_subtitle.cues[j - 1]) {
			owned_subtitle.cues[j - 1], owned_subtitle.cues[j] = owned_subtitle.cues[j], owned_subtitle.cues[j - 1]
			j -= 1
		}
	}
	return owned_subtitle
}

subs_saturating_add_signed :: proc "contextless" (value: u64, offset: i64) -> u64 {
	if offset >= 0 {
		sum, add_ok := checked_add_u64(value, u64(offset))
		if !add_ok {
			return max(u64)
		}
		return sum
	}
	magnitude := u64(-(offset + 1)) + 1
	if value >= magnitude {
		return value - magnitude
	}
	return 0
}

// subs_shifted moves every cue by offset ms; cues ending at or before
// 0 are dropped, ones starting before 0 begin at 0. Takes ownership.
subs_shifted :: proc(subtitle_value: Subs_Subtitle, offset: i64, allocator := context.allocator) -> Subs_Subtitle {
	owned_subtitle := subtitle_value
	write_index := 0
	for read_index in 0 ..< len(owned_subtitle.cues) {
		cue_value := owned_subtitle.cues[read_index]
		new_end := subs_saturating_add_signed(cue_value.end, offset)
		if new_end == 0 {
			if len(cue_value.text) > 0 {
				delete(cue_value.text, allocator)
			}
			continue
		}
		cue_value.start = subs_saturating_add_signed(cue_value.start, offset)
		cue_value.end = new_end
		owned_subtitle.cues[write_index] = cue_value
		write_index += 1
	}
	_ = resize(&owned_subtitle.cues, write_index)
	return owned_subtitle
}

// Subs_Segment is one run of the non-overlapping timeline.
Subs_Segment :: struct {
	start: u64,
	end:   u64,
	text:  string,
}

free_subs_segments :: proc(segments: ^[dynamic]Subs_Segment, allocator := context.allocator) {
	for segment in segments^ {
		if len(segment.text) > 0 {
			delete(segment.text, allocator)
		}
	}
	destroy_dynamic(segments)
}

// subs_segments builds the timeline without overlaps: edges from every
// cue start/end (cut at limit), cues on screen together joined by \n,
// adjacent identical runs merged. Gaps are left out.
subs_segments :: proc(cues: []Subs_Cue, limit: u64, allocator := context.allocator) -> (segments: [dynamic]Subs_Segment, err: Error) {
	edges, eerr := make([]u64, 2 * len(cues), allocator)
	if eerr != nil {
		return {}, eerr
	}
	defer delete(edges, allocator)
	for cue_value, i in cues {
		edges[2 * i] = min(cue_value.start, limit)
		edges[2 * i + 1] = min(cue_value.end, limit)
	}
	// Insertion sort (2n edges, subtitle files are small) + dedup.
	for i in 1 ..< len(edges) {
		j := i
		for j > 0 && edges[j - 1] > edges[j] {
			edges[j - 1], edges[j] = edges[j], edges[j - 1]
			j -= 1
		}
	}
	unique_count := 0
	for i in 0 ..< len(edges) {
		if i == 0 || edges[i] != edges[i - 1] {
			edges[unique_count] = edges[i]
			unique_count += 1
		}
	}
	out_values, oerr := make([dynamic]Subs_Segment, 0, 16, allocator)
	if oerr != nil {
		return {}, oerr
	}
	for edge_index in 0 ..< unique_count - 1 {
		from_value := edges[edge_index]
		to_value := edges[edge_index + 1]
		joined, jerr := subs_join_active(cues, from_value, to_value, allocator)
		if jerr != nil {
			free_subs_segments(&out_values, allocator)
			return {}, jerr
		}
		if len(joined) == 0 {
			continue
		}
		if len(out_values) > 0 {
			last_index := len(out_values) - 1
			last_segment := &out_values[last_index]
			if last_segment.end == from_value && last_segment.text == joined {
				last_segment.end = to_value
				if len(joined) > 0 {
					delete(joined, allocator)
				}
				continue
			}
		}
		new_segment := Subs_Segment{start = from_value, end = to_value, text = joined}
		if aerr := safe_append(&out_values, new_segment); aerr != nil {
			if len(joined) > 0 {
				delete(joined, allocator)
			}
			free_subs_segments(&out_values, allocator)
			return {}, aerr
		}
	}
	return out_values, nil
}

subs_join_active :: proc(cues: []Subs_Cue, from_value: u64, to_value: u64, allocator := context.allocator) -> (joined: string, err: Error) {
	total_len := 0
	active_count := 0
	for cue_value in cues {
		if cue_value.start <= from_value && cue_value.end >= to_value {
			if active_count > 0 {
				total_len += 1
			}
			total_len += len(cue_value.text)
			active_count += 1
		}
	}
	if active_count == 0 {
		return "", nil
	}
	out_values, aerr := make([]byte, total_len, allocator)
	if aerr != nil {
		return "", aerr
	}
	pos := 0
	first := true
	for cue_value in cues {
		if cue_value.start <= from_value && cue_value.end >= to_value {
			if !first {
				out_values[pos] = '\n'
				pos += 1
			}
			first = false
			copy(out_values[pos:], transmute([]byte)cue_value.text)
			pos += len(cue_value.text)
		}
	}
	return string(out_values), nil
}

