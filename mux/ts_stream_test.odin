package mux

import "core:os"
import "core:testing"

test_stream_segment_name :: proc(index: int) -> string {
	names := [4]string{"stream0.ts", "stream1.ts", "stream2.ts", "stream3.ts"}
	return names[index]
}

test_stream_reference :: proc(t: ^testing.T, dir: string, allocator := context.allocator) -> (tracks: [dynamic]Track, file_bytes: [dynamic]byte) {
	part_paths, perr := make([dynamic]string, 0, 4, allocator)
	testing.expect(t, perr == nil, "parts alloc failed")
	if perr != nil {
		return {}, {}
	}
	defer {
		for part_path in part_paths {
			if len(part_path) > 0 {
				delete(part_path, allocator)
			}
		}
		delete(part_paths)
	}
	for i in 0 ..< 4 {
		segment := test_fixture_bytes(t, test_stream_segment_name(i), allocator)
		if cap(segment) == 0 {
			return {}, {}
		}
		name_buffer: [8]byte
		name_buffer[0] = 'p'
		name_buffer[1] = 'a'
		name_buffer[2] = 'r'
		name_buffer[3] = 't'
		name_buffer[4] = byte('0' + i)
		name_buffer[5] = '.'
		name_buffer[6] = 't'
		name_buffer[7] = 's'
		path := test_join_path(t, dir, string(name_buffer[:]))
		if len(path) == 0 {
			delete(segment)
			return {}, {}
		}
		testing.expect(t, test_write_file(t, path, segment[:]), "write segment failed")
		delete(segment)
		expect_write_ok(t, safe_append(&part_paths, path))
	}
	input_value, ierr := input_concat(part_paths[:], allocator)
	testing.expect(t, ierr == nil, "concat failed")
	if ierr != nil {
		return {}, {}
	}
	defer input_free(input_value, allocator)
	want_kinds := [2]Kind{Kind.Video, Kind.Audio}
	index_tracks, _, rerr := ts_read_with(input_value, 0, want_kinds[:], nil, allocator)
	testing.expect(t, rerr == nil, "reference index failed")
	if rerr != nil {
		return {}, {}
	}
	defer free_tracks(index_tracks, allocator)
	ref_path := test_join_path(t, dir, "reference.mp4")
	if len(ref_path) == 0 {
		return {}, {}
	}
	defer delete(ref_path, allocator)
	inputs := []Input{input_value}
	_, _, werr := mp4_write(ref_path, inputs, index_tracks[:], Mp4_Options{}, nil, allocator)
	testing.expect(t, werr == nil, "reference write failed")
	if werr != nil {
		return {}, {}
	}
	ref_input, fierr := input_file(ref_path, allocator)
	testing.expect(t, fierr == nil, "reference input failed")
	if fierr != nil {
		return {}, {}
	}
	defer input_free(ref_input, allocator)
	ref_tracks, _, merr := mp4_read(ref_input, 0, allocator)
	testing.expect(t, merr == nil, "reference read failed")
	if merr != nil {
		return {}, {}
	}
	ref_bytes, rerr2 := os.read_entire_file(ref_path, allocator)
	testing.expect(t, rerr2 == nil, "reference bytes failed")
	if rerr2 != nil {
		free_tracks(ref_tracks, allocator)
		return {}, {}
	}
	out_bytes, cerr := make([dynamic]byte, 0, len(ref_bytes), allocator)
	testing.expect(t, cerr == nil, "ref bytes alloc failed")
	if cerr == nil {
		expect_write_ok(t, safe_append_slice(&out_bytes, ref_bytes))
	}
	delete(ref_bytes, allocator)
	return ref_tracks, out_bytes
}

test_assert_stream_same :: proc(t: ^testing.T, out_path: string, dir: string) {
	want_tracks, want_bytes := test_stream_reference(t, dir, context.allocator)
	if cap(want_tracks) == 0 && len(want_bytes) == 0 {
		return
	}
	defer free_tracks(want_tracks, context.allocator)
	defer delete(want_bytes)
	got_input, gerr := input_file(out_path, context.allocator)
	testing.expect(t, gerr == nil, "got input failed")
	if gerr != nil {
		return
	}
	defer input_free(got_input, context.allocator)
	got_tracks, _, merr := mp4_read(got_input, 0, context.allocator)
	testing.expect(t, merr == nil, "got read failed")
	if merr != nil {
		return
	}
	defer free_tracks(got_tracks, context.allocator)
	got_bytes_raw, rerr := os.read_entire_file(out_path, context.allocator)
	testing.expect(t, rerr == nil, "got bytes failed")
	if rerr != nil {
		return
	}
	defer delete(got_bytes_raw, context.allocator)
	testing.expect_value(t, len(got_tracks), len(want_tracks))
	shared_tracks := min(len(got_tracks), len(want_tracks))
	for track_index in 0 ..< shared_tracks {
		got_track := &got_tracks[track_index]
		want_track := &want_tracks[track_index]
		testing.expect_value(t, got_track.kind, want_track.kind)
		testing.expect(t, bytes_equal(got_track.stsd, want_track.stsd), "stsd differs")
		testing.expect_value(t, len(got_track.samples), len(want_track.samples))
		shared_samples := min(len(got_track.samples), len(want_track.samples))
		for i in 0 ..< shared_samples {
			got_sample := got_track.samples[i]
			want_sample := want_track.samples[i]
			testing.expect_value(t, got_sample.size, want_sample.size)
			testing.expect_value(t, got_sample.duration, want_sample.duration)
			testing.expect_value(t, got_sample.cts, want_sample.cts)
			testing.expect_value(t, got_sample.sync, want_sample.sync)
			got_range_ok := got_sample.pos + u64(got_sample.size) <= u64(len(got_bytes_raw))
			want_range_ok := want_sample.pos + u64(want_sample.size) <= u64(len(want_bytes))
			testing.expect(t, got_range_ok && want_range_ok, "sample range out of file")
			if got_range_ok && want_range_ok {
				got_slice := got_bytes_raw[int(got_sample.pos):int(got_sample.pos + u64(got_sample.size))]
				want_slice := want_bytes[int(want_sample.pos):int(want_sample.pos + u64(want_sample.size))]
				testing.expect(t, bytes_equal(got_slice, want_slice), "sample bytes differ")
			}
		}
	}
}

test_push_fixture_segment :: proc(t: ^testing.T, conv: ^Ts_To_Mp4, index: int) {
	segment := test_fixture_bytes(t, test_stream_segment_name(index), context.allocator)
	if cap(segment) == 0 {
		return
	}
	defer delete(segment)
	testing.expect(t, ts_to_mp4_push(conv, segment[:]) == nil, "push segment failed")
}

@(test)
test_segments_fed_in_order_give_the_joined_conversion :: proc(t: ^testing.T) {
	dir, dir_ok := test_temp_dir(t, "fdm-mux-stream-whole-")
	if !dir_ok {
		return
	}
	defer delete(dir, context.allocator)
	defer _ = os.remove_all(dir)
	out_path := test_join_path(t, dir, "stream.mp4")
	if len(out_path) == 0 {
		return
	}
	defer delete(out_path, context.allocator)
	conv, open_warnings, oerr := ts_to_mp4_open(out_path, false, context.allocator)
	testing.expect(t, oerr == nil, "open failed")
	if oerr != nil {
		return
	}
	testing.expect(t, !warnings_any(&open_warnings), "fresh open warned")
	for i in 0 ..< 4 {
		test_push_fixture_segment(t, &conv, i)
	}
	testing.expect_value(t, ts_to_mp4_next_segment(&conv), 4)
	report, _, ferr := ts_to_mp4_finish(&conv)
	testing.expect(t, ferr == nil, "finish failed")
	if ferr != nil {
		return
	}
	defer free_report(report, context.allocator)
	testing.expect_value(t, len(report.tracks), 2)
	verify_input, verr := input_file(out_path, context.allocator)
	testing.expect(t, verr == nil, "verify input failed")
	if verr == nil {
		file_len, lerr := input_len(verify_input)
		testing.expect(t, lerr == nil && file_len == report.size, "report size mismatch")
		input_free(verify_input, context.allocator)
	}
	test_assert_stream_same(t, out_path, dir)
	ckpt_path, kerr := ts_with_extension(out_path, "ckpt", context.allocator)
	testing.expect(t, kerr == nil, "ckpt path failed")
	if kerr == nil {
		testing.expect(t, !os.exists(ckpt_path), "checkpoint left behind")
		delete(ckpt_path, context.allocator)
	}
}

@(test)
test_a_stopped_conversion_resumes :: proc(t: ^testing.T) {
	dir, dir_ok := test_temp_dir(t, "fdm-mux-stream-resume-")
	if !dir_ok {
		return
	}
	defer delete(dir, context.allocator)
	defer _ = os.remove_all(dir)
	out_path := test_join_path(t, dir, "stream.mp4")
	if len(out_path) == 0 {
		return
	}
	defer delete(out_path, context.allocator)
	conv, _, oerr := ts_to_mp4_open(out_path, false, context.allocator)
	testing.expect(t, oerr == nil, "open failed")
	if oerr != nil {
		return
	}
	test_push_fixture_segment(t, &conv, 0)
	test_push_fixture_segment(t, &conv, 1)
	// Simulate a stopped process: close files, keep checkpoint/journal.
	ts_to_mp4_close(&conv)
	junk_file, jerr := os.open(out_path, {.Write, .Append})
	testing.expect(t, jerr == nil, "junk open failed")
	if jerr == nil {
		junk := [1000]byte{}
		for i in 0 ..< 1000 {
			junk[i] = 0xab
		}
		_, werr := os.write(junk_file, junk[:])
		testing.expect(t, werr == nil, "junk write failed")
		testing.expect(t, os.close(junk_file) == nil, "junk close failed")
	}
	resumed, resume_warnings, rerr := ts_to_mp4_open(out_path, true, context.allocator)
	testing.expect(t, rerr == nil, "resume open failed")
	if rerr != nil {
		return
	}
	conv = resumed
	testing.expect(t, !warnings_any(&resume_warnings), "clean resume warned")
	testing.expect_value(t, ts_to_mp4_next_segment(&conv), 2)
	test_push_fixture_segment(t, &conv, 2)
	test_push_fixture_segment(t, &conv, 3)
	report, _, ferr := ts_to_mp4_finish(&conv)
	testing.expect(t, ferr == nil, "resumed finish failed")
	if ferr == nil {
		free_report(report, context.allocator)
	}
	test_assert_stream_same(t, out_path, dir)
}

@(test)
test_a_first_segment_that_is_not_ts_is_refused :: proc(t: ^testing.T) {
	dir, dir_ok := test_temp_dir(t, "fdm-mux-stream-refused-")
	if !dir_ok {
		return
	}
	defer delete(dir, context.allocator)
	defer _ = os.remove_all(dir)
	out_path := test_join_path(t, dir, "stream.mp4")
	if len(out_path) == 0 {
		return
	}
	defer delete(out_path, context.allocator)
	conv, _, oerr := ts_to_mp4_open(out_path, false, context.allocator)
	testing.expect(t, oerr == nil, "open failed")
	if oerr != nil {
		return
	}
	segment_text := "#EXTM3U\nnot a segment"
	testing.expect(t, ts_to_mp4_push(&conv, transmute([]byte)segment_text) != nil, "non-TS segment accepted")
	testing.expect_value(t, ts_to_mp4_next_segment(&conv), 0)
	ts_to_mp4_discard(&conv)
	testing.expect(t, !os.exists(out_path), "discarded output exists")
}

@(test)
test_ts_stream_damaged_checkpoint_restarts :: proc(t: ^testing.T) {
	dir, dir_ok := test_temp_dir(t, "fdm-mux-stream-damaged-")
	if !dir_ok {
		return
	}
	defer delete(dir, context.allocator)
	defer _ = os.remove_all(dir)
	out_path := test_join_path(t, dir, "stream.mp4")
	if len(out_path) == 0 {
		return
	}
	defer delete(out_path, context.allocator)
	conv, _, oerr := ts_to_mp4_open(out_path, false, context.allocator)
	testing.expect(t, oerr == nil, "open failed")
	if oerr != nil {
		return
	}
	test_push_fixture_segment(t, &conv, 0)
	ts_to_mp4_close(&conv)
	ckpt_path, kerr := ts_with_extension(out_path, "ckpt", context.allocator)
	testing.expect(t, kerr == nil, "ckpt path failed")
	if kerr != nil {
		return
	}
	defer delete(ckpt_path, context.allocator)
	ckpt_file, cerr := os.open(ckpt_path, {.Write})
	testing.expect(t, cerr == nil, "ckpt open failed")
	if cerr == nil {
		garbage := []byte{'B', 'R', 'O', 'K', 'E', 'N', '!', '!'}
		testing.expect(t, fmp4_write_at_exact(ckpt_file, garbage, 0) == nil, "ckpt corrupt failed")
		testing.expect(t, os.close(ckpt_file) == nil, "ckpt close failed")
	}
	restarted, restart_warnings, rerr := ts_to_mp4_open(out_path, true, context.allocator)
	testing.expect(t, rerr == nil, "restart open failed")
	if rerr != nil {
		return
	}
	conv = restarted
	testing.expect_value(t, warnings_count(&restart_warnings, Warning_Code.Converter_Restarted), u64(1))
	testing.expect_value(t, ts_to_mp4_next_segment(&conv), 0)
	ts_to_mp4_discard(&conv)
}