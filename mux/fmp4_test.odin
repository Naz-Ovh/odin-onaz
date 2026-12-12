package mux

import "core:os"
import "core:testing"

test_fragment_blob :: proc(t: ^testing.T, track_id: u32, sequence: u32, tfdt_value: u64, sample_sizes: []u32, sample_duration: u32, seed: int, non_first_non_sync: bool, allocator := context.allocator) -> [dynamic]byte {
	blob, aerr := make([dynamic]byte, 0, 512, allocator)
	testing.expect(t, aerr == nil, "blob alloc failed")
	if aerr != nil {
		return {}
	}
	moof_start := test_box_begin(t, &blob, make_fourcc('m', 'o', 'o', 'f'))
	mfhd_start := test_box_begin_full(t, &blob, make_fourcc('m', 'f', 'h', 'd'), 0, 0)
	expect_write_ok(t, put_u32_be(&blob, sequence))
	test_box_end(t, &blob, mfhd_start)
	traf_start := test_box_begin(t, &blob, make_fourcc('t', 'r', 'a', 'f'))
	tfhd_start := test_box_begin_full(t, &blob, make_fourcc('t', 'f', 'h', 'd'), 0, TFHD_BASE_IS_MOOF)
	expect_write_ok(t, put_u32_be(&blob, track_id))
	test_box_end(t, &blob, tfhd_start)
	tfdt_start := test_box_begin_full(t, &blob, make_fourcc('t', 'f', 'd', 't'), 1, 0)
	expect_write_ok(t, put_u64_be(&blob, tfdt_value))
	test_box_end(t, &blob, tfdt_start)
	trun_flags: u32 = TRUN_DATA_OFFSET | TRUN_FIRST_FLAGS | TRUN_DURATION | TRUN_SIZE | TRUN_FLAGS
	trun_start := test_box_begin_full(t, &blob, make_fourcc('t', 'r', 'u', 'n'), 0, trun_flags)
	expect_write_ok(t, put_u32_be(&blob, u32(len(sample_sizes))))
	expect_write_ok(t, put_u32_be(&blob, 0))
	expect_write_ok(t, put_u32_be(&blob, 0))
	for sample_size_value, sample_position in sample_sizes {
		expect_write_ok(t, put_u32_be(&blob, sample_duration))
		expect_write_ok(t, put_u32_be(&blob, sample_size_value))
		sample_flags: u32 = 0
		if non_first_non_sync && sample_position > 0 {
			sample_flags = NON_SYNC
		}
		expect_write_ok(t, put_u32_be(&blob, sample_flags))
	}
	test_box_end(t, &blob, trun_start)
	test_box_end(t, &blob, traf_start)
	test_box_end(t, &blob, moof_start)
	data_offset := u32(len(blob) + 8)
	trun_at := test_find_bytes(blob[:], []byte{'t', 'r', 'u', 'n'})
	testing.expect(t, trun_at >= 0, "trun not found")
	if trun_at >= 0 {
		patch_u32_be(blob[:], trun_at + 12, data_offset)
	}
	mdat_start := test_box_begin(t, &blob, make_fourcc('m', 'd', 'a', 't'))
	byte_value := seed
	for sample_size in sample_sizes {
		for _ in 0 ..< int(sample_size) {
			expect_write_ok(t, safe_append(&blob, byte(byte_value)))
			byte_value += 1
		}
	}
	test_box_end(t, &blob, mdat_start)
	return blob
}

// A synthetic one-track fragmented MP4 (ftyp, moov with mvex, sidx,
// three moof+mdat fragments), video or audio flavored.
test_fragmented_pair_file :: proc(t: ^testing.T, is_video: bool, allocator := context.allocator) -> [dynamic]byte {
	media_timescale: u32 = 44100
	sample_duration: u32 = 1024
	fragment_sizes := [3]u32{7, 7, 7}
	sample_count := 3
	handler_kind := make_fourcc('s', 'o', 'u', 'n')
	entry_kind := make_fourcc('m', 'p', '4', 'a')
	extra_brand := make_fourcc('m', 'p', '4', 'a')
	tfdt_step: u64 = 132300
	if is_video {
		media_timescale = 90000
		sample_duration = 3000
		fragment_sizes = [3]u32{10, 10, 10}
		sample_count = 2
		handler_kind = make_fourcc('v', 'i', 'd', 'e')
		entry_kind = make_fourcc('a', 'v', 'c', '1')
		extra_brand = make_fourcc('a', 'v', 'c', '1')
		tfdt_step = 180000
	}
	blobs, berr := make([dynamic][dynamic]byte, 0, 3, allocator)
	testing.expect(t, berr == nil, "blobs alloc failed")
	if berr != nil {
		return {}
	}
	defer {
		for blob in blobs {
			if cap(blob) > 0 {
				delete(blob)
			}
		}
		delete(blobs)
	}
	for frag_index in 0 ..< 3 {
		sizes_slice := fragment_sizes[:sample_count]
		blob := test_fragment_blob(t, 1, u32(frag_index + 1), u64(frag_index) * tfdt_step, sizes_slice, sample_duration, frag_index * 50, is_video, allocator)
		if cap(blob) == 0 {
			return {}
		}
		expect_write_ok(t, safe_append(&blobs, blob))
	}
	out_bytes, aerr := make([dynamic]byte, 0, 2048, allocator)
	testing.expect(t, aerr == nil, "file alloc failed")
	if aerr != nil {
		return {}
	}
	ftyp_start := test_box_begin(t, &out_bytes, make_fourcc('f', 't', 'y', 'p'))
	expect_write_ok(t, safe_append_slice(&out_bytes, []byte{'i', 's', 'o', 'm'}))
	expect_write_ok(t, put_u32_be(&out_bytes, 0x200))
	expect_write_ok(t, safe_append_slice(&out_bytes, []byte{'i', 's', 'o', '6'}))
	expect_write_ok(t, safe_append_slice(&out_bytes, []byte{'d', 'a', 's', 'h'}))
	extra_bytes := extra_brand
	expect_write_ok(t, safe_append_slice(&out_bytes, extra_bytes[:]))
	test_box_end(t, &out_bytes, ftyp_start)
	moov_start := test_box_begin(t, &out_bytes, make_fourcc('m', 'o', 'o', 'v'))
	mvhd_start := test_box_begin_full(t, &out_bytes, make_fourcc('m', 'v', 'h', 'd'), 0, 0)
	expect_write_ok(t, put_u32_be(&out_bytes, 0))
	expect_write_ok(t, put_u32_be(&out_bytes, 0))
	expect_write_ok(t, put_u32_be(&out_bytes, 1000))
	expect_write_ok(t, put_u32_be(&out_bytes, 0))
	expect_write_ok(t, append_zeros(&out_bytes, 76))
	test_box_end(t, &out_bytes, mvhd_start)
	trak_start := test_box_begin(t, &out_bytes, make_fourcc('t', 'r', 'a', 'k'))
	tkhd_start := test_box_begin_full(t, &out_bytes, make_fourcc('t', 'k', 'h', 'd'), 0, 3)
	expect_write_ok(t, put_u32_be(&out_bytes, 0))
	expect_write_ok(t, put_u32_be(&out_bytes, 0))
	expect_write_ok(t, put_u32_be(&out_bytes, 1))
	expect_write_ok(t, put_u32_be(&out_bytes, 0))
	expect_write_ok(t, put_u32_be(&out_bytes, 0))
	expect_write_ok(t, append_zeros(&out_bytes, 52))
	expect_write_ok(t, put_u32_be(&out_bytes, 320 << 16))
	expect_write_ok(t, put_u32_be(&out_bytes, 240 << 16))
	test_box_end(t, &out_bytes, tkhd_start)
	mdia_start := test_box_begin(t, &out_bytes, make_fourcc('m', 'd', 'i', 'a'))
	mdhd_start := test_box_begin_full(t, &out_bytes, make_fourcc('m', 'd', 'h', 'd'), 0, 0)
	expect_write_ok(t, put_u32_be(&out_bytes, 0))
	expect_write_ok(t, put_u32_be(&out_bytes, 0))
	expect_write_ok(t, put_u32_be(&out_bytes, media_timescale))
	expect_write_ok(t, put_u32_be(&out_bytes, 0))
	expect_write_ok(t, put_u16_be(&out_bytes, LANGUAGE_UND))
	expect_write_ok(t, put_u16_be(&out_bytes, 0))
	test_box_end(t, &out_bytes, mdhd_start)
	hdlr_start := test_box_begin_full(t, &out_bytes, make_fourcc('h', 'd', 'l', 'r'), 0, 0)
	expect_write_ok(t, put_u32_be(&out_bytes, 0))
	expect_write_ok(t, safe_append_slice(&out_bytes, handler_kind[:]))
	expect_write_ok(t, append_zeros(&out_bytes, 16))
	test_box_end(t, &out_bytes, hdlr_start)
	minf_start := test_box_begin(t, &out_bytes, make_fourcc('m', 'i', 'n', 'f'))
	stbl_start := test_box_begin(t, &out_bytes, make_fourcc('s', 't', 'b', 'l'))
	stsd_start := test_box_begin_full(t, &out_bytes, make_fourcc('s', 't', 's', 'd'), 0, 0)
	expect_write_ok(t, put_u32_be(&out_bytes, 1))
	entry_start := test_box_begin(t, &out_bytes, entry_kind)
	expect_write_ok(t, append_zeros(&out_bytes, 78))
	test_box_end(t, &out_bytes, entry_start)
	test_box_end(t, &out_bytes, stsd_start)
	empty_kinds := [4][4]byte{
		make_fourcc('s', 't', 't', 's'),
		make_fourcc('s', 't', 's', 'c'),
		make_fourcc('s', 't', 'c', 'o'),
		make_fourcc('s', 't', 's', 'z'),
	}
	for table_kind in empty_kinds {
		table_start := test_box_begin_full(t, &out_bytes, table_kind, 0, 0)
		expect_write_ok(t, put_u32_be(&out_bytes, 0))
		expect_write_ok(t, put_u32_be(&out_bytes, 0))
		test_box_end(t, &out_bytes, table_start)
	}
	test_box_end(t, &out_bytes, stbl_start)
	test_box_end(t, &out_bytes, minf_start)
	test_box_end(t, &out_bytes, mdia_start)
	test_box_end(t, &out_bytes, trak_start)
	mvex_start := test_box_begin(t, &out_bytes, make_fourcc('m', 'v', 'e', 'x'))
	trex_start := test_box_begin_full(t, &out_bytes, make_fourcc('t', 'r', 'e', 'x'), 0, 0)
	expect_write_ok(t, put_u32_be(&out_bytes, 1))
	expect_write_ok(t, put_u32_be(&out_bytes, 1))
	expect_write_ok(t, put_u32_be(&out_bytes, sample_duration))
	expect_write_ok(t, put_u32_be(&out_bytes, 0))
	expect_write_ok(t, put_u32_be(&out_bytes, NON_SYNC))
	test_box_end(t, &out_bytes, trex_start)
	test_box_end(t, &out_bytes, mvex_start)
	test_box_end(t, &out_bytes, moov_start)
	// sidx right before the first fragment (first_offset 0).
	sidx_start := test_box_begin_full(t, &out_bytes, make_fourcc('s', 'i', 'd', 'x'), 1, 0)
	expect_write_ok(t, put_u32_be(&out_bytes, 1))
	expect_write_ok(t, put_u32_be(&out_bytes, media_timescale))
	expect_write_ok(t, put_u64_be(&out_bytes, 0))
	expect_write_ok(t, put_u64_be(&out_bytes, 0))
	expect_write_ok(t, put_u16_be(&out_bytes, 0))
	expect_write_ok(t, put_u16_be(&out_bytes, 3))
	for blob in blobs {
		expect_write_ok(t, put_u32_be(&out_bytes, u32(len(blob))))
		expect_write_ok(t, put_u32_be(&out_bytes, u32(sample_count) * sample_duration))
		expect_write_ok(t, put_u32_be(&out_bytes, 0x9000_0000))
	}
	test_box_end(t, &out_bytes, sidx_start)
	for blob in blobs {
		expect_write_ok(t, safe_append_slice(&out_bytes, blob[:]))
	}
	return out_bytes
}

// Reads the head from growing prefixes, as a download does.
test_indexed_from_prefixes :: proc(t: ^testing.T, data: []byte, allocator := context.allocator) -> Fmp4_Indexed {
	have := 64
	for {
		prefix_len := min(have, len(data))
		head_value, herr := fmp4_read_head(data[:prefix_len], allocator)
		testing.expect(t, herr == nil, "read_head failed")
		if herr != nil {
			return {}
		}
		if indexed_value, is_indexed := head_value.(Fmp4_Indexed); is_indexed {
			return indexed_value
		}
		if more_value, is_more := head_value.(Fmp4_More); is_more {
			needed := int(more_value)
			testing.expect(t, needed > have, "read_head asked for no more than it has")
			have = needed
			continue
		}
		testing.expect(t, false, "input has no index")
		return {}
	}
}

// The planned file built the way a download builds it: head and tail,
// each fragment copied to its place and patched on a temp file.
test_planned_pair_from_sources :: proc(t: ^testing.T, video_bytes: []byte, audio_bytes: []byte, allocator := context.allocator) -> (layout: Fmp4_Layout, out_bytes: [dynamic]byte) {
	video_indexed := test_indexed_from_prefixes(t, video_bytes[:], allocator)
	defer free_fmp4_indexed(&video_indexed)
	audio_indexed := test_indexed_from_prefixes(t, audio_bytes[:], allocator)
	defer free_fmp4_indexed(&audio_indexed)
	layout_value, perr := fmp4_plan_pair(&video_indexed, &audio_indexed, allocator)
	testing.expect(t, perr == nil, "plan_pair failed")
	if perr != nil {
		return {}, {}
	}
	layout = layout_value
	assembled, aerr := make([dynamic]byte, int(layout.size), allocator)
	testing.expect(t, aerr == nil, "assembled alloc failed")
	if aerr != nil {
		free_fmp4_layout(&layout)
		return {}, {}
	}
	copy(assembled[:], layout.head[:])
	copy(assembled[int(layout.tail_at):], layout.tail[:])
	for place in layout.places[0] {
		copy(assembled[int(place.dst):int(place.dst + place.len)], video_bytes[int(place.src):int(place.src + place.len)])
	}
	for place in layout.places[1] {
		copy(assembled[int(place.dst):int(place.dst + place.len)], audio_bytes[int(place.src):int(place.src + place.len)])
	}
	dir, dir_ok := test_temp_dir(t, "fdm-mux-fmp4-plan-")
	if !dir_ok {
		delete(assembled)
		free_fmp4_layout(&layout)
		return {}, {}
	}
	defer delete(dir, context.allocator)
	defer _ = os.remove_all(dir)
	path := test_join_path(t, dir, "planned.mp4")
	if len(path) == 0 {
		delete(assembled)
		free_fmp4_layout(&layout)
		return {}, {}
	}
	defer delete(path, context.allocator)
	testing.expect(t, test_write_file(t, path, assembled[:]), "write planned failed")
	delete(assembled)
	file_handle, ferr := os.open(path, {.Read, .Write})
	testing.expect(t, ferr == nil, "open planned failed")
	if ferr != nil {
		free_fmp4_layout(&layout)
		return {}, {}
	}
	defer _ = os.close(file_handle)
	for place in layout.places[0] {
		place_copy := place
		testing.expect(t, fmp4_patch_fragment(file_handle, &place_copy, FMP4_VIDEO_TRACK, allocator) == nil, "patch video failed")
	}
	for place in layout.places[1] {
		place_copy := place
		testing.expect(t, fmp4_patch_fragment(file_handle, &place_copy, FMP4_AUDIO_TRACK, allocator) == nil, "patch audio failed")
	}
	file_bytes, rerr := os.read_entire_file(path, allocator)
	testing.expect(t, rerr == nil, "read planned failed")
	if rerr != nil {
		free_fmp4_layout(&layout)
		return {}, {}
	}
	result_bytes, cerr := make([dynamic]byte, 0, len(file_bytes), allocator)
	testing.expect(t, cerr == nil, "result alloc failed")
	if cerr != nil {
		delete(file_bytes, allocator)
		free_fmp4_layout(&layout)
		return {}, {}
	}
	expect_write_ok(t, safe_append_slice(&result_bytes, file_bytes))
	delete(file_bytes, allocator)
	return layout, result_bytes
}


test_planned_pair_synthetic :: proc(t: ^testing.T, allocator := context.allocator) -> (layout: Fmp4_Layout, out_bytes: [dynamic]byte) {
	video_bytes := test_fragmented_pair_file(t, true, allocator)
	if cap(video_bytes) == 0 {
		return {}, {}
	}
	defer delete(video_bytes)
	audio_bytes := test_fragmented_pair_file(t, false, allocator)
	if cap(audio_bytes) == 0 {
		return {}, {}
	}
	defer delete(audio_bytes)
	return test_planned_pair_from_sources(t, video_bytes[:], audio_bytes[:], allocator)
}

test_planned_pair_fixtures :: proc(t: ^testing.T, allocator := context.allocator) -> (layout: Fmp4_Layout, out_bytes: [dynamic]byte) {
	video_bytes := test_fixture_bytes(t, "video.mp4", allocator)
	if cap(video_bytes) == 0 {
		return {}, {}
	}
	defer delete(video_bytes)
	audio_bytes := test_fixture_bytes(t, "audio.m4a", allocator)
	if cap(audio_bytes) == 0 {
		return {}, {}
	}
	defer delete(audio_bytes)
	return test_planned_pair_from_sources(t, video_bytes[:], audio_bytes[:], allocator)
}

Span_Test :: struct {
	start: u64,
	end:   u64,
}

insertion_sort_spans :: proc(spans: []Span_Test) {
	for i in 1 ..< len(spans) {
		j := i
		for j > 0 && spans[j - 1].start > spans[j].start {
			spans[j - 1], spans[j] = spans[j], spans[j - 1]
			j -= 1
		}
	}
}

insertion_sort_places :: proc(places: []Fmp4_Place) {
	for i in 1 ..< len(places) {
		j := i
		for j > 0 && places[j - 1].dst > places[j].dst {
			places[j - 1], places[j] = places[j], places[j - 1]
			j -= 1
		}
	}
}

@(test)
test_the_index_lists_every_fragment_synthetic :: proc(t: ^testing.T) {
	video_flags := [2]bool{true, false}
	for is_video in video_flags {
		data := test_fragmented_pair_file(t, is_video, context.allocator)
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
test_every_byte_of_the_output_is_planned_once_synthetic :: proc(t: ^testing.T) {
	layout, out_bytes := test_planned_pair_synthetic(t, context.allocator)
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
test_the_output_reads_as_the_two_inputs_synthetic :: proc(t: ^testing.T) {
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
test_planned_file_becomes_a_regular_mp4_synthetic :: proc(t: ^testing.T) {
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

@(test)
test_fmp4_malformed_inputs :: proc(t: ^testing.T) {
	// Box size smaller than its header.
	_, size_err := fmp4_read_head([]byte{0, 0, 0, 4, 'f', 't', 'y', 'p', 0, 0, 0, 0, 0, 0, 0, 0}, context.allocator)
	testing.expect(t, size_err == Mux_Error.Bad_Box_Size, "expected bad box size")
	// Planning without fragments fails.
	empty_indexed: Fmp4_Indexed
	_, plan_err := fmp4_plan_pair(&empty_indexed, &empty_indexed, context.allocator)
	testing.expect(t, plan_err != nil, "empty plan accepted")
	// Patching a fragment whose box runs past the fragment fails.
	dir, dir_ok := test_temp_dir(t, "fdm-mux-fmp4-bad-")
	if !dir_ok {
		return
	}
	defer delete(dir, context.allocator)
	defer _ = os.remove_all(dir)
	path := test_join_path(t, dir, "bad.mp4")
	if len(path) == 0 {
		return
	}
	defer delete(path, context.allocator)
	bad_bytes := [16]byte{0, 0, 0x03, 0xe8, 'm', 'o', 'o', 'f', 0, 0, 0, 0, 0, 0, 0, 0}
	testing.expect(t, test_write_file(t, path, bad_bytes[:]), "write bad fragment failed")
	file_handle, ferr := os.open(path, {.Read, .Write})
	testing.expect(t, ferr == nil, "open bad fragment failed")
	if ferr != nil {
		return
	}
	defer _ = os.close(file_handle)
	bad_place := Fmp4_Place{src = 0, len = 16, dst = 0, order = 0}
	testing.expect(t, fmp4_patch_fragment(file_handle, &bad_place, 1, context.allocator) == Mux_Error.Bad_Box_Size, "expected bad fragment box")
	// A moof over the 64 MiB cap is refused before reading it.
	huge_place := Fmp4_Place{src = 0, len = FMP4_MAX_MOOF + 1, dst = 0, order = 0}
	huge_bytes := [16]byte{4, 0, 0, 1, 'm', 'o', 'o', 'f', 0, 0, 0, 0, 0, 0, 0, 0}
	testing.expect(t, test_write_file(t, path, huge_bytes[:]), "write huge fragment failed")
	testing.expect(t, fmp4_patch_fragment(file_handle, &huge_place, 1, context.allocator) == Mux_Error.Box_Too_Large, "expected moof too large")
}