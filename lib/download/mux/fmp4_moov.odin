// The merged moov and mfra for a planned pair: the video mvhd with
// the longer duration, both traks and trex renumbered, and the
// per-track tfra index.

package mux

// fmp4_merged_moov builds the merged moov: the video mvhd with the
// longer duration and next track id 3, both traks renumbered, and an
// mvex with both trex renumbered.
fmp4_merged_moov :: proc(video: ^Fmp4_Indexed, audio: ^Fmp4_Indexed, allocator := context.allocator) -> (moov: [dynamic]byte, err: Error) {
	video_payload, _, perr := fmp4_box_payload(video.moov[:])
	if perr != nil {
		return {}, perr
	}
	audio_payload, _, perr2 := fmp4_box_payload(audio.moov[:])
	if perr2 != nil {
		return {}, perr2
	}
	mvhd_value, mvhd_err := fmp4_mvhd_copy(video_payload, video, audio, allocator)
	if mvhd_err != nil {
		return {}, mvhd_err
	}
	defer delete(mvhd_value, allocator)
	video_trak, terr := fmp4_renumbered_trak(video_payload, FMP4_VIDEO_TRACK, allocator)
	if terr != nil {
		return {}, terr
	}
	defer delete(video_trak)
	audio_trak, terr2 := fmp4_renumbered_trak(audio_payload, FMP4_AUDIO_TRACK, allocator)
	if terr2 != nil {
		return {}, terr2
	}
	defer delete(audio_trak)
	video_trex, terr3 := fmp4_renumbered_trex(video_payload, FMP4_VIDEO_TRACK, allocator)
	if terr3 != nil {
		return {}, terr3
	}
	defer delete(video_trex)
	audio_trex, terr4 := fmp4_renumbered_trex(audio_payload, FMP4_AUDIO_TRACK, allocator)
	if terr4 != nil {
		return {}, terr4
	}
	defer delete(audio_trex)
	out_values, oerr := make([dynamic]byte, 0, 1024, allocator)
	if oerr != nil {
		return {}, oerr
	}
	moov_start, berr := box_begin(&out_values, make_fourcc('m', 'o', 'o', 'v'))
	if berr != nil {
		delete(out_values)
		return {}, berr
	}
	mvhd_start, berr2 := box_begin(&out_values, make_fourcc('m', 'v', 'h', 'd'))
	if berr2 != nil {
		delete(out_values)
		return {}, berr2
	}
	if write_err := safe_append_slice(&out_values, mvhd_value[:]); write_err != nil {
		delete(out_values)
		return {}, write_err
	}
	if write_err := box_end(&out_values, mvhd_start); write_err != nil {
		delete(out_values)
		return {}, write_err
	}
	if write_err := safe_append_slice(&out_values, video_trak[:]); write_err != nil {
		delete(out_values)
		return {}, write_err
	}
	if write_err := safe_append_slice(&out_values, audio_trak[:]); write_err != nil {
		delete(out_values)
		return {}, write_err
	}
	mvex_start, berr3 := box_begin(&out_values, make_fourcc('m', 'v', 'e', 'x'))
	if berr3 != nil {
		delete(out_values)
		return {}, berr3
	}
	total_u64, _, total_err := fmp4_movie_total(video, audio)
	if total_err != nil {
		delete(out_values)
		return {}, total_err
	}
	mehd_start, berr4 := box_begin_full(&out_values, make_fourcc('m', 'e', 'h', 'd'), 1, 0)
	if berr4 != nil {
		delete(out_values)
		return {}, berr4
	}
	if write_err := put_u64_be(&out_values, total_u64); write_err != nil {
		delete(out_values)
		return {}, write_err
	}
	if write_err := box_end(&out_values, mehd_start); write_err != nil {
		delete(out_values)
		return {}, write_err
	}
	if write_err := safe_append_slice(&out_values, video_trex[:]); write_err != nil {
		delete(out_values)
		return {}, write_err
	}
	if write_err := safe_append_slice(&out_values, audio_trex[:]); write_err != nil {
		delete(out_values)
		return {}, write_err
	}
	if write_err := box_end(&out_values, mvex_start); write_err != nil {
		delete(out_values)
		return {}, write_err
	}
	if write_err := box_end(&out_values, moov_start); write_err != nil {
		delete(out_values)
		return {}, write_err
	}
	return out_values, nil
}

// fmp4_movie_total is the longer track end in mvhd timescale units,
// computed independently from fmp4_mvhd_copy's patching.
fmp4_movie_total :: proc(video: ^Fmp4_Indexed, audio: ^Fmp4_Indexed) -> (total: u64, timescale: u32, err: Error) {
	// The mvhd timescale is read again from the video moov payload by
	// fmp4_mvhd_copy; here recompute from both indexed files using
	// the video mvhd timescale stored during that copy is not kept,
	// so this helper re-reads it via fmp4_mvhd_timescale.
	mvhd_timescale, _, terr := fmp4_mvhd_timescale(video)
	if terr != nil {
		return 0, 0, terr
	}
	best: u128 = 0
	inputs := [2]^Fmp4_Indexed{video, audio}
	for input in inputs {
		end_value := fmp4_indexed_end(input)
		divisor := u128(input.timescale)
		if divisor == 0 {
			divisor = 1
		}
		scaled := (u128(end_value) * u128(mvhd_timescale) + divisor - 1) / divisor
		if scaled > best {
			best = scaled
		}
	}
	if best > u128(max(u64)) {
		return 0, 0, Mux_Error.Does_Not_Fit
	}
	return u64(best), mvhd_timescale, nil
}

fmp4_mvhd_timescale :: proc(video: ^Fmp4_Indexed) -> (timescale: u32, version: u8, err: Error) {
	payload, _, perr := fmp4_box_payload(video.moov[:])
	if perr != nil {
		return 0, 0, perr
	}
	reader := buf_new(payload)
	// Scratch boxes on the temp allocator: valid for this call only,
	// reclaimed when the caller resets its temp arena (no heap ownership).
	children, berr := buf_boxes(&reader, context.temp_allocator)
	if berr != nil {
		return 0, 0, berr
	}
	mvhd_body, found := find_box(children[:], make_fourcc('m', 'v', 'h', 'd'))
	if !found {
		return 0, 0, Mux_Error.Missing_Box
	}
	version_value: u8 = 0
	if len(mvhd_body) > 0 {
		version_value = mvhd_body[0]
	}
	scale_at := 12
	if version_value == 1 {
		scale_at = 20
	}
	if len(mvhd_body) < scale_at + 4 {
		return 0, 0, Mux_Error.Truncated
	}
	value: u32 = 0
	for i in 0 ..< 4 {
		value = (value << 8) | u32(mvhd_body[scale_at + i])
	}
	if value < 1 {
		value = 1
	}
	return value, version_value, nil
}

// fmp4_mvhd_copy copies the video mvhd body with its duration patched
// to the longer track end and next track id 3.
fmp4_mvhd_copy :: proc(video_payload: []byte, video: ^Fmp4_Indexed, audio: ^Fmp4_Indexed, allocator := context.allocator) -> (mvhd_copy: []byte, err: Error) {
	reader := buf_new(video_payload)
	children, berr := buf_boxes(&reader, allocator)
	if berr != nil {
		return nil, berr
	}
	defer delete(children)
	mvhd_body, found := find_box(children[:], make_fourcc('m', 'v', 'h', 'd'))
	if !found {
		return nil, Mux_Error.Missing_Box
	}
	copied, cerr := copy_bytes(mvhd_body, allocator)
	if cerr != nil {
		return nil, cerr
	}
	total_value, mvhd_timescale, terr := fmp4_movie_total(video, audio)
	if terr != nil {
		delete(copied, allocator)
		return nil, terr
	}
	version_value: u8 = 0
	if len(copied) > 0 {
		version_value = copied[0]
	}
	scale_at := 12
	if version_value == 1 {
		scale_at = 20
	}
	_ = mvhd_timescale
	if len(copied) < scale_at + 4 {
		delete(copied, allocator)
		return nil, Mux_Error.Truncated
	}
	if version_value == 1 {
		if len(copied) < 32 {
			delete(copied, allocator)
			return nil, Mux_Error.Truncated
		}
		be_put_u64(copied[24:32], total_value)
	} else {
		if len(copied) < 20 {
			delete(copied, allocator)
			return nil, Mux_Error.Truncated
		}
		total32: u32 = max(u32)
		if total_value <= u64(max(u32)) {
			total32 = u32(total_value)
		}
		for i in 0 ..< 4 {
			copied[16 + i] = byte(total32 >> uint(24 - 8 * i))
		}
	}
	next_at := len(copied) - 4
	copied[next_at] = 0
	copied[next_at + 1] = 0
	copied[next_at + 2] = 0
	copied[next_at + 3] = 3
	return copied, nil
}

// fmp4_renumbered_trak copies the moov's trak with its tkhd id set.
fmp4_renumbered_trak :: proc(moov_payload: []byte, new_id: u32, allocator := context.allocator) -> (trak_box: [dynamic]byte, err: Error) {
	moov_reader := buf_new(moov_payload)
	moov_children, berr := buf_boxes(&moov_reader, allocator)
	if berr != nil {
		return {}, berr
	}
	defer delete(moov_children)
	trak_body, trak_found := find_box(moov_children[:], make_fourcc('t', 'r', 'a', 'k'))
	if !trak_found {
		return {}, Mux_Error.Missing_Box
	}
	trak_reader := buf_new(trak_body)
	trak_children, terr := buf_boxes(&trak_reader, allocator)
	if terr != nil {
		return {}, terr
	}
	defer delete(trak_children)
	tkhd_body, tkhd_found := find_box(trak_children[:], make_fourcc('t', 'k', 'h', 'd'))
	if !tkhd_found {
		return {}, Mux_Error.Missing_Box
	}
	tkhd_copy, cerr := copy_bytes(tkhd_body, allocator)
	if cerr != nil {
		return {}, cerr
	}
	defer delete(tkhd_copy, allocator)
	id_at := 12
	if len(tkhd_copy) > 0 && tkhd_copy[0] == 1 {
		id_at = 20
	}
	if len(tkhd_copy) < id_at + 4 {
		return {}, Mux_Error.Truncated
	}
	be_put_u32(tkhd_copy[id_at:id_at + 4], new_id)
	out_values, oerr := make([dynamic]byte, 0, len(trak_body) + 8, allocator)
	if oerr != nil {
		return {}, oerr
	}
	trak_start, berr2 := box_begin(&out_values, make_fourcc('t', 'r', 'a', 'k'))
	if berr2 != nil {
		delete(out_values)
		return {}, berr2
	}
	for child_view in trak_children {
		child_start, berr3 := box_begin(&out_values, child_view.kind)
		if berr3 != nil {
			delete(out_values)
			return {}, berr3
		}
		body_to_write := child_view.body
		if equal_fourcc(child_view.kind, "tkhd") {
			body_to_write = tkhd_copy[:]
		}
		if write_err := safe_append_slice(&out_values, body_to_write); write_err != nil {
			delete(out_values)
			return {}, write_err
		}
		if write_err := box_end(&out_values, child_start); write_err != nil {
			delete(out_values)
			return {}, write_err
		}
	}
	if write_err := box_end(&out_values, trak_start); write_err != nil {
		delete(out_values)
		return {}, write_err
	}
	return out_values, nil
}

// fmp4_renumbered_trex copies the mvex trex with its track id set.
fmp4_renumbered_trex :: proc(moov_payload: []byte, new_id: u32, allocator := context.allocator) -> (trex_box: [dynamic]byte, err: Error) {
	moov_reader := buf_new(moov_payload)
	moov_children, berr := buf_boxes(&moov_reader, allocator)
	if berr != nil {
		return {}, berr
	}
	defer delete(moov_children)
	mvex_body, mvex_found := find_box(moov_children[:], make_fourcc('m', 'v', 'e', 'x'))
	if !mvex_found {
		return {}, Mux_Error.Missing_Box
	}
	mvex_reader := buf_new(mvex_body)
	mvex_children, merr := buf_boxes(&mvex_reader, allocator)
	if merr != nil {
		return {}, merr
	}
	defer delete(mvex_children)
	trex_body, trex_found := find_box(mvex_children[:], make_fourcc('t', 'r', 'e', 'x'))
	if !trex_found {
		return {}, Mux_Error.Missing_Box
	}
	trex_copy, cerr := copy_bytes(trex_body, allocator)
	if cerr != nil {
		return {}, cerr
	}
	defer delete(trex_copy, allocator)
	if len(trex_copy) < 8 {
		return {}, Mux_Error.Truncated
	}
	be_put_u32(trex_copy[4:8], new_id)
	out_values, oerr := make([dynamic]byte, 0, len(trex_body) + 8, allocator)
	if oerr != nil {
		return {}, oerr
	}
	trex_start, berr2 := box_begin(&out_values, make_fourcc('t', 'r', 'e', 'x'))
	if berr2 != nil {
		delete(out_values)
		return {}, berr2
	}
	if write_err := safe_append_slice(&out_values, trex_copy[:]); write_err != nil {
		delete(out_values)
		return {}, write_err
	}
	if write_err := box_end(&out_values, trex_start); write_err != nil {
		delete(out_values)
		return {}, write_err
	}
	return out_values, nil
}

// fmp4_write_mfra builds the mfra box: a tfra per track, then mfro
// holding the whole mfra size in its last 4 bytes.
fmp4_write_mfra :: proc(video: ^Fmp4_Indexed, audio: ^Fmp4_Indexed, places: ^[2][dynamic]Fmp4_Place, allocator := context.allocator) -> (mfra: [dynamic]byte, err: Error) {
	out_values, oerr := make([dynamic]byte, 0, 64, allocator)
	if oerr != nil {
		return {}, oerr
	}
	mfra_start, berr := box_begin(&out_values, make_fourcc('m', 'f', 'r', 'a'))
	if berr != nil {
		delete(out_values)
		return {}, berr
	}
	inputs := [2]^Fmp4_Indexed{video, audio}
	track_ids := [2]u32{FMP4_VIDEO_TRACK, FMP4_AUDIO_TRACK}
	for track_index in 0 ..< 2 {
		input := inputs[track_index]
		tfra_start, berr2 := box_begin_full(&out_values, make_fourcc('t', 'f', 'r', 'a'), 1, 0)
		if berr2 != nil {
			delete(out_values)
			return {}, berr2
		}
		if write_err := put_u32_be(&out_values, track_ids[track_index]); write_err != nil {
			delete(out_values)
			return {}, write_err
		}
		if write_err := put_u32_be(&out_values, 0); write_err != nil {
			delete(out_values)
			return {}, write_err
		}
		track_places := &places[track_index]
		if write_err := put_count(&out_values, len(track_places^)); write_err != nil {
			delete(out_values)
			return {}, write_err
		}
		for fragment, i in input.fragments {
			place := track_places^[i]
			divisor := u128(input.timescale)
			if divisor == 0 {
				divisor = 1
			}
			time_value := (u128(fragment.start) * u128(input.media_timescale)) / divisor
			if time_value > u128(max(u64)) {
				delete(out_values)
				return {}, Mux_Error.Does_Not_Fit
			}
			if write_err := put_u64_be(&out_values, u64(time_value)); write_err != nil {
				delete(out_values)
				return {}, write_err
			}
			if write_err := put_u64_be(&out_values, place.dst); write_err != nil {
				delete(out_values)
				return {}, write_err
			}
			if write_err := safe_append_slice(&out_values, []byte{1, 1, 1}); write_err != nil {
				delete(out_values)
				return {}, write_err
			}
		}
		if write_err := box_end(&out_values, tfra_start); write_err != nil {
			delete(out_values)
			return {}, write_err
		}
	}
	mfro_start, berr3 := box_begin_full(&out_values, make_fourcc('m', 'f', 'r', 'o'), 0, 0)
	if berr3 != nil {
		delete(out_values)
		return {}, berr3
	}
	if write_err := put_u32_be(&out_values, 0); write_err != nil {
		delete(out_values)
		return {}, write_err
	}
	if write_err := box_end(&out_values, mfro_start); write_err != nil {
		delete(out_values)
		return {}, write_err
	}
	if write_err := box_end(&out_values, mfra_start); write_err != nil {
		delete(out_values)
		return {}, write_err
	}
	if len(out_values) > int(max(u32)) {
		delete(out_values)
		return {}, Mux_Error.Does_Not_Fit
	}
	total_len := u32(len(out_values))
	at := len(out_values) - 4
	be_put_u32(out_values[at:at + 4], total_len)
	return out_values, nil
}