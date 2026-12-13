package detect

import "core:strings"
import "core:testing"

make_panel_config :: proc() -> Panel_Config {
	c: Panel_Config
	append(&c.types, clone_string("MP4"), clone_string("MP3"), clone_string("TS"), clone_string("M4A"))
	append(&c.min_sizes, Min_Size{ext = clone_string("MP3"), size = 51200})
	append(&c.exceptions, clone_string("*.gstatic.com"))
	return c
}

@(test)
test_detect_panel_exception_patterns :: proc(t: ^testing.T) {
	testing.expect(t, host_matches("*.gstatic.com", "www.gstatic.com"))
	testing.expect(t, host_matches("media*.giphy.com", "media2.giphy.com"))
	testing.expect(t, !host_matches("media*.giphy.com", "giphy.com"))
	testing.expect(t, host_matches("~youtube.com", "youtube.com"))
	testing.expect(t, host_matches("~youtube.com", "m.youtube.com"))
	testing.expect(t, !host_matches("~youtube.com", "notyoutube.com"))
}

@(test)
test_detect_min_size_rules :: proc(t: ^testing.T) {
	config := make_panel_config()
	defer panel_config_destroy(config)
	testing.expect(t, panel_big_enough(&config, "MP3", nil))
	testing.expect(t, !panel_big_enough(&config, "mp3", 1000))
	testing.expect(t, panel_big_enough(&config, "MP4", 10))
	testing.expect(t, panel_shows(&config, "mp4"))
	testing.expect(t, !panel_shows(&config, "JS"))
	testing.expect(t, panel_excluded(&config, "x.gstatic.com"))
	testing.expect(t, !panel_excluded(&config, "cdn.example"))
}

@(test)
test_detect_segment_patterns_collapse_runs :: proc(t: ^testing.T) {
	urls := make([dynamic]string, context.temp_allocator)
	for n in 1 ..< 50 {
		append(&urls, make_seg_url(n))
	}
	patterns := segment_patterns(urls[:])
	defer patterns_destroy(patterns)
	testing.expect_value(t, len(patterns), 1)
	testing.expect(t, patterns[0].kind == .Prefix && patterns[0].value == "https://h/v/seg_")
	testing.expect(t, pattern_matches(patterns[0], "https://h/v/seg_77.ts?tok=2"))
	testing.expect(t, !pattern_matches(patterns[0], "https://h/v/other.mp4"))
	single := []string{"https://h/a.mp4", "https://h/a.mp4", "https://h/a.mp4"}
	pats2 := segment_patterns(single)
	defer patterns_destroy(pats2)
	testing.expect(t, pats2[0].kind == .Exact)
	exact := Pattern{kind = .Exact, value = clone_string("https://h/a.ts?Policy=x&id=1")}
	defer pattern_destroy(exact)
	testing.expect(t, pattern_matches(exact, "https://h/a.ts?id=1&Signature=y"))
}

make_seg_url :: proc(n: int) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "https://h/v/seg_")
	write_u64_to_builder(&b, u64(n))
	strings.write_string(&b, ".ts?tok=1")
	return strings.to_string(b)
}

@(test)
test_detect_labels_and_keys :: proc(t: ^testing.T) {
	l1 := duration_label(80.0)
	defer free_string(l1)
	testing.expect_value(t, l1, "1 min 20 sec")
	l2 := duration_label(7.0)
	defer free_string(l2)
	testing.expect_value(t, l2, "7 sec")
	l3 := duration_label(3725.0)
	defer free_string(l3)
	testing.expect_value(t, l3, "1 hours 2 min")
	testing.expect_value(t, dedup_key("https://a/v.mp4#t=10"), "https://a/v.mp4")
	testing.expect_value(t, dedup_key("https://a/v.mp4#!frag"), "https://a/v.mp4#!frag")
	ext, ok := url_ext_upper("https://a/b/v.MP4?x=1")
	testing.expect(t, ok && ext == "MP4")
	free_string(ext)
	testing.expect(t, ext_for_mime("application/vnd.apple.mpegurl") == "M3U8")
	testing.expect(t, ext_for_mime("video/mp4") == "MP4")
	testing.expect(t, estimate_size(1000, 8.0) == 1000)
	testing.expect(t, estimate_size(nil, 8.0) == nil)
	testing.expect(t, estimate_size(1000, nil) == nil)
}

@(test)
test_detect_drive_playback_urls :: proc(t: ^testing.T) {
	testing.expect(t, is_drive_playback_url("https://content-workspacevideo-pa.googleapis.com/v1/drive/media/1D8U/playback?key=k&%24unique=gc999"))
	testing.expect(t, is_drive_playback_url("https://workspacevideo-pa.clients6.google.com/v1/drive/media/1D8U/playback"))
	testing.expect(t, !is_drive_playback_url("https://content-workspacevideo-pa.googleapis.com/v1/drive/media/1D8U/playback/more"))
	testing.expect(t, !is_drive_playback_url("https://content-workspacevideo-pa.googleapis.com/v1/drive/media//playback"))
	testing.expect(t, !is_drive_playback_url("https://evil.example/v1/drive/media/1D8U/playback"))
}

@(test)
test_detect_sniffing :: proc(t: ^testing.T) {
	testing.expect(t, is_media_url("https://a/v.mp4?x=1"))
	testing.expect(t, is_media_url("https://a/a.mp3"))
	testing.expect(t, !is_media_url("https://a/page.html"))
	testing.expect(t, is_hls_url("https://a/m.m3u8"))
	testing.expect(t, is_dash_url("https://a/m.mpd"))
	testing.expect(t, is_subtitle_url("https://a/s.vtt"))
	testing.expect(t, is_manifest_url("https://a/m.mpd"))
	testing.expect(t, media_kind_of_url("https://a/s.srt") == Media_Kind.Subtitles)
	testing.expect(t, media_kind_of_url("https://a/a.aac") == Media_Kind.Audio)
	testing.expect(t, media_kind_of_url("https://a/v.webm") == Media_Kind.Video)
	testing.expect(t, is_chunk_url("https://a/seg1.ts"))
}

@(test)
test_detect_candidate_gates :: proc(t: ^testing.T) {
	config := make_panel_config()
	defer panel_config_destroy(config)
	good := Candidate{url = "https://cdn/v.mp4", page_url = "https://site/"}
	testing.expect(t, candidate_offerable(good, &config))
	opt, ok := make_direct_option(good, &config)
	testing.expect(t, ok)
	video_option_destroy(opt)
	flv := Candidate{url = "https://cdn/x.flv"}
	testing.expect(t, !candidate_offerable(flv, &config))
	small := Candidate{url = "https://cdn/a.mp3", size = 1000}
	testing.expect(t, !candidate_offerable(small, &config))
	excluded := Candidate{url = "https://x.gstatic.com/v.mp4"}
	testing.expect(t, !candidate_offerable(excluded, &config))
	manifest := Candidate{url = "https://cdn/m.m3u8"}
	testing.expect(t, !candidate_offerable(manifest, &config))
}

@(test)
test_detect_hls_menu_sorted_with_subtitles :: proc(t: ^testing.T) {
	playlist, err := parse_hls_playlist(HLS_BASE, HLS_MASTER)
	testing.expect(t, err == nil)
	defer playlist_destroy(playlist)
	master := playlist.(Master_Playlist)
	menu := build_hls_menu(master, nil)
	defer video_menu_destroy(menu)
	testing.expect_value(t, len(menu.items), 4)
	// Sorted largest WxH first; audio-only rows (no frame) last in stable order.
	testing.expect(t, menu.items[0].info.height == 1080)
	testing.expect(t, menu.items[1].info.height == 720)
	testing.expect_value(t, menu.items[0].label, "quality 1080p")
	testing.expect_value(t, len(menu.subtitles), 1)
	testing.expect_value(t, menu.subtitles[0].language, "und")
	testing.expect_value(t, menu.subtitles[0].url, "https://cdn.example/path/subs/en.m3u8")
	testing.expect(t, menu.subtitles[0].format == .Hls_Vtt)
}

@(test)
test_detect_hls_menu_estimate :: proc(t: ^testing.T) {
	playlist, err := parse_hls_playlist(HLS_BASE, HLS_MASTER)
	testing.expect(t, err == nil)
	defer playlist_destroy(playlist)
	master := playlist.(Master_Playlist)
	menu := build_hls_menu(master, 100.0)
	defer video_menu_destroy(menu)
	testing.expect(t, menu.items[0].size != nil && menu.items[0].size.? == 4000000 * 100 / 8)
	testing.expect(t, menu.items[0].info.estimated)
}

@(test)
test_detect_dash_menu_labels_and_filter :: proc(t: ^testing.T) {
	text := `<MPD type="static" mediaPresentationDuration="PT80S"><Period>
<AdaptationSet mimeType="video/mp4"><Representation id="720" bandwidth="2500000" height="720"><BaseURL>DASH_720.mp4</BaseURL><SegmentBase indexRange="800-1000"><Initialization range="0-799"/></SegmentBase></Representation>
<Representation id="480" bandwidth="1200000" height="480"><BaseURL>DASH_480.mp4</BaseURL></Representation></AdaptationSet>
<AdaptationSet mimeType="audio/mp4"><Representation id="a" bandwidth="128000"><BaseURL>DASH_AUDIO_128.mp4</BaseURL></Representation></AdaptationSet>
<AdaptationSet mimeType="video/mp4"><ContentProtection schemeIdUri="urn:x"/><Representation id="drm" bandwidth="9000000" height="1080"><BaseURL>drm.mp4</BaseURL></Representation></AdaptationSet>
</Period></MPD>`
	mpd, err := parse_mpd("https://v.example/abc/DASHPlaylist.mpd?a=1", text)
	testing.expect(t, err == nil)
	defer mpd_destroy(mpd)
	config := make_panel_config()
	defer panel_config_destroy(config)
	menu := build_dash_menu(mpd, "https://v.example/abc/DASHPlaylist.mpd?a=1", &config)
	defer video_menu_destroy(menu)
	testing.expect_value(t, len(menu.items), 2)
	testing.expect_value(t, menu.items[0].label, "1 min 20 sec, quality 720p, 2500 kbps")
	testing.expect_value(t, menu.items[1].label, "1 min 20 sec, quality 480p, 1200 kbps")
	src, is_hls := menu.items[0].source.(Hls_Source)
	testing.expect(t, is_hls)
	testing.expect_value(t, src.playlist, "https://v.example/abc/DASHPlaylist.mpd?a=1#selected_id=720")
	testing.expect_value(t, src.audio, "https://v.example/abc/DASHPlaylist.mpd?a=1#selected_id=a")
	patterns := dash_segment_patterns(mpd)
	defer patterns_destroy(patterns)
	testing.expect(t, is_segment_url("https://v.example/abc/DASH_AUDIO_128.mp4?x=2", patterns[:]))
	testing.expect(t, is_segment_url("https://v.example/abc/DASH_720.mp4?range=0-10", patterns[:]))
}

@(test)
test_detect_dash_stream_title :: proc(t: ^testing.T) {
	mpd_for :: proc(title: string, allocator := context.allocator) -> (Mpd, Error) {
		text := strings.concatenate([]string{`<MPD type="static" mediaPresentationDuration="PT10S"><ProgramInformation><Title>`, title, `</Title></ProgramInformation><Period><AdaptationSet mimeType="video/mp4"><Representation id="v" bandwidth="1000" height="720"><BaseURL>v.mp4</BaseURL></Representation></AdaptationSet></Period></MPD>`}, allocator)
		defer free_string(text, allocator)
		return parse_mpd("https://h/m.mpd", text, allocator)
	}
	m1, e1 := mpd_for(" My film ")
	testing.expect(t, e1 == nil)
	defer mpd_destroy(m1)
	testing.expect(t, dash_stream_title(m1) == "My film")
	m2, e2 := mpd_for("dash.mpd generated by GPAC")
	testing.expect(t, e2 == nil)
	defer mpd_destroy(m2)
	testing.expect(t, dash_stream_title(m2) == nil)
	m3, e3 := mpd_for("/srv/media/out.mpd")
	testing.expect(t, e3 == nil)
	defer mpd_destroy(m3)
	testing.expect(t, dash_stream_title(m3) == nil)
}
