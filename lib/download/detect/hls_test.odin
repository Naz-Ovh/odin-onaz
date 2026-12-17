package detect

import "core:testing"

HLS_BASE :: "https://cdn.example/path/master.m3u8?token=abc"

HLS_MASTER :: `#EXTM3U
#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aac",NAME="Deutsch",LANGUAGE="de",AUTOSELECT=YES,URI="audio/de.m3u8"
#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aac",NAME="English",LANGUAGE="en",DEFAULT=YES,AUTOSELECT=YES,URI="audio/en.m3u8"
#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs",NAME="English",URI="subs/en.m3u8"
#EXT-X-STREAM-INF:BANDWIDTH=1500000,RESOLUTION=1280x720,CODECS="avc1.4d401f,mp4a.40.2",FRAME-RATE=29.970,AUDIO="aac"
v720.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=4000000,RESOLUTION=1920x1080,CODECS="avc1.640028,mp4a.40.2",AUDIO="aac"
https://other.example/v1080.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=64000,CODECS="mp4a.40.2"
low/audio.m3u8
`

expect_near :: proc(t: ^testing.T, got, want: f64, tol: f64) {
	diff := got - want
	if diff < 0 {
		diff = -diff
	}
	testing.expect(t, diff < tol, "float mismatch")
}

@(test)
test_hls_master_with_audio_groups :: proc(t: ^testing.T) {
	playlist, err := parse_hls_playlist(HLS_BASE, HLS_MASTER)
	testing.expect(t, err == nil)
	defer playlist_destroy(playlist)
	master, is_master := playlist.(Master_Playlist)
	testing.expect(t, is_master)
	testing.expect_value(t, len(master.variants), 3)
	testing.expect_value(t, len(master.renditions), 3)
	v := master.variants[0]
	testing.expect_value(t, v.uri, "https://cdn.example/path/v720.m3u8?token=abc")
	testing.expect(t, v.bandwidth == 1500000)
	testing.expect(t, v.width == 1280 && v.height == 720)
	testing.expect_value(t, v.codecs, "avc1.4d401f,mp4a.40.2")
	testing.expect(t, v.frame_rate != nil)
	expect_near(t, v.frame_rate.?, 29.97, 1e-9)
	testing.expect_value(t, v.audio_group, "aac")
	testing.expect_value(t, master.variants[1].uri, "https://other.example/v1080.m3u8")
	testing.expect_value(t, master.variants[2].uri, "https://cdn.example/path/low/audio.m3u8")
	idx := audio_rendition_index(master, v)
	testing.expect(t, idx >= 0)
	testing.expect_value(t, master.renditions[idx].name, "English")
	testing.expect(t, master.renditions[idx].is_default)
	best := best_variant_index(master)
	testing.expect(t, master.variants[best].bandwidth == 4000000)
}

@(test)
test_hls_choice_labels :: proc(t: ^testing.T) {
	playlist, err := parse_hls_playlist(HLS_BASE, HLS_MASTER)
	testing.expect(t, err == nil)
	defer playlist_destroy(playlist)
	master := playlist.(Master_Playlist)
	choices := hls_choices(master)
	defer hls_choices_destroy(choices)
	testing.expect_value(t, len(choices), 5)
	testing.expect_value(t, choices[0].label, "quality 720p")
	testing.expect(t, !choices[0].audio_only && choices[0].has_audio)
	testing.expect_value(t, choices[1].label, "quality 1080p")
	testing.expect_value(t, choices[2].label, "64 kbps")
	testing.expect_value(t, choices[3].label, "Deutsch (audio only)")
	testing.expect(t, choices[3].audio_only)
	testing.expect_value(t, choices[4].label, "English (audio only)")
}

@(test)
test_hls_media_playlist :: proc(t: ^testing.T) {
	text := `#EXTM3U
#EXT-X-TARGETDURATION:6
#EXT-X-MEDIA-SEQUENCE:7
#EXT-X-MAP:URI='init.mp4',BYTERANGE="720@0"
#EXT-X-KEY:METHOD=AES-128,URI="keys/k1.bin",IV=0x000102030405060708090a0b0c0d0e0f
#EXTINF:5.005,title
#EXT-X-BYTERANGE:1000@720
main.m4s
#EXTINF:4.5,
#EXT-X-BYTERANGE:900
main.m4s
#EXT-X-KEY:METHOD=AES-128,URI="keys/k2.bin"
#EXTINF:3,
seg3.m4s
#EXT-X-KEY:METHOD=NONE
#EXTINF:1
seg4.m4s
#EXT-X-ENDLIST
`
	playlist, err := parse_hls_playlist(HLS_BASE, text)
	testing.expect(t, err == nil)
	defer playlist_destroy(playlist)
	media, is_media := playlist.(Media_Playlist)
	testing.expect(t, is_media)
	expect_near(t, media.target_duration, 6.0, 1e-9)
	testing.expect_value(t, media.media_sequence, u64(7))
	testing.expect(t, media.end_list && media.encrypted && media_is_fmp4(media))
	testing.expect_value(t, media_container_ext(media), "mp4")
	testing.expect_value(t, len(media.segments), 5)
	expect_near(t, media_duration(media), 13.505, 1e-9)
	init_seg := media.segments[0]
	testing.expect(t, init_seg.init && init_seg.duration == 0)
	testing.expect(t, init_seg.byte_range != nil && init_seg.byte_range.?.length == 720 && init_seg.byte_range.?.offset == 0)
	testing.expect(t, !init_seg.has_key)
	s1 := media.segments[1]
	testing.expect(t, s1.byte_range != nil && s1.byte_range.?.length == 1000 && s1.byte_range.?.offset == 720)
	testing.expect_value(t, s1.sequence, u64(7))
	testing.expect(t, s1.has_key && s1.key.method == .Aes128)
	testing.expect_value(t, s1.key.uri, "https://cdn.example/path/keys/k1.bin")
	iv := iv_for(s1.key, 7)
	ok_iv := true
	for i in 0 ..< 16 {
		if iv[i] != byte(i) {
			ok_iv = false
		}
	}
	testing.expect(t, ok_iv)
	testing.expect(t, media.segments[2].byte_range != nil && media.segments[2].byte_range.?.length == 900 && media.segments[2].byte_range.?.offset == 1720)
	testing.expect_value(t, media.segments[2].sequence, u64(8))
	s3 := media.segments[3]
	testing.expect_value(t, s3.uri, "https://cdn.example/path/seg3.m4s?token=abc")
	iv3 := iv_for(s3.key, s3.sequence)
	testing.expect(t, iv3[15] == 9)
	testing.expect(t, !media.segments[4].has_key)
	testing.expect(t, !media_is_protected(media))
}

@(test)
test_hls_sample_aes_is_protected :: proc(t: ^testing.T) {
	text := "#EXTM3U\n#EXT-X-KEY:METHOD=SAMPLE-AES,URI=\"skd://x\",KEYFORMAT=\"com.apple.streamingkeydelivery\"\n#EXTINF:4,\na.ts\n"
	playlist, err := parse_hls_playlist(HLS_BASE, text)
	testing.expect(t, err == nil)
	defer playlist_destroy(playlist)
	media := playlist.(Media_Playlist)
	testing.expect(t, media_is_protected(media))
	testing.expect_value(t, media_container_ext(media), "ts")
}

@(test)
test_hls_byte_range_end_written_as_length :: proc(t: ^testing.T) {
	text := "#EXTM3U\n#EXTINF:1\n#EXT-X-BYTERANGE:100@0\nf.ts\n#EXTINF:1\n#EXT-X-BYTERANGE:100@100\nf.ts\n#EXTINF:1\n#EXT-X-BYTERANGE:3000@200\nf.ts\n#EXTINF:1\ng.ts\n"
	playlist, err := parse_hls_playlist(HLS_BASE, text)
	testing.expect(t, err == nil)
	defer playlist_destroy(playlist)
	media := playlist.(Media_Playlist)
	seg := media.segments[2]
	testing.expect(t, seg.byte_range != nil && seg.byte_range.?.length == 3000 && seg.byte_range.?.offset == 200)
	testing.expect(t, seg.fallback_range != nil && seg.fallback_range.?.length == 2800 && seg.fallback_range.?.offset == 200)
}

@(test)
test_hls_attributes_and_empty :: proc(t: ^testing.T) {
	attrs := hls_attributes(`A=1,B="x,y",C='z'`)
	defer name_value_destroy_list(attrs)
	testing.expect(t, attr_value(attrs[:], "A") == "1")
	testing.expect(t, attr_value(attrs[:], "B") == "x,y")
	testing.expect(t, attr_value(attrs[:], "C") == "z")
	playlist, err := parse_hls_playlist(HLS_BASE, "#EXTM3U\n")
	testing.expect(t, err != nil)
	playlist_destroy(playlist)
	testing.expect(t, err == Detect_Error.No_Segments)
}
