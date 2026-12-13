package youtube

import "core:strings"
import "core:testing"

test_stream :: proc(itag: u32, size: u64, fps: u32) -> Yt_Stream {
	return Yt_Stream{
		itag = itag,
		url = stream_test_url(itag),
		size = size,
		fps = fps,
		user_agent = "UA",
		client = "test",
	}
}

stream_test_url :: proc(itag: u32) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "https://h/videoplayback?itag=")
	write_u64_builder(&b, u64(itag))
	return strings.to_string(b)
}

choice_line_count :: proc(choices: []Yt_Choice) -> int {
	return len(choices)
}

expect_choice_labels :: proc(t: ^testing.T, choices: []Yt_Choice, want: []string) {
	testing.expect_value(t, len(choices), len(want))
	for choice, i in choices {
		if i >= len(want) {
			break
		}
		line_b := strings.builder_make(context.temp_allocator)
		strings.write_string(&line_b, choice.label)
		strings.write_byte(&line_b, ' ')
		strings.write_string(&line_b, choice.menu_ext)
		strings.write_byte(&line_b, ' ')
		write_u64_builder(&line_b, u64(choice.video.itag))
		strings.write_byte(&line_b, '+')
		audio_itag: u64 = 0
		if audio, has_audio := choice.audio.(Yt_Stream); has_audio {
			audio_itag = u64(audio.itag)
		}
		write_u64_builder(&line_b, audio_itag)
		line := strings.to_string(line_b)
		testing.expect_value(t, line, want[i])
	}
}

menu_test_label :: proc(itag: u32, fps: u32) -> string {
	row, _ := itag_lookup(itag)
	return menu_label(row, fps, context.temp_allocator)
}

@(test)
test_menu_labels :: proc(t: ^testing.T) {
	label_of := menu_test_label
	testing.expect_value(t, label_of(137, 30), "quality 1080p HD")
	testing.expect_value(t, label_of(137, 0), "quality 1080p HD")
	testing.expect_value(t, label_of(299, 0), "quality 1080p HD 60 fps")
	testing.expect_value(t, label_of(299, 50), "quality 1080p HD 50 fps")
	testing.expect_value(t, label_of(133, 15), "quality 240p 15 fps")
	testing.expect_value(t, label_of(140, 0), "quality medium (audio only)")
	testing.expect_value(t, label_of(161, 30), "quality 144p, protected content")
	testing.expect_value(t, label_of(150, 0), "quality high (audio only), protected content")
	testing.expect_value(t, label_of(18, 25), "quality 360p")
	testing.expect_value(t, label_of(401, 24), "quality 2160p 4K AV1")
}

@(test)
test_menu_compact_build :: proc(t: ^testing.T) {
	streams := []Yt_Stream{
		test_stream(18, 5000, 30),
		test_stream(137, 100, 30),
		test_stream(248, 90, 30),
		test_stream(399, 80, 30),
		test_stream(136, 60, 30),
		test_stream(247, 50, 30),
		test_stream(302, 70, 60),
		test_stream(160, 5, 30),
		test_stream(134, 20, 30),
		test_stream(140, 10, 0),
		test_stream(251, 9, 0),
		test_stream(249, 4, 0),
	}
	choices := build_menu(streams, Menu_Options{}, context.temp_allocator)
	expect_choice_labels(t, choices, []string{
		"quality 1080p HD MP4 137+140",
		"quality 720p HD MP4 136+140",
		"quality 720p HD 60 fps MKV 302+251",
		"quality 144p MP4 160+140",
		"quality 360p MP4 134+140",
	})
	testing.expect_value(t, choice_line_count(choices), 5)
	size0, _ := choices[0].size.(u64)
	testing.expect_value(t, size0, u64(110))
	container0, _ := choices[0].container.(Container)
	testing.expect_value(t, container0, Container.Mp4)
	testing.expect_value(t, choices[0].scheme, "ytatoidm")
	container2, _ := choices[2].container.(Container)
	testing.expect_value(t, container2, Container.Mkv)
	testing.expect_value(t, choices[2].scheme, "yta3toidm")
}

@(test)
test_menu_pairing_rules :: proc(t: ^testing.T) {
	choices := build_menu([]Yt_Stream{test_stream(18, 1, 30), test_stream(140, 1, 0)}, Menu_Options{}, context.temp_allocator)
	expect_choice_labels(t, choices, []string{"quality 360p MP4 18+0"})

	choices2 := build_menu([]Yt_Stream{test_stream(248, 1, 30), test_stream(140, 1, 0)}, Menu_Options{}, context.temp_allocator)
	expect_choice_labels(t, choices2, []string{"quality 1080p HD MKV 248+140"})
	testing.expect_value(t, choices2[0].scheme, "yta2toidm")

	choices3 := build_menu([]Yt_Stream{test_stream(137, 1, 30)}, Menu_Options{}, context.temp_allocator)
	testing.expect_value(t, len(choices3), 0)

	choices4 := build_menu([]Yt_Stream{test_stream(137, 1, 30), test_stream(140, 1, 0), test_stream(182, 1, 0)}, Menu_Options{}, context.temp_allocator)
	expect_choice_labels(t, choices4, []string{"quality 1080p HD MP4 137+182"})
}

@(test)
test_menu_drm_enabled_and_full :: proc(t: ^testing.T) {
	streams := []Yt_Stream{
		test_stream(142, 1, 30),
		test_stream(352, 1, 0),
		test_stream(248, 2, 30),
		test_stream(251, 1, 0),
		test_stream(137, 3, 30),
		test_stream(140, 1, 0),
	}
	expect_choice_labels(t, build_menu(streams, Menu_Options{}, context.temp_allocator), []string{"quality 1080p HD MP4 137+140"})
	drm_options := Menu_Options{catch_drm = true}
	expect_choice_labels(t, build_menu(streams, drm_options, context.temp_allocator), []string{
		"quality 240p, protected content MKV 142+352",
		"quality 1080p HD MP4 137+140",
	})
	mkv_options := Menu_Options{has_enabled_types = true, enabled_types = []string{"MKV"}}
	expect_choice_labels(t, build_menu(streams, mkv_options, context.temp_allocator), []string{"quality 1080p HD MKV 248+251"})
	all_options := Menu_Options{show_all = true}
	expect_choice_labels(t, build_menu(streams, all_options, context.temp_allocator), []string{
		"quality 1080p HD MP4 137+140",
		"quality 1080p HD MKV 248+251",
	})
}

@(test)
test_menu_frame_rate_buckets :: proc(t: ^testing.T) {
	streams := []Yt_Stream{test_stream(136, 1, 30), test_stream(298, 1, 60), test_stream(140, 1, 0)}
	expect_choice_labels(t, build_menu(streams, Menu_Options{}, context.temp_allocator), []string{
		"quality 720p HD MP4 136+140",
		"quality 720p HD 60 fps MP4 298+140",
	})
}

@(test)
test_choice_filename_sanitize :: proc(t: ^testing.T) {
	testing.expect_value(t, sanitize_filename("Me at the zoo", context.temp_allocator), "Me at the zoo")
	testing.expect_value(t, sanitize_filename("a/b:c*d?e", context.temp_allocator), "a_b_c_d_e")
	choice := Yt_Choice{menu_ext = "MP4"}
	testing.expect_value(t, choice_filename("My Title.", choice, context.temp_allocator), "My Title.mp4")
}

caption_track :: proc(url: string, lang: string, kind: string) -> Raw_Caption {
	return Raw_Caption{base_url = url, language = lang, kind = kind}
}

@(test)
test_captions_offer :: proc(t: ^testing.T) {
	tracks := []Raw_Caption{
		caption_track("https://www.youtube.com/api/timedtext?v=x&caps=asr,xyz&xorb=2&xobt=3&xovt=3&lang=en&fmt=srv3", "en", ""),
		caption_track("https://www.youtube.com/api/timedtext?v=x&kind=asr&lang=en-GB", "en-GB", "asr"),
		caption_track("https://www.youtube.com/api/timedtext?v=x&lang=de", "de", ""),
	}
	out := offer_captions(tracks, "en-US", true, true, context.temp_allocator)
	testing.expect_value(t, len(out), 2)
	testing.expect_value(t, out[0].label, "EN subtitles")
	testing.expect_value(t, out[0].ext, "VTT")
	testing.expect_value(t, out[0].url, "https://www.youtube.com/api/timedtext?v=x&caps=asr%2Cxyz&lang=en&fmt=vtt")
	testing.expect_value(t, out[1].label, "EN-GB subtitles (ASR)")
	testing.expect(t, out[1].asr, "expected ASR")

	out_ttml := offer_captions(tracks, "", false, true, context.temp_allocator)
	testing.expect_value(t, len(out_ttml), 3)
	for caption in out_ttml {
		testing.expect_value(t, caption.ext, "TTML")
	}
	testing.expect_value(t, out_ttml[2].label, "DE subtitles")

	out_none := offer_captions(tracks, "", false, false, context.temp_allocator)
	testing.expect_value(t, len(out_none), 0)
}