package detect

import "core:testing"

@(test)
test_x_host_and_cdn_checks :: proc(t: ^testing.T) {
	testing.expect(t, is_x_host("x.com"))
	testing.expect(t, is_x_host("mobile.x.com"))
	testing.expect(t, is_x_host("twitter.com"))
	testing.expect(t, is_x_host("www.twitter.com"))
	testing.expect(t, !is_x_host("video.twimg.com"))
	testing.expect(t, !is_x_host("notx.com"))
	testing.expect(t, is_x_url("https://x.com/SpaceX/status/123"))
	testing.expect(t, !is_x_url("https://video.twimg.com/foo.mp4"))
	testing.expect(t, is_x_cdn_host("video.twimg.com"))
	testing.expect(t, is_x_cdn_host("prod-fastly-a.video.pscp.tv"))
	testing.expect(t, !is_x_cdn_host("x.com"))
}

@(test)
test_x_parse_size_from_url :: proc(t: ^testing.T) {
	s1 := parse_x_size_from_url("https://video.twimg.com/amplify_video/2124481794925793280/vid/avc1/3840x2160/kETZWRVVZt5rI3P2.mp4?tag=29")
	testing.expect(t, s1 != nil && s1.?[0] == 3840 && s1.?[1] == 2160)
	s2 := parse_x_size_from_url("https://video.twimg.com/amplify_video/1963997501775634432/vid/avc1/2160x2700/ydW4Wru5nsSFDoxf.mp4?tag=21")
	testing.expect(t, s2 != nil && s2.?[0] == 2160 && s2.?[1] == 2700)
	s3 := parse_x_size_from_url("https://video.twimg.com/ext_tw_video/123/pu/vid/1280x720/clip.mp4?tag=12")
	testing.expect(t, s3 != nil && s3.?[0] == 1280 && s3.?[1] == 720)
	testing.expect(t, parse_x_size_from_url("https://video.twimg.com/nope.mp4") == nil)
}

@(test)
test_x_format_title :: proc(t: ^testing.T) {
	raw := "We're on our way to explore Europa.\n\nWatch on NASA+: https://t.co/QjE5q4i2Vv #NASA #Space"
	out := format_x_title(raw, "NASA", "2124902931874889728")
	defer free_string(out)
	testing.expect_value(t, out, "We're on our way to explore Europa. Watch on NASA+ (NASA)")
	out2 := format_x_title("https://t.co/onlylink #SpaceX", "SpaceX", "999")
	defer free_string(out2)
	testing.expect_value(t, out2, "SpaceX 999")
	out3 := format_x_title("", "", "999")
	defer free_string(out3)
	testing.expect_value(t, out3, "x_999")
}

X_PAYLOAD_SUBS :: `{"id":"111","title":"Happy Thanksgiving from the @Space_Station!","author":"NASA","durationMs":87402,"manifestUrl":"https://video.twimg.com/amplify_video/111/pl/master.m3u8","m3u8Text":"#EXTM3U\n#EXT-X-VERSION:6\n#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=\"subs\",NAME=\"English\",DEFAULT=YES,LANGUAGE=\"EN\",URI=\"/amplify_video/111/pl/s0/sub.m3u8\"\n#EXT-X-MEDIA:NAME=\"Audio\",TYPE=AUDIO,GROUP-ID=\"audio-128000\",AUTOSELECT=YES,URI=\"/amplify_video/111/pl/mp4a/128000/a.m3u8\"\n#EXT-X-STREAM-INF:AVERAGE-BANDWIDTH=2200338,BANDWIDTH=4334044,RESOLUTION=1920x1080,CODECS=\"mp4a.40.2,avc1.640032\",SUBTITLES=\"subs\",AUDIO=\"audio-128000\"\n/amplify_video/111/pl/avc1/1920x1080/v1080.m3u8\n","variants":[{"url":"https://video.twimg.com/amplify_video/111/vid/avc1/1920x1080/hd.mp4","contentType":"video/mp4","bitrate":10368000}]}`

@(test)
test_x_extracts_subtitles_and_variants :: proc(t: ^testing.T) {
	scripts := []string{X_PAYLOAD_SUBS}
	videos := x_videos(scripts)
	defer x_videos_destroy(videos)
	testing.expect_value(t, len(videos), 1)
	video := videos[0]
	testing.expect_value(t, video.id, "111")
	testing.expect_value(t, video.title, "Happy Thanksgiving from the @Space_Station! (NASA)")
	testing.expect_value(t, len(video.subtitles), 1)
	testing.expect_value(t, video.subtitles[0].language, "EN")
	has_direct := false
	has_hls_audio := false
	for v in video.variants {
		if !v.is_hls && v.width == 1920 {
			has_direct = true
		}
		if v.is_hls && v.has_audio {
			has_hls_audio = true
		}
	}
	testing.expect(t, has_direct && has_hls_audio)
}

X_PAYLOAD_4K :: `{"id":"2124481794925793280","title":"Falcon 9 lands on LZ-4","author":"SpaceX","durationMs":24509,"manifestUrl":"https://video.twimg.com/amplify_video/2124481794925793280/pl/master.m3u8?tag=29","m3u8Text":"#EXTM3U\n#EXT-X-VERSION:6\n#EXT-X-MEDIA:NAME=\"Audio\",TYPE=AUDIO,GROUP-ID=\"audio-128000\",AUTOSELECT=YES,URI=\"/amplify_video/2124481794925793280/pl/mp4a/128000/a.m3u8\"\n#EXT-X-STREAM-INF:AVERAGE-BANDWIDTH=12809792,BANDWIDTH=16717053,RESOLUTION=3840x2160,CODECS=\"mp4a.40.2,avc1.640033\",AUDIO=\"audio-128000\"\n/amplify_video/2124481794925793280/pl/avc1/3840x2160/u.m3u8\n#EXT-X-STREAM-INF:AVERAGE-BANDWIDTH=3713421,BANDWIDTH=4959169,RESOLUTION=1920x1080,CODECS=\"mp4a.40.2,avc1.640032\",AUDIO=\"audio-128000\"\n/amplify_video/2124481794925793280/pl/avc1/1920x1080/x.m3u8\n","variants":[{"url":"https://video.twimg.com/amplify_video/2124481794925793280/vid/avc1/480x270/a.mp4?tag=29","contentType":"video/mp4","bitrate":256000},{"url":"https://video.twimg.com/amplify_video/2124481794925793280/vid/avc1/640x360/b.mp4?tag=29","contentType":"video/mp4","bitrate":832000},{"url":"https://video.twimg.com/amplify_video/2124481794925793280/vid/avc1/1280x720/c.mp4?tag=29","contentType":"video/mp4","bitrate":2176000},{"url":"https://video.twimg.com/amplify_video/2124481794925793280/vid/avc1/1920x1080/d.mp4?tag=29","contentType":"video/mp4","bitrate":10368000},{"url":"https://video.twimg.com/amplify_video/2124481794925793280/vid/avc1/3840x2160/e.mp4?tag=29","contentType":"video/mp4","bitrate":25128000}]}`

@(test)
test_x_menu_direct_mp4_rows_with_hls_estimates :: proc(t: ^testing.T) {
	scripts := []string{X_PAYLOAD_4K}
	menus := x_build_menus(scripts, "2124481794925793280", 1, 0, "https://x.com/SpaceX", "", "Mozilla/5.0")
	defer x_menus_destroy(menus)
	testing.expect_value(t, len(menus), 1)
	menu := menus[0]
	testing.expect_value(t, menu.video_id, "2124481794925793280")
	testing.expect_value(t, len(menu.items), 5)
	testing.expect_value(t, menu.items[0].label, "3840x2160")
	testing.expect(t, menu.items[0].info.width == 3840 && menu.items[0].info.height == 2160)
	_, is_direct := menu.items[0].source.(Direct_Source)
	testing.expect(t, is_direct)
	testing.expect_value(t, menu.items[0].title, "Falcon 9 lands on LZ-4 (SpaceX)")
	testing.expect_value(t, menu.referrer, "https://x.com/")
	top_size := u64(0)
	if menu.items[0].size != nil {
		top_size = menu.items[0].size.?
	}
	testing.expect(t, top_size > 38000000 && top_size < 41000000)
	labels := []string{"3840x2160", "1920x1080", "1280x720", "640x360", "480x270"}
	for i in 0 ..< len(labels) {
		testing.expect_value(t, menu.items[i].label, labels[i])
	}
}

@(test)
test_x_menu_promotes_higher_hls :: proc(t: ^testing.T) {
	script := `{"id":"222","title":"Portrait or capped progressive","author":"Creator","durationMs":10000,"manifestUrl":"https://video.twimg.com/amplify_video/222/pl/master.m3u8","m3u8Text":"#EXTM3U\n#EXT-X-STREAM-INF:AVERAGE-BANDWIDTH=12000000,BANDWIDTH=15000000,RESOLUTION=3840x2160\n/amplify_video/222/pl/avc1/3840x2160/4k.m3u8\n#EXT-X-STREAM-INF:AVERAGE-BANDWIDTH=2000000,BANDWIDTH=3000000,RESOLUTION=1280x720\n/amplify_video/222/pl/avc1/1280x720/hd.m3u8\n","variants":[{"url":"https://video.twimg.com/amplify_video/222/vid/avc1/1280x720/hd.mp4","contentType":"video/mp4","bitrate":2176000}]}`
	scripts := []string{script}
	menus := x_build_menus(scripts, "222", 1, 0, "https://x.com/Creator", "", "Mozilla/5.0")
	defer x_menus_destroy(menus)
	testing.expect_value(t, len(menus[0].items), 2)
	testing.expect_value(t, menus[0].items[0].label, "3840x2160")
	_, is_hls := menus[0].items[0].source.(Hls_Source)
	testing.expect(t, is_hls)
	testing.expect_value(t, menus[0].items[1].label, "1280x720")
	_, is_direct := menus[0].items[1].source.(Direct_Source)
	testing.expect(t, is_direct)
}

@(test)
test_x_pscp_broadcast_and_target_filter :: proc(t: ^testing.T) {
	script := `{"id":"pscp:2brajgZlOKRMka","title":"Starship Flight 15","author":"SpaceX","manifestUrl":"https://prod-fastly-a.video.pscp.tv/Transcoding/v1/hls/tok/master_dynamic_1.m3u8?type=replay","m3u8Text":"#EXTM3U\n#EXT-X-DYNAMICALLY-GENERATED\n#EXT-X-STREAM-INF:PROGRAM-ID=1,BANDWIDTH=1200000,RESOLUTION=848x480\n/a/Transcoding/v1/hls/tok/480.m3u8?type=replay\n#EXT-X-STREAM-INF:PROGRAM-ID=1,BANDWIDTH=2750000,RESOLUTION=1280x720\n/a/Transcoding/v1/hls/tok/720.m3u8?type=replay\n#EXT-X-STREAM-INF:PROGRAM-ID=1,BANDWIDTH=5500000,RESOLUTION=1920x1080\n/a/Transcoding/v1/hls/tok/1080.m3u8?type=replay\n","variants":[]}`
	scripts := []string{script}
	menus := x_build_menus(scripts, "pscp:2brajgZlOKRMka", 1, 0, "https://x.com/SpaceX", "", "Mozilla/5.0")
	defer x_menus_destroy(menus)
	testing.expect_value(t, len(menus), 1)
	labels := []string{"1920x1080", "1280x720", "848x480"}
	testing.expect_value(t, len(menus[0].items), len(labels))
	for i in 0 ..< len(labels) {
		testing.expect_value(t, menus[0].items[i].label, labels[i])
	}
	testing.expect_value(t, menus[0].items[0].title, "Starship Flight 15 (SpaceX)")
	_, is_hls := menus[0].items[0].source.(Hls_Source)
	testing.expect(t, is_hls)
	empty := x_build_menus(scripts, "different_id", 1, 0, "https://x.com/GIPHY", "", "Mozilla/5.0")
	defer x_menus_destroy(empty)
	testing.expect_value(t, len(empty), 0)
}

@(test)
test_x_portrait_ordering :: proc(t: ^testing.T) {
	script := `{"id":"1963997501775634432","title":"welcome to the GIPHY Gallery","author":"GIPHY","durationMs":15000,"variants":[{"url":"https://video.twimg.com/amplify_video/1963997501775634432/vid/avc1/1080x1350/hd.mp4","contentType":"video/mp4","bitrate":10368000},{"url":"https://video.twimg.com/amplify_video/1963997501775634432/vid/avc1/2160x2700/4k.mp4","contentType":"video/mp4","bitrate":25128000}]}`
	scripts := []string{script}
	videos := x_videos(scripts)
	defer x_videos_destroy(videos)
	rows := x_entries(videos[0])
	defer x_entries_destroy(rows)
	testing.expect_value(t, rows[0].label, "2160x2700")
	testing.expect_value(t, rows[1].label, "1080x1350")
}

@(test)
test_x_invalid_json_script_skipped :: proc(t: ^testing.T) {
	scripts := []string{"not json at all", X_PAYLOAD_SUBS}
	videos := x_videos(scripts)
	defer x_videos_destroy(videos)
	testing.expect_value(t, len(videos), 1)
	testing.expect_value(t, videos[0].id, "111")
}
