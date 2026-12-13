// Writing the file: header, clusters, Cues, then the patched Segment
// size and SeekHead.

package mux

import "core:os"

// Mkv_Writer is the output file with its write position.
Mkv_Writer :: struct {
	out: Paced_Writer,
	pos: u64,
}

mkv_writer_write :: proc(writer: ^Mkv_Writer, data: []byte) -> Error {
	if err := paced_write(&writer.out, data); err != nil {
		return err
	}
	next_pos, add_ok := checked_add_u64(writer.pos, u64(len(data)))
	if !add_ok {
		return Mux_Error.Overflow
	}
	writer.pos = next_pos
	return nil
}

// mkv_cue_bytes builds the Cues element for the given cue points.
mkv_cue_bytes :: proc(cues: []Mkv_Cue, allocator := context.allocator) -> (cues_bytes: [dynamic]byte, err: Error) {
	inner, ierr := make([dynamic]byte, 0, 256, allocator)
	if ierr != nil {
		return {}, ierr
	}
	defer destroy_dynamic(&inner)
	for cue_value in cues {
		point_inner, perr := make([dynamic]byte, 0, 64, allocator)
		if perr != nil {
			return {}, perr
		}
		cue_time: u64 = 0
		if cue_value.ms > 0 {
			cue_time = u64(cue_value.ms)
		}
		point_err: Error = nil
		if point_err = ebml_put_uint(&point_inner, CUE_TIME, cue_time); point_err == nil {
			position_inner, qerr := make([dynamic]byte, 0, 32, allocator)
			if qerr != nil {
				point_err = qerr
			} else {
				if point_err = ebml_put_uint(&position_inner, CUE_TRACK, cue_value.track); point_err == nil {
					point_err = ebml_put_uint(&position_inner, CUE_CLUSTER_POSITION, cue_value.cluster)
				}
				if point_err == nil {
					point_err = ebml_put_uint(&position_inner, CUE_RELATIVE_POSITION, cue_value.relative)
				}
				if point_err == nil {
					point_err = ebml_binary(&point_inner, CUE_TRACK_POSITIONS, position_inner[:])
				}
				delete(position_inner)
			}
		}
		if point_err != nil {
			delete(point_inner)
			return {}, point_err
		}
		if write_err := ebml_binary(&inner, CUE_POINT, point_inner[:]); write_err != nil {
			delete(point_inner)
			return {}, write_err
		}
		delete(point_inner)
	}
	out_values, oerr := make([dynamic]byte, 0, len(inner) + 16, allocator)
	if oerr != nil {
		return {}, oerr
	}
	if write_err := ebml_binary(&out_values, CUES, inner[:]); write_err != nil {
		delete(out_values)
		return {}, write_err
	}
	return out_values, nil
}

// mkv_patch_segment patches the Segment size and SeekHead (with the
// Cues position when present) into the finished file; writer.out must
// already be finished (its file stays open here).
mkv_patch_segment :: proc(writer: ^Mkv_Writer, info: ^Mkv_Header_Info, cues_at: Maybe(u64), allocator := context.allocator) -> (size: u64, err: Error) {
	end_pos := writer.pos
	if ferr := paced_finish(&writer.out); ferr != nil {
		return 0, ferr
	}
	size_bytes, serr := make([dynamic]byte, 0, 8, allocator)
	if serr != nil {
		return 0, serr
	}
	defer destroy_dynamic(&size_bytes)
	segment_body_len := end_pos - info.segment
	if write_err := ebml_put_size_len(&size_bytes, segment_body_len, 8); write_err != nil {
		return 0, write_err
	}
	if werr := fmp4_write_at_exact(writer.out.file, size_bytes[:], info.segment_size_at); werr != nil {
		return 0, werr
	}
	seek_value, serr2 := make([dynamic]byte, 0, 64, allocator)
	if serr2 != nil {
		return 0, serr2
	}
	defer destroy_dynamic(&seek_value)
	if write_err := mkv_seek_head(&seek_value, info.info_pos, info.tracks_pos, cues_at, allocator); write_err != nil {
		return 0, write_err
	}
	if u64(len(seek_value)) != info.seek_head_len {
		return 0, Mux_Error.Bad_Box_Size
	}
	if werr := fmp4_write_at_exact(writer.out.file, seek_value[:], info.segment); werr != nil {
		return 0, werr
	}
	if serr3 := os.sync(writer.out.file); serr3 != nil {
		return 0, serr3
	}
	raw_size, lerr := os.file_size(writer.out.file)
	if lerr != nil {
		return 0, lerr
	}
	if raw_size < 0 {
		return 0, Mux_Error.Overflow
	}
	return u64(raw_size), nil
}

// mkv_write_clusters writes every frame into clusters interleaved by
// a time that never goes back (video with B-frames is in decode order).
mkv_write_clusters :: proc(writer: ^Mkv_Writer, state: ^Mkv_Clusters_State, placed: []Mkv_Placed, progress: ^Progress_Sink, allocator := context.allocator) -> Error {
	tracks := state.tracks
	cluster_blocks, cerr := make([dynamic]Mkv_Block_Out, 0, 64, allocator)
	if cerr != nil {
		return cerr
	}
	defer destroy_dynamic(&cluster_blocks)
	next_indexes, nerr := make([]int, len(tracks), allocator)
	if nerr != nil {
		return nerr
	}
	defer delete(next_indexes, allocator)
	clocks, clerr := make([]i64, len(tracks), allocator)
	if clerr != nil {
		return clerr
	}
	defer delete(clocks, allocator)
	for i in 0 ..< len(clocks) {
		clocks[i] = min(i64)
	}
	previous_ms, perr := make([]Maybe(i64), len(tracks), allocator)
	if perr != nil {
		return perr
	}
	defer delete(previous_ms, allocator)
	cluster_bytes: u64 = 0
	cluster_time_ms: i64 = 0
	for {
		pick_track := -1
		pick_key: i64 = 0
		for track, track_index in tracks {
			next_index := next_indexes[track_index]
			if next_index >= len(track.frames) {
				continue
			}
			frame := track.frames[next_index]
			key_time := clocks[track_index]
			shifted := saturating_sub_i64(frame.time, placed[track_index].shift)
			if shifted > key_time {
				key_time = shifted
			}
			if pick_track < 0 || key_time < pick_key {
				pick_track = track_index
				pick_key = key_time
			}
		}
		if pick_track < 0 {
			break
		}
		clocks[pick_track] = pick_key
		frame_index := next_indexes[pick_track]
		next_indexes[pick_track] += 1
		track := &tracks[pick_track]
		frame := track.frames[frame_index]
		ms_value := mkv_to_ms(saturating_sub_i64(frame.time, placed[pick_track].shift))
		block_out := Mkv_Block_Out{
			track = pick_track,
			frame = frame_index,
			ms = ms_value,
			payload = u64(frame.size) + 4,
		}
		if frame.flags & FRAME_GROUP != 0 {
			extra_value, extra_found := mkv_track_extra_at(track, frame_index)
			if !extra_found {
				return Mux_Error.Bad_Sample_Table
			}
			block_out.has_group = true
			block_out.extra_size = len(extra_value.raw)
			if extra_value.duration != nil {
				duration_raw := extra_value.duration.(u64)
				duration_i64: i64 = max(i64)
				if duration_raw <= u64(max(i64)) {
					duration_i64 = i64(duration_raw)
				}
				duration_ms := mkv_to_ms(duration_i64)
				if duration_ms < 0 {
					duration_ms = 0
				}
				block_out.group_duration = u64(duration_ms)
			}
			if frame.flags & FRAME_KEY == 0 {
				relative_value: i64 = -1
				if extra_value.reference != nil {
					relative_value = mkv_to_ms(extra_value.reference.(i64))
				} else if previous_ms[pick_track] != nil {
					relative_value = saturating_sub_i64(previous_ms[pick_track].(i64), ms_value)
				}
				if relative_value == 0 {
					relative_value = -1
				}
				block_out.group_reference = relative_value
			}
		}
		previous_ms[pick_track] = ms_value
		is_video_key := track.kind == Kind.Video && frame.flags & FRAME_KEY != 0
		age_ms := saturating_sub_i64(ms_value, cluster_time_ms)
		should_flush := false
		if len(cluster_blocks) > 0 {
			if is_video_key && cluster_bytes >= MKV_CLUSTER_MIN_AT_KEYFRAME {
				should_flush = true
			}
			if cluster_bytes >= MKV_CLUSTER_MAX_BYTES {
				should_flush = true
			}
			if age_ms >= MKV_CLUSTER_MAX_MS {
				should_flush = true
			}
			if age_ms < i64(min(i16)) || age_ms > i64(max(i16)) {
				should_flush = true
			}
		}
		if should_flush {
			if ferr := mkv_clusters_flush(state, writer, cluster_blocks[:], progress); ferr != nil {
				return ferr
			}
			clear(&cluster_blocks)
			cluster_bytes = 0
		}
		if len(cluster_blocks) == 0 {
			cluster_time_ms = ms_value
			if cluster_time_ms < 0 {
				cluster_time_ms = 0
			}
		}
		block_len, lerr := mkv_block_len(&block_out)
		if lerr != nil {
			return lerr
		}
		next_cluster_bytes, add_ok := checked_add_u64(cluster_bytes, block_len)
		if !add_ok {
			return Mux_Error.Overflow
		}
		cluster_bytes = next_cluster_bytes
		if aerr := safe_append(&cluster_blocks, block_out); aerr != nil {
			return aerr
		}
	}
	return mkv_clusters_flush(state, writer, cluster_blocks[:], progress)
}

// mkv_write writes tracks (video first) to out_path and returns the
// file size. placed comes from mkv_place over the same tracks.
mkv_write :: proc(out_path: string, inputs: []Input, tracks: []Mkv_Track, placed: []Mkv_Placed, progress: ^Progress_Sink, allocator := context.allocator) -> (size: u64, err: Error) {
	if len(tracks) == 0 || len(tracks) > 126 {
		return 0, Mux_Error.Bad_Sample_Table
	}
	data_len: u64 = 0
	for i in 0 ..< len(tracks) {
		track_size, serr := mkv_track_data_size(&tracks[i])
		if serr != nil {
			return 0, serr
		}
		next_len, add_ok := checked_add_u64(data_len, track_size)
		if !add_ok {
			return 0, Mux_Error.Overflow
		}
		data_len = next_len
	}
	if progress != nil {
		progress_total, add_ok := checked_add_u64(progress.done, data_len)
		if !add_ok {
			return 0, Mux_Error.Overflow
		}
		progress_sink_set_total(progress, progress_total)
	}
	duration_ms := 0.0
	for placed_entry in placed {
		candidate := (placed_entry.delay + placed_entry.seconds) * 1000.0
		if candidate > duration_ms {
			duration_ms = candidate
		}
	}
	file_value, ferr := os.create(out_path)
	if ferr != nil {
		return 0, ferr
	}
	defer {
		close_err := os.close(file_value)
		if err == nil && close_err != nil {
			err = close_err
		}
	}
	writer_value: Mkv_Writer
	paced_result := paced_new(file_value, &writer_value.out, allocator)
	if paced_result != nil {
		return 0, paced_result
	}
	defer paced_abort(&writer_value.out)
	header_info, herr := mkv_write_header(tracks, duration_ms, allocator)
	if herr != nil {
		return 0, herr
	}
	defer free_mkv_header_info(&header_info)
	if werr := mkv_writer_write(&writer_value, header_info.bytes[:]); werr != nil {
		return 0, werr
	}
	cue_track_index := 0
	cue_every := false
	for track, i in tracks {
		if track.kind == Kind.Video {
			cue_track_index = i
			break
		}
		if i == len(tracks) - 1 {
			cue_every = tracks[0].kind != Kind.Video
		}
	}
	clusters_state, cerr := mkv_clusters_new(tracks, inputs, header_info.segment, cue_track_index, cue_every, allocator)
	if cerr != nil {
		return 0, cerr
	}
	defer mkv_clusters_free(&clusters_state)
	if werr := mkv_write_clusters(&writer_value, &clusters_state, placed, progress, allocator); werr != nil {
		return 0, werr
	}
	if clusters_state.written != data_len {
		return 0, Mux_Error.Input_Changed
	}
	cues_pos := writer_value.pos - header_info.segment
	cues_at: Maybe(u64)
	if len(clusters_state.cues) > 0 {
		cue_bytes_value, cuerr := mkv_cue_bytes(clusters_state.cues[:], allocator)
		if cuerr != nil {
			return 0, cuerr
		}
		write_err := mkv_writer_write(&writer_value, cue_bytes_value[:])
		delete(cue_bytes_value)
		if write_err != nil {
			return 0, write_err
		}
		cues_at = cues_pos
	}
	return mkv_patch_segment(&writer_value, &header_info, cues_at, allocator)
}