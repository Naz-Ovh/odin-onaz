// End-to-end: index a small TS / MP4 / fMP4 input built in the test,
// remux it, read the output back with mp4read, and check tracks,
// sample counts, durations, and sample bytes byte for byte.

package mux

import "core:os"
import "core:testing"

test_sample_bytes :: proc(t: ^testing.T, input: Input, pos: u64, size: u32, allocator := context.allocator) -> [dynamic]byte {
	reader, rerr := concat_reader_open(input, allocator)
	testing.expect(t, rerr == nil, "sample reader open failed")
	if rerr != nil {
		return {}
	}
	defer concat_reader_close(&reader)
	testing.expect(t, concat_reader_seek(&reader, pos) == nil, "sample seek failed")
	out_values, aerr := make([dynamic]byte, int(size), allocator)
	testing.expect(t, aerr == nil, "sample alloc failed")
	if aerr != nil {
		return {}
	}
	testing.expect(t, concat_reader_read_exact(&reader, out_values[:]) == nil, "sample read failed")
	return out_values
}

test_expect_sample_bytes :: proc(t: ^testing.T, input: Input, track: ^Track, sample_index: int, expected: []byte) {
	got := test_sample_bytes(t, input, track.samples[sample_index].pos, track.samples[sample_index].size, context.allocator)
	if cap(got) == 0 && len(expected) > 0 {
		return
	}
	defer delete(got)
	test_expect_bytes(t, got[:], expected, "sample bytes differ")
}

@(test)
test_end_to_end_ts_to_mp4 :: proc(t: ^testing.T) {
	data := test_ts_file(t, context.allocator)
	if cap(data) == 0 {
		return
	}
	defer delete(data)
	input, dir, ok := test_write_ts_file(t, data[:])
	if !ok {
		return
	}
	defer delete(dir, context.allocator)
	defer _ = os.remove_all(dir)
	defer input_free(input, context.allocator)
	want := []Kind{Kind.Video, Kind.Audio}
	source_tracks, _, rerr := ts_read_with(input, 0, want, nil, context.allocator)
	testing.expect(t, rerr == nil, "ts index failed")
	if rerr != nil {
		return
	}
	defer free_tracks(source_tracks, context.allocator)
	testing.expect_value(t, len(source_tracks), 2)
	if len(source_tracks) != 2 {
		return
	}
	// Expected video sample: AVCC form of SPS + PPS + IDR.
	sps_bytes := test_sps_320x240()
	pps_bytes := []byte{0x68, 0xeb, 0xe3, 0xcb, 0x22, 0xc0}
	idr_bytes := []byte{0x65, 1, 2, 3}
	expected_video, eerr := make([dynamic]byte, 0, 64, context.allocator)
	testing.expect(t, eerr == nil, "expected alloc failed")
	if eerr != nil {
		return
	}
	defer delete(expected_video)
	nal_parts := [3][]byte{sps_bytes[:], pps_bytes, idr_bytes}
	for nal_bytes in nal_parts {
		expect_write_ok(t, put_u32_be(&expected_video, u32(len(nal_bytes))))
		expect_write_ok(t, safe_append_slice(&expected_video, nal_bytes))
	}
	expected_audio: [10]byte
	for i in 0 ..< 10 {
		expected_audio[i] = byte(i)
	}
	option_sets := [2]Mp4_Options{{}, {faststart = true, interleave = true}}
	for options in option_sets {
		out_path := test_join_path(t, dir, "out.mp4")
		if len(out_path) == 0 {
			return
		}
		defer delete(out_path, context.allocator)
		defer _ = os.remove(out_path)
		inputs := []Input{input}
		_, _, werr := mp4_write(out_path, inputs, source_tracks[:], options, nil, context.allocator)
		testing.expect(t, werr == nil, "mp4_write ts failed")
		if werr != nil {
			continue
		}
		out_input, ierr := input_file(out_path, context.allocator)
		testing.expect(t, ierr == nil, "output input failed")
		if ierr != nil {
			continue
		}
		out_tracks, _, oerr := mp4_read(out_input, 0, context.allocator)
		testing.expect(t, oerr == nil, "output read failed")
		if oerr == nil {
			defer free_tracks(out_tracks, context.allocator)
			testing.expect_value(t, len(out_tracks), 2)
			if len(out_tracks) == 2 {
				video_track := &out_tracks[0]
				testing.expect_value(t, video_track.kind, Kind.Video)
				testing.expect_value(t, video_track.timescale, u32(90_000))
				testing.expect_value(t, len(video_track.samples), 1)
				if len(video_track.samples) == 1 {
					testing.expect_value(t, video_track.samples[0].duration, u32(3000))
					testing.expect_value(t, video_track.samples[0].size, u32(len(expected_video)))
					test_expect_sample_bytes(t, out_input, video_track, 0, expected_video[:])
				}
				audio_track := &out_tracks[1]
				testing.expect_value(t, audio_track.kind, Kind.Audio)
				testing.expect_value(t, audio_track.timescale, u32(44100))
				testing.expect_value(t, len(audio_track.samples), 2)
				for sample_index in 0 ..< min(2, len(audio_track.samples)) {
					testing.expect_value(t, audio_track.samples[sample_index].duration, u32(1024))
					test_expect_sample_bytes(t, out_input, audio_track, sample_index, expected_audio[:])
				}
			}
		}
		input_free(out_input, context.allocator)
	}
}

@(test)
test_end_to_end_mp4_to_mp4 :: proc(t: ^testing.T) {
	data := test_fragmented_mp4(t, context.allocator)
	if cap(data) == 0 {
		return
	}
	defer delete(data)
	input, dir, ok := test_write_ts_file(t, data[:])
	if !ok {
		return
	}
	defer delete(dir, context.allocator)
	defer _ = os.remove_all(dir)
	defer input_free(input, context.allocator)
	source_tracks, _, rerr := mp4_read(input, 0, context.allocator)
	testing.expect(t, rerr == nil, "fragmented read failed")
	if rerr != nil {
		return
	}
	defer free_tracks(source_tracks, context.allocator)
	testing.expect_value(t, len(source_tracks), 1)
	if len(source_tracks) != 1 {
		return
	}
	out_path := test_join_path(t, dir, "remuxed.mp4")
	if len(out_path) == 0 {
		return
	}
	defer delete(out_path, context.allocator)
	inputs := []Input{input}
	_, _, werr := mp4_write(out_path, inputs, source_tracks[:], Mp4_Options{}, nil, context.allocator)
	testing.expect(t, werr == nil, "mp4_write mp4 failed")
	if werr != nil {
		return
	}
	out_input, ierr := input_file(out_path, context.allocator)
	testing.expect(t, ierr == nil, "output input failed")
	if ierr != nil {
		return
	}
	defer input_free(out_input, context.allocator)
	out_tracks, _, oerr := mp4_read(out_input, 0, context.allocator)
	testing.expect(t, oerr == nil, "output read failed")
	if oerr != nil {
		return
	}
	defer free_tracks(out_tracks, context.allocator)
	testing.expect_value(t, len(out_tracks), 1)
	if len(out_tracks) != 1 {
		return
	}
	source_track := &source_tracks[0]
	out_track := &out_tracks[0]
	testing.expect_value(t, len(out_track.samples), len(source_track.samples))
	shared := min(len(out_track.samples), len(source_track.samples))
	for i in 0 ..< shared {
		testing.expect_value(t, out_track.samples[i].size, source_track.samples[i].size)
		testing.expect_value(t, out_track.samples[i].duration, source_track.samples[i].duration)
		testing.expect_value(t, out_track.samples[i].sync, source_track.samples[i].sync)
		source_sample := source_track.samples[i]
		source_range_ok := source_sample.pos + u64(source_sample.size) <= u64(len(data))
		testing.expect(t, source_range_ok, "source sample out of range")
		if source_range_ok {
			expected := data[int(source_sample.pos):int(source_sample.pos + u64(source_sample.size))]
			test_expect_sample_bytes(t, out_input, out_track, i, expected)
		}
	}
}

@(test)
test_end_to_end_fmp4_pair_progressive :: proc(t: ^testing.T) {
	video_bytes := test_fragmented_pair_file(t, true, context.allocator)
	if cap(video_bytes) == 0 {
		return
	}
	defer delete(video_bytes)
	audio_bytes := test_fragmented_pair_file(t, false, context.allocator)
	if cap(audio_bytes) == 0 {
		return
	}
	defer delete(audio_bytes)
	layout, planned_bytes := test_planned_pair_synthetic(t, context.allocator)
	if cap(planned_bytes) == 0 {
		return
	}
	defer free_fmp4_layout(&layout)
	defer delete(planned_bytes)
	input, dir, ok := test_write_ts_file(t, planned_bytes[:])
	if !ok {
		return
	}
	defer delete(dir, context.allocator)
	defer _ = os.remove_all(dir)
	defer input_free(input, context.allocator)
	path := test_join_path(t, dir, "in.ts")
	if len(path) == 0 {
		return
	}
	defer delete(path, context.allocator)
	new_size, _, perr := fmp4_to_progressive(path, context.allocator)
	testing.expect(t, perr == nil, "to_progressive e2e failed")
	if perr != nil {
		return
	}
	progressive_input, ierr := input_file(path, context.allocator)
	testing.expect(t, ierr == nil, "progressive input failed")
	if ierr != nil {
		return
	}
	defer input_free(progressive_input, context.allocator)
	out_tracks, _, oerr := mp4_read(progressive_input, 0, context.allocator)
	testing.expect(t, oerr == nil, "progressive read failed")
	if oerr != nil {
		return
	}
	defer free_tracks(out_tracks, context.allocator)
	testing.expect_value(t, len(out_tracks), 2)
	sources := [2]struct {
		data: []byte,
		kind: Kind,
	}{
		{data = video_bytes[:], kind = Kind.Video},
		{data = audio_bytes[:], kind = Kind.Audio},
	}
	for source in sources {
		source_input, source_dir, source_ok := test_write_ts_file(t, source.data)
		if !source_ok {
			continue
		}
		source_tracks, _, serr := mp4_read(source_input, 0, context.allocator)
		testing.expect(t, serr == nil, "source read failed")
		if serr == nil && len(source_tracks) > 0 {
			source_track := &source_tracks[0]
			output_track: ^Track
			for i in 0 ..< len(out_tracks) {
				if out_tracks[i].kind == source.kind {
					output_track = &out_tracks[i]
				}
			}
			testing.expect(t, output_track != nil, "progressive track missing")
			if output_track != nil {
				testing.expect_value(t, len(output_track.samples), len(source_track.samples))
				shared := min(len(output_track.samples), len(source_track.samples))
				for i in 0 ..< shared {
					testing.expect_value(t, output_track.samples[i].size, source_track.samples[i].size)
					testing.expect_value(t, output_track.samples[i].duration, source_track.samples[i].duration)
					source_sample := source_track.samples[i]
					source_range_ok := source_sample.pos + u64(source_sample.size) <= u64(len(source.data))
					testing.expect(t, source_range_ok, "source sample out of range")
					if source_range_ok {
						expected := source.data[int(source_sample.pos):int(source_sample.pos + u64(source_sample.size))]
						test_expect_sample_bytes(t, progressive_input, output_track, i, expected)
					}
				}
			}
			free_tracks(source_tracks, context.allocator)
		}
		delete(source_dir, context.allocator)
		_ = os.remove_all(source_dir)
		input_free(source_input, context.allocator)
	}
	testing.expect(t, new_size > 0, "progressive size zero")
}