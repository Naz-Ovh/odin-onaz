package mux

import "core:testing"

make_test_track :: proc(first_dts: i64, start: i64, at: Maybe(f64), allocator := context.allocator) -> Track {
	samples, _ := make([dynamic]Sample, 0, 3, allocator)
	for _ in 0 ..< 3 {
		append(&samples, Sample{duration = 3000, size = 1})
	}
	return Track{
		kind = Kind.Video,
		input = 0,
		source = Source{kind = Source_Kind.Direct},
		timescale = 90000,
		stsd = []byte{},
		codec = "",
		language = LANGUAGE_UND,
		width = 0,
		height = 0,
		samples = samples,
		first_dts = first_dts,
		timing = Timing{start = start, at = at},
	}
}

abs_f64_test :: proc(value: f64) -> f64 {
	if value < 0 {
		return -value
	}
	return value
}

@(test)
test_later_track_gets_an_empty_edit :: proc(t: ^testing.T) {
	video := make_test_track(900_000, 903_000, 903_000.0 / 90000.0, context.allocator)
	defer delete(video.samples)
	audio := make_test_track(908_000, 908_000, 908_000.0 / 90000.0, context.allocator)
	defer delete(audio.samples)
	tracks := []Track{video, audio}
	edits, align_warnings, err := track_align(tracks, context.allocator)
	testing.expect(t, err == nil, "align failed")
	if err != nil {
		return
	}
	defer delete(edits)
	testing.expect_value(t, len(edits), 2)
	if len(edits) != 2 {
		return
	}
	testing.expect_value(t, edits[0].empty_seconds, 0.0)
	testing.expect_value(t, edits[0].media_offset, i64(3000))
	testing.expect(t, !warnings_any(&align_warnings), "unexpected align warnings")
	testing.expect(t, abs_f64_test(edits[1].empty_seconds - 5000.0 / 90000.0) < 1e-9, "audio empty edit mismatch")
	testing.expect_value(t, edits[1].media_offset, i64(0))
}

@(test)
test_unrelated_clocks_start_together :: proc(t: ^testing.T) {
	video := make_test_track(0, 0, 1000.0, context.allocator)
	defer delete(video.samples)
	audio := make_test_track(0, 0, 0.0, context.allocator)
	defer delete(audio.samples)
	tracks := []Track{video, audio}
	edits, align_warnings, err := track_align(tracks, context.allocator)
	testing.expect(t, err == nil, "align failed")
	if err != nil {
		return
	}
	defer delete(edits)
	testing.expect_value(t, len(edits), 2)
	if len(edits) != 2 {
		return
	}
	testing.expect_value(t, edits[0].empty_seconds, 0.0)
	testing.expect_value(t, edits[0].media_offset, i64(0))
	testing.expect_value(t, edits[1].empty_seconds, 0.0)
	testing.expect_value(t, edits[1].media_offset, i64(0))
	testing.expect_value(t, warnings_count(&align_warnings, Warning_Code.Unrelated_Clocks), u64(1))
}

@(test)
test_track_empty_and_zero_timescale :: proc(t: ^testing.T) {
	empty := Track{kind = Kind.Video, timescale = 0, first_dts = 42, language = LANGUAGE_UND}
	testing.expect_value(t, track_media_duration(&empty), u64(0))
	empty_size, empty_size_err := track_data_size(&empty)
	testing.expect(t, empty_size_err == nil, "empty data size failed")
	testing.expect_value(t, empty_size, u64(0))
	testing.expect_value(t, track_seconds(&empty), 0.0)
	testing.expect_value(t, track_presentation_end(&empty), i64(0))
	testing.expect_value(t, track_first_pts(&empty), i64(42))
	edits, empty_warnings, err := track_align([]Track{}, context.allocator)
	testing.expect(t, err == nil, "empty align failed")
	if err == nil {
		testing.expect_value(t, len(edits), 0)
		testing.expect(t, !warnings_any(&empty_warnings), "empty align warned")
		delete(edits)
	}
	solo := make_test_track(100, 100, 5.0, context.allocator)
	defer delete(solo.samples)
	solo_size, solo_size_err := track_data_size(&solo)
	testing.expect(t, solo_size_err == nil, "solo data size failed")
	testing.expect_value(t, solo_size, u64(3))
	solo_tracks := []Track{solo}
	solo_edits, solo_warnings, solo_err := track_align(solo_tracks, context.allocator)
	testing.expect(t, solo_err == nil, "solo align failed")
	if solo_err == nil {
		testing.expect(t, !warnings_any(&solo_warnings), "solo align warned")
		testing.expect_value(t, len(solo_edits), 1)
		if len(solo_edits) == 1 {
			testing.expect_value(t, solo_edits[0].empty_seconds, 0.0)
			testing.expect_value(t, solo_edits[0].media_offset, i64(0))
		}
		delete(solo_edits)
	}
}