// The top-level mux glue: index-pass dispatch by container (load),
// and the mux_mp4, mux_mkv (with subtitles) and mux_ts muxers.

package mux

// mux_remove_partial removes a partial output after a failed mux.
mux_remove_partial :: proc(out_path: string) {
	ts_remove_aside(out_path)
}

mux_merge_warnings :: proc(target: ^Mux_Warnings, source: Mux_Warnings) {
	source_copy := source
	for code_int in 0 ..< 5 {
		code_value := Warning_Code(code_int)
		warnings_add(target, code_value, warnings_count(&source_copy, code_value))
	}
}

// mux_load_tracks is the index pass for one input for MP4-family
// muxers: the tracks of want kinds it has, with warnings returned.
mux_load_tracks :: proc(input: Input, input_index: int, want: []Kind, sink: ^Progress_Sink, allocator := context.allocator) -> (tracks: [dynamic]Track, warnings: Mux_Warnings, err: Error) {
	input_format, perr := probe_input(input, allocator)
	if perr != nil {
		return {}, warnings, perr
	}
	position_value := index_position_new(sink)
	loaded_tracks: [dynamic]Track
	switch input_format {
	case .Mp4:
		tracks_value, file_warnings, rerr := mp4_read(input, input_index, allocator)
		warnings = file_warnings
		if rerr != nil {
			return {}, warnings, rerr
		}
		loaded_tracks = tracks_value
	case .MpegTs:
		tracks_value, file_warnings, rerr := ts_read_with(input, input_index, want, &position_value, allocator)
		warnings = file_warnings
		if rerr != nil {
			return {}, warnings, rerr
		}
		loaded_tracks = tracks_value
	case .Adts:
		single_track, file_warnings, rerr := ts_read_adts(input, input_index, allocator)
		warnings = file_warnings
		if rerr != nil {
			return {}, warnings, rerr
		}
		single_list, aerr := make([dynamic]Track, 0, 1, allocator)
		if aerr != nil {
			free_one_track(single_track, allocator)
			return {}, warnings, aerr
		}
		if aerr2 := safe_append(&single_list, single_track); aerr2 != nil {
			free_one_track(single_track, allocator)
			delete(single_list)
			return {}, warnings, aerr2
		}
		loaded_tracks = single_list
	case .Matroska:
		return {}, warnings, Mux_Error.Not_Matroska
	case .Unknown:
		return {}, warnings, Mux_Error.Bad_Descriptor
	}
	total_len, lerr := input_len(input)
	if lerr != nil {
		free_tracks(loaded_tracks, allocator)
		return {}, warnings, lerr
	}
	if ferr := index_position_finish(&position_value, total_len); ferr != nil {
		free_tracks(loaded_tracks, allocator)
		return {}, warnings, ferr
	}
	// Filter to wanted kinds in place (mp4_read returns every kind).
	write_index := 0
	for read_index in 0 ..< len(loaded_tracks) {
		if ts_want_contains(want, loaded_tracks[read_index].kind) {
			if write_index != read_index {
				loaded_tracks[write_index] = loaded_tracks[read_index]
			}
			write_index += 1
		} else {
			free_one_track(loaded_tracks[read_index], allocator)
		}
	}
	if rerr := resize(&loaded_tracks, write_index); rerr != nil {
		free_tracks(loaded_tracks, allocator)
		return {}, warnings, rerr
	}
	return loaded_tracks, warnings, nil
}

// mux_load_mkv_tracks indexes one input for the MKV muxer: Matroska
// inputs stay as MkvTracks; others convert through mkv_from_track.
mux_load_mkv_tracks :: proc(input: Input, input_index: int, want: []Kind, sink: ^Progress_Sink, allocator := context.allocator) -> (tracks: [dynamic]Mkv_Track, warnings: Mux_Warnings, err: Error) {
	input_format, perr := probe_input(input, allocator)
	if perr != nil {
		return {}, warnings, perr
	}
	if input_format == Format.Matroska {
		position_value := index_position_new(sink)
		mkv_tracks, file_warnings, rerr := mkv_read_with(input, input_index, want, &position_value, allocator)
		warnings = file_warnings
		if rerr != nil {
			return {}, warnings, rerr
		}
		total_len, lerr := input_len(input)
		if lerr != nil {
			free_mkv_tracks(mkv_tracks, allocator)
			return {}, warnings, lerr
		}
		if ferr := index_position_finish(&position_value, total_len); ferr != nil {
			free_mkv_tracks(mkv_tracks, allocator)
			return {}, warnings, ferr
		}
		return mkv_tracks, warnings, nil
	}
	source_tracks, load_warnings, lerr2 := mux_load_tracks(input, input_index, want, sink, allocator)
	warnings = load_warnings
	if lerr2 != nil {
		return {}, warnings, lerr2
	}
	defer free_tracks(source_tracks, allocator)
	converted, cerr := make([dynamic]Mkv_Track, 0, len(source_tracks), allocator)
	if cerr != nil {
		return {}, warnings, cerr
	}
	for i in 0 ..< len(source_tracks) {
		converted_track, conv_err := mkv_from_track(&source_tracks[i], allocator)
		if conv_err != nil {
			free_mkv_tracks(converted, allocator)
			return {}, warnings, conv_err
		}
		if aerr := safe_append(&converted, converted_track); aerr != nil {
			free_mkv_track(&converted_track, allocator)
			free_mkv_tracks(converted, allocator)
			return {}, warnings, aerr
		}
	}
	return converted, warnings, nil
}

mux_sort_mkv_video_first :: proc(tracks: ^[dynamic]Mkv_Track, allocator := context.allocator) -> Error {
	sorted, aerr := make([dynamic]Mkv_Track, 0, len(tracks^), allocator)
	if aerr != nil {
		return aerr
	}
	pass_kinds := [2]bool{true, false}
	for pass_is_video in pass_kinds {
		for track in tracks^ {
			if (track.kind == Kind.Video) == pass_is_video {
				if aerr2 := safe_append(&sorted, track); aerr2 != nil {
					delete(sorted)
					return aerr2
				}
			}
		}
	}
	if cap(tracks^) > 0 {
		delete(tracks^)
	}
	tracks^ = sorted
	return nil
}

// mux_mkv muxes video and (optionally) a separate audio into one
// Matroska file at out_path, copying frames. On error the partial
// output is removed.
mux_mkv :: proc(video: Input, audio: Maybe(Input), out_path: string, progress: ^Progress_Sink, allocator := context.allocator) -> (report: Report, warnings: Mux_Warnings, err: Error) {
	return mux_mkv_with(video, audio, nil, out_path, progress, allocator)
}

// mux_mkv_with is mux_mkv with subtitle languages as S_TEXT/UTF8
// tracks, their cues timed from the video's first frame and cut at
// its end (plan p3a9). On error the partial output is removed.
mux_mkv_with :: proc(video: Input, audio: Maybe(Input), subtitles: []Subtitle_Track, out_path: string, progress: ^Progress_Sink, allocator := context.allocator) -> (report: Report, warnings: Mux_Warnings, err: Error) {
	report_value, file_warnings, inner_err := mux_mkv_inner(video, audio, subtitles, out_path, progress, allocator)
	warnings = file_warnings
	if inner_err != nil {
		mux_remove_partial(out_path)
		return {}, warnings, inner_err
	}
	return report_value, warnings, nil
}

mux_mkv_inner :: proc(video: Input, audio: Maybe(Input), subtitles: []Subtitle_Track, out_path: string, progress: ^Progress_Sink, allocator := context.allocator) -> (report: Report, warnings: Mux_Warnings, err: Error) {
	inputs_array := [2]Input{video, {}}
	input_count := 1
	if audio != nil {
		inputs_array[1] = audio.(Input)
		input_count = 2
	}
	inputs_slice := inputs_array[:input_count]
	total_len: u64 = 0
	for input_value in inputs_slice {
		one_len, lerr := input_len(input_value)
		if lerr != nil {
			return {}, warnings, lerr
		}
		next_total, add_ok := checked_add_u64(total_len, one_len)
		if !add_ok {
			return {}, warnings, Mux_Error.Overflow
		}
		total_len = next_total
	}
	local_sink: Progress_Sink
	sink := progress
	if sink == nil {
		sink = &local_sink
	}
	sink_total, mul_ok := checked_mul_u64(total_len, 2)
	if !mul_ok {
		return {}, warnings, Mux_Error.Overflow
	}
	progress_sink_set_total(sink, sink_total)
	want_video_only := [1]Kind{Kind.Video}
	want_both := [2]Kind{Kind.Video, Kind.Audio}
	tracks_value: [dynamic]Mkv_Track
	if audio != nil {
		loaded, load_warnings, lerr := mux_load_mkv_tracks(video, 0, want_video_only[:], sink, allocator)
		mux_merge_warnings(&warnings, load_warnings)
		if lerr != nil {
			return {}, warnings, lerr
		}
		tracks_value = loaded
	} else {
		loaded, load_warnings, lerr := mux_load_mkv_tracks(video, 0, want_both[:], sink, allocator)
		mux_merge_warnings(&warnings, load_warnings)
		if lerr != nil {
			return {}, warnings, lerr
		}
		tracks_value = loaded
	}
	defer {
		free_mkv_tracks(tracks_value, allocator)
	}
	if audio != nil {
		want_audio := [1]Kind{Kind.Audio}
		audio_tracks, load_warnings2, lerr := mux_load_mkv_tracks(audio.(Input), 1, want_audio[:], sink, allocator)
		mux_merge_warnings(&warnings, load_warnings2)
		if lerr != nil {
			return {}, warnings, lerr
		}
		if len(audio_tracks) == 0 {
			delete(audio_tracks)
			return {}, warnings, Mux_Error.No_Stream
		}
		appended_count := 0
		append_err: Error = nil
		for audio_index in 0 ..< len(audio_tracks) {
			if aerr := safe_append(&tracks_value, audio_tracks[audio_index]); aerr != nil {
				append_err = aerr
				break
			}
			appended_count += 1
		}
		if append_err != nil {
			for remaining_index in appended_count ..< len(audio_tracks) {
				free_mkv_track(&audio_tracks[remaining_index], allocator)
			}
			delete(audio_tracks)
			return {}, warnings, append_err
		}
		delete(audio_tracks)
	}
	has_video := false
	for track in tracks_value {
		if track.kind == Kind.Video {
			has_video = true
		}
	}
	if !has_video && audio != nil {
		return {}, warnings, Mux_Error.No_Stream
	}
	if len(tracks_value) == 0 {
		return {}, warnings, Mux_Error.No_Stream
	}
	if serr := mux_sort_mkv_video_first(&tracks_value, allocator); serr != nil {
		return {}, warnings, serr
	}
	if len(subtitles) > 0 {
		main_index := 0
		for track_value, track_pos in tracks_value {
			if track_value.kind == Kind.Video {
				main_index = track_pos
				break
			}
		}
		main_track := &tracks_value[main_index]
		first_time: i64 = 0
		last_time: i64 = 0
		if len(main_track.frames) > 0 {
			first_time = main_track.frames[0].time
			last_time = main_track.frames[0].time
			for frame_value in main_track.frames {
				if frame_value.time < first_time {
					first_time = frame_value.time
				}
				if frame_value.time > last_time {
					last_time = frame_value.time
				}
			}
		}
		last_end := saturating_add_i64(last_time, main_track.last_duration)
		diff_ns := saturating_sub_i64(last_end, first_time)
		if diff_ns < 0 {
			diff_ns = 0
		}
		limit_ms := u64(diff_ns / 1_000_000)
		sub_tracks, sub_err := subs_mkv_tracks(subtitles, limit_ms, allocator)
		if sub_err != nil {
			return {}, warnings, sub_err
		}
		appended_count := 0
		append_err: Error = nil
		for sub_index in 0 ..< len(sub_tracks) {
			if aerr := safe_append(&tracks_value, sub_tracks[sub_index]); aerr != nil {
				append_err = aerr
				break
			}
			appended_count += 1
		}
		if append_err != nil {
			for remaining_index in appended_count ..< len(sub_tracks) {
				free_mkv_track(&sub_tracks[remaining_index], allocator)
			}
			delete(sub_tracks)
			return {}, warnings, append_err
		}
		delete(sub_tracks)
	}
	placed_values, place_warnings, perr := mkv_place(tracks_value[:], allocator)
	mux_merge_warnings(&warnings, place_warnings)
	if perr != nil {
		return {}, warnings, perr
	}
	defer destroy_dynamic(&placed_values)
	size_value, werr := mkv_write(out_path, inputs_slice, tracks_value[:], placed_values[:], sink, allocator)
	if werr != nil {
		return {}, warnings, werr
	}
	if rerr := progress_sink_report(sink); rerr != nil {
		return {}, warnings, rerr
	}
	report_tracks, terr := make([dynamic]Track_Report, 0, len(tracks_value), allocator)
	if terr != nil {
		return {}, warnings, terr
	}
	report_value := Report{size = size_value, tracks = report_tracks}
	for track, i in tracks_value {
		codec_clone, cerr := ts_clone_text(track.codec, allocator)
		if cerr != nil {
			free_report(report_value, allocator)
			return {}, warnings, cerr
		}
		entry := Track_Report{
			kind = track.kind,
			codec = codec_clone,
			samples = len(track.frames),
			seconds = placed_values[i].seconds,
			delay = placed_values[i].delay,
		}
		if aerr := safe_append(&report_value.tracks, entry); aerr != nil {
			if len(codec_clone) > 0 {
				delete(codec_clone, allocator)
			}
			free_report(report_value, allocator)
			return {}, warnings, aerr
		}
	}
	return report_value, warnings, nil
}

// mux_sort_tracks_video_first stably sorts tracks video first, as IDM
// writes them.
mux_sort_tracks_video_first :: proc(tracks: ^[dynamic]Track, allocator := context.allocator) -> Error {
	sorted, aerr := make([dynamic]Track, 0, len(tracks^), allocator)
	if aerr != nil {
		return aerr
	}
	pass_kinds := [2]bool{true, false}
	for pass_is_video in pass_kinds {
		for track in tracks^ {
			if (track.kind == Kind.Video) == pass_is_video {
				if aerr2 := safe_append(&sorted, track); aerr2 != nil {
					delete(sorted)
					return aerr2
				}
			}
		}
	}
	if cap(tracks^) > 0 {
		delete(tracks^)
	}
	tracks^ = sorted
	return nil
}

// mux_mp4 muxes video and (optionally) a separate audio into one MP4
// at out_path, copying the samples in IDM's layout. Without audio,
// every audio and video track of video is kept (TS to MP4, fMP4
// defragmenting); with audio, the video track(s) of video and the
// audio track(s) of audio. On error the partial output is removed.
mux_mp4 :: proc(video: Input, audio: Maybe(Input), out_path: string, progress: ^Progress_Sink, allocator := context.allocator) -> (report: Report, warnings: Mux_Warnings, err: Error) {
	return mux_mp4_with(video, audio, out_path, Mp4_Options{}, progress, allocator)
}

// mux_mp4_with is mux_mp4 with a chosen output layout. On error the
// partial output is removed.
mux_mp4_with :: proc(video: Input, audio: Maybe(Input), out_path: string, options: Mp4_Options, progress: ^Progress_Sink, allocator := context.allocator) -> (report: Report, warnings: Mux_Warnings, err: Error) {
	report_value, file_warnings, inner_err := mux_mp4_inner(video, audio, out_path, options, progress, allocator)
	warnings = file_warnings
	if inner_err != nil {
		mux_remove_partial(out_path)
		return {}, warnings, inner_err
	}
	return report_value, warnings, nil
}

mux_mp4_inner :: proc(video: Input, audio: Maybe(Input), out_path: string, options: Mp4_Options, progress: ^Progress_Sink, allocator := context.allocator) -> (report: Report, warnings: Mux_Warnings, err: Error) {
	inputs_array := [2]Input{video, {}}
	input_count := 1
	if audio != nil {
		inputs_array[1] = audio.(Input)
		input_count = 2
	}
	inputs_slice := inputs_array[:input_count]
	total_len: u64 = 0
	for input_value in inputs_slice {
		one_len, lerr := input_len(input_value)
		if lerr != nil {
			return {}, warnings, lerr
		}
		next_total, add_ok := checked_add_u64(total_len, one_len)
		if !add_ok {
			return {}, warnings, Mux_Error.Overflow
		}
		total_len = next_total
	}
	local_sink: Progress_Sink
	sink := progress
	if sink == nil {
		sink = &local_sink
	}
	sink_total, mul_ok := checked_mul_u64(total_len, 2)
	if !mul_ok {
		return {}, warnings, Mux_Error.Overflow
	}
	progress_sink_set_total(sink, sink_total)
	want_video_only := [1]Kind{Kind.Video}
	want_both := [2]Kind{Kind.Video, Kind.Audio}
	tracks_value: [dynamic]Track
	if audio != nil {
		loaded, load_warnings, lerr := mux_load_tracks(video, 0, want_video_only[:], sink, allocator)
		mux_merge_warnings(&warnings, load_warnings)
		if lerr != nil {
			return {}, warnings, lerr
		}
		tracks_value = loaded
	} else {
		loaded, load_warnings, lerr := mux_load_tracks(video, 0, want_both[:], sink, allocator)
		mux_merge_warnings(&warnings, load_warnings)
		if lerr != nil {
			return {}, warnings, lerr
		}
		tracks_value = loaded
	}
	defer {
		free_tracks(tracks_value, allocator)
	}
	if audio != nil {
		want_audio := [1]Kind{Kind.Audio}
		audio_tracks, load_warnings2, lerr := mux_load_tracks(audio.(Input), 1, want_audio[:], sink, allocator)
		mux_merge_warnings(&warnings, load_warnings2)
		if lerr != nil {
			return {}, warnings, lerr
		}
		if len(audio_tracks) == 0 {
			delete(audio_tracks)
			return {}, warnings, Mux_Error.No_Stream
		}
		appended_count := 0
		append_err: Error = nil
		for audio_index in 0 ..< len(audio_tracks) {
			if aerr := safe_append(&tracks_value, audio_tracks[audio_index]); aerr != nil {
				append_err = aerr
				break
			}
			appended_count += 1
		}
		if append_err != nil {
			for remaining_index in appended_count ..< len(audio_tracks) {
				free_one_track(audio_tracks[remaining_index], allocator)
			}
			delete(audio_tracks)
			return {}, warnings, append_err
		}
		delete(audio_tracks)
	}
	has_video := false
	for track in tracks_value {
		if track.kind == Kind.Video {
			has_video = true
		}
	}
	if !has_video && audio != nil {
		return {}, warnings, Mux_Error.No_Stream
	}
	if len(tracks_value) == 0 {
		return {}, warnings, Mux_Error.No_Stream
	}
	if serr := mux_sort_tracks_video_first(&tracks_value, allocator); serr != nil {
		return {}, warnings, serr
	}
	size_value, write_warnings, werr := mp4_write(out_path, inputs_slice, tracks_value[:], options, sink, allocator)
	mux_merge_warnings(&warnings, write_warnings)
	if werr != nil {
		return {}, warnings, werr
	}
	if rerr := progress_sink_report(sink); rerr != nil {
		return {}, warnings, rerr
	}
	edits_value, align_warnings, aerr := track_align(tracks_value[:], allocator)
	mux_merge_warnings(&warnings, align_warnings)
	if aerr != nil {
		return {}, warnings, aerr
	}
	defer destroy_dynamic(&edits_value)
	report_tracks, terr := make([dynamic]Track_Report, 0, len(tracks_value), allocator)
	if terr != nil {
		return {}, warnings, terr
	}
	report_value := Report{size = size_value, tracks = report_tracks}
	for track_index in 0 ..< len(tracks_value) {
		track_ref := &tracks_value[track_index]
		codec_clone, cerr := ts_clone_text(track_ref.codec, allocator)
		if cerr != nil {
			free_report(report_value, allocator)
			return {}, warnings, cerr
		}
		delay_value: f64 = 0
		if track_index < len(edits_value) {
			delay_value = edits_value[track_index].empty_seconds
		}
		entry := Track_Report{
			kind    = track_ref.kind,
			codec   = codec_clone,
			samples = len(track_ref.samples),
			seconds = track_seconds(track_ref),
			delay   = delay_value,
		}
		if aerr2 := safe_append(&report_value.tracks, entry); aerr2 != nil {
			if len(codec_clone) > 0 {
				delete(codec_clone, allocator)
			}
			free_report(report_value, allocator)
			return {}, warnings, aerr2
		}
	}
	return report_value, warnings, nil
}
// mux_ts is IDM's jts: mux an MPEG-TS video with a separate audio
// (MPEG-TS or raw ADTS AAC) into one MPEG-TS at out_path. On error the
// partial output is removed.
mux_ts :: proc(video: Input, audio: Input, out_path: string, progress: ^Progress_Sink, allocator := context.allocator) -> (report: Report, warnings: Mux_Warnings, err: Error) {
	report_value, file_warnings, inner_err := ts_mux(video, audio, out_path, progress, allocator)
	warnings = file_warnings
	if inner_err != nil {
		mux_remove_partial(out_path)
		return {}, warnings, inner_err
	}
	return report_value, warnings, nil
}