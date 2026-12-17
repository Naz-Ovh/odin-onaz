// Sample tables (stbl) for the MP4 writer: run-length tables,
// sync samples, chunk layout, and chunk offsets.

package mux

// Duration_Run / Cts_Run are run-length entries for stts / ctts.
Duration_Run :: struct {
	count: u32,
	value: u32,
}

Cts_Run :: struct {
	count: u32,
	value: i32,
}

run_length_durations :: proc(values: []u32, allocator := context.allocator) -> (runs: [dynamic]Duration_Run, err: Error) {
	out_values, aerr := make([dynamic]Duration_Run, 0, 4, allocator)
	if aerr != nil {
		return {}, aerr
	}
	for value in values {
		if len(out_values) > 0 {
			last := &out_values[len(out_values) - 1]
			// A run never passes u32::MAX: a new entry starts instead.
			if last.value == value && last.count < max(u32) {
				last.count += 1
				continue
			}
		}
		if aerr2 := safe_append(&out_values, Duration_Run{count = 1, value = value}); aerr2 != nil {
			delete(out_values)
			return {}, aerr2
		}
	}
	return out_values, nil
}

run_length_cts :: proc(values: []i32, allocator := context.allocator) -> (runs: [dynamic]Cts_Run, err: Error) {
	out_values, aerr := make([dynamic]Cts_Run, 0, 4, allocator)
	if aerr != nil {
		return {}, aerr
	}
	for value in values {
		if len(out_values) > 0 {
			last := &out_values[len(out_values) - 1]
			if last.value == value && last.count < max(u32) {
				last.count += 1
				continue
			}
		}
		if aerr2 := safe_append(&out_values, Cts_Run{count = 1, value = value}); aerr2 != nil {
			delete(out_values)
			return {}, aerr2
		}
	}
	return out_values, nil
}

run_durations_of_track :: proc(track: ^Track, allocator := context.allocator) -> (runs: [dynamic]Duration_Run, err: Error) {
	out_values, aerr := make([dynamic]Duration_Run, 0, 4, allocator)
	if aerr != nil {
		return {}, aerr
	}
	for sample in track.samples {
		value := sample.duration
		if len(out_values) > 0 {
			last := &out_values[len(out_values) - 1]
			if last.value == value && last.count < max(u32) {
				last.count += 1
				continue
			}
		}
		if aerr2 := safe_append(&out_values, Duration_Run{count = 1, value = value}); aerr2 != nil {
			delete(out_values)
			return {}, aerr2
		}
	}
	return out_values, nil
}

run_cts_of_track :: proc(track: ^Track, allocator := context.allocator) -> (runs: [dynamic]Cts_Run, err: Error) {
	out_values, aerr := make([dynamic]Cts_Run, 0, 4, allocator)
	if aerr != nil {
		return {}, aerr
	}
	for sample in track.samples {
		value := sample.cts
		if len(out_values) > 0 {
			last := &out_values[len(out_values) - 1]
			if last.value == value && last.count < max(u32) {
				last.count += 1
				continue
			}
		}
		if aerr2 := safe_append(&out_values, Cts_Run{count = 1, value = value}); aerr2 != nil {
			delete(out_values)
			return {}, aerr2
		}
	}
	return out_values, nil
}

mp4_write_stbl :: proc(out: ^[dynamic]byte, track: ^Track, chunks: []Mp4_Chunk, data_start: u64, use_co64: bool, allocator := context.allocator) -> Error {
	stbl_start, berr := box_begin(out, make_fourcc('s', 't', 'b', 'l'))
	if berr != nil {
		return berr
	}
	if err := mp4_write_stsd(out, track); err != nil {
		return err
	}
	if err := mp4_write_stts(out, track, allocator); err != nil {
		return err
	}
	if err := mp4_write_ctts(out, track, allocator); err != nil {
		return err
	}
	all_sync := true
	for sample in track.samples {
		if !sample.sync {
			all_sync = false
		}
	}
	if track.kind == Kind.Video && !all_sync {
		if err := mp4_write_stss(out, track, allocator); err != nil {
			return err
		}
	}
	if err := mp4_write_stsc(out, chunks, allocator); err != nil {
		return err
	}
	if err := mp4_write_stsz(out, track); err != nil {
		return err
	}
	if err := mp4_write_chunk_offsets(out, chunks, data_start, use_co64); err != nil {
		return err
	}
	return box_end(out, stbl_start)
}

mp4_write_stsd :: proc(out: ^[dynamic]byte, track: ^Track) -> Error {
	stsd_start, berr := box_begin_full(out, make_fourcc('s', 't', 's', 'd'), 0, 0)
	if berr != nil {
		return berr
	}
	if err := safe_append_slice(out, track.stsd); err != nil {
		return err
	}
	return box_end(out, stsd_start)
}

mp4_write_stts :: proc(out: ^[dynamic]byte, track: ^Track, allocator := context.allocator) -> Error {
	runs, rerr := run_durations_of_track(track, allocator)
	if rerr != nil {
		return rerr
	}
	defer delete(runs)
	stts_start, berr := box_begin_full(out, make_fourcc('s', 't', 't', 's'), 0, 0)
	if berr != nil {
		return berr
	}
	if err := put_count(out, len(runs)); err != nil {
		return err
	}
	for run in runs {
		if err := put_u32_be(out, run.count); err != nil {
			return err
		}
		if err := put_u32_be(out, run.value); err != nil {
			return err
		}
	}
	return box_end(out, stts_start)
}

mp4_write_ctts :: proc(out: ^[dynamic]byte, track: ^Track, allocator := context.allocator) -> Error {
	any_cts := false
	any_negative := false
	for sample in track.samples {
		if sample.cts != 0 {
			any_cts = true
		}
		if sample.cts < 0 {
			any_negative = true
		}
	}
	if !any_cts {
		return nil
	}
	runs, rerr := run_cts_of_track(track, allocator)
	if rerr != nil {
		return rerr
	}
	defer delete(runs)
	ctts_version: u8 = 0
	if any_negative {
		ctts_version = 1
	}
	ctts_start, berr := box_begin_full(out, make_fourcc('c', 't', 't', 's'), ctts_version, 0)
	if berr != nil {
		return berr
	}
	if err := put_count(out, len(runs)); err != nil {
		return err
	}
	for run in runs {
		if err := put_u32_be(out, run.count); err != nil {
			return err
		}
		if err := put_i32_be(out, run.value); err != nil {
			return err
		}
	}
	return box_end(out, ctts_start)
}

mp4_write_stss :: proc(out: ^[dynamic]byte, track: ^Track, allocator := context.allocator) -> Error {
	sync_numbers, serr := mp4_sync_numbers(track, allocator)
	if serr != nil {
		return serr
	}
	defer delete(sync_numbers)
	stss_start, berr := box_begin_full(out, make_fourcc('s', 't', 's', 's'), 0, 0)
	if berr != nil {
		return berr
	}
	if err := put_count(out, len(sync_numbers)); err != nil {
		return err
	}
	for number in sync_numbers {
		if err := put_u32_be(out, number); err != nil {
			return err
		}
	}
	return box_end(out, stss_start)
}

mp4_sync_numbers :: proc(track: ^Track, allocator := context.allocator) -> (numbers: [dynamic]u32, err: Error) {
	result, aerr := make([dynamic]u32, 0, 4, allocator)
	if aerr != nil {
		return {}, aerr
	}
	for sample, i in track.samples {
		if sample.sync {
			// i + 1 fits u32: track sample counts are memory-bounded,
			// and the checked conversion below proves it per entry.
			fitted, ferr := fit_u32_from_u64(u64(i) + 1)
			if ferr != nil {
				delete(result)
				return {}, ferr
			}
			if aerr2 := safe_append(&result, fitted); aerr2 != nil {
				delete(result)
				return {}, aerr2
			}
		}
	}
	return result, nil
}

mp4_write_stsc :: proc(out: ^[dynamic]byte, chunks: []Mp4_Chunk, allocator := context.allocator) -> Error {
	entries, eerr := make([dynamic]Chunk_Run, 0, 4, allocator)
	if eerr != nil {
		return eerr
	}
	defer delete(entries)
	for chunk, i in chunks {
		if len(entries) == 0 || entries[len(entries) - 1].per != chunk.count {
			entry := Chunk_Run{first = i + 1, per = chunk.count}
			if aerr := safe_append(&entries, entry); aerr != nil {
				return aerr
			}
		}
	}
	stsc_start, berr := box_begin_full(out, make_fourcc('s', 't', 's', 'c'), 0, 0)
	if berr != nil {
		return berr
	}
	if err := put_count(out, len(entries)); err != nil {
		return err
	}
	for entry in entries {
		first_fit, ferr := fit_u32_from_u64(u64(entry.first))
		if ferr != nil {
			return ferr
		}
		if err := put_u32_be(out, first_fit); err != nil {
			return err
		}
		per_fit, ferr2 := fit_u32_from_u64(u64(entry.per))
		if ferr2 != nil {
			return ferr2
		}
		if err := put_u32_be(out, per_fit); err != nil {
			return err
		}
		if err := put_u32_be(out, 1); err != nil {
			return err
		}
	}
	return box_end(out, stsc_start)
}

mp4_write_stsz :: proc(out: ^[dynamic]byte, track: ^Track) -> Error {
	first_size: u32 = 0
	if len(track.samples) > 0 {
		first_size = track.samples[0].size
	}
	all_same := true
	for sample in track.samples {
		if sample.size != first_size {
			all_same = false
		}
	}
	stsz_start, berr := box_begin_full(out, make_fourcc('s', 't', 's', 'z'), 0, 0)
	if berr != nil {
		return berr
	}
	fixed_word: u32 = 0
	if all_same {
		fixed_word = first_size
	}
	if err := put_u32_be(out, fixed_word); err != nil {
		return err
	}
	if err := put_count(out, len(track.samples)); err != nil {
		return err
	}
	if !all_same {
		for sample in track.samples {
			if err := put_u32_be(out, sample.size); err != nil {
				return err
			}
		}
	}
	return box_end(out, stsz_start)
}

mp4_write_chunk_offsets :: proc(out: ^[dynamic]byte, chunks: []Mp4_Chunk, data_start: u64, use_co64: bool) -> Error {
	if use_co64 {
		co64_start, berr := box_begin_full(out, make_fourcc('c', 'o', '6', '4'), 0, 0)
		if berr != nil {
			return berr
		}
		if err := put_count(out, len(chunks)); err != nil {
			return err
		}
		for chunk in chunks {
			offset_value, add_ok := checked_add_u64(data_start, chunk.offset)
			if !add_ok {
				return Mux_Error.Overflow
			}
			if err := put_u64_be(out, offset_value); err != nil {
				return err
			}
		}
		return box_end(out, co64_start)
	}
	stco_start, berr2 := box_begin_full(out, make_fourcc('s', 't', 'c', 'o'), 0, 0)
	if berr2 != nil {
		return berr2
	}
	if err := put_count(out, len(chunks)); err != nil {
		return err
	}
	for chunk in chunks {
		offset_value, add_ok := checked_add_u64(data_start, chunk.offset)
		if !add_ok {
			return Mux_Error.Overflow
		}
		fitted, ferr := fit_u32_from_u64(offset_value)
		if ferr != nil {
			return ferr
		}
		if err := put_u32_be(out, fitted); err != nil {
			return err
		}
	}
	return box_end(out, stco_start)
}