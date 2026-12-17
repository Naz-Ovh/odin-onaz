package mux

import "core:os"
import "core:testing"

// The Rust mkvplan tests (crates/fdm-mux/src/mkvplan/tests.rs) and the
// pair-plan subtitle test (subtitle/mkv_tests.rs) run on the WebM pair
// in testdata/ (VP9 clusters of 2 s, Opus of 3 s, Cues before the first
// Cluster).

// Reads the head from growing prefixes, as a download does.
test_mkvplan_indexed :: proc(t: ^testing.T, data: []byte, kind: Kind, allocator := context.allocator) -> Mkvplan_Indexed {
	have := 64
	for {
		slice_end := min(have, len(data))
		head_value, herr := mkvplan_read_head(data[:slice_end], kind, allocator)
		testing.expect(t, herr == nil, "read_head failed")
		if herr != nil {
			return {}
		}
		if indexed_value, is_indexed := head_value.(Mkvplan_Indexed); is_indexed {
			return indexed_value
		}
		if more_value, is_more := head_value.(Mkvplan_More); is_more {
			want := int(u64(more_value))
			testing.expect(t, want > have, "asks again for what it has")
			if want <= have {
				return {}
			}
			have = want
			continue
		}
		testing.expect(t, false, "the input has no index")
		return {}
	}
}

test_mkvplan_check_tiling :: proc(t: ^testing.T, indexed: ^Mkvplan_Indexed, data: []byte) {
	testing.expect(t, len(indexed.spans) > 0, "no spans to tile")
	if len(indexed.spans) == 0 {
		return
	}
	last_span := indexed.spans[len(indexed.spans) - 1]
	testing.expect_value(t, last_span.offset + last_span.len, u64(len(data)))
	for i in 1 ..< len(indexed.spans) {
		testing.expect_value(t, indexed.spans[i - 1].offset + indexed.spans[i - 1].len, indexed.spans[i].offset)
	}
}

test_expect_mkvplan_unindexed :: proc(t: ^testing.T, data: []byte, kind: Kind, allocator := context.allocator) {
	head_value, herr := mkvplan_read_head(data, kind, allocator)
	testing.expect(t, herr == nil, "read_head failed")
	if herr != nil {
		return
	}
	if indexed_value, is_indexed := head_value.(Mkvplan_Indexed); is_indexed {
		free_mkvplan_indexed(&indexed_value, allocator)
		testing.expect(t, false, "input was indexed")
		return
	}
	_, is_unindexed := head_value.(Mkvplan_Unindexed)
	testing.expect(t, is_unindexed, "input not unindexed")
}

// Writes the head and inserts, copies every span to its place and
// patches its track number, in file.
test_mkvplan_write_planned :: proc(t: ^testing.T, file: ^os.File, sources: [2][]byte, layout: ^Mkvplan_Layout, track_numbers: [2]u64, allocator := context.allocator) -> Error {
	if werr := fmp4_write_at_exact(file, layout.head[:], 0); werr != nil {
		return werr
	}
	for insert_index in 0 ..< len(layout.inserts) {
		insert_entry := &layout.inserts[insert_index]
		if werr := fmp4_write_at_exact(file, insert_entry.bytes[:], insert_entry.at); werr != nil {
			return werr
		}
	}
	for track_pos in 0 ..< 2 {
		output_track := u64(track_pos) + 1
		for place_index in 0 ..< len(layout.places[track_pos]) {
			place_entry := layout.places[track_pos][place_index]
			src_index, ierr := index_from_u64(place_entry.src)
			if ierr != nil {
				testing.expect(t, false, "span src does not fit")
				return ierr
			}
			len_index, ierr2 := index_from_u64(place_entry.len)
			if ierr2 != nil {
				testing.expect(t, false, "span len does not fit")
				return ierr2
			}
			testing.expect(t, src_index + len_index <= len(sources[track_pos]), "span past its source")
			if src_index + len_index > len(sources[track_pos]) {
				return Mux_Error.Element_Overruns_Input
			}
			if werr := fmp4_write_at_exact(file, sources[track_pos][src_index:src_index + len_index], place_entry.dst); werr != nil {
				return werr
			}
			if perr := mkvplan_patch_span(file, &place_entry, track_numbers[track_pos], output_track, allocator); perr != nil {
				return perr
			}
		}
	}
	return nil
}

// Builds the planned file the way a download builds it: the head, each
// span copied to its place and patched. The caller owns layout,
// out_bytes, out_path and dir.
test_mkvplan_build_planned :: proc(t: ^testing.T, subtitles: []Subtitle_Track, allocator := context.allocator) -> (layout: Mkvplan_Layout, out_bytes: []byte, out_path: string, dir: string, ok: bool) {
	video_bytes := test_fixture_bytes(t, "video.webm", allocator)
	if cap(video_bytes) == 0 {
		return {}, nil, "", "", false
	}
	audio_bytes := test_fixture_bytes(t, "audio.webm", allocator)
	if cap(audio_bytes) == 0 {
		delete(video_bytes)
		return {}, nil, "", "", false
	}
	video_indexed := test_mkvplan_indexed(t, video_bytes[:], Kind.Video, allocator)
	if len(video_indexed.spans) == 0 {
		delete(video_bytes)
		delete(audio_bytes)
		return {}, nil, "", "", false
	}
	audio_indexed := test_mkvplan_indexed(t, audio_bytes[:], Kind.Audio, allocator)
	if len(audio_indexed.spans) == 0 {
		free_mkvplan_indexed(&video_indexed, allocator)
		delete(video_bytes)
		delete(audio_bytes)
		return {}, nil, "", "", false
	}
	layout_value, perr := mkvplan_plan_pair_with(&video_indexed, &audio_indexed, subtitles, allocator)
	testing.expect(t, perr == nil, "plan_pair_with failed")
	if perr != nil {
		free_mkvplan_indexed(&video_indexed, allocator)
		free_mkvplan_indexed(&audio_indexed, allocator)
		delete(video_bytes)
		delete(audio_bytes)
		return {}, nil, "", "", false
	}
	dir_value, dir_ok := test_temp_dir(t, "fdm-mux-mkvplan-")
	if !dir_ok {
		free_mkvplan_layout(&layout_value)
		free_mkvplan_indexed(&video_indexed, allocator)
		free_mkvplan_indexed(&audio_indexed, allocator)
		delete(video_bytes)
		delete(audio_bytes)
		return {}, nil, "", "", false
	}
	path_value := test_join_path(t, dir_value, "out.mkv")
	if len(path_value) == 0 {
		delete(dir_value, allocator)
		free_mkvplan_layout(&layout_value)
		free_mkvplan_indexed(&video_indexed, allocator)
		free_mkvplan_indexed(&audio_indexed, allocator)
		delete(video_bytes)
		delete(audio_bytes)
		return {}, nil, "", "", false
	}
	size_index, ierr := index_from_u64(layout_value.size)
	if ierr != nil {
		testing.expect(t, false, "layout size does not fit")
		delete(path_value, allocator)
		delete(dir_value, allocator)
		free_mkvplan_layout(&layout_value)
		free_mkvplan_indexed(&video_indexed, allocator)
		free_mkvplan_indexed(&audio_indexed, allocator)
		delete(video_bytes)
		delete(audio_bytes)
		return {}, nil, "", "", false
	}
	zeros_value, zerr := make([]byte, size_index, allocator)
	if zerr != nil {
		delete(path_value, allocator)
		delete(dir_value, allocator)
		free_mkvplan_layout(&layout_value)
		free_mkvplan_indexed(&video_indexed, allocator)
		free_mkvplan_indexed(&audio_indexed, allocator)
		delete(video_bytes)
		delete(audio_bytes)
		return {}, nil, "", "", false
	}
	wrote_zeros := test_write_file(t, path_value, zeros_value)
	delete(zeros_value, allocator)
	if !wrote_zeros {
		delete(path_value, allocator)
		delete(dir_value, allocator)
		free_mkvplan_layout(&layout_value)
		free_mkvplan_indexed(&video_indexed, allocator)
		free_mkvplan_indexed(&audio_indexed, allocator)
		delete(video_bytes)
		delete(audio_bytes)
		return {}, nil, "", "", false
	}
	file_value, ferr := os.open(path_value, {.Read, .Write})
	if ferr != nil {
		testing.expect(t, false, "open planned file failed")
		delete(path_value, allocator)
		delete(dir_value, allocator)
		free_mkvplan_layout(&layout_value)
		free_mkvplan_indexed(&video_indexed, allocator)
		free_mkvplan_indexed(&audio_indexed, allocator)
		delete(video_bytes)
		delete(audio_bytes)
		return {}, nil, "", "", false
	}
	sources_list := [2][]byte{video_bytes[:], audio_bytes[:]}
	track_numbers := [2]u64{video_indexed.number, audio_indexed.number}
	write_err := test_mkvplan_write_planned(t, file_value, sources_list, &layout_value, track_numbers, allocator)
	testing.expect(t, write_err == nil, "writing planned spans failed")
	sync_err := os.sync(file_value)
	testing.expect(t, sync_err == nil, "sync planned file failed")
	close_err := os.close(file_value)
	testing.expect(t, close_err == nil, "close planned file failed")
	free_mkvplan_indexed(&video_indexed, allocator)
	free_mkvplan_indexed(&audio_indexed, allocator)
	delete(video_bytes)
	delete(audio_bytes)
	if write_err != nil || sync_err != nil || close_err != nil {
		delete(path_value, allocator)
		delete(dir_value, allocator)
		free_mkvplan_layout(&layout_value)
		return {}, nil, "", "", false
	}
	read_bytes, rerr := os.read_entire_file(path_value, allocator)
	testing.expect(t, rerr == nil, "read planned file failed")
	if rerr != nil {
		delete(path_value, allocator)
		delete(dir_value, allocator)
		free_mkvplan_layout(&layout_value)
		return {}, nil, "", "", false
	}
	return layout_value, read_bytes, path_value, dir_value, true
}

@(test)
test_heads_give_every_cluster :: proc(t: ^testing.T) {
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
	video_indexed := test_mkvplan_indexed(t, video_bytes[:], Kind.Video, context.allocator)
	if len(video_indexed.spans) == 0 {
		return
	}
	defer free_mkvplan_indexed(&video_indexed, context.allocator)
	audio_indexed := test_mkvplan_indexed(t, audio_bytes[:], Kind.Audio, context.allocator)
	if len(audio_indexed.spans) == 0 {
		return
	}
	defer free_mkvplan_indexed(&audio_indexed, context.allocator)
	testing.expect_value(t, video_indexed.scale, u64(1_000_000))
	testing.expect_value(t, len(video_indexed.spans), 4)
	testing.expect_value(t, video_indexed.spans[0].time, u64(0))
	testing.expect_value(t, len(audio_indexed.spans), 3)
	test_mkvplan_check_tiling(t, &video_indexed, video_bytes[:])
	test_mkvplan_check_tiling(t, &audio_indexed, audio_bytes[:])
}

@(test)
test_a_file_without_cues_up_front_is_not_planned :: proc(t: ^testing.T) {
	data_value := test_fixture_bytes(t, "video.webm", context.allocator)
	if cap(data_value) == 0 {
		return
	}
	defer delete(data_value)
	segment_at := 5 + int(data_value[4] & 0x7f)
	testing.expect(t, segment_at + 4 <= len(data_value) && bytes_equal(data_value[segment_at:segment_at + 4], []byte{0x18, 0x53, 0x80, 0x67}), "segment id mismatch in fixture")
	if segment_at + 8 > len(data_value) {
		return
	}
	at_value := segment_at + 4
	data_value[at_value] = 0x01
	for i in 1 ..< 8 {
		data_value[at_value + i] = 0xff
	}
	test_expect_mkvplan_unindexed(t, data_value[:], Kind.Video, context.allocator)
	not_webm_text := "not a webm file"
	not_webm_bytes := transmute([]byte)not_webm_text
	test_expect_mkvplan_unindexed(t, not_webm_bytes, Kind.Video, context.allocator)
}
@(test)
test_planned_output_has_every_frame :: proc(t: ^testing.T) {
	layout_value, out_bytes, out_path, dir_value, ok_value := test_mkvplan_build_planned(t, nil, context.allocator)
	if !ok_value {
		return
	}
	defer free_mkvplan_layout(&layout_value)
	defer delete(out_bytes, context.allocator)
	defer delete(out_path, context.allocator)
	defer delete(dir_value, context.allocator)
	defer _ = os.remove_all(dir_value)
	testing.expect_value(t, u64(len(out_bytes)), layout_value.size)
	spans_list, serr := make([dynamic]Span_Test, 0, 16, context.allocator)
	testing.expect(t, serr == nil, "spans alloc failed")
	if serr != nil {
		return
	}
	defer delete(spans_list)
	expect_write_ok(t, safe_append(&spans_list, Span_Test{start = 0, end = u64(len(layout_value.head))}))
	for track_places in layout_value.places {
		for place_entry in track_places {
			expect_write_ok(t, safe_append(&spans_list, Span_Test{start = place_entry.dst, end = place_entry.dst + place_entry.len}))
		}
	}
	insertion_sort_spans(spans_list[:])
	testing.expect(t, len(spans_list) > 1 && spans_list[1].start == u64(len(layout_value.head)), "first place not after head")
	for i in 1 ..< len(spans_list) {
		testing.expect_value(t, spans_list[i - 1].end, spans_list[i].start)
	}
	if len(spans_list) > 0 {
		testing.expect_value(t, spans_list[len(spans_list) - 1].end, layout_value.size)
	}
	test_check_sub_media(t, out_path)
	total_seconds: f64 = 0
	for span_seconds in layout_value.seconds[0] {
		total_seconds += span_seconds
	}
	testing.expect(t, abs_f64_test(total_seconds - 7.0) < 0.1, "seconds do not add up to the duration")
}

test_mkvplan_span_slice :: proc(t: ^testing.T, out_bytes: []byte, place_entry: Fmp4_Place) -> []byte {
	dst_index, ierr := index_from_u64(place_entry.dst)
	testing.expect(t, ierr == nil, "dst does not fit")
	len_index, ierr2 := index_from_u64(place_entry.len)
	testing.expect(t, ierr2 == nil, "len does not fit")
	if ierr != nil || ierr2 != nil {
		return {}
	}
	testing.expect(t, dst_index + len_index <= len(out_bytes), "span past output")
	if dst_index + len_index > len(out_bytes) {
		return {}
	}
	return out_bytes[dst_index:dst_index + len_index]
}

test_mkvplan_track_offset_count :: proc(t: ^testing.T, span_bytes: []byte, from_track: u64) -> int {
	offsets, terr := mkvplan_track_bytes(span_bytes, from_track, context.allocator)
	testing.expect(t, terr == nil, "track_bytes failed")
	if terr != nil {
		return 0
	}
	defer delete(offsets)
	return len(offsets)
}

@(test)
test_patched_blocks_carry_the_output_track :: proc(t: ^testing.T) {
	layout_value, out_bytes, out_path, dir_value, ok_value := test_mkvplan_build_planned(t, nil, context.allocator)
	if !ok_value {
		return
	}
	defer free_mkvplan_layout(&layout_value)
	defer delete(out_bytes, context.allocator)
	defer delete(out_path, context.allocator)
	defer delete(dir_value, context.allocator)
	defer _ = os.remove_all(dir_value)
	for place_entry in layout_value.places[1] {
		span_bytes := test_mkvplan_span_slice(t, out_bytes, place_entry)
		testing.expect_value(t, test_mkvplan_track_offset_count(t, span_bytes, 1), 0)
		testing.expect(t, test_mkvplan_track_offset_count(t, span_bytes, 2) > 0, "audio blocks not patched to track 2")
	}
	for place_entry in layout_value.places[0] {
		span_bytes := test_mkvplan_span_slice(t, out_bytes, place_entry)
		testing.expect(t, test_mkvplan_track_offset_count(t, span_bytes, 1) > 0, "video blocks lost track 1")
	}
}

// The cluster Timestamp of one insert, parsed from its bytes; ok is
// false when the bytes are not one Cluster with a Timestamp.
test_mkvplan_insert_time :: proc(insert_bytes: []byte, allocator := context.allocator) -> (time_value: u64, ok_value: bool) {
	top_elements, terr := ebml_children(insert_bytes, allocator)
	if terr != nil {
		return 0, false
	}
	defer delete(top_elements)
	if len(top_elements) == 0 || top_elements[0].id != CLUSTER {
		return 0, false
	}
	cluster_parts, perr := ebml_children(top_elements[0].body, allocator)
	if perr != nil {
		return 0, false
	}
	defer delete(cluster_parts)
	time_body, time_found := ebml_find(cluster_parts[:], TIMESTAMP)
	if !time_found {
		return 0, false
	}
	return ebml_uint(time_body), true
}

@(test)
test_the_pair_plan_places_text_clusters_by_time :: proc(t: ^testing.T) {
	subs_tracks := test_subs_mkv_fixture_tracks(t, context.allocator)
	if cap(subs_tracks) == 0 && len(subs_tracks) == 0 {
		return
	}
	defer free_subtitle_tracks(subs_tracks[:], context.allocator)
	defer delete(subs_tracks)
	layout_value, out_bytes, out_path, dir_value, ok_value := test_mkvplan_build_planned(t, subs_tracks[:], context.allocator)
	if !ok_value {
		return
	}
	defer free_mkvplan_layout(&layout_value)
	defer delete(out_bytes, context.allocator)
	defer delete(out_path, context.allocator)
	defer delete(dir_value, context.allocator)
	defer _ = os.remove_all(dir_value)
	pieces_list, perr := make([dynamic]Span_Test, 0, 16, context.allocator)
	testing.expect(t, perr == nil, "pieces alloc failed")
	if perr != nil {
		return
	}
	defer delete(pieces_list)
	expect_write_ok(t, safe_append(&pieces_list, Span_Test{start = 0, end = u64(len(layout_value.head))}))
	for track_places in layout_value.places {
		for place_entry in track_places {
			expect_write_ok(t, safe_append(&pieces_list, Span_Test{start = place_entry.dst, end = place_entry.dst + place_entry.len}))
		}
	}
	for insert_entry in layout_value.inserts {
		expect_write_ok(t, safe_append(&pieces_list, Span_Test{start = insert_entry.at, end = insert_entry.at + u64(len(insert_entry.bytes))}))
	}
	insertion_sort_spans(pieces_list[:])
	testing.expect(t, len(pieces_list) > 1 && pieces_list[1].start == u64(len(layout_value.head)), "first piece not after head")
	for i in 1 ..< len(pieces_list) {
		testing.expect_value(t, pieces_list[i - 1].end, pieces_list[i].start)
	}
	if len(pieces_list) > 0 {
		testing.expect_value(t, pieces_list[len(pieces_list) - 1].end, layout_value.size)
	}
	video_bytes := test_fixture_bytes(t, "video.webm", context.allocator)
	if cap(video_bytes) == 0 {
		return
	}
	defer delete(video_bytes)
	video_indexed := test_mkvplan_indexed(t, video_bytes[:], Kind.Video, context.allocator)
	if len(video_indexed.spans) == 0 {
		return
	}
	defer free_mkvplan_indexed(&video_indexed, context.allocator)
	for insert_entry in layout_value.inserts {
		cluster_time, time_ok := test_mkvplan_insert_time(insert_entry.bytes[:], context.allocator)
		testing.expect(t, time_ok, "insert is not a timed cluster")
		before_index := -1
		for place_index in 0 ..< len(layout_value.places[0]) {
			if layout_value.places[0][place_index].dst < insert_entry.at {
				before_index = place_index
			}
		}
		testing.expect(t, before_index >= 0, "insert before every video span")
		if before_index >= 0 && before_index < len(video_indexed.spans) {
			testing.expect(t, video_indexed.spans[before_index].time <= cluster_time, "cluster before its video span")
			if before_index + 1 < len(video_indexed.spans) {
				testing.expect(t, video_indexed.spans[before_index + 1].time > cluster_time, "cluster at or after next video span")
			}
		}
	}
	test_check_sub_text(t, out_bytes)
	test_check_sub_media(t, out_path)
}