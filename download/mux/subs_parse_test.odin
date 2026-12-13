package mux

import "core:testing"

test_make_cue :: proc(start: u64, end: u64, text: string, allocator := context.allocator) -> Subs_Cue {
	cloned, _ := strings_clone_view(text, allocator)
	return Subs_Cue{start = start, end = end, text = cloned}
}

test_expect_cue :: proc(t: ^testing.T, cue_value: Subs_Cue, start: u64, end: u64, text: string) {
	testing.expect_value(t, cue_value.start, start)
	testing.expect_value(t, cue_value.end, end)
	testing.expect_value(t, cue_value.text, text)
}

@(test)
test_overlapping_cues_become_runs :: proc(t: ^testing.T) {
	cues_list, _ := make([dynamic]Subs_Cue, 0, 3, context.allocator)
	defer subs_free_cues(&cues_list, context.allocator)
	append(&cues_list, test_make_cue(0, 2000, "a", context.allocator))
	append(&cues_list, test_make_cue(1000, 3000, "b", context.allocator))
	append(&cues_list, test_make_cue(5000, 6000, "c", context.allocator))
	segments_list, serr := subs_segments(cues_list[:], max(u64), context.allocator)
	testing.expect(t, serr == nil, "segments failed")
	if serr != nil {
		return
	}
	defer free_subs_segments(&segments_list, context.allocator)
	expected := [4]Subs_Segment{{start = 0, end = 1000}, {start = 1000, end = 2000}, {start = 2000, end = 3000}, {start = 5000, end = 6000}}
	expected_texts := [4]string{"a", "a\nb", "b", "c"}
	testing.expect_value(t, len(segments_list), 4)
	for i in 0 ..< min(4, len(segments_list)) {
		testing.expect_value(t, segments_list[i].start, expected[i].start)
		testing.expect_value(t, segments_list[i].end, expected[i].end)
		testing.expect_value(t, segments_list[i].text, expected_texts[i])
	}
}

@(test)
test_the_limit_cuts_the_end :: proc(t: ^testing.T) {
	cues_list, _ := make([dynamic]Subs_Cue, 0, 2, context.allocator)
	defer subs_free_cues(&cues_list, context.allocator)
	append(&cues_list, test_make_cue(0, 2000, "a", context.allocator))
	append(&cues_list, test_make_cue(3000, 4000, "b", context.allocator))
	segments_list, serr := subs_segments(cues_list[:], 1500, context.allocator)
	testing.expect(t, serr == nil, "segments failed")
	if serr != nil {
		return
	}
	defer free_subs_segments(&segments_list, context.allocator)
	testing.expect_value(t, len(segments_list), 1)
	if len(segments_list) == 1 {
		testing.expect_value(t, segments_list[0].start, u64(0))
		testing.expect_value(t, segments_list[0].end, u64(1500))
		testing.expect_value(t, segments_list[0].text, "a")
	}
}

@(test)
test_shifting_drops_what_ends_before_zero :: proc(t: ^testing.T) {
	subtitle_value: Subs_Subtitle
	subtitle_value.cues, _ = make([dynamic]Subs_Cue, 0, 2, context.allocator)
	append(&subtitle_value.cues, test_make_cue(0, 1000, "a", context.allocator))
	append(&subtitle_value.cues, test_make_cue(1500, 3000, "b", context.allocator))
	shifted := subs_shifted(subtitle_value, -2000, context.allocator)
	defer subs_free_subtitle(&shifted, context.allocator)
	testing.expect_value(t, len(shifted.cues), 1)
	if len(shifted.cues) == 1 {
		test_expect_cue(t, shifted.cues[0], 0, 1000, "b")
	}
}

@(test)
test_times :: proc(t: ^testing.T) {
	value1, ok1 := subs_time("01:02:03.004")
	testing.expect(t, ok1 && value1 == 3_723_004, "hh:mm:ss.ttt mismatch")
	value2, ok2 := subs_time("02:03.004")
	testing.expect(t, ok2 && value2 == 123_004, "mm:ss.ttt mismatch")
	value3, ok3 := subs_time("00:00:01,500")
	testing.expect(t, ok3 && value3 == 1500, "comma millis mismatch")
	_, ok4 := subs_time("00:61:00.000")
	testing.expect(t, !ok4, "minutes 61 accepted")
	_, ok5 := subs_time("1.5")
	testing.expect(t, !ok5, "short time accepted")
}
@(test)
test_cues_ids_settings_and_blocks :: proc(t: ^testing.T) {
	vtt_text := "\ufeffWEBVTT - title\nX-TIMESTAMP-MAP=MPEGTS:900000,LOCAL:00:00:00.000\n\nNOTE a comment\nspanning lines\n\nSTYLE\n::cue { color: red }\n\n1\n00:00:01.000 --> 00:00:02.500 line:90%\n<v Ann>Hello</v>\nthere\n\n00:03.000 --> 00:04.000\n&lt;3\n"
	subtitle_value, perr := subs_parse_vtt(vtt_text, context.allocator)
	testing.expect(t, perr == nil, "vtt parse failed")
	if perr != nil {
		return
	}
	defer subs_free_subtitle(&subtitle_value, context.allocator)
	testing.expect(t, subtitle_value.timestamp_map != nil, "timestamp map missing")
	if subtitle_value.timestamp_map != nil {
		map_value := subtitle_value.timestamp_map.(Subs_Timestamp_Map)
		testing.expect_value(t, map_value.local, u64(0))
		testing.expect_value(t, map_value.mpegts, u64(900_000))
		testing.expect_value(t, subs_timestamp_offset(&map_value), i64(10_000))
	}
	testing.expect_value(t, len(subtitle_value.cues), 2)
	if len(subtitle_value.cues) >= 1 {
		test_expect_cue(t, subtitle_value.cues[0], 1000, 2500, "Hello\nthere")
	}
	if len(subtitle_value.cues) >= 2 {
		test_expect_cue(t, subtitle_value.cues[1], 3000, 4000, "<3")
	}
}

@(test)
test_youtube_rolling_captions_lose_their_repeats :: proc(t: ^testing.T) {
	vtt_text := "WEBVTT\nKind: captions\nLanguage: en\n\n00:00:00.000 --> 00:00:02.869 align:start position:0%\n \nhello<00:00:00.539><c> world</c>\n\n00:00:02.869 --> 00:00:02.879 align:start position:0%\nhello world\n \n\n00:00:02.879 --> 00:00:05.000 align:start position:0%\nhello world\nnext<00:00:03.100><c> line</c>\n"
	subtitle_value, perr := subs_parse_vtt(vtt_text, context.allocator)
	testing.expect(t, perr == nil, "rolling vtt parse failed")
	if perr != nil {
		return
	}
	defer subs_free_subtitle(&subtitle_value, context.allocator)
	testing.expect_value(t, len(subtitle_value.cues), 2)
	if len(subtitle_value.cues) >= 1 {
		test_expect_cue(t, subtitle_value.cues[0], 0, 2869, "hello world")
	}
	if len(subtitle_value.cues) >= 2 {
		test_expect_cue(t, subtitle_value.cues[1], 2879, 5000, "next line")
	}
}

@(test)
test_crlf_and_not_vtt :: proc(t: ^testing.T) {
	subtitle_value, perr := subs_parse_vtt("WEBVTT\r\n\r\n00:00.000 --> 00:01.000\r\nx\r\n", context.allocator)
	testing.expect(t, perr == nil, "crlf vtt failed")
	if perr == nil {
		defer subs_free_subtitle(&subtitle_value, context.allocator)
		testing.expect_value(t, len(subtitle_value.cues), 1)
	}
	_, bad_err := subs_parse_vtt("1\n00:00:01,000 --> 00:00:02,000\nx", context.allocator)
	testing.expect(t, bad_err != nil, "non-vtt accepted")
}

@(test)
test_huge_hours_are_not_a_time :: proc(t: ^testing.T) {
	_, ok1 := subs_time("99999999999999999:00:00.000")
	testing.expect(t, !ok1, "huge hours accepted as time")
	_, _, ok2 := subs_timing("18446744073709551:00:00.000 --> 00:01.000")
	testing.expect(t, !ok2, "huge hours accepted as timing")
}

@(test)
test_reads_and_writes :: proc(t: ^testing.T) {
	srt_text := "1\r\n00:00:01,000 --> 00:00:02,000\r\n<i>Hi</i>\r\nyou\r\n\r\n2\r\n00:00:03,500 --> 00:00:04,000\r\nBye\r\n"
	subtitle_value, perr := subs_parse_srt(srt_text, context.allocator)
	testing.expect(t, perr == nil, "srt parse failed")
	if perr != nil {
		return
	}
	defer subs_free_subtitle(&subtitle_value, context.allocator)
	testing.expect_value(t, len(subtitle_value.cues), 2)
	if len(subtitle_value.cues) >= 1 {
		test_expect_cue(t, subtitle_value.cues[0], 1000, 2000, "Hi\nyou")
	}
	if len(subtitle_value.cues) >= 2 {
		test_expect_cue(t, subtitle_value.cues[1], 3500, 4000, "Bye")
	}
	written, werr := subs_to_srt(subtitle_value.cues[:], context.allocator)
	testing.expect(t, werr == nil, "to_srt failed")
	if werr == nil {
		defer delete(written, context.allocator)
		testing.expect_value(t, written, "1\r\n00:00:01,000 --> 00:00:02,000\r\nHi\r\nyou\r\n\r\n2\r\n00:00:03,500 --> 00:00:04,000\r\nBye\r\n\r\n")
	}
}

@(test)
test_lenient_input :: proc(t: ^testing.T) {
	srt_text := "00:00:01.000 --> 00:00:02.000\nno number\n2\n00:00:03,000 --> 00:00:04,000\nnext\n"
	subtitle_value, perr := subs_parse_srt(srt_text, context.allocator)
	testing.expect(t, perr == nil, "lenient srt failed")
	if perr == nil {
		defer subs_free_subtitle(&subtitle_value, context.allocator)
		testing.expect_value(t, len(subtitle_value.cues), 2)
		if len(subtitle_value.cues) >= 1 {
			testing.expect_value(t, subtitle_value.cues[0].text, "no number")
		}
	}
	_, bad_err := subs_parse_srt("hello", context.allocator)
	testing.expect(t, bad_err != nil, "hello accepted as srt")
}

@(test)
test_long_times :: proc(t: ^testing.T) {
	out_values, aerr := make([dynamic]byte, 0, 16, context.allocator)
	testing.expect(t, aerr == nil, "alloc failed")
	if aerr != nil {
		return
	}
	defer delete(out_values)
	testing.expect(t, subs_stamp(&out_values, 3_723_004) == nil, "stamp failed")
	testing.expect_value(t, string(out_values[:]), "01:02:03,004")
}

@(test)
test_tags_and_entities :: proc(t: ^testing.T) {
	cases := [6]struct {
		raw:  string,
		want: string,
	}{
		{raw = "<v Roger><b>Hi</b> &amp; bye</v>", want = "Hi & bye"},
		{raw = "<c.yellow>one</c><00:00:01.200><c> two</c>", want = "one two"},
		{raw = "{\\an8}<i>top</i>", want = "top"},
		{raw = "a < b {not a tag}", want = "a < b {not a tag}"},
		{raw = "x &lt;3 &#233; &#x263A; &lrm;y &unknown; z", want = "x <3 é ☺ y &unknown; z"},
		{raw = "  line one \n\n  line two  ", want = "line one\nline two"},
	}
	for entry in cases {
		got, gerr := subs_plain(entry.raw, context.allocator)
		testing.expect(t, gerr == nil, "plain failed")
		if gerr == nil {
			testing.expect_value(t, got, entry.want)
			if len(got) > 0 {
				delete(got, context.allocator)
			}
		}
	}
}

@(test)
test_table_is_sorted :: proc(t: ^testing.T) {
	table := subs_lang_t_table()
	for i in 1 ..< len(table) {
		testing.expect(t, table[i - 1][0] < table[i][0], "lang table not sorted")
	}
}

test_expect_lang_code :: proc(t: ^testing.T, got: string, got_err: Error, want: string) {
	testing.expect(t, got_err == nil, "lang code failed")
	if got_err == nil {
		testing.expect_value(t, got, want)
		if len(got) > 0 {
			delete(got, context.allocator)
		}
	}
}

@(test)
test_codes :: proc(t: ^testing.T) {
	code1, e1 := subs_iso639_2t("en", context.allocator)
	test_expect_lang_code(t, code1, e1, "eng")
	code2, e2 := subs_iso639_2t("en-US", context.allocator)
	test_expect_lang_code(t, code2, e2, "eng")
	code3, e3 := subs_iso639_2t("pt_BR", context.allocator)
	test_expect_lang_code(t, code3, e3, "por")
	code4, e4 := subs_iso639_2t("zh-Hans", context.allocator)
	test_expect_lang_code(t, code4, e4, "zho")
	code5, e5 := subs_iso639_2t("iw", context.allocator)
	test_expect_lang_code(t, code5, e5, "heb")
	code6, e6 := subs_iso639_2t("fil", context.allocator)
	test_expect_lang_code(t, code6, e6, "fil")
	code7, e7 := subs_iso639_2t("ger", context.allocator)
	test_expect_lang_code(t, code7, e7, "deu")
	code8, e8 := subs_iso639_2t("", context.allocator)
	test_expect_lang_code(t, code8, e8, "und")
	code9, e9 := subs_iso639_2t("x-unknown", context.allocator)
	test_expect_lang_code(t, code9, e9, "und")
	code10, e10 := subs_iso639_2b("de", context.allocator)
	test_expect_lang_code(t, code10, e10, "ger")
	code11, e11 := subs_iso639_2b("zh-TW", context.allocator)
	test_expect_lang_code(t, code11, e11, "chi")
	code12, e12 := subs_iso639_2b("bn", context.allocator)
	test_expect_lang_code(t, code12, e12, "ben")
}