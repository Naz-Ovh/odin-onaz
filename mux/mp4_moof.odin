// moof: one fragment's tfhd/trun samples (fragmented MP4).

package mux

TFHD_BASE_DATA_OFFSET :: 0x1
TFHD_DESCRIPTION_INDEX :: 0x2
TFHD_DURATION :: 0x8
TFHD_SIZE :: 0x10
TFHD_FLAGS :: 0x20
TFHD_BASE_IS_MOOF :: 0x20000
TRUN_DATA_OFFSET :: 0x1
TRUN_FIRST_FLAGS :: 0x4
TRUN_DURATION :: 0x100
TRUN_SIZE :: 0x200
TRUN_FLAGS :: 0x400
TRUN_CTS :: 0x800
// NON_SYNC is sample_is_non_sync_sample in the sample flags.
NON_SYNC :: 0x10000

parse_mp4_moof :: proc(body: []byte, moof_pos: u64, input_end: u64, traks: []Mp4_Trak, allocator := context.allocator) -> Error {
	previous_end := moof_pos
	reader := buf_new(body)
	boxes, berr := buf_boxes(&reader, allocator)
	if berr != nil {
		return berr
	}
	defer delete(boxes)
	for box_view in boxes {
		if !equal_fourcc(box_view.kind, "traf") {
			continue
		}
		traf_reader := buf_new(box_view.body)
		traf_boxes, terr := buf_boxes(&traf_reader, allocator)
		if terr != nil {
			return terr
		}
		// delete(traf_boxes) runs at proc exit via this defer; the
		// views slice into body, which outlives the parse.
		defer delete(traf_boxes)
		tfhd_body, tfhd_found := find_box(traf_boxes[:], make_fourcc('t', 'f', 'h', 'd'))
		if !tfhd_found {
			return Mux_Error.Missing_Box
		}
		tfhd_reader := buf_new(tfhd_body)
		_, tfhd_flags, ferr := buf_full(&tfhd_reader)
		if ferr != nil {
			return ferr
		}
		track_id, e1 := buf_u32(&tfhd_reader)
		if e1 != nil {
			return e1
		}
		trak_index := -1
		for i in 0 ..< len(traks) {
			if traks[i].id == track_id {
				trak_index = i
				break
			}
		}
		if trak_index < 0 {
			continue
		}
		// NOTE: held across mp4_read_truns below, which appends only to
		// trak.samples (a different array). Never hold this pointer across
		// an append to `traks` itself - that would dangle it.
		trak := &traks[trak_index]
		base_explicit: Maybe(u64)
		if tfhd_flags & TFHD_BASE_DATA_OFFSET != 0 {
			base_value, e2 := buf_u64(&tfhd_reader)
			if e2 != nil {
				return e2
			}
			base_explicit = base_value
		}
		if tfhd_flags & TFHD_DESCRIPTION_INDEX != 0 {
			if _, e3 := buf_u32(&tfhd_reader); e3 != nil {
				return e3
			}
		}
		defaults := trak.trex
		if tfhd_flags & TFHD_DURATION != 0 {
			value, e4 := buf_u32(&tfhd_reader)
			if e4 != nil {
				return e4
			}
			defaults.duration = value
		}
		if tfhd_flags & TFHD_SIZE != 0 {
			value, e5 := buf_u32(&tfhd_reader)
			if e5 != nil {
				return e5
			}
			defaults.size = value
		}
		if tfhd_flags & TFHD_FLAGS != 0 {
			value, e6 := buf_u32(&tfhd_reader)
			if e6 != nil {
				return e6
			}
			defaults.flags = value
		}
		base := previous_end
		if base_explicit != nil {
			base = base_explicit.(u64)
		} else if tfhd_flags & TFHD_BASE_IS_MOOF != 0 {
			base = moof_pos
		}
		tfdt_body, tfdt_found := find_box(traf_boxes[:], make_fourcc('t', 'f', 'd', 't'))
		if tfdt_found {
			tfdt_reader := buf_new(tfdt_body)
			tfdt_version, _, ferr2 := buf_full(&tfdt_reader)
			if ferr2 != nil {
				return ferr2
			}
			tfdt_time: u64 = 0
			if tfdt_version == 1 {
				time_wide, e7 := buf_u64(&tfdt_reader)
				if e7 != nil {
					return e7
				}
				tfdt_time = time_wide
			} else {
				time32, e7 := buf_u32(&tfdt_reader)
				if e7 != nil {
					return e7
				}
				tfdt_time = u64(time32)
			}
			if tfdt_time > u64(max(i64)) {
				return Mux_Error.Does_Not_Fit
			}
			fragment := Fragment_Entry{first_index = len(trak.samples), tfdt = i64(tfdt_time)}
			if aerr := safe_append(&trak.fragments, fragment); aerr != nil {
				return aerr
			}
		} else if len(trak.fragments) == 0 {
			fragment := Fragment_Entry{first_index = len(trak.samples), tfdt = 0}
			if aerr := safe_append(&trak.fragments, fragment); aerr != nil {
				return aerr
			}
		}
		data_end, derr := mp4_read_truns(traf_boxes[:], trak, base, defaults, input_end)
		if derr != nil {
			return derr
		}
		previous_end = data_end
	}
	return nil
}

// mp4_read_truns reads the samples of a traf's trun boxes, placed from
// base with the given defaults; returns where the last sample ends.
mp4_read_truns :: proc(boxes: []Box_View, trak: ^Mp4_Trak, base: u64, defaults: Defaults, input_end: u64) -> (data_end: u64, err: Error) {
	data_pos := base
	for box_view in boxes {
		if !equal_fourcc(box_view.kind, "trun") {
			continue
		}
		reader := buf_new(box_view.body)
		_, trun_flags, ferr := buf_full(&reader)
		if ferr != nil {
			return 0, ferr
		}
		sample_count_u32, e1 := buf_u32(&reader)
		if e1 != nil {
			return 0, e1
		}
		sample_total, ierr := index_from_u64(u64(sample_count_u32))
		if ierr != nil {
			return 0, ierr
		}
		if trun_flags & TRUN_DATA_OFFSET != 0 {
			offset_value, e2 := buf_i32(&reader)
			if e2 != nil {
				return 0, e2
			}
			// Wrapping, as in Rust: an offset before the file start
			// gives positions past its end, and finish drops those
			// samples. Unsigned addition wraps modulo 2^64.
			data_pos = base + u64(i64(offset_value))
		}
		first_flags: Maybe(u32)
		if trun_flags & TRUN_FIRST_FLAGS != 0 {
			value, e3 := buf_u32(&reader)
			if e3 != nil {
				return 0, e3
			}
			first_flags = value
		}
		flagless, max_flagless, bound_err := trun_bounds(&reader, trun_flags, defaults, data_pos, input_end, sample_total)
		if bound_err != nil {
			return 0, bound_err
		}
		for sample_position in 0 ..< sample_total {
			if flagless && sample_position >= max_flagless {
				break
			}
			sample_duration := defaults.duration
			if trun_flags & TRUN_DURATION != 0 {
				value, e4 := buf_u32(&reader)
				if e4 != nil {
					return 0, e4
				}
				sample_duration = value
			}
			sample_size := defaults.size
			if trun_flags & TRUN_SIZE != 0 {
				value, e5 := buf_u32(&reader)
				if e5 != nil {
					return 0, e5
				}
				sample_size = value
			}
			sample_flags := defaults.flags
			if trun_flags & TRUN_FLAGS != 0 {
				value, e6 := buf_u32(&reader)
				if e6 != nil {
					return 0, e6
				}
				sample_flags = value
			}
			if sample_position == 0 && first_flags != nil {
				sample_flags = first_flags.(u32)
			}
			// Version 1 composition offsets are signed; version 0 is
			// read as signed too (same bits for every real file).
			sample_cts: i32 = 0
			if trun_flags & TRUN_CTS != 0 {
				value, e7 := buf_i32(&reader)
				if e7 != nil {
					return 0, e7
				}
				sample_cts = value
			}
			new_sample := Sample{
				pos = data_pos,
				size = sample_size,
				duration = sample_duration,
				cts = sample_cts,
				sync = sample_flags & NON_SYNC == 0,
			}
			if aerr := safe_append(&trak.samples, new_sample); aerr != nil {
				return 0, aerr
			}
			next_pos, add_ok := checked_add_u64(data_pos, u64(sample_size))
			if !add_ok {
				return 0, Mux_Error.Overflow
			}
			data_pos = next_pos
		}
	}
	return data_pos, nil
}

// trun_bounds caps a trun's sample count before any sample is
// appended (see mp4_read_truns): with per-sample fields the entries
// are in the box, so the count cannot exceed the remaining box
// bytes; a flagless trun stores no per-sample bytes, so its samples
// (which live in the media data) are capped by the input bytes left
// from data_pos, at least one byte per sample, so a zero default
// size cannot expand a tiny box into an unbounded list. Samples
// past the input end are dropped by mp4_finish anyway.
trun_bounds :: proc(reader: ^Buf, trun_flags: u32, defaults: Defaults, data_pos: u64, input_end: u64, sample_total: int) -> (flagless: bool, max_flagless: int, err: Error) {
	entry_bytes: int = 0
	if trun_flags & TRUN_DURATION != 0 {
		entry_bytes += 4
	}
	if trun_flags & TRUN_SIZE != 0 {
		entry_bytes += 4
	}
	if trun_flags & TRUN_FLAGS != 0 {
		entry_bytes += 4
	}
	if trun_flags & TRUN_CTS != 0 {
		entry_bytes += 4
	}
	flagless = entry_bytes == 0
	max_flagless = max(int)
	if entry_bytes > 0 {
		if u64(sample_total) > u64(buf_remaining(reader) / entry_bytes) {
			return true, 0, Mux_Error.Bad_Sample_Table
		}
	} else {
		per_sample := u64(defaults.size)
		if per_sample < 1 {
			per_sample = 1
		}
		left := saturating_sub_u64(input_end, data_pos)
		allowed := left / per_sample
		if allowed > u64(max(int)) {
			allowed = u64(max(int))
		}
		max_flagless = int(allowed)
	}
	return flagless, max_flagless, nil
}
