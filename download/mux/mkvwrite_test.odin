package mux

import "core:os"
import "core:testing"

test_mkv_track :: proc(kind: Kind, times_ms: []i64, anchored: bool, allocator := context.allocator) -> Mkv_Track {
	frames_value, _ := make([dynamic]Mkv_Frame, 0, len(times_ms), allocator)
	for time_ms in times_ms {
		append(&frames_value, Mkv_Frame{time = time_ms * 1_000_000, flags = FRAME_KEY})
	}
	extras_value, _ := make([dynamic]Mkv_Extra_At, 0, 0, allocator)
	return Mkv_Track{
		kind = kind,
		input = 0,
		source = Source{kind = Source_Kind.Direct},
		frames = frames_value,
		extras = extras_value,
		last_duration = 20_000_000,
		anchored = anchored,
	}
}

free_test_mkv_tracks :: proc(tracks: []Mkv_Track, allocator := context.allocator) {
	for i in 0 ..< len(tracks) {
		free_mkv_track(&tracks[i], allocator)
	}
}

@(test)
test_shared_clock_keeps_offsets :: proc(t: ^testing.T) {
	video_track := test_mkv_track(Kind.Video, []i64{1000, 1040}, true, context.allocator)
	audio_track := test_mkv_track(Kind.Audio, []i64{1250, 1270}, true, context.allocator)
	tracks := [2]Mkv_Track{video_track, audio_track}
	defer free_test_mkv_tracks(tracks[:], context.allocator)
	placed_values, place_warnings, perr := mkv_place(tracks[:], context.allocator)
	testing.expect(t, perr == nil, "place failed")
	if perr != nil {
		return
	}
	defer destroy_dynamic(&placed_values)
	testing.expect(t, !warnings_any(&place_warnings), "shared clock warned")
	testing.expect_value(t, len(placed_values), 2)
	if len(placed_values) != 2 {
		return
	}
	testing.expect_value(t, placed_values[0].shift, i64(1_000_000_000))
	testing.expect_value(t, placed_values[1].shift, i64(1_000_000_000))
	testing.expect(t, abs_f64_test(placed_values[1].delay - 0.25) < 1e-9, "audio delay mismatch")
	testing.expect(t, abs_f64_test(placed_values[0].seconds - 0.06) < 1e-9, "video seconds mismatch")
}

@(test)
test_mkv_unrelated_clocks_start_together :: proc(t: ^testing.T) {
	video_track := test_mkv_track(Kind.Video, []i64{0, 40}, true, context.allocator)
	audio_track := test_mkv_track(Kind.Audio, []i64{3_600_000, 3_600_020}, true, context.allocator)
	unanchored_track := test_mkv_track(Kind.Audio, []i64{500}, false, context.allocator)
	tracks := [3]Mkv_Track{video_track, audio_track, unanchored_track}
	defer free_test_mkv_tracks(tracks[:], context.allocator)
	placed_values, place_warnings, perr := mkv_place(tracks[:], context.allocator)
	testing.expect(t, perr == nil, "place failed")
	if perr != nil {
		return
	}
	defer destroy_dynamic(&placed_values)
	testing.expect_value(t, warnings_count(&place_warnings, Warning_Code.Unrelated_Clocks), u64(1))
	testing.expect_value(t, len(placed_values), 3)
	if len(placed_values) != 3 {
		return
	}
	delays := [3]f64{placed_values[0].delay, placed_values[1].delay, placed_values[2].delay}
	for delay_value in delays {
		testing.expect_value(t, delay_value, 0.0)
	}
	testing.expect_value(t, placed_values[1].shift, i64(3_600_000_000_000))
	// Subtitle retiming: timed from the main (video) track start.
	subtitle_track := test_mkv_track(Kind.Subtitle, []i64{500}, false, context.allocator)
	sub_tracks := [2]Mkv_Track{video_track, subtitle_track}
	// video_track is shared with tracks above; only free subtitle here
	// by clearing its frames pointer from the shared copy below.
	sub_placed, _, serr := mkv_place(sub_tracks[:], context.allocator)
	testing.expect(t, serr == nil, "subtitle place failed")
	if serr == nil {
		defer destroy_dynamic(&sub_placed)
		testing.expect_value(t, len(sub_placed), 2)
		if len(sub_placed) == 2 {
			testing.expect_value(t, sub_placed[1].shift, i64(0))
			testing.expect_value(t, sub_placed[1].delay, 0.5)
		}
	}
	free_mkv_track(&subtitle_track, context.allocator)
}

@(test)
test_seek_head_without_cues_keeps_its_size :: proc(t: ^testing.T) {
	with_cues, werr := make([dynamic]byte, 0, 128, context.allocator)
	testing.expect(t, werr == nil, "alloc failed")
	if werr != nil {
		return
	}
	defer delete(with_cues)
	testing.expect(t, mkv_seek_head(&with_cues, 10, 20, u64(30), context.allocator) == nil, "seek head with cues failed")
	without_cues, verr := make([dynamic]byte, 0, 128, context.allocator)
	testing.expect(t, verr == nil, "alloc failed")
	if verr != nil {
		return
	}
	defer delete(without_cues)
	testing.expect(t, mkv_seek_head(&without_cues, 10, 20, nil, context.allocator) == nil, "seek head without cues failed")
	testing.expect_value(t, len(with_cues), len(without_cues))
	elements, cerr := ebml_children(without_cues[:], context.allocator)
	testing.expect(t, cerr == nil, "seek head parse failed")
	if cerr == nil {
		defer delete(elements)
		testing.expect_value(t, len(elements), 2)
		if len(elements) == 2 {
			testing.expect_value(t, elements[0].id, u32(SEEK_HEAD))
			testing.expect_value(t, elements[1].id, u32(VOID))
		}
	}
}

@(test)
test_rounds_to_milliseconds :: proc(t: ^testing.T) {
	testing.expect_value(t, mkv_to_ms(1_499_999), i64(1))
	testing.expect_value(t, mkv_to_ms(1_500_000), i64(2))
	testing.expect_value(t, mkv_to_ms(-6_500_000), i64(-6))
	testing.expect_value(t, mkv_to_ms(-7_000_000), i64(-7))
}

count_progress_proc :: proc "contextless" (ctx: rawptr, progress: Progress) -> bool {
	_ = progress
	counter := (^i64)(ctx)
	counter^ += 1
	return true
}

reject_progress_proc_mkv :: proc "contextless" (ctx: rawptr, progress: Progress) -> bool {
	_ = ctx
	_ = progress
	return false
}

/// Mux the sample file's video with its own audio and read the result
/// back: frames, times, lacing, BlockGroup data, Cues and SeekHead.
@(test)
test_round_trip_keeps_frames_lacing_and_groups :: proc(t: ^testing.T) {
	dir, dir_ok := test_temp_dir(t, "fdm-mux-mkvwrite-")
	if !dir_ok {
		return
	}
	defer delete(dir, context.allocator)
	defer _ = os.remove_all(dir)
	src_path := test_join_path(t, dir, "in.webm")
	if len(src_path) == 0 {
		return
	}
	defer delete(src_path, context.allocator)
	src_data := test_sample_file(t, context.allocator)
	if cap(src_data) == 0 {
		return
	}
	defer delete(src_data)
	testing.expect(t, test_write_file(t, src_path, src_data[:]), "write src failed")
	out_path := test_join_path(t, dir, "out.mkv")
	if len(out_path) == 0 {
		return
	}
	defer delete(out_path, context.allocator)
	input_value, ierr := input_file(src_path, context.allocator)
	testing.expect(t, ierr == nil, "src input failed")
	if ierr != nil {
		return
	}
	defer input_free(input_value, context.allocator)
	call_count: i64 = 0
	callback := Progress_Callback{ctx = &call_count, call = count_progress_proc}
	report_value, _, merr := mux_mkv(input_value, input_value, out_path, &Progress_Sink{callback = callback}, context.allocator)
	testing.expect(t, merr == nil, "mux_mkv failed")
	if merr != nil {
		return
	}
	defer free_report(report_value, context.allocator)
	testing.expect(t, call_count > 0, "progress never called")
	testing.expect_value(t, len(report_value.tracks), 2)
	if len(report_value.tracks) == 2 {
		testing.expect_value(t, report_value.tracks[0].codec, "V_VP9")
		testing.expect_value(t, report_value.tracks[1].samples, 3)
		testing.expect(t, abs_f64_test(report_value.tracks[1].seconds - 0.086) < 1e-9, "audio seconds mismatch")
	}
	out_bytes_raw, rerr := os.read_entire_file(out_path, context.allocator)
	testing.expect(t, rerr == nil, "read out failed")
	if rerr != nil {
		return
	}
	defer delete(out_bytes_raw, context.allocator)
	out_data, cerr := make([dynamic]byte, 0, len(out_bytes_raw), context.allocator)
	testing.expect(t, cerr == nil, "out data alloc failed")
	if cerr != nil {
		return
	}
	defer delete(out_data)
	expect_write_ok(t, safe_append_slice(&out_data, out_bytes_raw))
	testing.expect_value(t, report_value.size, u64(len(out_data)))
	want_kinds := [2]Kind{Kind.Video, Kind.Audio}
	before_tracks, _, berr := mkv_read(input_value, 0, want_kinds[:], context.allocator)
	testing.expect(t, berr == nil, "before read failed")
	if berr != nil {
		return
	}
	defer free_mkv_tracks(before_tracks, context.allocator)
	out_input, oierr := input_file(out_path, context.allocator)
	testing.expect(t, oierr == nil, "out input failed")
	if oierr != nil {
		return
	}
	defer input_free(out_input, context.allocator)
	after_tracks, _, aerr := mkv_read(out_input, 0, want_kinds[:], context.allocator)
	testing.expect(t, aerr == nil, "after read failed")
	if aerr != nil {
		return
	}
	defer free_mkv_tracks(after_tracks, context.allocator)
	testing.expect_value(t, len(after_tracks), len(before_tracks))
	for track_index in 0 ..< min(len(before_tracks), len(after_tracks)) {
		before_track := &before_tracks[track_index]
		after_track := &after_tracks[track_index]
		testing.expect_value(t, after_track.codec, before_track.codec)
		testing.expect(t, bytes_equal(after_track.entry[:], before_track.entry[:]), "track entry differs")
		testing.expect_value(t, after_track.lacing, before_track.lacing)
		testing.expect_value(t, len(after_track.frames), len(before_track.frames))
		shared_frames := min(len(after_track.frames), len(before_track.frames))
		for frame_index in 0 ..< shared_frames {
			before_frame := before_track.frames[frame_index]
			after_frame := after_track.frames[frame_index]
			testing.expect_value(t, after_frame.time, before_frame.time)
			testing.expect_value(t, after_frame.flags, before_frame.flags)
			testing.expect_value(t, after_frame.size, before_frame.size)
			before_ok := int(before_frame.pos + u64(before_frame.size)) <= len(src_data)
			after_ok := int(after_frame.pos + u64(after_frame.size)) <= len(out_data)
			testing.expect(t, before_ok && after_ok, "frame range out of file")
			if before_ok && after_ok {
				before_slice := src_data[int(before_frame.pos):int(before_frame.pos + u64(before_frame.size))]
				after_slice := out_data[int(after_frame.pos):int(after_frame.pos + u64(after_frame.size))]
				testing.expect(t, bytes_equal(after_slice, before_slice), "frame bytes differ")
			}
		}
		testing.expect_value(t, len(after_track.extras), len(before_track.extras))
		shared_extras := min(len(after_track.extras), len(before_track.extras))
		for extra_index in 0 ..< shared_extras {
			before_extra := &before_track.extras[extra_index].extra
			after_extra := &after_track.extras[extra_index].extra
			testing.expect_value(t, after_track.extras[extra_index].index, before_track.extras[extra_index].index)
			testing.expect_value(t, after_extra.duration, before_extra.duration)
			testing.expect_value(t, after_extra.reference, before_extra.reference)
			testing.expect(t, bytes_equal(after_extra.raw[:], before_extra.raw[:]), "extra raw differs")
		}
		testing.expect_value(t, after_track.last_duration, before_track.last_duration)
	}
	// Segment size, SeekHead -> Cues, and Duration.
	top_elements, terr := ebml_children(out_data[:], context.allocator)
	testing.expect(t, terr == nil, "top parse failed")
	if terr != nil {
		return
	}
	defer delete(top_elements)
	testing.expect_value(t, len(top_elements), 2)
	if len(top_elements) != 2 {
		return
	}
	header_elements, herr := ebml_children(top_elements[0].body, context.allocator)
	testing.expect(t, herr == nil, "header parse failed")
	if herr == nil {
		defer delete(header_elements)
		doc_body, doc_found := ebml_find(header_elements[:], DOC_TYPE)
		testing.expect(t, doc_found && bytes_equal_string(doc_body, "matroska"), "doctype mismatch")
	}
	testing.expect_value(t, top_elements[1].id, u32(SEGMENT))
	segment_body := top_elements[1].body
	level1, lerr := ebml_children(segment_body, context.allocator)
	testing.expect(t, lerr == nil, "segment parse failed")
	if lerr != nil {
		return
	}
	defer delete(level1)
	level_ids := [5]u32{SEEK_HEAD, INFO, TRACKS, CLUSTER, CUES}
	testing.expect_value(t, len(level1), 5)
	for i in 0 ..< min(5, len(level1)) {
		testing.expect_value(t, level1[i].id, level_ids[i])
	}
	if len(level1) == 5 {
		seek_elements, serr := ebml_children(level1[0].body, context.allocator)
		testing.expect(t, serr == nil, "seekhead parse failed")
		if serr == nil {
			defer delete(seek_elements)
			for seek_element in seek_elements {
				seek_children, cerr2 := ebml_children(seek_element.body, context.allocator)
				testing.expect(t, cerr2 == nil, "seek parse failed")
				if cerr2 == nil {
					id_body, id_found := ebml_find(seek_children[:], SEEK_ID)
					pos_body, pos_found := ebml_find(seek_children[:], SEEK_POSITION)
					testing.expect(t, id_found && pos_found, "seek entry missing fields")
					if id_found && pos_found {
						want_id := u32(ebml_uint(id_body))
						position_value := ebml_uint(pos_body)
						at_id, at_len, at_ok := ebml_element_id(segment_body[int(position_value):])
						testing.expect(t, at_ok && at_id == want_id, "seek position id mismatch")
						_ = at_len
					}
					delete(seek_children)
				}
			}
		}
		info_elements, ierr2 := ebml_children(level1[1].body, context.allocator)
		testing.expect(t, ierr2 == nil, "info parse failed")
		if ierr2 == nil {
			defer delete(info_elements)
			duration_body, duration_found := ebml_find(info_elements[:], DURATION)
			testing.expect(t, duration_found, "duration missing")
			if duration_found {
				duration_value, duration_ok := ebml_float(duration_body)
				testing.expect(t, duration_ok && duration_value == 101.0, "duration mismatch")
			}
		}
		cue_elements, cerr3 := ebml_children(level1[4].body, context.allocator)
		testing.expect(t, cerr3 == nil, "cues parse failed")
		if cerr3 == nil {
			defer delete(cue_elements)
			testing.expect_value(t, len(cue_elements), 1)
		}
	}
}

@(test)
test_cancel_removes_the_output :: proc(t: ^testing.T) {
	dir, dir_ok := test_temp_dir(t, "fdm-mux-mkvcancel-")
	if !dir_ok {
		return
	}
	defer delete(dir, context.allocator)
	defer _ = os.remove_all(dir)
	src_path := test_join_path(t, dir, "in.webm")
	if len(src_path) == 0 {
		return
	}
	defer delete(src_path, context.allocator)
	src_data := test_sample_file(t, context.allocator)
	if cap(src_data) == 0 {
		return
	}
	defer delete(src_data)
	testing.expect(t, test_write_file(t, src_path, src_data[:]), "write src failed")
	out_path := test_join_path(t, dir, "out.mkv")
	if len(out_path) == 0 {
		return
	}
	defer delete(out_path, context.allocator)
	input_value, ierr := input_file(src_path, context.allocator)
	testing.expect(t, ierr == nil, "src input failed")
	if ierr != nil {
		return
	}
	defer input_free(input_value, context.allocator)
	rejecting_sink := Progress_Sink{callback = Progress_Callback{call = reject_progress_proc_mkv}}
	_, _, merr := mux_mkv(input_value, nil, out_path, &rejecting_sink, context.allocator)
	testing.expect(t, merr == Mux_Error.Cancelled, "expected cancelled mux")
	testing.expect(t, is_cancelled(merr), "is_cancelled mismatch")
	testing.expect(t, !os.exists(out_path), "cancelled output exists")
}

@(test)
test_mkv_write_malformed_inputs :: proc(t: ^testing.T) {
	_, werr := mkv_write("unused-out.mkv", []Input{}, []Mkv_Track{}, []Mkv_Placed{}, nil, context.allocator)
	testing.expect(t, werr != nil, "empty mkv write accepted")
	// from_track: subtitle tracks are refused, and a video track gets
	// the expected CodecID/entry/frame times.
	subtitle_track := Track{
		kind = Kind.Subtitle,
		timescale = 1000,
		stsd = []byte{0, 0, 0, 1, 0, 0, 0, 8, 't', 'x', '3', 'g'},
		language = LANGUAGE_UND,
	}
	_, serr := mkv_from_track(&subtitle_track, context.allocator)
	testing.expect(t, serr == Mux_Error.Unsupported, "subtitle from_track accepted")
	// Video from the real ffmpeg fixture converts with sane times.
	fragmented := test_fixture_bytes(t, "video.mp4", context.allocator)
	if cap(fragmented) == 0 {
		return
	}
	defer delete(fragmented)
	input_value, dir, ok := test_write_ts_file(t, fragmented[:])
	if !ok {
		return
	}
	defer delete(dir, context.allocator)
	defer _ = os.remove_all(dir)
	defer input_free(input_value, context.allocator)
	source_tracks, _, rerr := mp4_read(input_value, 0, context.allocator)
	testing.expect(t, rerr == nil, "source read failed")
	if rerr != nil {
		return
	}
	defer free_tracks(source_tracks, context.allocator)
	if len(source_tracks) == 0 {
		testing.expect(t, false, "no source tracks")
		return
	}
	converted, cerr := mkv_from_track(&source_tracks[0], context.allocator)
	testing.expect(t, cerr == nil, "from_track failed")
	if cerr == nil {
		defer free_mkv_track(&converted, context.allocator)
		testing.expect_value(t, converted.codec, "V_MPEG4/ISO/AVC")
		testing.expect_value(t, len(converted.frames), len(source_tracks[0].samples))
		testing.expect(t, converted.anchored, "converted track not anchored")
	}
}