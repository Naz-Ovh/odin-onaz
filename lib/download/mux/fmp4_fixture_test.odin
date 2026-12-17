package mux

import "core:os"
import "core:strings"
import "core:testing"

// The Rust fmp4 tests (crates/fdm-mux/src/fmp4/tests.rs) run on the
// ffmpeg-made fixtures in testdata/; these are the same tests on those
// exact files. The synthetic-input versions keep the _synthetic
// suffix in fmp4_test.odin.

test_fixture_bytes :: proc(t: ^testing.T, name: string, allocator := context.allocator) -> [dynamic]byte {
	candidate_dirs := [4]string{"testdata/", "lib/download/mux/testdata/", "download/mux/testdata/", "packages/onaz/lib/download/mux/testdata/"}
	for dir_prefix in candidate_dirs {
		path, perr := strings.concatenate({dir_prefix, name}, allocator)
		testing.expect(t, perr == nil, "fixture path alloc failed")
		if perr != nil {
			continue
		}
		file_bytes, rerr := os.read_entire_file(path, allocator)
		if len(path) > 0 {
			delete(path, allocator)
		}
		if rerr == nil {
			out_bytes, aerr := make([dynamic]byte, 0, len(file_bytes), allocator)
			testing.expect(t, aerr == nil, "fixture alloc failed")
			if aerr == nil {
				expect_write_ok(t, safe_append_slice(&out_bytes, file_bytes))
			}
			delete(file_bytes, allocator)
			return out_bytes
		}
	}
	testing.expect(t, false, "fixture not found in testdata/")
	return {}
}

@(test)
test_the_index_lists_every_fragment :: proc(t: ^testing.T) {
	fixture_names := [2]string{"video.mp4", "audio.m4a"}
	for fixture_name in fixture_names {
		data := test_fixture_bytes(t, fixture_name, context.allocator)
		if cap(data) == 0 {
			continue
		}
		indexed_value := test_indexed_from_prefixes(t, data[:], context.allocator)
		testing.expect(t, len(indexed_value.fragments) >= 3, "too few indexed fragments")
		if len(indexed_value.fragments) > 0 {
			last := indexed_value.fragments[len(indexed_value.fragments) - 1]
			testing.expect(t, last.offset + last.size <= u64(len(data)), "last fragment past file")
		}
		free_fmp4_indexed(&indexed_value)
		head_value, herr := fmp4_read_head(data[:40], context.allocator)
		testing.expect(t, herr == nil, "short read_head failed")
		_, is_more := head_value.(Fmp4_More)
		testing.expect(t, is_more, "short prefix should ask for more")
		delete(data)
	}
}

@(test)
test_every_byte_of_the_output_is_planned_once :: proc(t: ^testing.T) {
	layout, out_bytes := test_planned_pair_fixtures(t, context.allocator)
	if cap(out_bytes) == 0 {
		return
	}
	defer free_fmp4_layout(&layout)
	defer delete(out_bytes)
	spans, serr := make([dynamic]Span_Test, 0, 16, context.allocator)
	testing.expect(t, serr == nil, "spans alloc failed")
	if serr != nil {
		return
	}
	defer delete(spans)
	expect_write_ok(t, safe_append(&spans, Span_Test{start = 0, end = u64(len(layout.head))}))
	expect_write_ok(t, safe_append(&spans, Span_Test{start = layout.tail_at, end = layout.size}))
	for track_places in layout.places {
		for place in track_places {
			expect_write_ok(t, safe_append(&spans, Span_Test{start = place.dst, end = place.dst + place.len}))
		}
	}
	insertion_sort_spans(spans[:])
	for i in 1 ..< len(spans) {
		testing.expect_value(t, spans[i - 1].end, spans[i].start)
	}
	if len(spans) > 0 {
		testing.expect_value(t, spans[len(spans) - 1].end, layout.size)
	}
	// Video and audio are interleaved, in sequence-number order.
	all_places, perr := make([dynamic]Fmp4_Place, 0, 8, context.allocator)
	testing.expect(t, perr == nil, "places alloc failed")
	if perr != nil {
		return
	}
	defer delete(all_places)
	for track_places in layout.places {
		for place in track_places {
			expect_write_ok(t, safe_append(&all_places, place))
		}
	}
	insertion_sort_places(all_places[:])
	for i in 1 ..< len(all_places) {
		testing.expect(t, all_places[i - 1].order < all_places[i].order, "place order not by destination")
	}
	if len(layout.places[1]) > 0 && len(layout.places[0]) > 0 {
		testing.expect(t, layout.places[1][0].dst < layout.places[0][len(layout.places[0]) - 1].dst, "audio not interleaved early")
	}
}

@(test)
test_the_output_reads_as_the_two_inputs :: proc(t: ^testing.T) {
	video_bytes := test_fixture_bytes(t, "video.mp4", context.allocator)
	if cap(video_bytes) == 0 {
		return
	}
	defer delete(video_bytes)
	audio_bytes := test_fixture_bytes(t, "audio.m4a", context.allocator)
	if cap(audio_bytes) == 0 {
		return
	}
	defer delete(audio_bytes)
	layout, planned_bytes := test_planned_pair_fixtures(t, context.allocator)
	if cap(planned_bytes) == 0 {
		return
	}
	defer free_fmp4_layout(&layout)
	defer delete(planned_bytes)
	planned_input, planned_dir, planned_ok := test_write_ts_file(t, planned_bytes[:])
	if !planned_ok {
		return
	}
	defer delete(planned_dir, context.allocator)
	defer _ = os.remove_all(planned_dir)
	defer input_free(planned_input, context.allocator)
	output_tracks, _, rerr := mp4_read(planned_input, 0, context.allocator)
	testing.expect(t, rerr == nil, "planned read failed")
	if rerr != nil {
		return
	}
	defer free_tracks(output_tracks, context.allocator)
	testing.expect_value(t, len(output_tracks), 2)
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
			for i in 0 ..< len(output_tracks) {
				if output_tracks[i].kind == source.kind {
					output_track = &output_tracks[i]
				}
			}
			testing.expect(t, output_track != nil, "output track missing")
			if output_track != nil {
				testing.expect_value(t, len(output_track.samples), len(source_track.samples))
				shared := min(len(output_track.samples), len(source_track.samples))
				for i in 0 ..< shared {
					got := output_track.samples[i]
					want := source_track.samples[i]
					testing.expect_value(t, got.size, want.size)
					testing.expect_value(t, got.duration, want.duration)
					testing.expect_value(t, got.sync, want.sync)
					got_range_ok := got.pos + u64(got.size) <= u64(len(planned_bytes))
					want_range_ok := want.pos + u64(want.size) <= u64(len(source.data))
					testing.expect(t, got_range_ok && want_range_ok, "sample range out of file")
					if got_range_ok && want_range_ok {
						got_bytes := planned_bytes[int(got.pos):int(got.pos + u64(got.size))]
						want_bytes := source.data[int(want.pos):int(want.pos + u64(want.size))]
						testing.expect(t, bytes_equal(got_bytes, want_bytes), "sample bytes differ")
					}
				}
			}
			free_tracks(source_tracks, context.allocator)
		}
		delete(source_dir, context.allocator)
		_ = os.remove_all(source_dir)
		input_free(source_input, context.allocator)
	}
}

@(test)
test_planned_file_becomes_a_regular_mp4 :: proc(t: ^testing.T) {
	layout, planned_bytes := test_planned_pair_fixtures(t, context.allocator)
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
	before_tracks, _, berr := mp4_read(input, 0, context.allocator)
	testing.expect(t, berr == nil, "before read failed")
	if berr != nil {
		return
	}
	defer free_tracks(before_tracks, context.allocator)
	new_size, _, perr := fmp4_to_progressive(path, context.allocator)
	testing.expect(t, perr == nil, "to_progressive failed")
	if perr != nil {
		return
	}
	file_bytes, rerr := os.read_entire_file(path, context.allocator)
	testing.expect(t, rerr == nil, "read progressive failed")
	if rerr != nil {
		return
	}
	defer delete(file_bytes, context.allocator)
	testing.expect_value(t, u64(len(file_bytes)), new_size)
	expected_types := [4]string{"ftyp", "free", "mdat", "moov"}
	type_index := 0
	at := 0
	for at < len(file_bytes) {
		testing.expect(t, at + 8 <= len(file_bytes), "box header past file")
		if at + 8 > len(file_bytes) {
			break
		}
		size32_value := (u32(file_bytes[at]) << 24) | (u32(file_bytes[at + 1]) << 16) | (u32(file_bytes[at + 2]) << 8) | u32(file_bytes[at + 3])
		box_size: u64 = u64(size32_value)
		if size32_value == 1 {
			testing.expect(t, at + 16 <= len(file_bytes), "wide header past file")
			if at + 16 > len(file_bytes) {
				break
			}
			wide_value: u64 = 0
			for i in 0 ..< 8 {
				wide_value = (wide_value << 8) | u64(file_bytes[at + 8 + i])
			}
			box_size = wide_value
		}
		testing.expect(t, type_index < 4, "too many top-level boxes")
		if type_index < 4 {
			testing.expect(t, bytes_equal_string(file_bytes[at + 4:at + 8], expected_types[type_index]), "top-level box type mismatch")
		}
		type_index += 1
		testing.expect(t, box_size >= 8 && u64(at) + box_size <= u64(len(file_bytes)), "box past file")
		if box_size < 8 {
			break
		}
		at += int(box_size)
	}
	testing.expect_value(t, type_index, 4)
	after_input, ierr := input_file(path, context.allocator)
	testing.expect(t, ierr == nil, "after input failed")
	if ierr != nil {
		return
	}
	defer input_free(after_input, context.allocator)
	after_tracks, _, aerr := mp4_read(after_input, 0, context.allocator)
	testing.expect(t, aerr == nil, "after read failed")
	if aerr != nil {
		return
	}
	defer free_tracks(after_tracks, context.allocator)
	testing.expect_value(t, len(after_tracks), 2)
	testing.expect_value(t, len(before_tracks), len(after_tracks))
	shared_tracks := min(len(before_tracks), len(after_tracks))
	for track_index in 0 ..< shared_tracks {
		testing.expect_value(t, after_tracks[track_index].kind, before_tracks[track_index].kind)
		testing.expect_value(t, len(after_tracks[track_index].samples), len(before_tracks[track_index].samples))
		shared_samples := min(len(after_tracks[track_index].samples), len(before_tracks[track_index].samples))
		for i in 0 ..< shared_samples {
			testing.expect(t, after_tracks[track_index].samples[i] == before_tracks[track_index].samples[i], "sample changed in progressive")
		}
	}
}
