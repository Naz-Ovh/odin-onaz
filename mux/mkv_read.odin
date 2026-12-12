// The index pass: walk the elements, read the track list and every
// block's header (24 bytes per frame kept). The reader walks elements
// flat, entering Segment and Cluster instead of skipping them, so
// unknown sizes, segments after a sized Segment, and repeated init
// segments (DASH parts through one concat input) all work.

package mux


// mkv_read reads the tracks of want kinds of a Matroska/WebM input.
mkv_read :: proc(input: Input, input_index: int, want: []Kind, allocator := context.allocator) -> (tracks: [dynamic]Mkv_Track, warnings: Mux_Warnings, err: Error) {
	return mkv_read_with(input, input_index, want, nil, allocator)
}

// mkv_read_with also reports how far it has read through position
// (when non-nil) at every block. A header error after the track list
// stops the read there with a Table_Truncated warning, as Rust logs
// and stops; before the track list it is an error.
mkv_read_with :: proc(input: Input, input_index: int, want: []Kind, position: ^Index_Position, allocator := context.allocator) -> (tracks: [dynamic]Mkv_Track, warnings: Mux_Warnings, err: Error) {
	reader_value, rerr := concat_reader_open(input, allocator)
	if rerr != nil {
		return {}, warnings, rerr
	}
	total_len := reader_value.total
	stream_value := ebml_stream_new(reader_value, total_len)
	defer ebml_stream_close(&stream_value)
	scale_value: i64 = 1_000_000
	have_ebml := false
	have_info := false
	have_tracks := false
	parsed_tracks, perr := make([dynamic]Mkv_Parsed, 0, 4, allocator)
	if perr != nil {
		return {}, warnings, perr
	}
	defer {
		for i in 0 ..< len(parsed_tracks) {
			free_mkv_parsed(&parsed_tracks[i], allocator)
		}
		if cap(parsed_tracks) > 0 {
			delete(parsed_tracks)
		}
	}
	by_number, berr := make([dynamic]Mkv_Number_At, 0, 4, allocator)
	if berr != nil {
		return {}, warnings, berr
	}
	defer destroy_dynamic(&by_number)
	cluster_time: Maybe(i64)
	for {
		header_value, has_header, herr := ebml_stream_header(&stream_value)
		if herr != nil {
			if have_tracks {
				warnings_add(&warnings, Warning_Code.Table_Truncated, 1)
				break
			}
			return {}, warnings, herr
		}
		if !has_header {
			break
		}
		is_truncated_box, terr := mkv_is_truncated_box(&header_value, total_len, have_ebml, &warnings)
		if terr != nil {
			return {}, warnings, terr
		}
		if is_truncated_box {
			break
		}
		if header_value.id == EBML {
			if cerr := mkv_check_doc_type(&stream_value, &header_value, allocator); cerr != nil {
				return {}, warnings, cerr
			}
			have_ebml = true
		} else if header_value.id == SEGMENT {
			// Entered, not skipped: children follow.
		} else if header_value.id == CLUSTER {
			cluster_time = nil
		} else if header_value.id == TIMESTAMP {
			body_value, lerr := mkv_load(&stream_value, &header_value, allocator)
			if lerr != nil {
				return {}, warnings, lerr
			}
			fitted_time, ferr := mkv_fit_i64(ebml_uint(body_value))
			delete(body_value, allocator)
			if ferr != nil {
				return {}, warnings, ferr
			}
			cluster_time = fitted_time
		} else if header_value.id == INFO && !have_info {
			body_value, lerr := mkv_load(&stream_value, &header_value, allocator)
			if lerr != nil {
				return {}, warnings, lerr
			}
			elements, cerr := ebml_children(body_value, allocator)
			if cerr != nil {
				delete(body_value, allocator)
				return {}, warnings, cerr
			}
			scale_body, scale_found := ebml_find(elements[:], TIMESTAMP_SCALE)
			if scale_found {
				raw_scale := ebml_uint(scale_body)
				if raw_scale < 1 {
					raw_scale = 1
				}
				fitted_scale, ferr := mkv_fit_i64(raw_scale)
				delete(elements)
				delete(body_value, allocator)
				if ferr != nil {
					return {}, warnings, ferr
				}
				scale_value = fitted_scale
			} else {
				delete(elements)
				delete(body_value, allocator)
			}
			have_info = true
		} else if header_value.id == TRACKS && !have_tracks {
			body_value, lerr := mkv_load(&stream_value, &header_value, allocator)
			if lerr != nil {
				return {}, warnings, lerr
			}
			rerr2 := mkv_read_tracks(body_value, input_index, want, &parsed_tracks, &by_number, allocator)
			delete(body_value, allocator)
			if rerr2 != nil {
				return {}, warnings, rerr2
			}
			have_tracks = true
		} else if header_value.id == SIMPLE_BLOCK || header_value.id == BLOCK_GROUP {
			is_simple := header_value.id == SIMPLE_BLOCK
			size_maybe := header_value.size
			if size_maybe == nil {
				return {}, warnings, Mux_Error.Bad_Ebml_Size
			}
			block_size := size_maybe.(u64)
			if !have_tracks {
				return {}, warnings, Mux_Error.Missing_Box
			}
			if cluster_time == nil {
				return {}, warnings, Mux_Error.Missing_Box
			}
			block_value: Mkv_Block
			block_has := false
			extra_value: Mkv_Extra
			extra_has := false
			if is_simple {
				single_block, single_has, berr2 := mkv_read_block(&stream_value, header_value.body_pos, block_size, true)
				if berr2 != nil {
					return {}, warnings, berr2
				}
				block_value = single_block
				block_has = single_has
			} else {
				group_block, group_has, group_extra, group_extra_has, gerr := mkv_read_group(&stream_value, header_value.body_pos, block_size, allocator)
				if gerr != nil {
					return {}, warnings, gerr
				}
				block_value = group_block
				block_has = group_has
				extra_value = group_extra
				extra_has = group_extra_has
			}
			if block_has {
				if parsed_index, number_found := mkv_number_lookup(by_number[:], block_value.track_number); number_found {
					if aerr := mkv_add_frame(&parsed_tracks[parsed_index], &block_value, extra_value, extra_has, cluster_time.(i64), scale_value, allocator); aerr != nil {
						if extra_has {
							free_mkv_extra(&extra_value)
						}
						return {}, warnings, aerr
					}
				} else if extra_has {
					free_mkv_extra(&extra_value)
				}
			} else if extra_has {
				free_mkv_extra(&extra_value)
			}
			block_end, add_ok := checked_add_u64(header_value.body_pos, block_size)
			if !add_ok {
				return {}, warnings, Mux_Error.Overflow
			}
			if serr := ebml_stream_seek(&stream_value, block_end); serr != nil {
				return {}, warnings, serr
			}
			if position != nil {
				if perr2 := index_position_at(position, stream_value.pos); perr2 != nil {
					return {}, warnings, perr2
				}
			}
		} else if header_value.size != nil {
			block_end, add_ok := checked_add_u64(header_value.body_pos, header_value.size.(u64))
			if !add_ok {
				return {}, warnings, Mux_Error.Overflow
			}
			if serr := ebml_stream_seek(&stream_value, block_end); serr != nil {
				return {}, warnings, serr
			}
		} else {
			return {}, warnings, Mux_Error.Bad_Ebml_Size
		}
	}
	if !have_tracks {
		return {}, warnings, Mux_Error.Missing_Box
	}
	out_values, oerr := make([dynamic]Mkv_Track, 0, len(parsed_tracks), allocator)
	if oerr != nil {
		return {}, warnings, oerr
	}
	for i in 0 ..< len(parsed_tracks) {
		parsed_value := &parsed_tracks[i]
		if len(parsed_value.track.frames) == 0 {
			free_mkv_track(&parsed_value.track, allocator)
			parsed_value.track = {}
			continue
		}
		parsed_value.track.last_duration = mkv_last_duration(parsed_value)
		track_copy := parsed_value.track
		if aerr := safe_append(&out_values, track_copy); aerr != nil {
			// Parsed tracks still own everything (the copy above only
			// copied headers into the failed append's temp).
			free_tracks_partial_mkv(out_values, allocator)
			return {}, warnings, aerr
		}
		parsed_value.track = {}
	}
	return out_values, warnings, nil
}

free_tracks_partial_mkv :: proc(tracks: [dynamic]Mkv_Track, allocator := context.allocator) {
	for i in 0 ..< len(tracks) {
		free_mkv_track(&tracks[i], allocator)
	}
	if cap(tracks) > 0 {
		delete(tracks)
	}
}

// mkv_is_truncated_box: the first element must be EBML; an element
// (other than Segment/Cluster, which may be cut) ending past the file
// ends the read there with a Table_Truncated warning.
mkv_is_truncated_box :: proc(header: ^Ebml_Header, total_len: u64, have_ebml: bool, warnings: ^Mux_Warnings) -> (truncated: bool, err: Error) {
	if !have_ebml && header.id != EBML {
		return false, Mux_Error.Not_Matroska
	}
	size_maybe := header.size
	if size_maybe != nil {
		end_pos, add_ok := checked_add_u64(header.body_pos, size_maybe.(u64))
		if (!add_ok || end_pos > total_len) && header.id != SEGMENT && header.id != CLUSTER {
			warnings_add(warnings, Warning_Code.Table_Truncated, 1)
			return true, nil
		}
	}
	return false, nil
}

// Mkv_Block is a parsed block header.
Mkv_Block :: struct {
	track_number: u64,
	relative:     i16,
	frame:        Mkv_Frame,
	lace:         u32,
}

// mkv_add_frame adds one block's frame (and BlockGroup extra) to its
// track, timed from the cluster timestamp in nanoseconds.
mkv_add_frame :: proc(parsed: ^Mkv_Parsed, block: ^Mkv_Block, extra: Mkv_Extra, has_extra: bool, cluster_time: i64, scale_value: i64, allocator := context.allocator) -> Error {
	frame_value := block.frame
	// Saturating: a time past +-292 years clamps instead of wrapping.
	// Only timestamps are affected, never byte sizes or offsets.
	frame_value.time = saturating_mul_i64(saturating_add_i64(cluster_time, i64(block.relative)), scale_value)
	if has_extra {
		scaled_extra := mkv_extra_scaled(extra, scale_value)
		frame_value.flags |= FRAME_GROUP
		frame_index, ferr := fit_u32_from_u64(u64(len(parsed.track.frames)))
		if ferr != nil {
			free_mkv_extra(&scaled_extra)
			return ferr
		}
		extra_entry := Mkv_Extra_At{index = frame_index, extra = scaled_extra}
		if aerr := safe_append(&parsed.track.extras, extra_entry); aerr != nil {
			free_mkv_extra(&scaled_extra)
			return aerr
		}
	}
	if frame_value.flags & FRAME_LACING != 0 {
		parsed.track.lacing = true
	}
	parsed.last_lace = block.lace
	return safe_append(&parsed.track.frames, frame_value)
}

// mkv_last_duration is the duration of the last frame in ns: its
// BlockDuration, or DefaultDuration times the laced frames, or the
// step from the frame before. File durations saturate at i64::MAX
// (timestamps only, never byte sizes).
mkv_last_duration :: proc(parsed: ^Mkv_Parsed) -> i64 {
	frame_count := len(parsed.track.frames)
	if frame_count == 0 {
		return 0
	}
	last_index := frame_count - 1
	last_extra, extra_found := mkv_track_extra_at(&parsed.track, last_index)
	if extra_found && last_extra.duration != nil {
		duration_value := last_extra.duration.(u64)
		if duration_value > u64(max(i64)) {
			return max(i64)
		}
		return i64(duration_value)
	}
	if parsed.default_duration != nil {
		default_value := parsed.default_duration.(u64)
		if default_value > u64(max(i64)) {
			return saturating_mul_i64(max(i64), i64(max(parsed.last_lace, u32(1))))
		}
		return saturating_mul_i64(i64(default_value), i64(max(parsed.last_lace, u32(1))))
	}
	if last_index == 0 {
		return 0
	}
	step := saturating_sub_i64(parsed.track.frames[last_index].time, parsed.track.frames[last_index - 1].time)
	if step < 0 {
		return 0
	}
	return step
}

// mkv_read_block reads the header of a (Simple)Block whose body is at
// body_pos. has is always true on success (errors return err).
mkv_read_block :: proc(stream: ^Ebml_Stream, body_pos: u64, size: u64, simple: bool) -> (block: Mkv_Block, has: bool, err: Error) {
	if serr := ebml_stream_seek(stream, body_pos); serr != nil {
		return {}, false, serr
	}
	head: [13]byte
	head_count := 13
	if size < 13 {
		head_count = int(size)
	}
	if rerr := ebml_stream_read_exact(stream, head[:head_count]); rerr != nil {
		return {}, false, rerr
	}
	track_value, track_len, _, vint_ok := ebml_vint(head[:head_count])
	if !vint_ok {
		return {}, false, Mux_Error.Bad_Ebml_Id
	}
	if head_count < track_len + 3 {
		return {}, false, Mux_Error.Truncated
	}
	relative_value := i16((u16(head[track_len]) << 8) | u16(head[track_len + 1]))
	raw_flags := head[track_len + 2]
	header_len := track_len + 3
	frame_flags := raw_flags & (FRAME_INVISIBLE | FRAME_LACING)
	if simple {
		frame_flags |= raw_flags & (FRAME_KEY | FRAME_DISCARDABLE)
	}
	lace_value: u32 = 1
	if raw_flags & FRAME_LACING != 0 && head_count > track_len + 3 {
		lace_value = u32(head[track_len + 3]) + 1
	}
	if size < u64(header_len) {
		return {}, false, Mux_Error.Truncated
	}
	data_size, ferr := fit_u32_from_u64(size - u64(header_len))
	if ferr != nil {
		return {}, false, ferr
	}
	frame_pos, add_ok := checked_add_u64(body_pos, u64(header_len))
	if !add_ok {
		return {}, false, Mux_Error.Overflow
	}
	block_value := Mkv_Block{
		track_number = track_value,
		relative = relative_value,
		frame = Mkv_Frame{pos = frame_pos, size = data_size, flags = frame_flags},
		lace = lace_value,
	}
	return block_value, true, nil
}

// mkv_read_group reads a BlockGroup: its Block and the kept children.
mkv_read_group :: proc(stream: ^Ebml_Stream, body_pos: u64, size: u64, allocator := context.allocator) -> (block: Mkv_Block, has_block: bool, extra: Mkv_Extra, has_extra: bool, err: Error) {
	end_pos, add_ok := checked_add_u64(body_pos, size)
	if !add_ok {
		return {}, false, {}, false, Mux_Error.Overflow
	}
	extra_value: Mkv_Extra
	raw_made, raw_merr := make([dynamic]byte, 0, 16, allocator)
	if raw_merr != nil {
		return {}, false, {}, false, raw_merr
	}
	extra_value.raw = raw_made
	defer {
		if err != nil && cap(extra_value.raw) > 0 {
			delete(extra_value.raw)
		}
	}
	if serr := ebml_stream_seek(stream, body_pos); serr != nil {
		err = serr
		return {}, false, {}, false, err
	}
	for stream.pos < end_pos {
		child_header, has_header, herr := ebml_stream_header(stream)
		if herr != nil {
			err = herr
			return {}, false, {}, false, err
		}
		if !has_header {
			break
		}
		child_size_maybe := child_header.size
		if child_size_maybe == nil {
			err = Mux_Error.Bad_Ebml_Size
			return {}, false, {}, false, err
		}
		child_size := child_size_maybe.(u64)
		child_end, add_ok2 := checked_add_u64(child_header.body_pos, child_size)
		if !add_ok2 || child_end > end_pos {
			err = Mux_Error.Bad_Box_Size
			return {}, false, {}, false, err
		}
		if child_header.id == BLOCK {
			group_block, group_has, berr := mkv_read_block(stream, child_header.body_pos, child_size, false)
			if berr != nil {
				err = berr
				return {}, false, {}, false, err
			}
			if group_has {
				block = group_block
				has_block = true
			}
		} else if child_header.id == REFERENCE_BLOCK {
			raw_value, rerr := ebml_stream_read_vec(stream, child_size, allocator)
			if rerr != nil {
				err = rerr
				return {}, false, {}, false, err
			}
			extra_value.reference = ebml_int(raw_value)
			delete(raw_value, allocator)
		} else if child_header.id == BLOCK_DURATION {
			raw_value, rerr := ebml_stream_read_vec(stream, child_size, allocator)
			if rerr != nil {
				err = rerr
				return {}, false, {}, false, err
			}
			extra_value.duration = ebml_uint(raw_value)
			delete(raw_value, allocator)
		} else if child_size <= MKV_MAX_EXTRA {
			child_total, add_ok3 := checked_add_u64(child_header.body_pos - child_header.start, child_size)
			if !add_ok3 {
				err = Mux_Error.Overflow
				return {}, false, {}, false, err
			}
			if serr := ebml_stream_seek(stream, child_header.start); serr != nil {
				err = serr
				return {}, false, {}, false, err
			}
			raw_value, rerr := ebml_stream_read_vec(stream, child_total, allocator)
			if rerr != nil {
				err = rerr
				return {}, false, {}, false, err
			}
			aerr := safe_append_slice(&extra_value.raw, raw_value)
			delete(raw_value, allocator)
			if aerr != nil {
				err = aerr
				return {}, false, {}, false, err
			}
		}
		if serr := ebml_stream_seek(stream, child_end); serr != nil {
			err = serr
			return {}, false, {}, false, err
		}
	}
	if !has_block {
		if cap(extra_value.raw) > 0 {
			delete(extra_value.raw)
		}
		return {}, false, {}, false, nil
	}
	if extra_value.reference == nil {
		block.frame.flags |= FRAME_KEY
	}
	// A group with only a ReferenceBlock is written as a SimpleBlock.
	keep_extra := extra_value.duration != nil || len(extra_value.raw) > 0
	if !keep_extra {
		if cap(extra_value.raw) > 0 {
			delete(extra_value.raw)
		}
		return block, true, {}, false, nil
	}
	return block, true, extra_value, true, nil
}