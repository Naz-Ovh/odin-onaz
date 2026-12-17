package mux

import "core:os"
import "core:testing"

// Helpers ported from subtitle/mkv_tests.rs (text_blocks/entries).

Sub_Entry_Info :: struct {
	number:       u64,
	type_value:   u64,
	codec:        string,
	language:     string,
	bcp47:        string,
	name:         string,
	default_flag: u64,
}

free_sub_entries :: proc(entries: ^[dynamic]Sub_Entry_Info, allocator := context.allocator) {
	for entry in entries^ {
		entry_copy := entry
		if len(entry_copy.codec) > 0 {
			delete(entry_copy.codec, allocator)
		}
		if len(entry_copy.language) > 0 {
			delete(entry_copy.language, allocator)
		}
		if len(entry_copy.bcp47) > 0 {
			delete(entry_copy.bcp47, allocator)
		}
		if len(entry_copy.name) > 0 {
			delete(entry_copy.name, allocator)
		}
	}
	destroy_dynamic(entries)
}

test_sub_text_blocks :: proc(t: ^testing.T, file_bytes: []byte, allocator := context.allocator) -> [dynamic]Subs_Text_Block {
	out_values, aerr := make([dynamic]Subs_Text_Block, 0, 8, allocator)
	testing.expect(t, aerr == nil, "blocks alloc failed")
	if aerr != nil {
		return {}
	}
	top_elements, terr := ebml_children(file_bytes, allocator)
	testing.expect(t, terr == nil, "top parse failed")
	if terr != nil {
		delete(out_values)
		return {}
	}
	defer delete(top_elements)
	segment_body, segment_found := ebml_find(top_elements[:], SEGMENT)
	testing.expect(t, segment_found, "segment missing")
	if !segment_found {
		delete(out_values)
		return {}
	}
	segment_elements, serr := ebml_children(segment_body, allocator)
	testing.expect(t, serr == nil, "segment parse failed")
	if serr != nil {
		delete(out_values)
		return {}
	}
	defer delete(segment_elements)
	for cluster_element in segment_elements {
		if cluster_element.id != CLUSTER {
			continue
		}
		cluster_parts, perr := ebml_children(cluster_element.body, allocator)
		testing.expect(t, perr == nil, "cluster parse failed")
		if perr != nil {
			continue
		}
		time_body, time_found := ebml_find(cluster_parts[:], TIMESTAMP)
		testing.expect(t, time_found, "cluster timestamp missing")
		cluster_time := ebml_uint(time_body)
		for group_element in cluster_parts {
			if group_element.id != BLOCK_GROUP {
				continue
			}
			group_fields, gerr := ebml_children(group_element.body, allocator)
			testing.expect(t, gerr == nil, "group parse failed")
			if gerr != nil {
				continue
			}
			block_body, block_found := ebml_find(group_fields[:], BLOCK)
			duration_body, duration_found := ebml_find(group_fields[:], BLOCK_DURATION)
			if block_found && duration_found && len(block_body) >= 4 {
				track_value := u64(block_body[0] & 0x7f)
				if track_value > FMP4_AUDIO_TRACK {
					relative_ms := i64(i16((u16(block_body[1]) << 8) | u16(block_body[2])))
					at_ms := u64(i64(cluster_time) + relative_ms)
					text_clone, cerr := strings_clone_view(string(block_body[4:]), allocator)
					testing.expect(t, cerr == nil, "block text clone failed")
					if cerr != nil {
						delete(group_fields)
						delete(cluster_parts)
						free_subs_text_blocks(&out_values, allocator)
						return {}
					}
					block_entry := Subs_Text_Block{
						track = track_value,
						start = at_ms,
						duration = ebml_uint(duration_body),
						text = text_clone,
					}
					if aerr2 := safe_append(&out_values, block_entry); aerr2 != nil {
						delete(text_clone, allocator)
						delete(group_fields)
						delete(cluster_parts)
						free_subs_text_blocks(&out_values, allocator)
						return {}
					}
				}
			}
			delete(group_fields)
		}
		delete(cluster_parts)
	}
	return out_values
}

test_sub_entries :: proc(t: ^testing.T, file_bytes: []byte, allocator := context.allocator) -> [dynamic]Sub_Entry_Info {
	out_values, aerr := make([dynamic]Sub_Entry_Info, 0, 4, allocator)
	testing.expect(t, aerr == nil, "entries alloc failed")
	if aerr != nil {
		return {}
	}
	top_elements, terr := ebml_children(file_bytes, allocator)
	testing.expect(t, terr == nil, "top parse failed")
	if terr != nil {
		delete(out_values)
		return {}
	}
	defer delete(top_elements)
	segment_body, segment_found := ebml_find(top_elements[:], SEGMENT)
	testing.expect(t, segment_found, "segment missing")
	if !segment_found {
		delete(out_values)
		return {}
	}
	segment_elements, serr := ebml_children(segment_body, allocator)
	testing.expect(t, serr == nil, "segment parse failed")
	if serr != nil {
		delete(out_values)
		return {}
	}
	defer delete(segment_elements)
	tracks_body, tracks_found := ebml_find(segment_elements[:], TRACKS)
	testing.expect(t, tracks_found, "tracks missing")
	if !tracks_found {
		delete(out_values)
		return {}
	}
	track_elements, terr2 := ebml_children(tracks_body, allocator)
	testing.expect(t, terr2 == nil, "tracks parse failed")
	if terr2 != nil {
		delete(out_values)
		return {}
	}
	defer delete(track_elements)
	for track_element in track_elements {
		fields, ferr := ebml_children(track_element.body, allocator)
		testing.expect(t, ferr == nil, "entry parse failed")
		if ferr != nil {
			continue
		}
		entry_value := Sub_Entry_Info{}
		number_body, number_found := ebml_find(fields[:], TRACK_NUMBER)
		if number_found {
			entry_value.number = ebml_uint(number_body)
		}
		type_body, type_found := ebml_find(fields[:], TRACK_TYPE)
		if type_found {
			entry_value.type_value = ebml_uint(type_body)
		}
		codec_body, codec_found := ebml_find(fields[:], CODEC_ID)
		if codec_found {
			entry_value.codec, _ = ebml_string(codec_body, allocator)
		}
		language_body, language_found := ebml_find(fields[:], LANGUAGE)
		if language_found {
			entry_value.language, _ = ebml_string(language_body, allocator)
		}
		bcp47_body, bcp47_found := ebml_find(fields[:], LANGUAGE_BCP47)
		if bcp47_found {
			entry_value.bcp47, _ = ebml_string(bcp47_body, allocator)
		}
		name_body, name_found := ebml_find(fields[:], NAME)
		if name_found {
			entry_value.name, _ = ebml_string(name_body, allocator)
		}
		default_body, default_found := ebml_find(fields[:], FLAG_DEFAULT)
		entry_value.default_flag = 1
		if default_found {
			entry_value.default_flag = ebml_uint(default_body)
		}
		delete(fields)
		if aerr2 := safe_append(&out_values, entry_value); aerr2 != nil {
			free_sub_entries(&out_values, allocator)
			return {}
		}
	}
	return out_values
}

// The text blocks every test expects: cues after the video's end
// (7 s) go, the one across it is cut, the French track is left out.
test_check_sub_text :: proc(t: ^testing.T, file_bytes: []byte) {
	blocks := test_sub_text_blocks(t, file_bytes, context.allocator)
	if cap(blocks) == 0 && len(blocks) == 0 {
		testing.expect(t, false, "no text blocks")
		return
	}
	defer free_subs_text_blocks(&blocks, context.allocator)
	testing.expect_value(t, len(blocks), 4)
	if len(blocks) >= 1 {
		testing.expect_value(t, blocks[0].track, u64(4))
		testing.expect_value(t, blocks[0].start, u64(500))
		testing.expect_value(t, blocks[0].duration, u64(1000))
		testing.expect_value(t, blocks[0].text, "Hallo")
	}
	if len(blocks) >= 2 {
		testing.expect_value(t, blocks[1].track, u64(3))
		testing.expect_value(t, blocks[1].start, u64(1000))
		testing.expect_value(t, blocks[1].duration, u64(1500))
		testing.expect_value(t, blocks[1].text, "Hello")
	}
	if len(blocks) >= 3 {
		testing.expect_value(t, blocks[2].track, u64(3))
		testing.expect_value(t, blocks[2].start, u64(2000))
		testing.expect_value(t, blocks[2].duration, u64(1000))
		testing.expect_value(t, blocks[2].text, "World")
	}
	if len(blocks) >= 4 {
		testing.expect_value(t, blocks[3].track, u64(3))
		testing.expect_value(t, blocks[3].start, u64(6500))
		testing.expect_value(t, blocks[3].text, "late")
		testing.expect(t, blocks[3].duration >= 400 && blocks[3].duration <= 520, "late cue not cut at video end")
	}
	entries := test_sub_entries(t, file_bytes, context.allocator)
	if cap(entries) == 0 && len(entries) == 0 {
		return
	}
	defer free_sub_entries(&entries, context.allocator)
	testing.expect_value(t, len(entries), 4)
	if len(entries) == 4 {
		testing.expect_value(t, entries[2].number, u64(3))
		testing.expect_value(t, entries[2].type_value, u64(0x11))
		testing.expect_value(t, entries[2].codec, "S_TEXT/UTF8")
		testing.expect_value(t, entries[2].language, "eng")
		testing.expect_value(t, entries[2].bcp47, "en")
		testing.expect_value(t, entries[2].name, "English")
		testing.expect_value(t, entries[2].default_flag, u64(1))
		testing.expect_value(t, entries[3].number, u64(4))
		testing.expect_value(t, entries[3].type_value, u64(0x11))
		testing.expect_value(t, entries[3].codec, "S_TEXT/UTF8")
		testing.expect_value(t, entries[3].language, "ger")
		testing.expect_value(t, entries[3].bcp47, "de")
		testing.expect_value(t, entries[3].name, "")
		testing.expect_value(t, entries[3].default_flag, u64(0))
	}
}

// Video and audio frames are exactly the inputs'.
test_check_sub_media :: proc(t: ^testing.T, out_path: string) {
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
	want_both := [2]Kind{Kind.Video, Kind.Audio}
	out_input, oierr := input_file(out_path, context.allocator)
	testing.expect(t, oierr == nil, "out input failed")
	if oierr != nil {
		return
	}
	defer input_free(out_input, context.allocator)
	out_tracks, _, rerr := mkv_read(out_input, 0, want_both[:], context.allocator)
	testing.expect(t, rerr == nil, "out read failed")
	if rerr != nil {
		return
	}
	defer free_mkv_tracks(out_tracks, context.allocator)
	video_input, vdir, vok := test_write_ts_file(t, video_bytes[:])
	if !vok {
		return
	}
	defer delete(vdir, context.allocator)
	defer _ = os.remove_all(vdir)
	defer input_free(video_input, context.allocator)
	video_tracks, _, verr := mkv_read(video_input, 0, want_both[:], context.allocator)
	testing.expect(t, verr == nil, "video source read failed")
	if verr != nil {
		return
	}
	defer free_mkv_tracks(video_tracks, context.allocator)
	audio_input, adir, aok := test_write_ts_file(t, audio_bytes[:])
	if !aok {
		return
	}
	defer delete(adir, context.allocator)
	defer _ = os.remove_all(adir)
	defer input_free(audio_input, context.allocator)
	audio_tracks, _, aerr := mkv_read(audio_input, 0, want_both[:], context.allocator)
	testing.expect(t, aerr == nil, "audio source read failed")
	if aerr != nil {
		return
	}
	defer free_mkv_tracks(audio_tracks, context.allocator)
	testing.expect_value(t, len(out_tracks), 2)
	if len(out_tracks) != 2 || len(video_tracks) == 0 || len(audio_tracks) == 0 {
		return
	}
	testing.expect_value(t, len(out_tracks[0].frames), len(video_tracks[0].frames))
	for i in 0 ..< min(len(out_tracks[0].frames), len(video_tracks[0].frames)) {
		testing.expect_value(t, out_tracks[0].frames[i].time, video_tracks[0].frames[i].time)
		testing.expect_value(t, out_tracks[0].frames[i].size, video_tracks[0].frames[i].size)
	}
	testing.expect_value(t, len(out_tracks[1].frames), len(audio_tracks[0].frames))
	for i in 0 ..< min(len(out_tracks[1].frames), len(audio_tracks[0].frames)) {
		testing.expect_value(t, out_tracks[1].frames[i].time, audio_tracks[0].frames[i].time)
		testing.expect_value(t, out_tracks[1].frames[i].size, audio_tracks[0].frames[i].size)
	}
}

test_subs_mkv_fixture_tracks :: proc(t: ^testing.T, allocator := context.allocator) -> [dynamic]Subtitle_Track {
	out_values, aerr := make([dynamic]Subtitle_Track, 0, 3, allocator)
	testing.expect(t, aerr == nil, "subs alloc failed")
	if aerr != nil {
		return {}
	}
	english_cues, _ := make([dynamic]Subs_Cue, 0, 4, allocator)
	append(&english_cues, test_make_cue(1000, 2500, "Hello", allocator))
	append(&english_cues, test_make_cue(2000, 3000, "World", allocator))
	append(&english_cues, test_make_cue(6500, 9000, "late", allocator))
	append(&english_cues, test_make_cue(8000, 9000, "after", allocator))
	english_name, _ := strings_clone_view("English", allocator)
	english_track, terr := subtitle_track_make("en", english_name, true, english_cues, allocator)
	if len(english_name) > 0 {
		delete(english_name, allocator)
	}
	testing.expect(t, terr == nil, "english track failed")
	expect_write_ok(t, safe_append(&out_values, english_track))
	german_cues, _ := make([dynamic]Subs_Cue, 0, 1, allocator)
	append(&german_cues, test_make_cue(500, 1500, "Hallo", allocator))
	german_track, terr2 := subtitle_track_make("de", nil, false, german_cues, allocator)
	testing.expect(t, terr2 == nil, "german track failed")
	expect_write_ok(t, safe_append(&out_values, german_track))
	french_cues, _ := make([dynamic]Subs_Cue, 0, 0, allocator)
	french_track, terr3 := subtitle_track_make("fr", nil, false, french_cues, allocator)
	testing.expect(t, terr3 == nil, "french track failed")
	expect_write_ok(t, safe_append(&out_values, french_track))
	return out_values
}
@(test)
test_the_mkv_muxer_interleaves_text_tracks :: proc(t: ^testing.T) {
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
	video_input, video_dir, video_ok := test_write_ts_file(t, video_bytes[:])
	if !video_ok {
		return
	}
	defer delete(video_dir, context.allocator)
	defer _ = os.remove_all(video_dir)
	defer input_free(video_input, context.allocator)
	audio_input, audio_dir, audio_ok := test_write_ts_file(t, audio_bytes[:])
	if !audio_ok {
		return
	}
	defer delete(audio_dir, context.allocator)
	defer _ = os.remove_all(audio_dir)
	defer input_free(audio_input, context.allocator)
	out_path := test_join_path(t, video_dir, "muxed.mkv")
	if len(out_path) == 0 {
		return
	}
	defer delete(out_path, context.allocator)
	subs_tracks := test_subs_mkv_fixture_tracks(t, context.allocator)
	if cap(subs_tracks) == 0 && len(subs_tracks) == 0 {
		return
	}
	defer free_subtitle_tracks(subs_tracks[:], context.allocator)
	defer delete(subs_tracks)
	report_value, _, merr := mux_mkv_with(video_input, audio_input, subs_tracks[:], out_path, nil, context.allocator)
	testing.expect(t, merr == nil, "mux_mkv_with subs failed")
	if merr != nil {
		return
	}
	defer free_report(report_value, context.allocator)
	testing.expect_value(t, len(report_value.tracks), 4)
	if len(report_value.tracks) == 4 {
		testing.expect_value(t, report_value.tracks[2].kind, Kind.Subtitle)
		testing.expect(t, abs_f64_test(report_value.tracks[2].delay - 1.0) < 1e-9, "first cue at 1 s mismatch")
	}
	data_bytes, rerr := os.read_entire_file(out_path, context.allocator)
	testing.expect(t, rerr == nil, "read muxed failed")
	if rerr != nil {
		return
	}
	defer delete(data_bytes, context.allocator)
	test_check_sub_text(t, data_bytes)
	test_check_sub_media(t, out_path)
}

@(test)
test_subtitle_fixture_vtt_into_mp4_and_mkv :: proc(t: ^testing.T) {
	vtt_bytes := test_fixture_bytes(t, "sample.vtt", context.allocator)
	if cap(vtt_bytes) == 0 {
		return
	}
	defer delete(vtt_bytes)
	parsed_subs, perr := subs_parse(string(vtt_bytes[:]), context.allocator)
	testing.expect(t, perr == nil, "sample.vtt parse failed")
	if perr != nil {
		return
	}
	testing.expect_value(t, len(parsed_subs.cues), 2)
	fixture_cues := parsed_subs.cues
	parsed_subs.cues = {}
	english_name, _ := strings_clone_view("English", context.allocator)
	fixture_track, terr := subtitle_track_make("en", english_name, true, fixture_cues, context.allocator)
	if len(english_name) > 0 {
		delete(english_name, context.allocator)
	}
	testing.expect(t, terr == nil, "fixture track failed")
	if terr != nil {
		subs_free_subtitle(&parsed_subs, context.allocator)
		return
	}
	defer free_subtitle_track(&fixture_track, context.allocator)
	subs_free_subtitle(&parsed_subs, context.allocator)
	tracks_slice := [1]Subtitle_Track{fixture_track}
	// Into MP4: remux the synthetic fragmented MP4, then add subtitles.
	fragmented := test_fixture_bytes(t, "video.mp4", context.allocator)
	if cap(fragmented) == 0 {
		return
	}
	defer delete(fragmented)
	source_input, dir, ok := test_write_ts_file(t, fragmented[:])
	if !ok {
		return
	}
	defer delete(dir, context.allocator)
	defer _ = os.remove_all(dir)
	defer input_free(source_input, context.allocator)
	source_tracks, _, srerr := mp4_read(source_input, 0, context.allocator)
	testing.expect(t, srerr == nil, "fragmented source read failed")
	if srerr != nil {
		return
	}
	mp4_path := test_join_path(t, dir, "with_subs.mp4")
	if len(mp4_path) == 0 {
		free_tracks(source_tracks, context.allocator)
		return
	}
	defer delete(mp4_path, context.allocator)
	inputs_slice := []Input{source_input}
	source_sample_count := 0
	if len(source_tracks) > 0 {
		source_sample_count = len(source_tracks[0].samples)
	}
	_, _, werr := mp4_write(mp4_path, inputs_slice, source_tracks[:], Mp4_Options{}, nil, context.allocator)
	free_tracks(source_tracks, context.allocator)
	testing.expect(t, werr == nil, "mp4_write for subs failed")
	if werr != nil {
		return
	}
	testing.expect(t, mux_add_subtitles(mp4_path, tracks_slice[:], context.allocator) == nil, "add fixture subs to mp4 failed")
	mp4_bytes, rerr := os.read_entire_file(mp4_path, context.allocator)
	testing.expect(t, rerr == nil, "read subtitled mp4 failed")
	if rerr == nil {
		defer delete(mp4_bytes, context.allocator)
		testing.expect(t, test_find_bytes(mp4_bytes, []byte{'t', 'x', '3', 'g'}) >= 0, "tx3g entry missing")
		testing.expect(t, test_find_bytes(mp4_bytes, []byte{'H', 'e', 'l', 'l', 'o', ' ', 'f', 'i', 'x', 't', 'u', 'r', 'e'}) >= 0, "fixture cue text missing in mp4")
		testing.expect(t, test_find_bytes(mp4_bytes, []byte{'S', 'e', 'c', 'o', 'n', 'd', ' ', 'l', 'i', 'n', 'e', ' ', 'h', 'e', 'r', 'e'}) >= 0, "second fixture cue missing in mp4")
		out_input, ierr := input_file(mp4_path, context.allocator)
		testing.expect(t, ierr == nil, "subtitled input failed")
		if ierr == nil {
			defer input_free(out_input, context.allocator)
			out_tracks, _, merr2 := mp4_read(out_input, 0, context.allocator)
			testing.expect(t, merr2 == nil, "subtitled mp4 read failed")
			if merr2 == nil {
				defer free_tracks(out_tracks, context.allocator)
				testing.expect_value(t, len(out_tracks), 1)
				if len(out_tracks) == 1 {
					testing.expect_value(t, len(out_tracks[0].samples), source_sample_count)
				}
			}
		}
	}
	// Into MKV: the WebM fixture through mux_mkv_with.
	video_bytes := test_fixture_bytes(t, "video.webm", context.allocator)
	if cap(video_bytes) == 0 {
		return
	}
	defer delete(video_bytes)
	webm_input, webm_dir, webm_ok := test_write_ts_file(t, video_bytes[:])
	if !webm_ok {
		return
	}
	defer delete(webm_dir, context.allocator)
	defer _ = os.remove_all(webm_dir)
	defer input_free(webm_input, context.allocator)
	mkv_path := test_join_path(t, webm_dir, "with_subs.mkv")
	if len(mkv_path) == 0 {
		return
	}
	defer delete(mkv_path, context.allocator)
	mkv_report, _, merr := mux_mkv_with(webm_input, nil, tracks_slice[:], mkv_path, nil, context.allocator)
	testing.expect(t, merr == nil, "mux_mkv_with fixture subs failed")
	if merr != nil {
		return
	}
	defer free_report(mkv_report, context.allocator)
	mkv_bytes, rerr2 := os.read_entire_file(mkv_path, context.allocator)
	testing.expect(t, rerr2 == nil, "read subtitled mkv failed")
	if rerr2 == nil {
		defer delete(mkv_bytes, context.allocator)
		testing.expect(t, test_find_bytes(mkv_bytes, []byte{'S', '_', 'T', 'E', 'X', 'T', '/', 'U', 'T', 'F', '8'}) >= 0, "text codec missing in mkv")
		testing.expect(t, test_find_bytes(mkv_bytes, []byte{'H', 'e', 'l', 'l', 'o', ' ', 'f', 'i', 'x', 't', 'u', 'r', 'e'}) >= 0, "fixture cue missing in mkv")
		entries := test_sub_entries(t, mkv_bytes, context.allocator)
		if cap(entries) > 0 || len(entries) > 0 {
			defer free_sub_entries(&entries, context.allocator)
			found_text := false
			for entry in entries {
				if entry.codec == "S_TEXT/UTF8" {
					found_text = true
					testing.expect_value(t, entry.language, "eng")
				}
			}
			testing.expect(t, found_text, "text track entry missing")
		}
	}
}