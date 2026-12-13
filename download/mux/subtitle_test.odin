package mux

import "core:os"
import "core:strings"
import "core:testing"

// ftyp + mdat + moov (mvhd: 1000 Hz, 10 s, next id 2; one trak id 1),
// or with the moov before the mdat (faststart).
test_sub_movie :: proc(t: ^testing.T, faststart: bool, allocator := context.allocator) -> [dynamic]byte {
	out_values, aerr := make([dynamic]byte, 0, 256, allocator)
	testing.expect(t, aerr == nil, "movie alloc failed")
	if aerr != nil {
		return {}
	}
	ftyp_start := test_box_begin(t, &out_values, make_fourcc('f', 't', 'y', 'p'))
	expect_write_ok(t, safe_append_slice(&out_values, []byte{'i', 's', 'o', 'm', 0, 0, 2, 0, 'i', 's', 'o', 'm'}))
	test_box_end(t, &out_values, ftyp_start)
	moov_bytes, merr := make([dynamic]byte, 0, 256, allocator)
	testing.expect(t, merr == nil, "moov alloc failed")
	if merr != nil {
		delete(out_values)
		return {}
	}
	moov_start := test_box_begin(t, &moov_bytes, make_fourcc('m', 'o', 'o', 'v'))
	mvhd_start := test_box_begin_full(t, &moov_bytes, make_fourcc('m', 'v', 'h', 'd'), 0, 0)
	expect_write_ok(t, append_zeros(&moov_bytes, 8))
	expect_write_ok(t, put_u32_be(&moov_bytes, 1000))
	expect_write_ok(t, put_u32_be(&moov_bytes, 10_000))
	expect_write_ok(t, append_zeros(&moov_bytes, 76))
	expect_write_ok(t, put_u32_be(&moov_bytes, 2))
	test_box_end(t, &moov_bytes, mvhd_start)
	trak_start := test_box_begin(t, &moov_bytes, make_fourcc('t', 'r', 'a', 'k'))
	tkhd_start := test_box_begin_full(t, &moov_bytes, make_fourcc('t', 'k', 'h', 'd'), 0, 3)
	expect_write_ok(t, append_zeros(&moov_bytes, 8))
	expect_write_ok(t, put_u32_be(&moov_bytes, 1))
	expect_write_ok(t, append_zeros(&moov_bytes, 68))
	test_box_end(t, &moov_bytes, tkhd_start)
	test_box_end(t, &moov_bytes, trak_start)
	test_box_end(t, &moov_bytes, moov_start)
	mdat_bytes, derr := make([dynamic]byte, 0, 64, allocator)
	testing.expect(t, derr == nil, "mdat alloc failed")
	if derr != nil {
		delete(out_values)
		delete(moov_bytes)
		return {}
	}
	mdat_start := test_box_begin(t, &mdat_bytes, make_fourcc('m', 'd', 'a', 't'))
	for _ in 0 ..< 20 {
		expect_write_ok(t, safe_append(&mdat_bytes, byte(7)))
	}
	test_box_end(t, &mdat_bytes, mdat_start)
	if faststart {
		expect_write_ok(t, safe_append_slice(&out_values, moov_bytes[:]))
		expect_write_ok(t, safe_append_slice(&out_values, mdat_bytes[:]))
	} else {
		expect_write_ok(t, safe_append_slice(&out_values, mdat_bytes[:]))
		expect_write_ok(t, safe_append_slice(&out_values, moov_bytes[:]))
	}
	delete(moov_bytes)
	delete(mdat_bytes)
	return out_values
}

test_sub_track :: proc(t: ^testing.T, language: string, is_default: bool, cue_tuples: []Subs_Cue, allocator := context.allocator) -> Subtitle_Track {
	cues_value, cerr := make([dynamic]Subs_Cue, 0, len(cue_tuples), allocator)
	testing.expect(t, cerr == nil, "cues alloc failed")
	if cerr != nil {
		return {}
	}
	for cue_value in cue_tuples {
		append(&cues_value, test_make_cue(cue_value.start, cue_value.end, cue_value.text, allocator))
	}
	name_text, nerr := strings.concatenate({language, " subs"}, allocator)
	testing.expect(t, nerr == nil, "name alloc failed")
	if nerr != nil {
		subs_free_cues(&cues_value, allocator)
		return {}
	}
	track_value, terr := subtitle_track_make(language, name_text, is_default, cues_value, allocator)
	if len(name_text) > 0 {
		delete(name_text, allocator)
	}
	testing.expect(t, terr == nil, "track make failed")
	return track_value
}

test_sub_child :: proc(t: ^testing.T, data: []byte, kinds: ..[4]byte) -> []byte {
	current := data
	for kind in kinds {
		reader := buf_new(current)
		boxes, berr := buf_boxes(&reader, context.allocator)
		testing.expect(t, berr == nil, "child boxes failed")
		if berr != nil {
			return {}
		}
		body_value, found := find_box(boxes[:], kind)
		delete(boxes)
		testing.expect(t, found, "child box missing")
		if !found {
			return {}
		}
		current = body_value
	}
	return current
}

test_sub_u32_at :: proc(t: ^testing.T, data: []byte, at: int) -> u32 {
	testing.expect(t, at + 4 <= len(data), "u32_at out of range")
	if at + 4 > len(data) {
		return 0
	}
	return (u32(data[at]) << 24) | (u32(data[at + 1]) << 16) | (u32(data[at + 2]) << 8) | u32(data[at + 3])
}

test_check_english_track :: proc(t: ^testing.T, trak_body: []byte, data: []byte) -> int {
	tkhd_body := test_sub_child(t, trak_body, make_fourcc('t', 'k', 'h', 'd'))
	testing.expect_value(t, test_sub_u32_at(t, tkhd_body, 0) & 0xff_ffff, u32(3))
	testing.expect_value(t, test_sub_u32_at(t, tkhd_body, 12), u32(2))
	mdhd_body := test_sub_child(t, trak_body, make_fourcc('m', 'd', 'i', 'a'), make_fourcc('m', 'd', 'h', 'd'))
	testing.expect(t, len(mdhd_body) >= 22, "mdhd short")
	if len(mdhd_body) >= 22 {
		language_value := (u16(mdhd_body[20]) << 8) | u16(mdhd_body[21])
		testing.expect_value(t, language_value, u16((5 << 10) | (14 << 5) | 7))
	}
	hdlr_body := test_sub_child(t, trak_body, make_fourcc('m', 'd', 'i', 'a'), make_fourcc('h', 'd', 'l', 'r'))
	testing.expect(t, len(hdlr_body) >= 12 && bytes_equal_string(hdlr_body[8:12], "sbtl"), "hdlr kind mismatch")
	testing.expect(t, test_ends_with(hdlr_body, "en subs\x00"), "hdlr name mismatch")
	stbl_body := test_sub_child(t, trak_body, make_fourcc('m', 'd', 'i', 'a'), make_fourcc('m', 'i', 'n', 'f'), make_fourcc('s', 't', 'b', 'l'))
	stsd_body := test_sub_child(t, stbl_body, make_fourcc('s', 't', 's', 'd'))
	testing.expect(t, len(stsd_body) >= 16 && bytes_equal_string(stsd_body[12:16], "tx3g"), "tx3g entry mismatch")
	// Samples: gap 0-1000, "Hello" 1000-2000, both 2000-2500, "World"
	// 2500-3000, gap 3000-9500, "late" 9500-10000 (cut at movie end).
	time_table := test_sub_child(t, stbl_body, make_fourcc('s', 't', 't', 's'))
	run_count := int(test_sub_u32_at(t, time_table, 4))
	expected_runs := [4][2]u32{{2, 1000}, {2, 500}, {1, 6500}, {1, 500}}
	testing.expect_value(t, run_count, 4)
	for i in 0 ..< min(4, run_count) {
		testing.expect_value(t, test_sub_u32_at(t, time_table, 8 + i * 8), expected_runs[i][0])
		testing.expect_value(t, test_sub_u32_at(t, time_table, 12 + i * 8), expected_runs[i][1])
	}
	size_table := test_sub_child(t, stbl_body, make_fourcc('s', 't', 's', 'z'))
	size_count := int(test_sub_u32_at(t, size_table, 8))
	offset_value := int(test_sub_u32_at(t, test_sub_child(t, stbl_body, make_fourcc('s', 't', 'c', 'o')), 8))
	expected_texts := [6]string{"", "Hello", "Hello\nWorld", "World", "", "late"}
	testing.expect_value(t, size_count, 6)
	at_value := offset_value
	for i in 0 ..< min(6, size_count) {
		size_value := int(test_sub_u32_at(t, size_table, 12 + i * 4))
		testing.expect(t, at_value + 2 <= len(data), "sample past file")
		if at_value + 2 > len(data) {
			break
		}
		text_len := int(u16(data[at_value]) << 8 | u16(data[at_value + 1]))
		testing.expect_value(t, text_len + 2, size_value)
		testing.expect(t, at_value + 2 + text_len <= len(data), "sample text past file")
		if at_value + 2 + text_len <= len(data) {
			testing.expect_value(t, string(data[at_value + 2:at_value + 2 + text_len]), expected_texts[i])
		}
		at_value += size_value
	}
	return at_value
}

test_ends_with :: proc(data: []byte, suffix: string) -> bool {
	if len(data) < len(suffix) {
		return false
	}
	return bytes_equal_string(data[len(data) - len(suffix):], suffix)
}

@(test)
test_tracks_are_appended_and_the_old_moov_becomes_free :: proc(t: ^testing.T) {
	dir, dir_ok := test_temp_dir(t, "fdm-mux-subs-")
	if !dir_ok {
		return
	}
	defer delete(dir, context.allocator)
	defer _ = os.remove_all(dir)
	path := test_join_path(t, dir, "end.mp4")
	if len(path) == 0 {
		return
	}
	defer delete(path, context.allocator)
	original := test_sub_movie(t, false, context.allocator)
	if cap(original) == 0 {
		return
	}
	defer delete(original)
	testing.expect(t, test_write_file(t, path, original[:]), "write movie failed")
	english_cues := []Subs_Cue{
		{start = 1000, end = 2500, text = "Hello"},
		{start = 2000, end = 3000, text = "World"},
		{start = 9500, end = 12_000, text = "late"},
	}
	german_cues := []Subs_Cue{{start = 0, end = 500, text = "Hallo"}}
	french_cues := []Subs_Cue{{start = 20_000, end = 21_000, text = "après la fin"}}
	english_track := test_sub_track(t, "en", true, english_cues, context.allocator)
	defer free_subtitle_track(&english_track, context.allocator)
	german_track := test_sub_track(t, "de", false, german_cues, context.allocator)
	defer free_subtitle_track(&german_track, context.allocator)
	french_track := test_sub_track(t, "fr", false, french_cues, context.allocator)
	defer free_subtitle_track(&french_track, context.allocator)
	tracks_slice := [3]Subtitle_Track{english_track, german_track, french_track}
	testing.expect(t, mux_add_subtitles(path, tracks_slice[:], context.allocator) == nil, "add_subtitles failed")
	data_bytes, rerr := os.read_entire_file(path, context.allocator)
	testing.expect(t, rerr == nil, "read result failed")
	if rerr != nil {
		return
	}
	defer delete(data_bytes, context.allocator)
	moov_at := 20 + 28
	testing.expect(t, bytes_equal(data_bytes[:moov_at + 4], original[:moov_at + 4]), "prefix changed")
	testing.expect(t, bytes_equal_string(data_bytes[moov_at + 4:moov_at + 8], "free"), "old moov not freed")
	testing.expect(t, bytes_equal(data_bytes[moov_at + 8:len(original)], original[moov_at + 8:]), "middle changed")
	top_reader := buf_new(data_bytes)
	top_boxes, terr := buf_boxes(&top_reader, context.allocator)
	testing.expect(t, terr == nil, "top boxes failed")
	if terr != nil {
		return
	}
	defer delete(top_boxes)
	expected_kinds := [5][4]byte{
		make_fourcc('f', 't', 'y', 'p'),
		make_fourcc('m', 'd', 'a', 't'),
		make_fourcc('f', 'r', 'e', 'e'),
		make_fourcc('m', 'd', 'a', 't'),
		make_fourcc('m', 'o', 'o', 'v'),
	}
	testing.expect_value(t, len(top_boxes), 5)
	for i in 0 ..< min(5, len(top_boxes)) {
		testing.expect_value(t, top_boxes[i].kind, expected_kinds[i])
	}
	moov_body: []byte
	for box_view in top_boxes {
		if equal_fourcc(box_view.kind, "moov") {
			moov_body = box_view.body
		}
	}
	testing.expect(t, len(moov_body) > 0, "moov missing")
	if len(moov_body) == 0 {
		return
	}
	mvhd_body := test_sub_child(t, moov_body, make_fourcc('m', 'v', 'h', 'd'))
	testing.expect_value(t, test_sub_u32_at(t, mvhd_body, len(mvhd_body) - 4), u32(4))
	moov_reader := buf_new(moov_body)
	moov_children, merr := buf_boxes(&moov_reader, context.allocator)
	testing.expect(t, merr == nil, "moov children failed")
	if merr != nil {
		return
	}
	defer delete(moov_children)
	trak_bodies, terr2 := make([dynamic][]byte, 0, 4, context.allocator)
	testing.expect(t, terr2 == nil, "trak list alloc failed")
	if terr2 != nil {
		return
	}
	defer delete(trak_bodies)
	for child_view in moov_children {
		if equal_fourcc(child_view.kind, "trak") {
			expect_write_ok(t, safe_append(&trak_bodies, child_view.body))
		}
	}
	testing.expect_value(t, len(trak_bodies), 3)
	if len(trak_bodies) != 3 {
		return
	}
	at_value := test_check_english_track(t, trak_bodies[1], data_bytes)
	german_trak := trak_bodies[2]
	german_tkhd := test_sub_child(t, german_trak, make_fourcc('t', 'k', 'h', 'd'))
	testing.expect_value(t, test_sub_u32_at(t, german_tkhd, 0) & 0xff_ffff, u32(2))
	german_stbl := test_sub_child(t, german_trak, make_fourcc('m', 'd', 'i', 'a'), make_fourcc('m', 'i', 'n', 'f'), make_fourcc('s', 't', 'b', 'l'))
	german_offset := int(test_sub_u32_at(t, test_sub_child(t, german_stbl, make_fourcc('s', 't', 'c', 'o')), 8))
	testing.expect_value(t, german_offset, at_value)
	testing.expect(t, german_offset + 7 <= len(data_bytes) && bytes_equal(data_bytes[german_offset:german_offset + 7], []byte{0, 5, 'H', 'a', 'l', 'l', 'o'}), "german sample mismatch")
}

@(test)
test_a_faststart_file_keeps_its_data_in_place :: proc(t: ^testing.T) {
	dir, dir_ok := test_temp_dir(t, "fdm-mux-subs-fast-")
	if !dir_ok {
		return
	}
	defer delete(dir, context.allocator)
	defer _ = os.remove_all(dir)
	path := test_join_path(t, dir, "front.mp4")
	if len(path) == 0 {
		return
	}
	defer delete(path, context.allocator)
	original := test_sub_movie(t, true, context.allocator)
	if cap(original) == 0 {
		return
	}
	defer delete(original)
	testing.expect(t, test_write_file(t, path, original[:]), "write movie failed")
	bengali_cues := []Subs_Cue{{start = 0, end = 1000, text = "হ্যালো"}}
	bengali_track := test_sub_track(t, "bn", false, bengali_cues, context.allocator)
	defer free_subtitle_track(&bengali_track, context.allocator)
	tracks_slice := [1]Subtitle_Track{bengali_track}
	testing.expect(t, mux_add_subtitles(path, tracks_slice[:], context.allocator) == nil, "add_subtitles faststart failed")
	data_bytes, rerr := os.read_entire_file(path, context.allocator)
	testing.expect(t, rerr == nil, "read result failed")
	if rerr != nil {
		return
	}
	defer delete(data_bytes, context.allocator)
	top_reader := buf_new(data_bytes)
	top_boxes, terr := buf_boxes(&top_reader, context.allocator)
	testing.expect(t, terr == nil, "top boxes failed")
	if terr == nil {
		defer delete(top_boxes)
		expected_kinds := [5][4]byte{
			make_fourcc('f', 't', 'y', 'p'),
			make_fourcc('f', 'r', 'e', 'e'),
			make_fourcc('m', 'd', 'a', 't'),
			make_fourcc('m', 'd', 'a', 't'),
			make_fourcc('m', 'o', 'o', 'v'),
		}
		testing.expect_value(t, len(top_boxes), 5)
		for i in 0 ..< min(5, len(top_boxes)) {
			testing.expect_value(t, top_boxes[i].kind, expected_kinds[i])
		}
	}
	testing.expect(t, len(data_bytes) >= 20 && bytes_equal(data_bytes[:20], original[:20]), "ftyp changed")
	testing.expect(t, len(data_bytes) >= len(original) && bytes_equal(data_bytes[len(original) - 28:len(original)], original[len(original) - 28:]), "mdat tail changed")
	moov_body: []byte
	for box_view in top_boxes {
		if equal_fourcc(box_view.kind, "moov") {
			moov_body = box_view.body
		}
	}
	moov_reader := buf_new(moov_body)
	moov_children, merr := buf_boxes(&moov_reader, context.allocator)
	testing.expect(t, merr == nil, "moov children failed")
	if merr == nil {
		defer delete(moov_children)
		trak_count := 0
		for child_view in moov_children {
			if equal_fourcc(child_view.kind, "trak") {
				trak_count += 1
			}
		}
		testing.expect_value(t, trak_count, 2)
	}
}

@(test)
test_nothing_to_add_leaves_the_file_alone :: proc(t: ^testing.T) {
	dir, dir_ok := test_temp_dir(t, "fdm-mux-subs-none-")
	if !dir_ok {
		return
	}
	defer delete(dir, context.allocator)
	defer _ = os.remove_all(dir)
	path := test_join_path(t, dir, "none.mp4")
	if len(path) == 0 {
		return
	}
	defer delete(path, context.allocator)
	original := test_sub_movie(t, false, context.allocator)
	if cap(original) == 0 {
		return
	}
	defer delete(original)
	testing.expect(t, test_write_file(t, path, original[:]), "write movie failed")
	english_track := test_sub_track(t, "en", true, []Subs_Cue{}, context.allocator)
	defer free_subtitle_track(&english_track, context.allocator)
	tracks_slice := [1]Subtitle_Track{english_track}
	testing.expect(t, mux_add_subtitles(path, tracks_slice[:], context.allocator) == nil, "add empty subs failed")
	data_bytes, rerr := os.read_entire_file(path, context.allocator)
	testing.expect(t, rerr == nil, "read result failed")
	if rerr == nil {
		defer delete(data_bytes, context.allocator)
		testing.expect(t, bytes_equal(data_bytes, original[:]), "file changed with nothing to add")
	}
}

@(test)
test_not_an_mp4 :: proc(t: ^testing.T) {
	dir, dir_ok := test_temp_dir(t, "fdm-mux-subs-notmp4-")
	if !dir_ok {
		return
	}
	defer delete(dir, context.allocator)
	defer _ = os.remove_all(dir)
	path := test_join_path(t, dir, "x.txt")
	if len(path) == 0 {
		return
	}
	defer delete(path, context.allocator)
	not_mp4 := []byte{'h', 'e', 'l', 'l', 'o', ' ', 'w', 'o', 'r', 'l', 'd', ',', ' ', 'n', 'o', 't', ' ', 'a', ' ', 'v', 'i', 'd', 'e', 'o', ' ', 'a', 't', ' ', 'a', 'l', 'l'}
	testing.expect(t, test_write_file(t, path, not_mp4), "write text failed")
	english_cues := []Subs_Cue{{start = 0, end = 1, text = "x"}}
	english_track := test_sub_track(t, "en", true, english_cues, context.allocator)
	defer free_subtitle_track(&english_track, context.allocator)
	tracks_slice := [1]Subtitle_Track{english_track}
	testing.expect(t, mux_add_subtitles(path, tracks_slice[:], context.allocator) != nil, "text file accepted as mp4")
}

@(test)
test_subtitle_mp4_malformed_inputs :: proc(t: ^testing.T) {
	// A fragmented MP4 (mvex) cannot take subtitle tracks this way.
	fragmented := test_fragmented_mp4(t, context.allocator)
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
	path := test_join_path(t, dir, "in.ts")
	if len(path) == 0 {
		return
	}
	defer delete(path, context.allocator)
	english_cues := []Subs_Cue{{start = 0, end = 1, text = "x"}}
	english_track := test_sub_track(t, "en", true, english_cues, context.allocator)
	defer free_subtitle_track(&english_track, context.allocator)
	tracks_slice := [1]Subtitle_Track{english_track}
	testing.expect(t, mux_add_subtitles(path, tracks_slice[:], context.allocator) == Mux_Error.Unsupported, "fragmented mp4 accepted for subtitles")
}