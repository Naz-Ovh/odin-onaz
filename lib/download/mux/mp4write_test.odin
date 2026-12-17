package mux

import "core:os"
import "core:testing"

test_write_track :: proc(kind: Kind, timescale: u32, count: int, duration: u32, allocator := context.allocator) -> Track {
	samples, _ := make([dynamic]Sample, 0, count, allocator)
	for i in 0 ..< count {
		append(&samples, Sample{
			pos = u64(i),
			size = 100,
			duration = duration,
			cts = 0,
			sync = i % 10 == 0,
		})
	}
	stsd_value, _ := make([]byte, 4, allocator)
	return Track{
		kind = kind,
		input = 0,
		source = Source{kind = Source_Kind.Direct},
		timescale = timescale,
		stsd = stsd_value,
		codec = "test",
		language = LANGUAGE_UND,
		samples = samples,
		timing = Timing{start = 0, at = 0.0},
	}
}

free_test_write_tracks :: proc(tracks: []Track, allocator := context.allocator) {
	for i in 0 ..< len(tracks) {
		if cap(tracks[i].samples) > 0 {
			delete(tracks[i].samples)
		}
		if len(tracks[i].stsd) > 0 {
			delete(tracks[i].stsd, allocator)
		}
	}
}

@(test)
test_chunks_follow_idm_order_or_interleave :: proc(t: ^testing.T) {
	video := test_write_track(Kind.Video, 90000, 50, 3600, context.allocator)
	audio := test_write_track(Kind.Audio, 48000, 94, 1024, context.allocator)
	tracks := [2]Track{video, audio}
	defer free_test_write_tracks(tracks[:], context.allocator)
	// 50 frames at 25 fps = 2 s -> 2 chunks; 94 AAC frames ~2 s -> 2 chunks.
	idm_chunks, err := plan_mp4_chunks(tracks[:], false, context.allocator)
	testing.expect(t, err == nil, "plan idm failed")
	if err == nil {
		defer delete(idm_chunks)
		idm_order := [4]int{0, 0, 1, 1}
		testing.expect_value(t, len(idm_chunks), 4)
		if len(idm_chunks) == 4 {
			for chunk, i in idm_chunks {
				testing.expect_value(t, chunk.track, idm_order[i])
			}
			testing.expect_value(t, idm_chunks[2].offset, u64(5000))
		}
	}
	mixed_chunks, err2 := plan_mp4_chunks(tracks[:], true, context.allocator)
	testing.expect(t, err2 == nil, "plan mixed failed")
	if err2 == nil {
		defer delete(mixed_chunks)
		mixed_order := [4]int{0, 1, 0, 1}
		testing.expect_value(t, len(mixed_chunks), 4)
		total_count := 0
		for chunk, i in mixed_chunks {
			testing.expect_value(t, chunk.track, mixed_order[i])
			total_count += chunk.count
		}
		testing.expect_value(t, total_count, 144)
	}
}

@(test)
test_large_mdat_uses_the_free_box :: proc(t: ^testing.T) {
	out_values, aerr := make([dynamic]byte, 0, 16, context.allocator)
	testing.expect(t, aerr == nil, "alloc failed")
	if aerr != nil {
		return
	}
	defer delete(out_values)
	testing.expect(t, mp4_mdat_header(&out_values, 100) == nil, "small mdat header failed")
	testing.expect(t, bytes_equal(out_values[8:16], []byte{0, 0, 0, 108, 'm', 'd', 'a', 't'}), "small mdat header mismatch")
	big_values, berr := make([dynamic]byte, 0, 16, context.allocator)
	testing.expect(t, berr == nil, "alloc failed")
	if berr != nil {
		return
	}
	defer delete(big_values)
	testing.expect(t, mp4_mdat_header(&big_values, 5 << 30) == nil, "big mdat header failed")
	testing.expect_value(t, len(big_values), 16)
	if len(big_values) == 16 {
		testing.expect(t, bytes_equal(big_values[:8], []byte{0, 0, 0, 1, 'm', 'd', 'a', 't'}), "wide mdat header mismatch")
		wide_size: u64 = 0
		for i in 0 ..< 8 {
			wide_size = (wide_size << 8) | u64(big_values[8 + i])
		}
		testing.expect_value(t, wide_size, u64(5 << 30) + 16)
	}
}

@(test)
test_mp4_write_malformed_inputs :: proc(t: ^testing.T) {
	// A chunk offset past u32 with 32-bit stco is a checked error.
	video := test_write_track(Kind.Video, 90000, 1, 3000, context.allocator)
	defer free_test_write_tracks([]Track{video}, context.allocator)
	tracks := []Track{video}
	chunks := []Mp4_Chunk{{track = 0, first = 0, count = 1, offset = 0}}
	edits := []Align_Edit{{empty_seconds = 0, media_offset = 0}}
	_, moov_err := build_mp4_moov(tracks, chunks, u64(max(u32)) + 1, edits, false, context.allocator)
	testing.expect(t, moov_err == Mux_Error.Does_Not_Fit, "expected chunk offset fit error")
	moov_ok, moov_ok_err := build_mp4_moov(tracks, chunks, u64(max(u32)) + 1, edits, true, context.allocator)
	testing.expect(t, moov_ok_err == nil, "co64 moov failed")
	if moov_ok_err == nil {
		delete(moov_ok)
	}
	// A TS frame whose size changed between passes is Input_Changed.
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
	ts_tracks, _, rerr := ts_read_with(input, 0, want, nil, context.allocator)
	testing.expect(t, rerr == nil, "ts read failed")
	if rerr != nil {
		return
	}
	defer free_tracks(ts_tracks, context.allocator)
	if len(ts_tracks) == 0 || len(ts_tracks[0].samples) == 0 {
		testing.expect(t, false, "no ts samples to corrupt")
		return
	}
	ts_tracks[0].samples[0].size += 1
	out_path := test_join_path(t, dir, "changed.mp4")
	if len(out_path) == 0 {
		return
	}
	defer delete(out_path, context.allocator)
	defer _ = os.remove(out_path)
	inputs := []Input{input}
	_, _, write_err := mp4_write(out_path, inputs, ts_tracks[:], Mp4_Options{}, nil, context.allocator)
	testing.expect(t, write_err == Mux_Error.Input_Changed, "expected input changed")
	ts_tracks[0].samples[0].size -= 1
	// A direct sample past the end of its file is a truncated read.
	fragmented_data := test_fragmented_mp4(t, context.allocator)
	if cap(fragmented_data) == 0 {
		return
	}
	defer delete(fragmented_data)
	direct_input, direct_dir, direct_ok := test_write_ts_file(t, fragmented_data[:])
	if !direct_ok {
		return
	}
	defer delete(direct_dir, context.allocator)
	defer _ = os.remove_all(direct_dir)
	defer input_free(direct_input, context.allocator)
	direct_tracks, _, drerr := mp4_read(direct_input, 0, context.allocator)
	testing.expect(t, drerr == nil, "fragmented read failed")
	if drerr != nil {
		return
	}
	defer free_tracks(direct_tracks, context.allocator)
	if len(direct_tracks) == 0 || len(direct_tracks[0].samples) == 0 {
		testing.expect(t, false, "no direct samples to corrupt")
		return
	}
	direct_tracks[0].samples[0].pos += 1 << 20
	direct_out := test_join_path(t, direct_dir, "truncated.mp4")
	if len(direct_out) == 0 {
		return
	}
	defer delete(direct_out, context.allocator)
	defer _ = os.remove(direct_out)
	direct_inputs := []Input{direct_input}
	_, _, direct_err := mp4_write(direct_out, direct_inputs, direct_tracks[:], Mp4_Options{}, nil, context.allocator)
	testing.expect(t, direct_err == Mux_Error.Truncated, "expected truncated sample read")
}