package mux

import "core:os"
import "core:testing"

// mux_mp4 has no dedicated Rust unit tests (stream_tests compose the
// same conversion by hand), so these cover it on the testdata fixtures:
// the joined TS segments byte-for-byte against that composition, a
// separate ADTS audio with a video MP4, and partial-output removal.

@(test)
test_mux_mp4_converts_ts_segments :: proc(t: ^testing.T) {
	dir_value, dir_ok := test_temp_dir(t, "fdm-mux-mp4-ts-")
	if !dir_ok {
		return
	}
	defer delete(dir_value, context.allocator)
	defer _ = os.remove_all(dir_value)
	part_paths, perr := make([dynamic]string, 0, 4, context.allocator)
	testing.expect(t, perr == nil, "parts alloc failed")
	if perr != nil {
		return
	}
	defer {
		for part_path in part_paths {
			if len(part_path) > 0 {
				delete(part_path, context.allocator)
			}
		}
		delete(part_paths)
	}
	for i in 0 ..< 4 {
		segment := test_fixture_bytes(t, test_stream_segment_name(i), context.allocator)
		if cap(segment) == 0 {
			return
		}
		name_buffer: [7]byte
		name_buffer[0] = 's'
		name_buffer[1] = 'e'
		name_buffer[2] = 'g'
		name_buffer[3] = byte('0' + i)
		name_buffer[4] = '.'
		name_buffer[5] = 't'
		name_buffer[6] = 's'
		path := test_join_path(t, dir_value, string(name_buffer[:]))
		if len(path) == 0 {
			delete(segment)
			return
		}
		testing.expect(t, test_write_file(t, path, segment[:]), "write segment failed")
		delete(segment)
		expect_write_ok(t, safe_append(&part_paths, path))
	}
	input_value, ierr := input_concat(part_paths[:], context.allocator)
	testing.expect(t, ierr == nil, "concat failed")
	if ierr != nil {
		return
	}
	defer input_free(input_value, context.allocator)
	out_path := test_join_path(t, dir_value, "muxed.mp4")
	if len(out_path) == 0 {
		return
	}
	defer delete(out_path, context.allocator)
	report_value, _, merr := mux_mp4(input_value, nil, out_path, nil, context.allocator)
	testing.expect(t, merr == nil, "mux_mp4 ts failed")
	if merr != nil {
		return
	}
	defer free_report(report_value, context.allocator)
	testing.expect_value(t, len(report_value.tracks), 2)
	if len(report_value.tracks) == 2 {
		testing.expect_value(t, report_value.tracks[0].kind, Kind.Video)
		testing.expect_value(t, report_value.tracks[1].kind, Kind.Audio)
	}
	testing.expect(t, report_value.size > 0, "empty mp4 report")
	test_assert_stream_same(t, out_path, dir_value)
}

@(test)
test_mux_mp4_with_separate_adts_audio :: proc(t: ^testing.T) {
	dir_value, dir_ok := test_temp_dir(t, "fdm-mux-mp4-adts-")
	if !dir_ok {
		return
	}
	defer delete(dir_value, context.allocator)
	defer _ = os.remove_all(dir_value)
	video_bytes := test_fixture_bytes(t, "video.mp4", context.allocator)
	if cap(video_bytes) == 0 {
		return
	}
	defer delete(video_bytes)
	video_input, video_dir, vok := test_write_ts_file(t, video_bytes[:])
	if !vok {
		return
	}
	defer delete(video_dir, context.allocator)
	defer _ = os.remove_all(video_dir)
	defer input_free(video_input, context.allocator)
	video_tracks, _, verr := mp4_read(video_input, 0, context.allocator)
	testing.expect(t, verr == nil, "video source read failed")
	if verr != nil {
		return
	}
	defer free_tracks(video_tracks, context.allocator)
	testing.expect_value(t, len(video_tracks), 1)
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
	audio_path := test_join_path(t, dir_value, "audio.aac")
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
	audio_track, _, aerr2 := ts_read_adts(audio_input, 1, context.allocator)
	testing.expect(t, aerr2 == nil, "adts source read failed")
	if aerr2 != nil {
		return
	}
	defer free_one_track(audio_track, context.allocator)
	out_path := test_join_path(t, dir_value, "joined.mp4")
	if len(out_path) == 0 {
		return
	}
	defer delete(out_path, context.allocator)
	options_value := Mp4_Options{faststart = true}
	report_value, _, merr := mux_mp4_with(video_input, audio_input, out_path, options_value, nil, context.allocator)
	testing.expect(t, merr == nil, "mux_mp4 adts audio failed")
	if merr != nil {
		return
	}
	defer free_report(report_value, context.allocator)
	testing.expect_value(t, len(report_value.tracks), 2)
	if len(report_value.tracks) == 2 {
		testing.expect_value(t, report_value.tracks[0].kind, Kind.Video)
		testing.expect_value(t, report_value.tracks[1].kind, Kind.Audio)
		testing.expect_value(t, report_value.tracks[0].samples, len(video_tracks[0].samples))
		testing.expect_value(t, report_value.tracks[1].samples, len(audio_track.samples))
	}
	out_input, oierr := input_file(out_path, context.allocator)
	testing.expect(t, oierr == nil, "output input failed")
	if oierr != nil {
		return
	}
	defer input_free(out_input, context.allocator)
	out_tracks, _, oerr2 := mp4_read(out_input, 0, context.allocator)
	testing.expect(t, oerr2 == nil, "output read failed")
	if oerr2 != nil {
		return
	}
	defer free_tracks(out_tracks, context.allocator)
	testing.expect_value(t, len(out_tracks), 2)
	if len(out_tracks) == 2 && len(video_tracks) == 1 {
		testing.expect_value(t, len(out_tracks[0].samples), len(video_tracks[0].samples))
		for i in 0 ..< min(len(out_tracks[0].samples), len(video_tracks[0].samples)) {
			testing.expect_value(t, out_tracks[0].samples[i].size, video_tracks[0].samples[i].size)
			testing.expect_value(t, out_tracks[0].samples[i].duration, video_tracks[0].samples[i].duration)
		}
		testing.expect_value(t, len(out_tracks[1].samples), len(audio_track.samples))
		for i in 0 ..< min(len(out_tracks[1].samples), len(audio_track.samples)) {
			testing.expect_value(t, out_tracks[1].samples[i].size, audio_track.samples[i].size)
			testing.expect_value(t, out_tracks[1].samples[i].duration, audio_track.samples[i].duration)
		}
	}
}

@(test)
test_mux_mp4_error_removes_partial_output :: proc(t: ^testing.T) {
	dir_value, dir_ok := test_temp_dir(t, "fdm-mux-mp4-err-")
	if !dir_ok {
		return
	}
	defer delete(dir_value, context.allocator)
	defer _ = os.remove_all(dir_value)
	video_bytes := test_fixture_bytes(t, "video.mp4", context.allocator)
	if cap(video_bytes) == 0 {
		return
	}
	defer delete(video_bytes)
	video_path := test_join_path(t, dir_value, "video.mp4")
	if len(video_path) == 0 {
		return
	}
	defer delete(video_path, context.allocator)
	testing.expect(t, test_write_file(t, video_path, video_bytes[:]), "write video failed")
	video_input, ierr := input_file(video_path, context.allocator)
	testing.expect(t, ierr == nil, "video input failed")
	if ierr != nil {
		return
	}
	defer input_free(video_input, context.allocator)
	out_path := test_join_path(t, dir_value, "partial.mp4")
	if len(out_path) == 0 {
		return
	}
	defer delete(out_path, context.allocator)
	sentinel := []byte{'p', 'a', 'r', 't', 'i', 'a', 'l'}
	testing.expect(t, test_write_file(t, out_path, sentinel), "write sentinel failed")
	// The video-only MP4 has no audio track to take from the second input.
	_, _, merr := mux_mp4(video_input, video_input, out_path, nil, context.allocator)
	testing.expect(t, merr != nil, "video-only audio accepted")
	_, stat_err := os.stat(out_path, context.allocator)
	testing.expect(t, stat_err != nil, "partial output left behind")
}