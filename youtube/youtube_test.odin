package youtube

import "core:strings"
import "core:testing"

expect_id :: proc(t: ^testing.T, url: string, want: string) {
	got, ok := video_id_from_url(url)
	if len(want) == 0 {
		testing.expect(t, !ok, "expected no video id")
		return
	}
	defer delete(got)
	testing.expect(t, ok, "expected video id")
	testing.expect_value(t, got, want)
}

@(test)
test_video_ids_from_urls :: proc(t: ^testing.T) {
	expect_id(t, "https://www.youtube.com/watch?v=jNQXAC9IVRw", "jNQXAC9IVRw")
	expect_id(t, "https://www.youtube.com/watch?list=x&v=jNQXAC9IVRw&t=3", "jNQXAC9IVRw")
	expect_id(t, "https://www.youtube.com/shorts/jNQXAC9IVRw", "jNQXAC9IVRw")
	expect_id(t, "https://www.youtube.com/live/jNQXAC9IVRw?si=x", "jNQXAC9IVRw")
	expect_id(t, "https://www.youtube.com/embed/jNQXAC9IVRw?x", "jNQXAC9IVRw")
	expect_id(t, "https://www.youtube.com/embed?docid=jNQXAC9IVRw", "jNQXAC9IVRw")
	expect_id(t, "https://youtu.be/jNQXAC9IVRw?t=3", "jNQXAC9IVRw")
	expect_id(t, "https://www.youtube.com/watch?v=short", "")
	expect_id(t, "https://www.youtube.com/channel/jNQXAC9IVRw", "")
	got, ok := extract_video_id("https://www.youtube.com/watch?v=jNQXAC9IVRw")
	defer delete(got)
	testing.expect(t, ok, "extract_video_id failed")
	testing.expect_value(t, got, "jNQXAC9IVRw")
}

@(test)
test_urlq_edits :: proc(t: ^testing.T) {
	u := "https://h/videoplayback?a=1&n=ab%2Bc&sp=x%2Cy#f"
	n_value, _ := urlq_get(u, "n", context.temp_allocator)
	testing.expect_value(t, n_value, "ab+c")
	_, has_zz := urlq_get(u, "zz", context.temp_allocator)
	testing.expect(t, !has_zz, "unexpected zz")
	testing.expect(t, urlq_has(u, "sp") && !urlq_has(u, "s"), "has failed")
	testing.expect_value(t, urlq_set(u, "n", "q/r", context.temp_allocator), "https://h/videoplayback?a=1&n=q%2Fr&sp=x%2Cy#f")
	testing.expect_value(t, urlq_set(u, "pot", "P", context.temp_allocator), "https://h/videoplayback?a=1&n=ab%2Bc&sp=x%2Cy&pot=P#f")
	testing.expect_value(t, urlq_set("https://h/p", "a", "1", context.temp_allocator), "https://h/p?a=1")
	testing.expect_value(t, urlq_remove(u, []string{"a", "sp"}, context.temp_allocator), "https://h/videoplayback?n=ab%2Bc#f")
	testing.expect_value(t, urlq_remove("https://h/p?a=1", []string{"a"}, context.temp_allocator), "https://h/p")
	testing.expect(t, urlq_has("https://h/p?flag&b=2", "flag"), "flag missing")
	pairs := urlq_pairs("s=AB%3D%3DC&sp=sig&url=https%3A%2F%2Fh%2Fv%3Fa%3D1", context.temp_allocator)
	testing.expect_value(t, pairs[0][0], "s")
	testing.expect_value(t, pairs[0][1], "AB==C")
	testing.expect_value(t, pairs[2][1], "https://h/v?a=1")
}

@(test)
test_page_data_from_json_message :: proc(t: ^testing.T) {
	page, ok := page_data_from_json("{\"videoId\":\"jNQXAC9IVRw\",\"sts\":\"20739\",\"loggedIn\":\"false\",\"sessionIndex\":0,\"client\":\"{\\\"clientName\\\":\\\"WEB\\\",\\\"remoteHost\\\":\\\"1.2.3.4\\\",\\\"visitorData\\\":\\\"V\\\"}\",\"playerResponse\":null,\"extra\":1}", context.temp_allocator)
	testing.expect(t, ok, "page parse failed")
	sts, has_sts := page.sts.(u32)
	testing.expect(t, has_sts && sts == 20739, "sts mismatch")
	logged_in, has_logged := page.logged_in.(bool)
	testing.expect(t, has_logged && !logged_in, "logged_in mismatch")
	session, has_session := page.session_index.(u32)
	testing.expect(t, has_session && session == 0, "session mismatch")
	remote, _ := client_field(page, "remoteHost", context.temp_allocator)
	testing.expect_value(t, remote, "1.2.3.4")
	_, has_nope := client_field(page, "nope", context.temp_allocator)
	testing.expect(t, !has_nope, "unexpected nope field")
	id, _ := page_video_id(page, context.temp_allocator)
	testing.expect_value(t, id, "jNQXAC9IVRw")

	page2, ok2 := page_data_from_json("{\"client\":{\"browserName\":\"Edge\"},\"pageUrl\":\"https://www.youtube.com/shorts/abcdefghijk\"}", context.temp_allocator)
	testing.expect(t, ok2, "page2 parse failed")
	browser, _ := client_field(page2, "browserName", context.temp_allocator)
	testing.expect_value(t, browser, "Edge")
	id2, _ := page_video_id(page2, context.temp_allocator)
	testing.expect_value(t, id2, "abcdefghijk")
}

@(test)
test_page_data_from_watch_html :: proc(t: ^testing.T) {
	html := "<script>ytcfg.set({\"INNERTUBE_CONTEXT\":{\"client\":{\"hl\":\"en\",\"visitorData\":\"V1\",\"remoteHost\":\"9.9.9.9\"},\"user\":{}},\"LOGGED_IN\":false,\"PLAYER_JS_URL\":\"\\/s\\/player\\/0229cd64\\/player_es6.vflset\\/en_US\\/base.js\",\"STS\":20739,\"VISITOR_DATA\":\"V1\",\"SESSION_INDEX\":\"0\",\"DATASYNC_ID\":\"x||\"});</script><script>var ytInitialPlayerResponse = {\"videoDetails\":{\"videoId\":\"jNQXAC9IVRw\",\"title\":\"Me at the {zoo}\\\"\"}};var x;</script>"
	page := page_data_from_watch_html(html, "https://www.youtube.com/watch?v=jNQXAC9IVRw", context.temp_allocator)
	testing.expect_value(t, page.video_id, "jNQXAC9IVRw")
	testing.expect_value(t, page.title, "Me at the {zoo}\"")
	testing.expect_value(t, page.player_url, "/s/player/0229cd64/player_es6.vflset/en_US/base.js")
	sts, _ := page.sts.(u32)
	testing.expect_value(t, sts, u32(20739))
	testing.expect_value(t, page.visitor_data, "V1")
	logged_in, _ := page.logged_in.(bool)
	testing.expect(t, !logged_in, "logged_in should be false")
	testing.expect_value(t, page.datasync_id, "x||")
	remote, _ := client_field(page, "remoteHost", context.temp_allocator)
	testing.expect_value(t, remote, "9.9.9.9")
	testing.expect(t, len(page.player_response) > 0, "player response missing")
	response, ok := parse_player_response(page.player_response, context.temp_allocator)
	testing.expect(t, ok, "player response parse failed")
	testing.expect_value(t, response.title, "Me at the {zoo}\"")
}

RESPONSE_SAMPLE :: "{\n" +
	"\"responseContext\": {\"visitorData\": \"VIS\", \"mainAppWebResponseContext\": {\"loggedOut\": true}},\n" +
	"\"playabilityStatus\": {\"status\": \"OK\"},\n" +
	"\"videoDetails\": {\"videoId\": \"jNQXAC9IVRw\", \"title\": \"Me at the zoo\", \"lengthSeconds\": \"19\"},\n" +
	"\"streamingData\": {\n" +
	"\"formats\": [{\"itag\": 18, \"url\": \"https://h/videoplayback?itag=18&n=NNN&sig=X\", \"fps\": 30, \"contentLength\": \"791997\", \"mimeType\": \"video/mp4\", \"width\": 640, \"height\": 360, \"bitrate\": 500000}],\n" +
	"\"adaptiveFormats\": [\n" +
	"{\"itag\": 137, \"signatureCipher\": \"s=SSS%3D&sp=sig&url=https%3A%2F%2Fh%2Fvideoplayback%3Fitag%3D137%26n%3DNNN\", \"initRange\": {\"start\": \"0\", \"end\": \"740\"}, \"indexRange\": {\"start\": \"741\", \"end\": \"900\"}, \"contentLength\": \"1000\", \"approxDurationMs\": \"19000\", \"fps\": 30},\n" +
	"{\"itag\": 140, \"url\": \"https://h/videoplayback?itag=140\", \"isDrc\": true},\n" +
	"{\"itag\": 140, \"url\": \"https://h/videoplayback?itag=140&b\", \"audioTrack\": {\"audioIsDefault\": false}},\n" +
	"{\"itag\": 251}\n" +
	"],\n" +
	"\"hlsManifestUrl\": \"https://m/hls\"\n" +
	"},\n" +
	"\"captions\": {\"playerCaptionsTracklistRenderer\": {\"captionTracks\": [\n" +
	"{\"baseUrl\": \"https://www.youtube.com/api/timedtext?v=x&lang=en\", \"languageCode\": \"en\"},\n" +
	"{\"baseUrl\": \"https://www.youtube.com/api/timedtext?v=x&lang=en&kind=asr\", \"languageCode\": \"en\", \"kind\": \"asr\"}\n" +
	"]}}\n" +
	"}"

@(test)
test_response_parsing :: proc(t: ^testing.T) {
	r, ok := parse_player_response(RESPONSE_SAMPLE, context.temp_allocator)
	testing.expect(t, ok, "response parse failed")
	testing.expect_value(t, r.video_id, "jNQXAC9IVRw")
	testing.expect_value(t, r.title, "Me at the zoo")
	length, _ := r.length_seconds.(u64)
	testing.expect_value(t, length, u64(19))
	testing.expect_value(t, r.status, "OK")
	testing.expect_value(t, r.visitor_data, "VIS")
	logged_out, _ := r.logged_out.(bool)
	testing.expect(t, logged_out, "logged_out should be true")
	testing.expect_value(t, r.hls_manifest_url, "https://m/hls")
	testing.expect_value(t, len(r.formats), 5)
	testing.expect(t, format_signed(r.formats[0]) && len(r.formats[0].s) == 0, "format 18 signed")
	content_length, _ := r.formats[0].content_length.(u64)
	testing.expect_value(t, content_length, u64(791997))
	testing.expect_value(t, r.formats[0].width, u32(640))
	testing.expect_value(t, r.formats[0].height, u32(360))
	testing.expect_value(t, r.formats[0].bitrate, u32(500000))
	f137 := r.formats[1]
	testing.expect_value(t, f137.s, "SSS=")
	testing.expect_value(t, f137.sp, "sig")
	testing.expect_value(t, f137.url, "https://h/videoplayback?itag=137&n=NNN")
	testing.expect(t, !format_signed(f137), "format 137 unsigned")
	init_range, _ := f137.init_range.(Obj_Range)
	testing.expect_value(t, init_range.start, u64(0))
	testing.expect_value(t, init_range.end, u64(740))
	index_range, _ := f137.index_range.(Obj_Range)
	testing.expect_value(t, index_range.start, u64(741))
	testing.expect_value(t, index_range.end, u64(900))
	duration, _ := f137.approx_duration_ms.(u64)
	testing.expect_value(t, duration, u64(19000))
	testing.expect_value(t, r.formats[2].itag, u32(182))
	testing.expect(t, r.formats[2].is_drc, "DRC flag")
	audio_default, _ := r.formats[3].audio_default.(bool)
	testing.expect(t, !audio_default, "audio default false")
	testing.expect_value(t, len(r.formats[4].url), 0)
	testing.expect_value(t, len(r.captions), 2)
	testing.expect_value(t, r.captions[1].kind, "asr")
}

@(test)
test_response_wrapped_and_bad :: proc(t: ^testing.T) {
	wrapped := concatenate_free(t, "{\"playerResponse\": ", RESPONSE_SAMPLE, "}")
	r, ok := parse_player_response(wrapped, context.temp_allocator)
	testing.expect(t, ok, "wrapped parse failed")
	testing.expect_value(t, len(r.formats), 5)
	_, bad1 := parse_player_response("[1]", context.temp_allocator)
	testing.expect(t, !bad1, "array should fail")
	_, bad2 := parse_player_response("nope", context.temp_allocator)
	testing.expect(t, !bad2, "nope should fail")
	empty, ok3 := parse_player_response("{\"playabilityStatus\":{\"status\":\"LOGIN_REQUIRED\",\"reason\":\"Sign in\"}}", context.temp_allocator)
	testing.expect(t, ok3, "empty parse failed")
	testing.expect_value(t, len(empty.formats), 0)
	testing.expect_value(t, empty.reason, "Sign in")
}

concatenate_free :: proc(t: ^testing.T, a: string, b: string, c: string) -> string {
	out, err := strings.concatenate([]string{a, b, c}, context.temp_allocator)
	testing.expect(t, err == nil, "concat failed")
	return out
}