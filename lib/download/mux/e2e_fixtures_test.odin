// End-to-end on the real ffmpeg fixtures in testdata/: webm + webm ->
// mkv, mp4 + webm -> mkv, and raw AAC -> TS, each read back and
// checked against the source tracks byte for byte.

package mux

import "core:os"
import "core:testing"

test_mkv_frame_bytes_equal :: proc(t: ^testing.T, got_bytes: []byte, got_frame: Mkv_Frame, want_bytes: []byte, want_frame: Mkv_Frame) {
	got_range_ok := got_frame.pos + u64(got_frame.size) <= u64(len(got_bytes))
	want_range_ok := want_frame.pos + u64(want_frame.size) <= u64(len(want_bytes))
	testing.expect(t, got_range_ok && want_range_ok, "mkv frame range out of file")
	if got_range_ok && want_range_ok {
		got_slice := got_bytes[int(got_frame.pos):int(got_frame.pos + u64(got_frame.size))]
		want_slice := want_bytes[int(want_frame.pos):int(want_frame.pos + u64(want_frame.size))]
		testing.expect(t, bytes_equal(got_slice, want_slice), "mkv frame bytes differ")
	}
}

@(test)
test_end_to_end_webm_pair_to_mkv :: proc(t: ^testing.T) {
	video_bytes := test_fixture_bytes(t, "video.webm", context.allocator)
	if cap(video_bytes) == 0 {
		return
	}
	defer delete(video_bytes)
	audio_bytes := test_fixture_bytes(t, "audio.webm", context.allocator)
	if cap(audio_bytes) == 0 {
		return
	}
	defer delete(audio_bytes)
	video_input, dir, ok := test_write_ts_file(t, video_bytes[:])
	if !ok {
		return
	}
	defer delete(dir, context.allocator)
	defer _ = os.remove_all(dir)
	defer input_free(video_input, context.allocator)
	audio_path := test_join_path(t, dir, "audio.webm")
	if len(audio_path) == 0 {
		return
	}
	defer delete(audio_path, context.allocator)
	testing.expect(t, test_write_file(t, audio_path, audio_bytes[:]), "write audio fixture failed")
	audio_input, ierr := input_file(audio_path, context.allocator)
	testing.expect(t, ierr == nil, "audio input failed")
	if ierr != nil {
		return
	}
	defer input_free(audio_input, context.allocator)
	want_video := [1]Kind{Kind.Video}
	want_audio := [1]Kind{Kind.Audio}
	want_both := [2]Kind{Kind.Video, Kind.Audio}
	source_video_tracks, _, verr := mkv_read(video_input, 0, want_video[:], context.allocator)
	testing.expect(t, verr == nil, "source video read failed")
	if verr != nil {
		return
	}
	defer free_mkv_tracks(source_video_tracks, context.allocator)
	source_audio_tracks, _, aerr := mkv_read(audio_input, 1, want_audio[:], context.allocator)
	testing.expect(t, aerr == nil, "source audio read failed")
	if aerr != nil {
		return
	}
	defer free_mkv_tracks(source_audio_tracks, context.allocator)
	out_path := test_join_path(t, dir, "pair.mkv")
	if len(out_path) == 0 {
		return
	}
	defer delete(out_path, context.allocator)
	report_value, _, merr := mux_mkv(video_input, audio_input, out_path, nil, context.allocator)
	testing.expect(t, merr == nil, "mux_mkv webm pair failed")
	if merr != nil {
		return
	}
	defer free_report(report_value, context.allocator)
	testing.expect_value(t, len(report_value.tracks), 2)
	out_input, oierr := input_file(out_path, context.allocator)
	testing.expect(t, oierr == nil, "output input failed")
	if oierr != nil {
		return
	}
	defer input_free(out_input, context.allocator)
	out_tracks, _, rerr := mkv_read(out_input, 0, want_both[:], context.allocator)
	testing.expect(t, rerr == nil, "output mkv read failed")
	if rerr != nil {
		return
	}
	defer free_mkv_tracks(out_tracks, context.allocator)
	testing.expect_value(t, len(out_tracks), 2)
	if len(out_tracks) != 2 || len(source_video_tracks) != 1 || len(source_audio_tracks) != 1 {
		return
	}
	out_bytes, rerr2 := os.read_entire_file(out_path, context.allocator)
	testing.expect(t, rerr2 == nil, "output bytes read failed")
	if rerr2 != nil {
		return
	}
	defer delete(out_bytes, context.allocator)
	testing.expect_value(t, report_value.size, u64(len(out_bytes)))
	// Earliest anchored first frame is the placement shift.
	shift_value := source_video_tracks[0].frames[0].time
	if len(source_audio_tracks[0].frames) > 0 && source_audio_tracks[0].frames[0].time < shift_value {
		shift_value = source_audio_tracks[0].frames[0].time
	}
	compare_pair :: proc(t: ^testing.T, got: ^Mkv_Track, want: ^Mkv_Track, got_bytes: []byte, want_bytes: []byte, shift_value: i64) {
		testing.expect_value(t, got.codec, want.codec)
		testing.expect_value(t, len(got.frames), len(want.frames))
		shared := min(len(got.frames), len(want.frames))
		for i in 0 ..< shared {
			testing.expect_value(t, got.frames[i].time, want.frames[i].time - shift_value)
			testing.expect_value(t, got.frames[i].size, want.frames[i].size)
			test_mkv_frame_bytes_equal(t, got_bytes, got.frames[i], want_bytes, want.frames[i])
		}
	}
	compare_pair(t, &out_tracks[0], &source_video_tracks[0], out_bytes, video_bytes[:], shift_value)
	compare_pair(t, &out_tracks[1], &source_audio_tracks[0], out_bytes, audio_bytes[:], shift_value)
}

@(test)
test_end_to_end_mp4_plus_webm_to_mkv :: proc(t: ^testing.T) {
	video_bytes := test_fixture_bytes(t, "video.mp4", context.allocator)
	if cap(video_bytes) == 0 {
		return
	}
	defer delete(video_bytes)
	audio_bytes := test_fixture_bytes(t, "audio.webm", context.allocator)
	if cap(audio_bytes) == 0 {
		return
	}
	defer delete(audio_bytes)
	video_input, dir, ok := test_write_ts_file(t, video_bytes[:])
	if !ok {
		return
	}
	defer delete(dir, context.allocator)
	defer _ = os.remove_all(dir)
	defer input_free(video_input, context.allocator)
	audio_path := test_join_path(t, dir, "audio.webm")
	if len(audio_path) == 0 {
		return
	}
	defer delete(audio_path, context.allocator)
	testing.expect(t, test_write_file(t, audio_path, audio_bytes[:]), "write audio fixture failed")
	audio_input, ierr := input_file(audio_path, context.allocator)
	testing.expect(t, ierr == nil, "audio input failed")
	if ierr != nil {
		return
	}
	defer input_free(audio_input, context.allocator)
	source_tracks, _, serr := mp4_read(video_input, 0, context.allocator)
	testing.expect(t, serr == nil, "mp4 source read failed")
	if serr != nil {
		return
	}
	defer free_tracks(source_tracks, context.allocator)
	testing.expect_value(t, len(source_tracks), 1)
	if len(source_tracks) != 1 {
		return
	}
	want_audio := [1]Kind{Kind.Audio}
	source_audio_tracks, _, aerr := mkv_read(audio_input, 1, want_audio[:], context.allocator)
	testing.expect(t, aerr == nil, "webm audio read failed")
	if aerr != nil {
		return
	}
	defer free_mkv_tracks(source_audio_tracks, context.allocator)
	out_path := test_join_path(t, dir, "mixed.mkv")
	if len(out_path) == 0 {
		return
	}
	defer delete(out_path, context.allocator)
	report_value, _, merr := mux_mkv(video_input, audio_input, out_path, nil, context.allocator)
	testing.expect(t, merr == nil, "mux_mkv mp4+webm failed")
	if merr != nil {
		return
	}
	defer free_report(report_value, context.allocator)
	testing.expect_value(t, len(report_value.tracks), 2)
	if len(report_value.tracks) == 2 {
		testing.expect_value(t, report_value.tracks[0].codec, "V_MPEG4/ISO/AVC")
		testing.expect_value(t, report_value.tracks[1].codec, "A_OPUS")
	}
	out_input, oierr := input_file(out_path, context.allocator)
	testing.expect(t, oierr == nil, "output input failed")
	if oierr != nil {
		return
	}
	defer input_free(out_input, context.allocator)
	want_both := [2]Kind{Kind.Video, Kind.Audio}
	out_tracks, _, rerr := mkv_read(out_input, 0, want_both[:], context.allocator)
	testing.expect(t, rerr == nil, "mixed output read failed")
	if rerr != nil {
		return
	}
	defer free_mkv_tracks(out_tracks, context.allocator)
	testing.expect_value(t, len(out_tracks), 2)
	if len(out_tracks) != 2 || len(source_audio_tracks) != 1 {
		return
	}
	out_bytes, rerr2 := os.read_entire_file(out_path, context.allocator)
	testing.expect(t, rerr2 == nil, "mixed bytes read failed")
	if rerr2 != nil {
		return
	}
	defer delete(out_bytes, context.allocator)
	// Video frames: same count/sizes/bytes as the MP4 samples.
	out_video := &out_tracks[0]
	source_video := &source_tracks[0]
	testing.expect_value(t, len(out_video.frames), len(source_video.samples))
	shared_video := min(len(out_video.frames), len(source_video.samples))
	for i in 0 ..< shared_video {
		out_frame := out_video.frames[i]
		source_sample := source_video.samples[i]
		testing.expect_value(t, out_frame.size, source_sample.size)
		out_range_ok := out_frame.pos + u64(out_frame.size) <= u64(len(out_bytes))
		source_range_ok := source_sample.pos + u64(source_sample.size) <= u64(len(video_bytes))
		testing.expect(t, out_range_ok && source_range_ok, "video sample range out of file")
		if out_range_ok && source_range_ok {
			got_slice := out_bytes[int(out_frame.pos):int(out_frame.pos + u64(out_frame.size))]
			want_slice := video_bytes[int(source_sample.pos):int(source_sample.pos + u64(source_sample.size))]
			testing.expect(t, bytes_equal(got_slice, want_slice), "video sample bytes differ")
		}
	}
	// Audio frames: same count/sizes/bytes as the WebM source.
	out_audio := &out_tracks[1]
	source_audio := &source_audio_tracks[0]
	testing.expect_value(t, len(out_audio.frames), len(source_audio.frames))
	shared_audio := min(len(out_audio.frames), len(source_audio.frames))
	for i in 0 ..< shared_audio {
		testing.expect_value(t, out_audio.frames[i].size, source_audio.frames[i].size)
		test_mkv_frame_bytes_equal(t, out_bytes, out_audio.frames[i], audio_bytes[:], source_audio.frames[i])
	}
}

@(test)
test_end_to_end_aac_to_ts :: proc(t: ^testing.T) {
	video_bytes := test_fixture_bytes(t, "stream0.ts", context.allocator)
	if cap(video_bytes) == 0 {
		return
	}
	defer delete(video_bytes)
	video_input, dir, ok := test_write_ts_file(t, video_bytes[:])
	if !ok {
		return
	}
	defer delete(dir, context.allocator)
	defer _ = os.remove_all(dir)
	defer input_free(video_input, context.allocator)
	// Raw ADTS audio: three made frames with payload patterns.
	audio_bytes, aerr := make([dynamic]byte, 0, 128, context.allocator)
	testing.expect(t, aerr == nil, "aac alloc failed")
	if aerr != nil {
		return
	}
	defer delete(audio_bytes)
	for _ in 0 ..< 3 {
		frame_bytes, ferr := make_adts_frame(10, context.allocator)
		if ferr != nil {
			testing.expect(t, false, "adts frame failed")
			return
		}
		expect_write_ok(t, safe_append_slice(&audio_bytes, frame_bytes[:]))
		delete(frame_bytes)
	}
	audio_path := test_join_path(t, dir, "audio.aac")
	if len(audio_path) == 0 {
		return
	}
	defer delete(audio_path, context.allocator)
	testing.expect(t, test_write_file(t, audio_path, audio_bytes[:]), "write aac failed")
	audio_input, ierr := input_file(audio_path, context.allocator)
	testing.expect(t, ierr == nil, "aac input failed")
	if ierr != nil {
		return
	}
	defer input_free(audio_input, context.allocator)
	out_path := test_join_path(t, dir, "joined.ts")
	if len(out_path) == 0 {
		return
	}
	defer delete(out_path, context.allocator)
	report_value, _, merr := mux_ts(video_input, audio_input, out_path, nil, context.allocator)
	testing.expect(t, merr == nil, "mux_ts aac failed")
	if merr != nil {
		return
	}
	defer free_report(report_value, context.allocator)
	testing.expect_value(t, len(report_value.tracks), 2)
	if len(report_value.tracks) == 2 {
		testing.expect_value(t, report_value.tracks[0].codec, "ts:0x1b")
		testing.expect_value(t, report_value.tracks[1].codec, "ts:0x0f")
		testing.expect_value(t, report_value.tracks[1].samples, 1)
	}
	out_input, oierr := input_file(out_path, context.allocator)
	testing.expect(t, oierr == nil, "output input failed")
	if oierr != nil {
		return
	}
	defer input_free(out_input, context.allocator)
	program, perr := ts_probe_program(out_input, context.allocator)
	testing.expect(t, perr == nil, "output probe failed")
	if perr != nil {
		return
	}
	defer free_ts_program(&program, context.allocator)
	testing.expect_value(t, len(program.streams), 2)
	audio_pid_value: u16 = 0
	video_pid_value: u16 = 0
	for stream_row in program.streams {
		if stream_row.stream_type == TS_STREAM_AAC {
			audio_pid_value = stream_row.pid
		}
		if stream_row.stream_type == TS_STREAM_H264 {
			video_pid_value = stream_row.pid
		}
	}
	testing.expect(t, audio_pid_value != 0 && video_pid_value != 0, "output streams missing")
	// Audio read back: three frames of the made payload pattern.
	audio_source := Source{kind = Source_Kind.Ts_Audio, pid = audio_pid_value}
	audio_cursor, cerr := ts_frame_cursor_new(out_input, audio_source, context.allocator)
	testing.expect(t, cerr == nil, "audio cursor failed")
	if cerr == nil {
		defer ts_frame_cursor_free(&audio_cursor)
		audio_out, aoerr := make([dynamic]byte, 0, 64, context.allocator)
		testing.expect(t, aoerr == nil, "audio out alloc failed")
		if aoerr == nil {
			defer delete(audio_out)
			expected_payload := [10]byte{0, 1, 2, 3, 4, 5, 6, 7, 8, 9}
			for _ in 0 ..< 3 {
				before_len := len(audio_out)
				frame_size, has_frame, ferr2 := ts_frame_cursor_next(&audio_cursor, &audio_out)
				testing.expect(t, ferr2 == nil && has_frame, "audio cursor frame missing")
				testing.expect_value(t, frame_size, 10)
				if has_frame {
					testing.expect(t, bytes_equal(audio_out[before_len:], expected_payload[:]), "audio payload bytes differ")
				}
			}
		}
	}
	// Video read back: cursor frames byte-equal to the source's first frames.
	source_program, serr := ts_probe_program(video_input, context.allocator)
	testing.expect(t, serr == nil, "source probe failed")
	if serr == nil {
		defer free_ts_program(&source_program, context.allocator)
		source_video_pid: u16 = 0
		for stream_row in source_program.streams {
			if stream_row.stream_type == TS_STREAM_H264 {
				source_video_pid = stream_row.pid
			}
		}
		source_cursor, scerr := ts_frame_cursor_new(video_input, Source{kind = Source_Kind.Ts_Video, pid = source_video_pid}, context.allocator)
		testing.expect(t, scerr == nil, "source cursor failed")
		if scerr == nil {
			defer ts_frame_cursor_free(&source_cursor)
			out_cursor, ocerr := ts_frame_cursor_new(out_input, Source{kind = Source_Kind.Ts_Video, pid = video_pid_value}, context.allocator)
			testing.expect(t, ocerr == nil, "out cursor failed")
			if ocerr == nil {
				defer ts_frame_cursor_free(&out_cursor)
				source_buf, serr2 := make([dynamic]byte, 0, 4096, context.allocator)
				out_buf, oerr2 := make([dynamic]byte, 0, 4096, context.allocator)
				testing.expect(t, serr2 == nil && oerr2 == nil, "cursor bufs alloc failed")
				if serr2 == nil && oerr2 == nil {
					defer delete(source_buf)
					defer delete(out_buf)
					for _ in 0 ..< 3 {
						source_before := len(source_buf)
						out_before := len(out_buf)
						_, source_has, _ := ts_frame_cursor_next(&source_cursor, &source_buf)
						_, out_has, _ := ts_frame_cursor_next(&out_cursor, &out_buf)
						testing.expect(t, source_has && out_has, "video cursor frame missing")
						if source_has && out_has {
							testing.expect(t, bytes_equal(out_buf[out_before:], source_buf[source_before:]), "video frame bytes differ")
						}
					}
				}
			}
		}
	}
}