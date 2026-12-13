// Progressive MP4 sample tables (stbl): sizes, durations, offsets,
// composition offsets, sync samples, and chunk layout.

package mux

// Chunk_Run is one stsc entry: (first chunk number, samples per chunk).
Chunk_Run :: struct {
	first: int,
	per:   int,
}

parse_mp4_stbl :: proc(trak: ^Mp4_Trak, body: []byte, file_size: u64, warnings: ^Mux_Warnings, allocator := context.allocator) -> Error {
	reader := buf_new(body)
	boxes, berr := buf_boxes(&reader, allocator)
	if berr != nil {
		return berr
	}
	defer delete(boxes)
	stsd_body, stsd_found := find_box(boxes[:], make_fourcc('s', 't', 's', 'd'))
	if !stsd_found {
		return Mux_Error.Missing_Box
	}
	if len(stsd_body) < 4 {
		return Mux_Error.Bad_Sample_Entry
	}
	stsd_copy, cerr := copy_bytes(stsd_body[4:], allocator)
	if cerr != nil {
		return cerr
	}
	trak.stsd = stsd_copy
	if len(stsd_copy) >= 12 {
		codec_kind: [4]byte
		copy(codec_kind[:], stsd_copy[8:12])
		codec_text, ferr := fourcc_string(codec_kind, allocator)
		if ferr != nil {
			return ferr
		}
		trak.codec = codec_text
	}
	sizes, serr := mp4_sample_sizes(boxes[:], file_size, allocator)
	if serr != nil {
		return serr
	}
	defer destroy_dynamic(&sizes)
	count := len(sizes)
	if count == 0 {
		// Fragmented: samples come from moof boxes.
		return nil
	}
	durations, derr := mp4_sample_durations(boxes[:], count, allocator)
	if derr != nil {
		return derr
	}
	defer destroy_dynamic(&durations)
	cts_values, cerr2 := mp4_composition_offsets(boxes[:], count, allocator)
	if cerr2 != nil {
		return cerr2
	}
	defer destroy_dynamic(&cts_values)
	sync_values, serr2 := mp4_sync_samples(boxes[:], count, allocator)
	if serr2 != nil {
		return serr2
	}
	defer destroy_dynamic(&sync_values)
	chunks, cherr := mp4_chunk_offsets(boxes[:], allocator)
	if cherr != nil {
		return cherr
	}
	defer destroy_dynamic(&chunks)
	runs, rerr := mp4_chunk_runs(boxes[:], allocator)
	if rerr != nil {
		return rerr
	}
	defer destroy_dynamic(&runs)
	if len(runs) == 0 || len(chunks) == 0 {
		return Mux_Error.Bad_Sample_Table
	}
	// Chunk offsets and the samples-per-chunk runs give each sample's
	// offset. A table covering fewer samples than stsz states yields a
	// shorter list, counted as Table_Truncated instead of logged.
	sample_index := 0
	for run_position in 0 ..< len(runs) {
		run := runs[run_position]
		end_chunk := len(chunks) + 1
		if run_position + 1 < len(runs) {
			end_chunk = runs[run_position + 1].first
		}
		for chunk_number in run.first ..< end_chunk {
			chunk_slot := chunk_number - 1
			if chunk_slot < 0 || chunk_slot >= len(chunks) {
				break
			}
			sample_pos := chunks[chunk_slot]
			for _ in 0 ..< run.per {
				if sample_index >= count {
					break
				}
				new_sample := Sample{
					pos = sample_pos,
					size = sizes[sample_index],
					duration = durations[sample_index],
					cts = cts_values[sample_index],
					sync = sync_values[sample_index],
				}
				if aerr := safe_append(&trak.samples, new_sample); aerr != nil {
					return aerr
				}
				next_pos, add_ok := checked_add_u64(sample_pos, u64(sizes[sample_index]))
				if !add_ok {
					return Mux_Error.Overflow
				}
				sample_pos = next_pos
				sample_index += 1
			}
		}
	}
	if sample_index < count {
		warnings_add(warnings, Warning_Code.Table_Truncated, u64(count - sample_index))
	}
	return nil
}

// mp4_sample_sizes reads sample sizes from stsz or stz2 (empty when
// neither exists: a fragmented file). A fixed-size stsz states only a
// count, so file_size bounds it before allocating; a size table is
// bounded by its own bytes in the box.
mp4_sample_sizes :: proc(boxes: []Box_View, file_size: u64, allocator := context.allocator) -> (sizes: [dynamic]u32, err: Error) {
	stsz_body, has_stsz := find_box(boxes, make_fourcc('s', 't', 's', 'z'))
	if has_stsz {
		reader := buf_new(stsz_body)
		if _, _, ferr := buf_full(&reader); ferr != nil {
			return {}, ferr
		}
		fixed_size, e1 := buf_u32(&reader)
		if e1 != nil {
			return {}, e1
		}
		count_u32, e2 := buf_u32(&reader)
		if e2 != nil {
			return {}, e2
		}
		count, ierr := index_from_u64(u64(count_u32))
		if ierr != nil {
			return {}, ierr
		}
		if fixed_size != 0 {
			total_bytes, mul_ok := checked_mul_u64(u64(fixed_size), u64(count_u32))
			if !mul_ok || total_bytes > file_size {
				return {}, Mux_Error.Bad_Sample_Table
			}
			filled, aerr := make([dynamic]u32, count, allocator)
			if aerr != nil {
				return {}, aerr
			}
			for i in 0 ..< count {
				filled[i] = fixed_size
			}
			return filled, nil
		}
		capacity := min(count, buf_remaining(&reader) / 4)
		out_values, aerr2 := make([dynamic]u32, 0, capacity, allocator)
		if aerr2 != nil {
			return {}, aerr2
		}
		for _ in 0 ..< count {
			value, e3 := buf_u32(&reader)
			if e3 != nil {
				delete(out_values)
				return {}, e3
			}
			if aerr3 := safe_append(&out_values, value); aerr3 != nil {
				delete(out_values)
				return {}, aerr3
			}
		}
		return out_values, nil
	}
	stz2_body, has_stz2 := find_box(boxes, make_fourcc('s', 't', 'z', '2'))
	if !has_stz2 {
		empty, aerr := make([dynamic]u32, 0, 0, allocator)
		if aerr != nil {
			return {}, aerr
		}
		return empty, nil
	}
	reader2 := buf_new(stz2_body)
	if _, _, ferr2 := buf_full(&reader2); ferr2 != nil {
		return {}, ferr2
	}
	field_raw, e4 := buf_u32(&reader2)
	if e4 != nil {
		return {}, e4
	}
	field_size := field_raw & 0xff
	count_u32_2, e5 := buf_u32(&reader2)
	if e5 != nil {
		return {}, e5
	}
	count2, ierr2 := index_from_u64(u64(count_u32_2))
	if ierr2 != nil {
		return {}, ierr2
	}
	if field_size == 4 {
		byte_count_u64 := (u64(count_u32_2) + 1) / 2
		byte_count, ierr3 := index_from_u64(byte_count_u64)
		if ierr3 != nil {
			return {}, ierr3
		}
		packed, terr := buf_take(&reader2, byte_count)
		if terr != nil {
			return {}, terr
		}
		out_values2, aerr := make([dynamic]u32, 0, count2, allocator)
		if aerr != nil {
			return {}, aerr
		}
		for i in 0 ..< count2 {
			packed_byte := packed[i / 2]
			value: u32 = 0
			if i % 2 == 0 {
				value = u32(packed_byte >> 4)
			} else {
				value = u32(packed_byte & 0x0f)
			}
			if aerr2 := safe_append(&out_values2, value); aerr2 != nil {
				delete(out_values2)
				return {}, aerr2
			}
		}
		return out_values2, nil
	}
	if field_size == 8 {
		raw_bytes, terr2 := buf_take(&reader2, count2)
		if terr2 != nil {
			return {}, terr2
		}
		out_values3, aerr := make([dynamic]u32, 0, count2, allocator)
		if aerr != nil {
			return {}, aerr
		}
		for raw_value in raw_bytes {
			if aerr2 := safe_append(&out_values3, u32(raw_value)); aerr2 != nil {
				delete(out_values3)
				return {}, aerr2
			}
		}
		return out_values3, nil
	}
	if field_size == 16 {
		out_values4, aerr := make([dynamic]u32, 0, count2, allocator)
		if aerr != nil {
			return {}, aerr
		}
		for _ in 0 ..< count2 {
			value16, e6 := buf_u16(&reader2)
			if e6 != nil {
				delete(out_values4)
				return {}, e6
			}
			if aerr2 := safe_append(&out_values4, u32(value16)); aerr2 != nil {
				delete(out_values4)
				return {}, aerr2
			}
		}
		return out_values4, nil
	}
	return {}, Mux_Error.Bad_Sample_Table
}

// mp4_sample_durations reads durations from stts, the last repeated
// to count; entries past count are capped.
mp4_sample_durations :: proc(boxes: []Box_View, count: int, allocator := context.allocator) -> (durations: [dynamic]u32, err: Error) {
	out_values, aerr := make([dynamic]u32, 0, count, allocator)
	if aerr != nil {
		return {}, aerr
	}
	stts_body, has_stts := find_box(boxes, make_fourcc('s', 't', 't', 's'))
	if has_stts {
		reader := buf_new(stts_body)
		if _, _, ferr := buf_full(&reader); ferr != nil {
			delete(out_values)
			return {}, ferr
		}
		entry_count, e1 := buf_u32(&reader)
		if e1 != nil {
			delete(out_values)
			return {}, e1
		}
		entry_total, ierr := index_from_u64(u64(entry_count))
		if ierr != nil {
			delete(out_values)
			return {}, ierr
		}
		for _ in 0 ..< entry_total {
			sample_count_u32, e2 := buf_u32(&reader)
			if e2 != nil {
				delete(out_values)
				return {}, e2
			}
			delta, e3 := buf_u32(&reader)
			if e3 != nil {
				delete(out_values)
				return {}, e3
			}
			sample_count, ierr2 := index_from_u64(u64(sample_count_u32))
			if ierr2 != nil {
				delete(out_values)
				return {}, ierr2
			}
			remaining := count - len(out_values)
			take_count := min(sample_count, remaining)
			for _ in 0 ..< take_count {
				if aerr2 := safe_append(&out_values, delta); aerr2 != nil {
					delete(out_values)
					return {}, aerr2
				}
			}
		}
	}
	last_value: u32 = 1
	if len(out_values) > 0 {
		last_value = out_values[len(out_values) - 1]
	}
	for len(out_values) < count {
		if aerr2 := safe_append(&out_values, last_value); aerr2 != nil {
			delete(out_values)
			return {}, aerr2
		}
	}
	return out_values, nil
}

// mp4_composition_offsets reads cts offsets (version 0 read as signed,
// as muxers writing negative offsets in version 0 intend), capped to
// the first count samples.
mp4_composition_offsets :: proc(boxes: []Box_View, count: int, allocator := context.allocator) -> (offsets: [dynamic]i32, err: Error) {
	out_values, aerr := make([dynamic]i32, count, allocator)
	if aerr != nil {
		return {}, aerr
	}
	ctts_body, has_ctts := find_box(boxes, make_fourcc('c', 't', 't', 's'))
	if !has_ctts {
		return out_values, nil
	}
	reader := buf_new(ctts_body)
	if _, _, ferr := buf_full(&reader); ferr != nil {
		delete(out_values)
		return {}, ferr
	}
	entry_count, e1 := buf_u32(&reader)
	if e1 != nil {
		delete(out_values)
		return {}, e1
	}
	entry_total, ierr := index_from_u64(u64(entry_count))
	if ierr != nil {
		delete(out_values)
		return {}, ierr
	}
	position_u64: u64 = 0
	for _ in 0 ..< entry_total {
		sample_count_u32, e2 := buf_u32(&reader)
		if e2 != nil {
			delete(out_values)
			return {}, e2
		}
		offset_value, e3 := buf_i32(&reader)
		if e3 != nil {
			delete(out_values)
			return {}, e3
		}
		end_u64, add_ok := checked_add_u64(position_u64, u64(sample_count_u32))
		if !add_ok {
			delete(out_values)
			return {}, Mux_Error.Overflow
		}
		fill_end := end_u64
		if fill_end > u64(count) {
			fill_end = u64(count)
		}
		if position_u64 < fill_end {
			for slot in int(position_u64) ..< int(fill_end) {
				out_values[slot] = offset_value
			}
		}
		position_u64 = end_u64
	}
	return out_values, nil
}

// mp4_sync_samples reads sync samples from stss; without one every
// sample is a sync sample. Entries outside 1..count are ignored.
mp4_sync_samples :: proc(boxes: []Box_View, count: int, allocator := context.allocator) -> (sync_values: [dynamic]bool, err: Error) {
	stss_body, has_stss := find_box(boxes, make_fourcc('s', 't', 's', 's'))
	out_values, aerr := make([dynamic]bool, count, allocator)
	if aerr != nil {
		return {}, aerr
	}
	if !has_stss {
		for i in 0 ..< count {
			out_values[i] = true
		}
		return out_values, nil
	}
	reader := buf_new(stss_body)
	if _, _, ferr := buf_full(&reader); ferr != nil {
		delete(out_values)
		return {}, ferr
	}
	entry_count, e1 := buf_u32(&reader)
	if e1 != nil {
		delete(out_values)
		return {}, e1
	}
	entry_total, ierr := index_from_u64(u64(entry_count))
	if ierr != nil {
		delete(out_values)
		return {}, ierr
	}
	for _ in 0 ..< entry_total {
		entry_value, e2 := buf_u32(&reader)
		if e2 != nil {
			delete(out_values)
			return {}, e2
		}
		if entry_value >= 1 && u64(entry_value) <= u64(count) {
			out_values[int(entry_value) - 1] = true
		}
	}
	return out_values, nil
}

// mp4_chunk_offsets reads chunk offsets from stco or co64.
mp4_chunk_offsets :: proc(boxes: []Box_View, allocator := context.allocator) -> (chunks: [dynamic]u64, err: Error) {
	out_values, aerr := make([dynamic]u64, 0, 4, allocator)
	if aerr != nil {
		return {}, aerr
	}
	stco_body, has_stco := find_box(boxes, make_fourcc('s', 't', 'c', 'o'))
	if has_stco {
		reader := buf_new(stco_body)
		if _, _, ferr := buf_full(&reader); ferr != nil {
			delete(out_values)
			return {}, ferr
		}
		entry_count, e1 := buf_u32(&reader)
		if e1 != nil {
			delete(out_values)
			return {}, e1
		}
		entry_total, ierr := index_from_u64(u64(entry_count))
		if ierr != nil {
			delete(out_values)
			return {}, ierr
		}
		for _ in 0 ..< entry_total {
			value32, e2 := buf_u32(&reader)
			if e2 != nil {
				delete(out_values)
				return {}, e2
			}
			if aerr2 := safe_append(&out_values, u64(value32)); aerr2 != nil {
				delete(out_values)
				return {}, aerr2
			}
		}
		return out_values, nil
	}
	co64_body, has_co64 := find_box(boxes, make_fourcc('c', 'o', '6', '4'))
	if !has_co64 {
		return out_values, nil
	}
	reader2 := buf_new(co64_body)
	if _, _, ferr2 := buf_full(&reader2); ferr2 != nil {
		delete(out_values)
		return {}, ferr2
	}
	entry_count2, e3 := buf_u32(&reader2)
	if e3 != nil {
		delete(out_values)
		return {}, e3
	}
	entry_total2, ierr2 := index_from_u64(u64(entry_count2))
	if ierr2 != nil {
		delete(out_values)
		return {}, ierr2
	}
	for _ in 0 ..< entry_total2 {
		value64, e4 := buf_u64(&reader2)
		if e4 != nil {
			delete(out_values)
			return {}, e4
		}
		if aerr2 := safe_append(&out_values, value64); aerr2 != nil {
			delete(out_values)
			return {}, aerr2
		}
	}
	return out_values, nil
}

// mp4_chunk_runs reads samples-per-chunk runs from stsc. A first
// chunk of 0 is clamped to 1, as in Rust.
mp4_chunk_runs :: proc(boxes: []Box_View, allocator := context.allocator) -> (runs: [dynamic]Chunk_Run, err: Error) {
	out_values, aerr := make([dynamic]Chunk_Run, 0, 4, allocator)
	if aerr != nil {
		return {}, aerr
	}
	stsc_body, has_stsc := find_box(boxes, make_fourcc('s', 't', 's', 'c'))
	if !has_stsc {
		return out_values, nil
	}
	reader := buf_new(stsc_body)
	if _, _, ferr := buf_full(&reader); ferr != nil {
		delete(out_values)
		return {}, ferr
	}
	entry_count, e1 := buf_u32(&reader)
	if e1 != nil {
		delete(out_values)
		return {}, e1
	}
	entry_total, ierr := index_from_u64(u64(entry_count))
	if ierr != nil {
		delete(out_values)
		return {}, ierr
	}
	for _ in 0 ..< entry_total {
		first_u32, e2 := buf_u32(&reader)
		if e2 != nil {
			delete(out_values)
			return {}, e2
		}
		per_u32, e3 := buf_u32(&reader)
		if e3 != nil {
			delete(out_values)
			return {}, e3
		}
		if _, e4 := buf_u32(&reader); e4 != nil {
			delete(out_values)
			return {}, e4
		}
		first_value, ierr2 := index_from_u64(u64(first_u32))
		if ierr2 != nil {
			delete(out_values)
			return {}, ierr2
		}
		per_value, ierr3 := index_from_u64(u64(per_u32))
		if ierr3 != nil {
			delete(out_values)
			return {}, ierr3
		}
		if first_value < 1 {
			first_value = 1
		}
		if aerr2 := safe_append(&out_values, Chunk_Run{first = first_value, per = per_value}); aerr2 != nil {
			delete(out_values)
			return {}, aerr2
		}
	}
	return out_values, nil
}