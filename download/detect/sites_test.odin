package detect

import "core:encoding/base64"
import "core:strings"
import "core:testing"

// Ported Rust unit vectors from crates/fdm-detect/src/{facebook,
// instagram,tiktok}/*_tests.rs and detector page_scripts routing.

site_test_replace_all :: proc(s: string, old: string, new: string) -> string {
	replaced, _ := strings.replace_all(s, old, new, context.temp_allocator)
	return replaced
}

site_test_efg :: proc(tag: string) -> string {
	json_text := strings.concatenate([]string{`{"vencode_tag":"`, tag, `","urlgen_source":"www"}`}, context.temp_allocator)
	encoded, _ := base64.encode(transmute([]byte)json_text, base64.ENC_TABLE, context.temp_allocator)
	return site_test_replace_all(encoded, "=", "%3D")
}

site_test_efg_url :: proc(name: string, tag: string) -> string {
	efg := site_test_efg(tag)
	return strings.concatenate([]string{"https://scontent.xx.fbcdn.net/o1/v/t2/f2/m366/", name, ".mp4?_nc_cat=1&efg=", efg, "&oh=x"}, context.temp_allocator)
}

site_test_json_string :: proc(s: string) -> string {
	escaped := site_test_replace_all(s, `\`, `\\`)
	escaped = site_test_replace_all(escaped, `"`, `\"`)
	escaped = site_test_replace_all(escaped, "\n", `\n`)
	return strings.concatenate([]string{`"`, escaped, `"`}, context.temp_allocator)
}

FB_TEST_HD :: "https://video.xx.fbcdn.net/o1/v/t2/f2/m69/hd.mp4?_nc_cat=1&oh=x"
FB_TEST_SD :: "https://video.xx.fbcdn.net/o1/v/t2/f2/m69/sd.mp4?_nc_cat=1&oh=y"

fb_test_reel :: proc() -> string {
	raw := `{"require":[["ScheduledServerJS","handle",null,[{"__bbox":{"result":{"data":{"video":{"id":"111","creation_story":{"message":{"text":"Sunset at the beach\n#travel"},"short_form_video_context":{"video_owner":{"name":"Someone"},"playback_video":{"id":"111","video_status_type":"ok","permalink_url":"https://www.facebook.com/reel/111","videoDeliveryLegacyFields":{"id":"111","browser_native_hd_url":"HDURL","browser_native_sd_url":"SDURL","dash_manifest_url":null}}}}}}}}}]]]}`
	with_hd := site_test_replace_all(raw, "HDURL", FB_TEST_HD)
	return site_test_replace_all(with_hd, "SDURL", FB_TEST_SD)
}

@(test)
test_site_hosts_and_sniff :: proc(t: ^testing.T) {
	testing.expect(t, is_facebook_host("www.facebook.com"))
	testing.expect(t, is_facebook_host("m.facebook.com"))
	testing.expect(t, is_facebook_host("fb.watch"))
	testing.expect(t, !is_facebook_host("notfacebook.com"))
	testing.expect(t, is_instagram_host("www.instagram.com"))
	testing.expect(t, !is_instagram_host("notinstagram.com"))
	testing.expect(t, is_instagram_url("https://www.instagram.com/reel/ABC123456/"))
	testing.expect(t, is_tiktok_host("www.tiktok.com"))
	testing.expect(t, is_tiktok_url("https://www.tiktok.com/@tiktok"))
	testing.expect(t, !is_tiktok_host("nottiktok.com"))
	slice := "https://scontent.fdac14-1.fna.fbcdn.net/o1/v/t2/f2/m366/AQMh.mp4?_nc_cat=107&efg=e&bytestart=957&byteend=483608"
	testing.expect(t, facebook_ignores(slice, "MP4"))
	testing.expect(t, facebook_ignores("https://video.xx.fbcdn.net/v/t42.1790-2/1.mp4?bytestart=0&byteend=900", "MP4"))
	testing.expect(t, facebook_ignores("https://v.fbcdn.net/hvideo-ash/x/1.m4a", "M4A"))
	testing.expect(t, !facebook_ignores("https://video.fdac99-1.fna.fbcdn.net/o1/v/t2/f2/m366/AQNz.mp4?_nc_cat=1&oh=x", "MP4"))
	testing.expect(t, !facebook_ignores("https://cdn.example/v/t/1.mp4?bytestart=0", "MP4"))
	testing.expect(t, !facebook_ignores("https://fbcdn.net.evil.example/o1/v/t2/a.mp4?bytestart=0", "MP4"))
	testing.expect(t, !facebook_ignores("https://v.fbcdn.net/hvideo-ash/x/1.mp4", "MP4"))
	testing.expect(t, !facebook_ignores("https://instagram.fdac14-1.fna.fbcdn.net/o1/v/t2/f2/m367/AQMh.mp4?bytestart=818&byteend=921", "MP4"))
	testing.expect(t, instagram_ignores("https://instagram.fdac14-1.fna.fbcdn.net/o1/v/t2/f2/m367/AQMh.mp4?bytestart=818&byteend=921", "MP4"))
	testing.expect(t, instagram_ignores("https://scontent.cdninstagram.com/v/t50.2886-16/1.mp4?bytestart=0&byteend=900", "MP4"))
	testing.expect(t, instagram_ignores("https://instagram.fdac14-1.fna.fbcdn.net/hvideo-xfa1/v/t2/f2/m367/chunk.m4s", "M4S"))
	testing.expect(t, !instagram_ignores("https://instagram.fdac14-1.fna.fbcdn.net/o1/v/t2/f2/m367/full.mp4?_nc_cat=1&oh=x", "MP4"))
	testing.expect(t, !instagram_ignores("https://scontent.fdac14-1.fna.fbcdn.net/o1/v/t2/f2/m366/AQMh.mp4?bytestart=957&byteend=483608", "MP4"))
	testing.expect(t, tiktok_ignores("https://v16-webapp-prime.us.tiktok.com/video/tos/useast2a/tos-useast2a-ve-0068c001-tx/oABC/?a=1988&mime_type=video_mp4", "https://www.tiktok.com/@tiktok/video/7710348513128828191"))
	testing.expect(t, tiktok_ignores("https://pull-f5.tiktokcdn.com/stage/stream-123.mp4", ""))
	testing.expect(t, !tiktok_ignores("https://example.com/video/tos/something.mp4", "https://example.com/"))
	testing.expect(t, !tiktok_ignores("https://www.tiktok.com/@tiktok/video/7710348513128828191", ""))
	id, id_ok := tiktok_video_id_from_url("https://www.tiktok.com/@tiktok/video/7710348513128828191?lang=en")
	testing.expect(t, id_ok && id == "7710348513128828191")
	id2, id2_ok := tiktok_video_id_from_url("https://www.tiktok.com/v/7710348513128828191")
	testing.expect(t, id2_ok && id2 == "7710348513128828191")
	_, id3_ok := tiktok_video_id_from_url("https://www.tiktok.com/foryou")
	testing.expect(t, !id3_ok)
	_, id4_ok := tiktok_video_id_from_url("https://www.tiktok.com/v/7710348513128828191.html")
	testing.expect(t, !id4_ok)
}

@(test)
test_facebook_reel_feed_and_legacy :: proc(t: ^testing.T) {
	scripts := []string{fb_test_reel()}
	videos := facebook_videos(scripts)
	defer fb_videos_destroy(videos)
	testing.expect_value(t, len(videos), 1)
	testing.expect_value(t, videos[0].id, "111")
	testing.expect_value(t, videos[0].title, "Sunset at the beach #travel")
	testing.expect_value(t, len(videos[0].files), 2)
	testing.expect_value(t, videos[0].files[0].quality, "HD")
	testing.expect_value(t, videos[0].files[0].url, FB_TEST_HD)
	testing.expect_value(t, videos[0].files[1].quality, "SD")
	testing.expect_value(t, videos[0].files[1].url, FB_TEST_SD)
	testing.expect(t, !videos[0].has_manifest)
	menus := facebook_menus(scripts)
	defer menus_destroy(menus)
	testing.expect_value(t, len(menus), 1)
	testing.expect_value(t, len(menus[0].items), 2)
	testing.expect_value(t, menus[0].items[0].label, "quality HD")
	testing.expect_value(t, menus[0].items[0].title, "Sunset at the beach #travel")
	feed_raw := `{"data":{"viewer":{"news_feed":{"edges":[{"node":{"__typename":"Video","id":"222","name":"A named video","playable_url":"SDURL","playable_url_quality_hd":"HDURL"}},{"node":{"__typename":"Story","id":"9"}}]}}}}`
	feed := site_test_replace_all(site_test_replace_all(feed_raw, "HDURL", FB_TEST_HD), "SDURL", FB_TEST_SD)
	legacy := strings.concatenate([]string{`{"videoData":[{"video_id":"333","hd_src":"`, FB_TEST_HD, `","sd_src":null}]}`,}, context.temp_allocator)
	found := facebook_videos([]string{feed, legacy})
	defer fb_videos_destroy(found)
	testing.expect_value(t, len(found), 2)
	testing.expect_value(t, found[0].id, "222")
	testing.expect_value(t, found[0].title, "A named video")
	testing.expect_value(t, found[0].files[0].quality, "HD")
	testing.expect_value(t, found[1].id, "333")
	testing.expect_value(t, len(found[1].files), 1)
}

@(test)
test_facebook_progressive_urls_and_efg_labels :: proc(t: ^testing.T) {
	body := strings.concatenate([]string{`{"video":{"id":"444","video_status_type":"ok","videoDeliveryResponseFragment":{"videoDeliveryResponseResult":{"progressive_urls":[{"progressive_url":"`, FB_TEST_SD, `","failure_reason":null,"metadata":{"quality":"SD"}},{"progressive_url":"`, FB_TEST_HD, `","quality":"hd"}]}},"browser_native_hd_url":"https://other.example/x.mp4"}}`}, context.temp_allocator)
	videos := facebook_videos([]string{body})
	defer fb_videos_destroy(videos)
	testing.expect_value(t, len(videos), 1)
	testing.expect_value(t, videos[0].files[0].quality, "SD")
	testing.expect_value(t, videos[0].files[0].url, FB_TEST_SD)
	testing.expect_value(t, videos[0].files[1].quality, "HD")
	sd := site_test_efg_url("a", "xpv_progressive.FACEBOOK..C3.360.sve_sd")
	hd := site_test_efg_url("b", "xpv_progressive.FACEBOOK..C3.720.dash_h264-basic-gen2_720p")
	body2 := strings.concatenate([]string{`{"video":{"id":"777","video_status_type":"ok","progressive_urls":[{"progressive_url":"`, sd, `","metadata":{"quality":"SD"}},{"progressive_url":"`, hd, `","metadata":{"quality":"HD"}},{"progressive_url":"`, FB_TEST_HD, `","metadata":{"quality":"HD"}}]}}`}, context.temp_allocator)
	menus := facebook_menus([]string{body2})
	defer menus_destroy(menus)
	testing.expect_value(t, len(menus), 1)
	testing.expect_value(t, len(menus[0].items), 3)
	testing.expect_value(t, menus[0].items[0].label, "360p")
	testing.expect_value(t, menus[0].items[1].label, "720p")
	testing.expect_value(t, menus[0].items[2].label, "quality HD")
}

@(test)
test_facebook_dedup_xssi_ndjson_and_relay_id :: proc(t: ^testing.T) {
	first := strings.concatenate([]string{`{"video":{"id":"555","video_status_type":"ok","playable_url":"`, FB_TEST_SD, `"}}`}, context.temp_allocator)
	second := `{"video":{"id":"555","video_status_type":"ok","name":"Late title","playable_url":"https://other.example/y.mp4"}}`
	found := facebook_videos([]string{first, second})
	defer fb_videos_destroy(found)
	testing.expect_value(t, len(found), 1)
	testing.expect_value(t, found[0].title, "Late title")
	testing.expect_value(t, len(found[0].files), 1)
	testing.expect_value(t, found[0].files[0].url, FB_TEST_SD)
	response := strings.concatenate([]string{
		`for (;;);{"data":{"video":{"id":"888","browser_native_hd_url":"HDURL","browser_native_sd_url":"SDURL"}}}`, "\n", `{"data":{"node":{"__typename":"Video","id":"999","videoDeliveryResponseFragment":{"videoDeliveryResponseResult":{"progressive_urls":[{"progressive_url":"HDURL","metadata":{"quality":"HD"}}]}}}}}`, "\n", `{"data":{"message":{"text":"Caption from second chunk"},"video":{"id":"888","playable_url":"SDURL"}}}`},
		context.temp_allocator)
	response = site_test_replace_all(response, "HDURL", FB_TEST_HD)
	response = site_test_replace_all(response, "SDURL", FB_TEST_SD)
	nd := facebook_videos([]string{response})
	defer fb_videos_destroy(nd)
	testing.expect_value(t, len(nd), 2)
	for v in nd {
		if v.id == "888" {
			testing.expect_value(t, v.title, "Caption from second chunk")
			testing.expect_value(t, len(v.files), 2)
		}
		if v.id == "999" {
			testing.expect_value(t, len(v.files), 1)
			testing.expect_value(t, v.files[0].quality, "HD")
		}
	}
	relay_raw := `{"data":{"node":{"__typename":"GenericAttachmentMedia","id":"VmlkZW86MTIzNDU2Nzg5MA==","legacy_fbid":"1234567890","videoDeliveryResponseFragment":{"videoDeliveryResponseResult":{"progressive_urls":[{"progressive_url":"HDURL","metadata":{"quality":"HD"}}]}}}}}`
	relay := site_test_replace_all(relay_raw, "HDURL", FB_TEST_HD)
	rv := facebook_videos([]string{relay})
	defer fb_videos_destroy(rv)
	testing.expect_value(t, len(rv), 1)
	testing.expect_value(t, rv[0].id, "1234567890")
	empty := facebook_videos([]string{"requireLazy(['x'], function(){})", `{"video":{"id":"1","video_status_type":"ok"}}`})
	defer fb_videos_destroy(empty)
	testing.expect_value(t, len(empty), 0)
}

fb_test_rep :: proc(id: string, codecs: string, size: u32, bandwidth: u64) -> string {
	return strings.concatenate([]string{
		`<Representation id="`, id, `" mimeType="video/mp4" codecs="`, codecs, `" width="`, site_format_i64(i64(size), context.temp_allocator), `" height="`, site_format_i64(i64(size), context.temp_allocator), `" bandwidth="`, site_format_i64(i64(bandwidth), context.temp_allocator), `"><BaseURL>https://scontent.xx.fbcdn.net/o1/v/t2/f2/m366/`, id, `.mp4?oh=v</BaseURL><SegmentBase indexRange="827-942" timescale="15360"><Initialization range="0-826"/></SegmentBase></Representation>`,
	}, context.temp_allocator)
}

fb_test_page :: proc() -> string {
	mpd := strings.concatenate([]string{
		`<?xml version="1.0" encoding="UTF-8"?><MPD xmlns="urn:mpeg:dash:schema:mpd:2011" profiles="urn:mpeg:dash:profile:isoff-on-demand:2011" type="static" mediaPresentationDuration="PT32.624035S"><Period id="0"><AdaptationSet id="0" contentType="video">`,
		fb_test_rep("1v", "av01.0.04M.08", 720, 153791),
		fb_test_rep("2v", "av01.0.04M.08", 720, 1213059),
		fb_test_rep("3v", "av01.0.08M.08", 1080, 1998893),
		fb_test_rep("4v", "avc1.64001f", 720, 900000),
		`</AdaptationSet><AdaptationSet id="1" contentType="audio"><Representation id="9a" mimeType="audio/mp4" codecs="mp4a.40.5" bandwidth="61895"><BaseURL>https://scontent.xx.fbcdn.net/o1/v/t2/f2/m366/audio.mp4?oh=a</BaseURL><SegmentBase indexRange="800-900"><Initialization range="0-799"/></SegmentBase></Representation></AdaptationSet></Period></MPD>`,
	}, context.temp_allocator)
	sd := site_test_efg_url("sd", "xpv_progressive.FACEBOOK..C3.360.sve_sd")
	hd := site_test_efg_url("hd", "xpv_progressive.FACEBOOK..C3.720.dash_h264-basic-gen2_720p")
	return strings.concatenate([]string{
		`{"media":{"__typename":"Video","id":"888","video_status_type":"ok","videoDeliveryResponseFragment":{"videoDeliveryResponseResult":{"dash_manifests":[{"manifest_xml":`,
		site_test_json_string(mpd),
		`}],"progressive_urls":[{"progressive_url":"`, sd, `","metadata":{"quality":"SD"}},{"progressive_url":"`, hd, `","metadata":{"quality":"HD"}}]}}}}`,
	}, context.temp_allocator)
}

@(test)
test_facebook_menu_manifest_pairs :: proc(t: ^testing.T) {
	page := fb_test_page()
	videos := facebook_videos([]string{page})
	defer fb_videos_destroy(videos)
	testing.expect_value(t, len(videos), 1)
	testing.expect(t, videos[0].has_manifest && strings.contains(videos[0].manifest, "<MPD"))
	entries := facebook_entries(videos[0])
	defer fb_entries_destroy(entries)
	testing.expect_value(t, len(entries), 3)
	testing.expect_value(t, entries[0].label, "1080x1080 AV1, ~8.0 MB")
	testing.expect_value(t, entries[1].label, "720x720")
	testing.expect_value(t, entries[2].label, "360x360")
	hs, is_hls := entries[0].source.(Hls_Source)
	testing.expect(t, is_hls)
	if is_hls {
		testing.expect_value(t, hs.playlist, "https://scontent.xx.fbcdn.net/o1/v/t2/f2/m366/3v.mp4?oh=v#fdm-file=mp4")
		testing.expect(t, hs.has_audio)
		testing.expect_value(t, hs.audio, "https://scontent.xx.fbcdn.net/o1/v/t2/f2/m366/audio.mp4?oh=a#fdm-file=m4a")
	}
	testing.expect_value(t, entries[0].url, "https://scontent.xx.fbcdn.net/o1/v/t2/f2/m366/3v.mp4?oh=v")
	_, is_direct := entries[1].source.(Direct_Source)
	testing.expect(t, is_direct)
	manifest_only := site_test_replace_all(page, "progressive_urls", "other")
	mv := facebook_videos([]string{manifest_only})
	defer fb_videos_destroy(mv)
	mentries := facebook_entries(mv[0])
	defer fb_entries_destroy(mentries)
	testing.expect_value(t, len(mentries), 2)
	testing.expect_value(t, mentries[1].label, "720x720 AV1, ~5.0 MB")
	portrait := site_test_replace_all(page, `width=\"1080\" height=\"1080\"`, `width=\"1080\" height=\"1920\"`)
	// fb_test_rep emits plain quotes, so replace that shape instead.
	pv := facebook_videos([]string{portrait})
	defer fb_videos_destroy(pv)
	pentries := facebook_entries(pv[0])
	defer fb_entries_destroy(pentries)
	testing.expect_value(t, pentries[0].label, "1080x1920 AV1, ~8.0 MB")
	found720 := false
	found360 := false
	for e in pentries {
		if e.label == "720x1280" {
			found720 = true
		}
		if e.label == "360x640" {
			found360 = true
		}
	}
	testing.expect(t, found720 && found360)
}

@(test)
test_facebook_long_caption_cut :: proc(t: ^testing.T) {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, `{"message":{"text":"`)
	for _ in 0 ..< 40 {
		strings.write_string(&b, "word ")
	}
	strings.write_string(&b, `"},"playback_video":{"id":"666","video_status_type":"ok","playable_url":"` + FB_TEST_SD + `"}}`)
	body := strings.to_string(b)
	videos := facebook_videos([]string{body})
	defer fb_videos_destroy(videos)
	testing.expect_value(t, len(videos), 1)
	testing.expect(t, len(videos[0].title) <= 100 && strings.has_suffix(videos[0].title, "word"))
}

ig_test_mpd :: proc() -> string {
	return `<?xml version="1.0"?><MPD xmlns="urn:mpeg:dash:schema:mpd:2011" mediaPresentationDuration="PT12.5S"><Period><AdaptationSet contentType="video"><Representation id="1v" mimeType="video/mp4" codecs="avc1.64002a" width="1080" height="1920" bandwidth="1500000"><BaseURL>https://example.invalid/dash_1080.mp4</BaseURL></Representation></AdaptationSet><AdaptationSet contentType="audio"><Representation id="1a" mimeType="audio/mp4" codecs="mp4a.40.2" bandwidth="96000"><BaseURL>https://example.invalid/dash_audio.mp4</BaseURL></Representation></AdaptationSet></Period></MPD>`
}

@(test)
test_instagram_nested_relay_reel :: proc(t: ^testing.T) {
	inner := strings.concatenate([]string{
		`{"data":{"xdt_api__v1__media__shortcode__web_info":{"items":[{"pk":"3501234567890123456","id":"3501234567890123456_12345","code":"C_testReel1","video_duration":12.5,"caption":{"text":"Morning coffee\nreel #espresso"},"video_versions":[{"type":101,"width":720,"height":1280,"url":"https://example.invalid/prog_720.mp4"},{"type":102,"width":720,"height":1280,"url":"https://example.invalid/prog_720_dup.mp4"}],"video_dash_manifest":`,
		site_test_json_string(ig_test_mpd()),
		`}]}}}`,
	}, context.temp_allocator)
	outer := strings.concatenate([]string{
		`{"require":[["RelayPrefetchedStreamCache","next",[],["adp_PolarisReelQuery",{"__bbox":{"result":{"response":`,
		site_test_json_string(inner),
		"}", "}", "}", "]", "]", "]", "}",
	}, context.temp_allocator)
	// The Rust vector wraps the cache entry in one more array level;
	// any nesting works because strings are walked recursively.
	videos := instagram_videos([]string{outer})
	defer ig_videos_destroy(videos)
	testing.expect_value(t, len(videos), 1)
	v := videos[0]
	testing.expect(t, v.has_pk && v.pk == "3501234567890123456")
	testing.expect(t, v.has_code && v.code == "C_testReel1")
	testing.expect_value(t, v.title, "Morning coffee reel #espresso")
	testing.expect(t, v.duration_ms == 12500)
	testing.expect_value(t, len(v.files), 2)
	testing.expect(t, v.has_manifest)
	testing.expect(t, ig_video_matches_id(v, "3501234567890123456"))
	testing.expect(t, ig_video_matches_id(v, "3501234567890123456_12345"))
	testing.expect(t, ig_video_matches_id(v, "C_testReel1"))
}

@(test)
test_instagram_carousel_and_canonical :: proc(t: ^testing.T) {
	payload := `{"media_or_ad":{"pk":"999000","code":"CarouselCd1","media_type":8,"caption":{"text":"Trip highlights"},"carousel_media":[{"pk":"999001","media_type":2,"video_versions":[{"type":101,"width":1080,"height":1350,"url":"https://example.invalid/c1.mp4"}]},{"pk":"999002","media_type":1},{"pk":"999003","media_type":2,"video_versions":[{"type":101,"width":1080,"height":1350,"url":"https://example.invalid/c3.mp4"}]}]}}`
	videos := instagram_videos([]string{payload})
	defer ig_videos_destroy(videos)
	testing.expect_value(t, len(videos), 2)
	testing.expect_value(t, videos[0].pk, "999001")
	testing.expect_value(t, videos[0].parent_pk, "999000")
	testing.expect_value(t, videos[0].code, "CarouselCd1")
	testing.expect_value(t, videos[0].title, "Trip highlights (1)")
	testing.expect(t, ig_video_matches_id(videos[0], "999000"))
	testing.expect(t, ig_video_matches_own_pk(videos[0], "999001"))
	testing.expect(t, !ig_video_matches_own_pk(videos[1], "999001"))
	testing.expect_value(t, videos[1].title, "Trip highlights (3)")
	payload2 := `{"title":"Instagram","code":"OuterCode","items":[{"pk":"123","video_versions":[{"type":101,"width":720,"height":1280,"url":"https://example.invalid/v.mp4"}]}],"carousel_media":[{"media_type":2,"video_versions":[{"type":101,"width":720,"height":1280,"url":"https://example.invalid/c.mp4"}]}]}`
	found := instagram_videos([]string{payload2})
	defer ig_videos_destroy(found)
	testing.expect_value(t, len(found), 2)
	for v in found {
		if v.has_pk && v.pk == "123" {
			testing.expect(t, !v.has_title)
			testing.expect(t, !v.has_code)
		}
		if !v.has_pk {
			cid, ok := ig_video_canonical_id(v)
			testing.expect(t, ok && cid == "OuterCode")
			testing.expect(t, ig_video_matches_id(v, cid))
		}
	}
}

@(test)
test_instagram_xssi_legacy_dedup :: proc(t: ^testing.T) {
	first := `for (;;);{"shortcode_media":{"__typename":"GraphVideo","id":"55512345","shortcode":"LegacyShort","title":"title","edge_media_to_caption":{"edges":[{"node":{"text":"Legacy clip"}}]},"dimensions":{"width":640,"height":640},"video_url":"https://example.invalid/legacy.mp4"}}`
	second := `{"item":{"pk":"55512345","video_versions":[{"type":101,"width":640,"height":640,"url":"https://example.invalid/higher.mp4"}]}}`
	videos := instagram_videos([]string{first, second})
	defer ig_videos_destroy(videos)
	testing.expect_value(t, len(videos), 1)
	testing.expect_value(t, videos[0].code, "LegacyShort")
	testing.expect_value(t, videos[0].title, "Legacy clip")
	testing.expect_value(t, len(videos[0].files), 2)
	testing.expect(t, videos[0].files[0].width == 640)
}

ig_test_rep :: proc(id: string, codecs: string, w: u32, h: u32, bandwidth: u64) -> string {
	return strings.concatenate([]string{
		`<Representation id="`, id, `" mimeType="video/mp4" codecs="`, codecs, `" width="`, site_format_i64(i64(w), context.temp_allocator), `" height="`, site_format_i64(i64(h), context.temp_allocator), `" bandwidth="`, site_format_i64(i64(bandwidth), context.temp_allocator), `"><BaseURL>https://example.invalid/o1/v/t2/f2/m367/`, id, `.mp4?oh=v</BaseURL><SegmentBase indexRange="827-942" timescale="15360"><Initialization range="0-826"/></SegmentBase></Representation>`,
	}, context.temp_allocator)
}

ig_test_reel_json :: proc() -> string {
	mpd := strings.concatenate([]string{
		`<?xml version="1.0" encoding="UTF-8"?><MPD xmlns="urn:mpeg:dash:schema:mpd:2011" profiles="urn:mpeg:dash:profile:isoff-on-demand:2011" type="static" mediaPresentationDuration="PT32.0S"><Period id="0"><AdaptationSet id="0" contentType="video">`,
		ig_test_rep("1v", "avc1.64001f", 720, 1280, 900000),
		ig_test_rep("2v", "av01.0.08M.08", 1080, 1920, 1998000),
		ig_test_rep("3v", "vp09.00.31.08", 540, 960, 500000),
		`</AdaptationSet><AdaptationSet id="1" contentType="audio"><Representation id="9a" mimeType="audio/mp4" codecs="mp4a.40.5" bandwidth="64000"><BaseURL>https://example.invalid/o1/v/t2/f2/m367/audio.mp4?oh=a</BaseURL><SegmentBase indexRange="800-900"><Initialization range="0-799"/></SegmentBase></Representation></AdaptationSet></Period></MPD>`,
	}, context.temp_allocator)
	return strings.concatenate([]string{
		`{"items":[{"pk":"111","code":"TargetReel","video_duration":32.0,"caption":{"text":"Target clip"},"video_versions":[{"type":102,"width":720,"height":1280,"url":"https://example.invalid/o1/v/t2/f2/m367/prog_720_alt.mp4"},{"type":101,"width":720,"height":1280,"url":"https://example.invalid/o1/v/t2/f2/m367/prog_720.mp4"}],"video_dash_manifest":`,
		site_test_json_string(mpd),
		`},{"pk":"222","code":"OtherReel","video_duration":10.0,"caption":{"text":"Preloaded next reel"},"video_versions":[{"type":101,"width":720,"height":1280,"url":"https://example.invalid/o1/v/t2/f2/m367/other.mp4"}]}]}`,
	}, context.temp_allocator)
}

@(test)
test_instagram_menu_and_target_filter :: proc(t: ^testing.T) {
	raw := ig_test_reel_json()
	videos := instagram_videos([]string{raw})
	defer ig_videos_destroy(videos)
	testing.expect_value(t, len(videos), 2)
	entries := instagram_entries(videos[0])
	defer ig_entries_destroy(entries)
	testing.expect_value(t, len(entries), 3)
	testing.expect_value(t, entries[0].label, "1080x1920 AV1, ~7.9 MB")
	testing.expect_value(t, entries[1].label, "720x1280")
	testing.expect_value(t, entries[2].label, "540x960 VP9, ~2.2 MB")
	hs, is_hls := entries[0].source.(Hls_Source)
	testing.expect(t, is_hls)
	if is_hls {
		testing.expect_value(t, hs.playlist, "https://example.invalid/o1/v/t2/f2/m367/2v.mp4?oh=v#fdm-file=mp4")
		testing.expect_value(t, hs.audio, "https://example.invalid/o1/v/t2/f2/m367/audio.mp4?oh=a#fdm-file=m4a")
	}
	direct, is_direct := entries[1].source.(Direct_Source)
	testing.expect(t, is_direct && direct.url == "https://example.invalid/o1/v/t2/f2/m367/prog_720.mp4")
	by_code := instagram_menus([]string{raw}, "TargetReel", "")
	defer menus_destroy(by_code)
	testing.expect_value(t, len(by_code), 1)
	testing.expect_value(t, len(by_code[0].items), 3)
	testing.expect(t, by_code[0].items[0].info.estimated)
	testing.expect(t, !by_code[0].items[1].info.estimated)
	testing.expect(t, by_code[0].items[0].info.width == 1080 && by_code[0].items[0].info.height == 1920)
	by_pk := instagram_menus([]string{raw}, "222", "")
	defer menus_destroy(by_pk)
	testing.expect_value(t, len(by_pk), 1)
	testing.expect_value(t, by_pk[0].items[0].title, "Preloaded next reel")
}

@(test)
test_instagram_carousel_offers_and_efg :: proc(t: ^testing.T) {
	payload := `{"media_or_ad":{"pk":"999000","code":"CarouselCd1","caption":{"text":"Trip"},"carousel_media":[{"pk":"999001","video_versions":[{"type":101,"width":1080,"height":1350,"url":"https://example.invalid/o1/v/t2/f2/m367/c1.mp4"}]},{"pk":"999002"},{"pk":"999003","video_versions":[{"type":101,"width":1080,"height":1350,"url":"https://example.invalid/o1/v/t2/f2/m367/c3.mp4"}]}]}}`
	by_parent := instagram_menus([]string{payload}, "999000", "CarouselCd1")
	defer menus_destroy(by_parent)
	testing.expect_value(t, len(by_parent), 2)
	by_child := instagram_menus([]string{payload}, "999001", "CarouselCd1")
	defer menus_destroy(by_child)
	testing.expect_value(t, len(by_child), 1)
	by_code := instagram_menus([]string{payload}, "", "CarouselCd1")
	defer menus_destroy(by_code)
	testing.expect_value(t, len(by_code), 2)
	fallback := instagram_menus([]string{payload}, "888888", "CarouselCd1")
	defer menus_destroy(fallback)
	testing.expect_value(t, len(fallback), 2)
	efg := site_test_efg("xpv_progressive.INSTAGRAM.CLIPS.C3.720.dash_baseline_1_v1")
	efg_payload := strings.concatenate([]string{
		`{"items":[{"pk":"4036874","code":"DgF28H6PcXh","video_versions":[{"type":102,"url":"https://example.invalid/o1/v/t2/f2/m367/prog_alt.mp4?efg=`, efg, `&oh=1"},{"type":101,"url":"https://example.invalid/o1/v/t2/f2/m367/prog_hd.mp4?efg=`, efg, `&oh=2"}]}]}`,
	}, context.temp_allocator)
	ev := instagram_videos([]string{efg_payload})
	defer ig_videos_destroy(ev)
	eentries := instagram_entries(ev[0])
	defer ig_entries_destroy(eentries)
	testing.expect_value(t, len(eentries), 1)
	testing.expect_value(t, eentries[0].label, "720p")
	testing.expect(t, strings.has_prefix(eentries[0].url, "https://example.invalid/o1/v/t2/f2/m367/prog_hd.mp4?efg=") && strings.has_suffix(eentries[0].url, "&oh=2"))
}

@(test)
test_instagram_efg_manifest_aspect :: proc(t: ^testing.T) {
	efg := site_test_efg("xpv_progressive.INSTAGRAM.CLIPS.C3.720.dash_baseline_1_v1")
	mpd := strings.concatenate([]string{
		`<?xml version="1.0" encoding="UTF-8"?><MPD xmlns="urn:mpeg:dash:schema:mpd:2011" mediaPresentationDuration="PT25.0S"><Period id="0"><AdaptationSet id="0" contentType="video">`,
		ig_test_rep("1v", "vp09.00.31.08", 720, 1280, 1500000),
		ig_test_rep("2v", "vp09.00.40.08", 1080, 1920, 2400000),
		`</AdaptationSet><AdaptationSet id="1" contentType="audio"><Representation id="9a" mimeType="audio/mp4" codecs="mp4a.40.5" bandwidth="64000"><BaseURL>https://example.invalid/o1/v/t2/f2/m367/audio.mp4</BaseURL></Representation></AdaptationSet></Period></MPD>`,
	}, context.temp_allocator)
	payload := strings.concatenate([]string{
		`{"items":[{"pk":"4036874","code":"DgF28H6PcXh","video_duration":25.0,"video_versions":[{"type":101,"url":"https://example.invalid/o1/v/t2/f2/m367/prog.mp4?efg=`, efg, `&oh=1"},{"type":102,"url":"https://example.invalid/o1/v/t2/f2/m367/prog2.mp4?efg=`, efg, `&oh=2"}],"video_dash_manifest":`,
		site_test_json_string(mpd),
		`}]}`,
	}, context.temp_allocator)
	videos := instagram_videos([]string{payload})
	defer ig_videos_destroy(videos)
	entries := instagram_entries(videos[0])
	defer ig_entries_destroy(entries)
	testing.expect_value(t, len(entries), 2)
	testing.expect_value(t, entries[0].label, "1080x1920 VP9, ~7.3 MB")
	testing.expect_value(t, entries[1].label, "720x1280")
	_, is_direct := entries[1].source.(Direct_Source)
	testing.expect(t, is_direct)
}

@(test)
test_tiktok_rehydration :: proc(t: ^testing.T) {
	rehyd := `{"__DEFAULT_SCOPE__":{"webapp.video-detail":{"itemInfo":{"itemStruct":{"id":"7710348513128828191","desc":"Sunset skating clip #fyp","video":{"duration":18,"width":576,"height":1024,"playAddr":"https://example.invalid/play_576.mp4","downloadAddr":"https://example.invalid/playwm/watermarked.mp4","bitrateInfo":[{"Bitrate":1850000,"CodecType":"h264","PlayAddr":{"Width":1080,"Height":1920,"DataSize":"4194304","UrlList":["https://cdn.example.invalid/1080.mp4","https://v16-webapp-prime.tiktok.com/video/tos/1080.mp4"]}},{"Bitrate":900000,"CodecType":"h264","PlayAddr":{"Width":720,"Height":1280,"DataSize":2097152,"UrlList":["https://v16-webapp.tiktok.com/video/tos/playwm/wm.mp4","https://v16-webapp.tiktok.com/video/tos/720.mp4"]}}]}}}}}}`
	videos := tiktok_videos([]string{rehyd})
	defer tiktok_videos_destroy(videos)
	testing.expect_value(t, len(videos), 1)
	v := videos[0]
	testing.expect_value(t, v.id, "7710348513128828191")
	testing.expect_value(t, v.title, "Sunset skating clip")
	testing.expect(t, v.duration_secs == 18)
	testing.expect_value(t, len(v.streams), 4)
	testing.expect_value(t, v.streams[0].url, "https://v16-webapp-prime.tiktok.com/video/tos/1080.mp4")
	testing.expect(t, !v.streams[0].watermarked)
	testing.expect(t, v.streams[0].data_size == 4194304)
	testing.expect_value(t, v.streams[1].url, "https://v16-webapp.tiktok.com/video/tos/720.mp4")
	testing.expect(t, !v.streams[1].watermarked)
	testing.expect(t, v.streams[3].watermarked)
}

@(test)
test_tiktok_feed_durations_and_titles :: proc(t: ^testing.T) {
	feed := `{"itemList":[{"id":"7700000000000000001","desc":"First feed video","video":{"duration":10,"width":720,"height":1280,"playAddr":"https://example.invalid/feed1.mp4"}},{"id":"7700000000000000002","desc":"Second feed video","video":{"duration":15,"width":720,"height":1280,"downloadAddr":"https://example.invalid/feed2_wm.mp4"}}]}`
	videos := tiktok_videos([]string{feed})
	defer tiktok_videos_destroy(videos)
	testing.expect_value(t, len(videos), 2)
	testing.expect(t, !videos[0].streams[0].watermarked)
	testing.expect(t, videos[1].streams[0].watermarked)
	web_long := `{"id":"7700000000000000010","video":{"duration":1200,"playAddr":"https://example.invalid/web_20min.mp4"}}`
	aweme_ms := `{"aweme_id":"7700000000000000011","video":{"duration":15000,"play_addr":{"url_list":["https://example.invalid/aweme_15s.mp4"]}}}`
	explicit_ms := `{"id":"7700000000000000012","video":{"durationMs":15000,"playAddr":"https://example.invalid/explicit_15s.mp4"}}`
	untyped_ms := `{"id":"7700000000000000013","video":{"duration":15000,"downloadAddr":"https://example.invalid/untyped_15s.mp4"}}`
	dv := tiktok_videos([]string{web_long, aweme_ms, explicit_ms, untyped_ms})
	defer tiktok_videos_destroy(dv)
	testing.expect_value(t, len(dv), 4)
	testing.expect(t, dv[0].duration_secs == 1200)
	testing.expect(t, dv[1].duration_secs == 15)
	testing.expect(t, dv[2].duration_secs == 15)
	testing.expect(t, dv[3].duration_secs == 15)
	titles_payload := `{"itemList":[{"id":"7700000000000000021","desc":"Part #1 Sunset skating, #fyp #viral","author":{"uniqueId":"alice"},"video":{"playAddr":"https://example.invalid/a.mp4"}},{"id":"7700000000000000022","desc":"#fyp #trending","author":{"uniqueId":"@bob"},"video":{"playAddr":"https://example.invalid/b.mp4"}},{"id":"7700000000000000023","desc":"This is a very long caption explaining every single detail of a peaceful morning walk along the riverfront under clear blue skies #morning","author":{"uniqueId":"carol"},"video":{"playAddr":"https://example.invalid/c.mp4"}},{"id":"7700000000000000024","video":{"playAddr":"https://example.invalid/d.mp4"}}]}`
	tv := tiktok_videos([]string{titles_payload})
	defer tiktok_videos_destroy(tv)
	testing.expect_value(t, len(tv), 4)
	by_id := make(map[string]TikTok_Video, context.temp_allocator)
	for v in tv {
		by_id[v.id] = v
	}
	testing.expect_value(t, by_id["7700000000000000021"].title, "Part #1 Sunset skating (@alice)")
	testing.expect_value(t, by_id["7700000000000000022"].title, "@bob 7700000000000000022")
	long_title := by_id["7700000000000000023"].title
	testing.expect(t, strings.has_suffix(long_title, " (@carol)"))
	testing.expect(t, site_rune_count(long_title) <= 100)
	testing.expect(t, !by_id["7700000000000000024"].has_title)
}

tt_test_feed :: proc() -> string {
	return `{"itemList":[{"id":"7710348513128828191","desc":"Clean dance clip","video":{"duration":20,"downloadAddr":"https://example.invalid/playwm/watermarked_1080.mp4","bitrateInfo":[{"Bitrate":1200000,"CodecType":"h264","PlayAddr":{"Width":720,"Height":1280,"DataSize":3145728,"UrlList":["https://v16-webapp.tiktok.com/video/tos/720.mp4"]}},{"Bitrate":2200000,"CodecType":"bytevc1","PlayAddr":{"Width":1080,"Height":1920,"DataSize":5242880,"UrlList":["https://v16-webapp.tiktok.com/video/tos/1080_hevc.mp4"]}},{"Bitrate":2000000,"CodecType":"h264","PlayAddr":{"Width":1080,"Height":1920,"DataSize":4900000,"UrlList":["https://v16-webapp.tiktok.com/video/tos/1080_h264.mp4"]}}]}},{"id":"7700000000000009999","desc":"Other feed item","video":{"duration":12,"playAddr":"https://v16-webapp.tiktok.com/video/tos/other.mp4"}}]}`
}

@(test)
test_tiktok_menu_and_target_filter :: proc(t: ^testing.T) {
	raw := tt_test_feed()
	videos := tiktok_videos([]string{raw})
	defer tiktok_videos_destroy(videos)
	testing.expect_value(t, len(videos), 2)
	entries := tiktok_entries(videos[0])
	defer tiktok_entries_destroy(entries)
	testing.expect_value(t, len(entries), 2)
	testing.expect_value(t, entries[0].label, "1080x1920 HEVC, 5.0 MB")
	testing.expect_value(t, entries[1].label, "720x1280, 3.0 MB")
	testing.expect(t, entries[0].bytes == 5242880)
	testing.expect(t, !entries[0].estimated)
	for e in entries {
		testing.expect(t, !strings.contains(e.url, "watermarked") && !strings.contains(e.url, "/playwm/"))
	}
	targeted := tiktok_menus([]string{raw}, "7710348513128828191", "https://www.tiktok.com/foryou")
	defer menus_destroy(targeted)
	testing.expect_value(t, len(targeted), 1)
	testing.expect_value(t, len(targeted[0].items), 2)
	testing.expect_value(t, targeted[0].items[0].ext, "MP4")
	unfiltered := tiktok_menus([]string{raw}, "", "https://www.tiktok.com/foryou")
	defer menus_destroy(unfiltered)
	testing.expect_value(t, len(unfiltered), 0)
	url_fallback := tiktok_menus([]string{raw}, "", "https://www.tiktok.com/@tiktok/video/7710348513128828191")
	defer menus_destroy(url_fallback)
	testing.expect_value(t, len(url_fallback), 1)
	missing := `{"itemStruct":{"id":"7710348513128828999","video":{"duration":9,"bitrateInfo":[{"Bitrate":800000,"PlayAddr":{"Width":576,"Height":1024,"UrlList":["https://v16-webapp.tiktok.com/video/tos/x.mp4"]}}]}}}`
	built := tiktok_menus([]string{missing}, "7710348513128828999", "https://www.tiktok.com/explore")
	defer menus_destroy(built)
	testing.expect_value(t, len(built), 1)
	testing.expect_value(t, built[0].items[0].title, "tiktok_7710348513128828999")
}

@(test)
test_detect_page_scripts_dispatch :: proc(t: ^testing.T) {
	fb_menu, fb_ok, _ := detect_page_scripts("https://www.facebook.com/reel/111", []string{fb_test_reel()})
	defer if fb_ok { video_menu_destroy(fb_menu) }
	testing.expect(t, fb_ok)
	testing.expect_value(t, fb_menu.items[0].label, "quality HD")
	ig_menu, ig_ok, _ := detect_page_scripts("https://www.instagram.com/reel/TargetReel/", []string{ig_test_reel_json()})
	defer if ig_ok { video_menu_destroy(ig_menu) }
	testing.expect(t, ig_ok)
	testing.expect_value(t, ig_menu.items[0].label, "1080x1920 AV1, ~7.9 MB")
	tt_menu, tt_ok, _ := detect_page_scripts("https://www.tiktok.com/@tiktok/video/7710348513128828191", []string{tt_test_feed()})
	defer if tt_ok { video_menu_destroy(tt_menu) }
	testing.expect(t, tt_ok)
	testing.expect_value(t, tt_menu.items[0].label, "1080x1920 HEVC, 5.0 MB")
	x_menus := detect_page_menus("https://x.com/SpaceX/status/1", []string{X_PAYLOAD_SUBS}, "111", "")
	defer menus_destroy(x_menus)
	testing.expect_value(t, len(x_menus), 1)
	testing.expect_value(t, len(x_menus[0].items), 1)
	none_menu, none_ok, _ := detect_page_scripts("https://example.com/", []string{"not json"})
	defer if none_ok { video_menu_destroy(none_menu) }
	testing.expect(t, !none_ok)
	testing.expect(t, site_of_url("https://www.tiktok.com/x") == .TikTok)
	testing.expect(t, site_of_url("https://fb.watch/abc") == .Facebook)
	testing.expect(t, site_of_url("https://example.com/") == .Unknown)
}

@(test)
test_detect_media_body_hls_dash :: proc(t: ^testing.T) {
	master := "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=1280x720\nv720.m3u8\n#EXT-X-STREAM-INF:BANDWIDTH=400000,RESOLUTION=640x360\nv360.m3u8\n"
	menu, ok, _ := detect_media_body("https://cdn.example/master.m3u8", master, nil)
	defer if ok { video_menu_destroy(menu) }
	testing.expect(t, ok)
	testing.expect_value(t, len(menu.items), 2)
	testing.expect_value(t, menu.items[0].label, "quality 720p")
	mpd := `<?xml version="1.0"?><MPD xmlns="urn:mpeg:dash:schema:mpd:2011" mediaPresentationDuration="PT10S"><Period><AdaptationSet contentType="video"><Representation id="v1" mimeType="video/mp4" width="640" height="360" bandwidth="500000"><BaseURL>https://cdn.example/v.mp4</BaseURL></Representation></AdaptationSet></Period></MPD>`
	dmenu, dok, _ := detect_media_body("https://cdn.example/manifest.mpd", mpd, nil)
	defer if dok { video_menu_destroy(dmenu) }
	testing.expect(t, dok)
	testing.expect_value(t, len(dmenu.items), 1)
	gmenu, gok, _ := detect_media_body("https://cdn.example/x.txt", "hello", nil)
	defer if gok { video_menu_destroy(gmenu) }
	testing.expect(t, !gok)
}