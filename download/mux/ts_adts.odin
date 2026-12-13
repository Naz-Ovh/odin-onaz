// Index pass over a raw ADTS file (HLS packed audio .aac): frames stay
// in place, ID3 timestamps (if any) anchor the track.

package mux

ts_read_at :: proc(reader: ^Concat_Reader, current: ^u64, pos: u64, buf: []byte) -> Error {
	if serr := concat_reader_seek_to(reader, current, pos); serr != nil {
		return serr
	}
	if rerr := concat_reader_read_exact(reader, buf); rerr != nil {
		return rerr
	}
	current^ += u64(len(buf))
	return nil
}

// ts_read_adts indexes a raw ADTS input into one audio Track whose
// samples point at the frames in place (Source Direct). Warnings is
// always zero: the Rust core has no warn spot on this path.
ts_read_adts :: proc(input: Input, input_index: int, allocator := context.allocator) -> (track: Track, warnings: Mux_Warnings, err: Error) {
	reader, rerr := concat_reader_open(input, allocator)
	if rerr != nil {
		return {}, warnings, rerr
	}
	defer concat_reader_close(&reader)
	total := reader.total
	pos: u64 = 0
	current: u64 = 0
	head: [10]byte
	table, terr := ts_table_builder_new(TS_MAX_GAP, 1024, allocator)
	if terr != nil {
		return {}, warnings, terr
	}
	defer ts_table_builder_free(&table)
	window, werr := make([]byte, 64 * 1024, allocator)
	if werr != nil {
		return {}, warnings, werr
	}
	defer delete(window, allocator)
	first_header: Maybe(Adts)
	bytes_total: u64 = 0
	pending_time: Maybe(i64)
	unwrap: Ts_Unwrap
	for total - pos >= 7 {
		left_now := total - pos
		head_len := 10
		if left_now < 10 {
			head_len = int(left_now)
		}
		if rerr2 := ts_read_at(&reader, &current, pos, head[:head_len]); rerr2 != nil {
			return {}, warnings, rerr2
		}
		tag_len_value, tag_ok := id3_len(head[:head_len])
		if tag_ok {
			capped := u64(tag_len_value)
			if capped > left_now {
				capped = left_now
			}
			capped_len, ierr := index_from_u64(capped)
			if ierr != nil {
				return {}, warnings, ierr
			}
			tag_buf, terr2 := make([]byte, capped_len, allocator)
			if terr2 != nil {
				return {}, warnings, terr2
			}
			if rerr3 := ts_read_at(&reader, &current, pos, tag_buf); rerr3 != nil {
				delete(tag_buf, allocator)
				return {}, warnings, rerr3
			}
			stamp_value, stamp_ok := id3_timestamp(tag_buf)
			delete(tag_buf, allocator)
			if stamp_ok {
				pending_time = ts_unwrap(&unwrap, stamp_value)
			}
			pos += capped
			continue
		}
		parsed_header, parsed_ok := adts_parse(head[:head_len])
		if parsed_ok {
			frame_end, add_ok := checked_add_u64(pos, u64(parsed_header.frame_len))
			if !add_ok || frame_end > total {
				// Truncated last frame.
				break
			}
			if first_header == nil {
				first_header = parsed_header
			}
			header := first_header.(Adts)
			rate := i64(adts_sample_rate(&header))
			frame_time: Maybe(i64)
			if pending_time != nil {
				// Saturating multiplication affects only timestamps.
				frame_time = saturating_mul_i64(pending_time.(i64), rate) / 90_000
				pending_time = nil
			}
			frame_size := parsed_header.frame_len - parsed_header.header_len
			if perr := ts_table_push_audio(&table, frame_time, adts_samples(&parsed_header), frame_size, pos + u64(parsed_header.header_len)); perr != nil {
				return {}, warnings, perr
			}
			next_total, add_ok2 := checked_add_u64(bytes_total, u64(frame_size))
			if !add_ok2 {
				return {}, warnings, Mux_Error.Overflow
			}
			bytes_total = next_total
			pos = frame_end
			continue
		}
		// Garbage: look for the next frame or tag in a bounded window.
		window_len := 64 * 1024
		if left_now < u64(window_len) {
			window_len = int(left_now)
		}
		if rerr4 := ts_read_at(&reader, &current, pos, window[:window_len]); rerr4 != nil {
			return {}, warnings, rerr4
		}
		resync_at, resync_found := aac_resync(window[1:window_len])
		advance: u64 = u64(window_len)
		if resync_found {
			advance = u64(resync_at + 1)
		}
		pos += advance
	}
	if first_header == nil {
		return {}, warnings, Mux_Error.No_Aac_Frames
	}
	audio_track_value, aerr := ts_audio_track(input_index, Source{kind = Source_Kind.Direct}, first_header.(Adts), &table, bytes_total, allocator)
	if aerr != nil {
		return {}, warnings, aerr
	}
	if audio_track_value.timing.at == nil {
		audio_track_value.timing.start = 0
	}
	return audio_track_value, warnings, nil
}