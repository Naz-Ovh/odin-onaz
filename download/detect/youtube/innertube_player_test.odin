package youtube

import json "core:encoding/json"
import "core:strings"
import "core:testing"

ORIGIN_FOR_TEST :: "https://www.youtube.com"

json_parse_check :: proc(text: string) -> bool {
	value, err := json.parse_string(text, .JSON, true, context.temp_allocator)
	if err != .None {
		return false
	}
	defer json.destroy_value(value, context.temp_allocator)
	return true
}

@(test)
test_itag_lookups :: proc(t: ^testing.T) {
	v, _ := itag_lookup(137)
	testing.expect_value(t, v.family, u8(1))
	testing.expect_value(t, v.res, u8(0x0e))
	testing.expect_value(t, v.rank, u8(0x37))
	testing.expect_value(t, v.container, "MP4")
	testing.expect_value(t, v.label, "1080p HD")
	testing.expect(t, v.pair && !v.drm && itag_is_adaptive(v) && !itag_is_audio(v), "137 flags")
	a, _ := itag_lookup(140)
	testing.expect(t, itag_is_audio(a) && !a.pair, "140 flags")
	testing.expect_value(t, a.container, "M4A")
	testing.expect_value(t, a.label, "medium")
	testing.expect_value(t, a.fps_or_alias, u16(182))
	row303, _ := itag_lookup(303)
	testing.expect_value(t, row303.fps_or_alias, u16(60))
	row248, _ := itag_lookup(248)
	testing.expect_value(t, row248.container, "MKV")
	row161, _ := itag_lookup(161)
	testing.expect(t, row161.drm, "161 drm")
	row18, _ := itag_lookup(18)
	testing.expect(t, !itag_is_adaptive(row18), "18 not adaptive")
	_, ok0 := itag_lookup(0)
	testing.expect(t, !ok0, "0 unknown")
	_, ok1 := itag_lookup(1)
	testing.expect(t, !ok1, "1 unknown")
	_, ok_limit := itag_lookup(0x370)
	testing.expect(t, !ok_limit, "limit unknown")
	_, ok_max := itag_lookup(max(u32))
	testing.expect(t, !ok_max, "max unknown")
	_, ok999 := itag_lookup(999)
	testing.expect(t, !ok999, "999 unknown")
	testing.expect_value(t, len(ITAG_TABLE), 169)
}

chain_itags :: proc(itag: u32) -> []u16 {
	row, _ := itag_lookup(itag)
	chain := itag_audio_chain(row, context.temp_allocator)
	out := make([]u16, len(chain), context.temp_allocator)
	for entry, i in chain {
		out[i] = entry.itag
	}
	return out
}

expect_chain :: proc(t: ^testing.T, itag: u32, want: []u16) {
	got := chain_itags(itag)
	testing.expect_value(t, len(got), len(want))
	for value, i in got {
		if i < len(want) {
			testing.expect_value(t, value, want[i])
		}
	}
}

@(test)
test_itag_audio_chains :: proc(t: ^testing.T) {
	expect_chain(t, 160, []u16{182, 140, 181, 139, 599})
	expect_chain(t, 228, []u16{140, 181, 139, 599})
	expect_chain(t, 270, []u16{234, 233, 139, 599})
	expect_chain(t, 142, []u16{352, 351, 350, 150, 149, 148})
	expect_chain(t, 137, []u16{172, 188, 251, 187, 186, 171, 185, 250, 184, 249, 600, 183, 141, 182, 140, 181, 139, 599})
	got266 := chain_itags(266)
	testing.expect_value(t, len(got266), 25)
	testing.expect_value(t, got266[0], u16(328))
	testing.expect_value(t, got266[7], u16(172))
}

expect_player_id :: proc(t: ^testing.T, url: string, want: string) {
	got, ok := player_id_from_url(url)
	if len(want) == 0 {
		testing.expect(t, !ok, "expected no player id")
		return
	}
	testing.expect(t, ok, "expected player id")
	testing.expect_value(t, got, want)
}

@(test)
test_player_ids :: proc(t: ^testing.T) {
	expect_player_id(t, "/s/player/0229cd64/player_es6.vflset/bn_BD/base.js", "0229cd64")
	expect_player_id(t, "https://www.youtube.com/s/player/74edf1a3/player_ias.vflset/en_US/base.js", "74edf1a3")
	expect_player_id(t, "/s/player/abcdefgh/tv-player-ias.vflset/base.js", "")
	expect_player_id(t, "/s/player/abcdefgh/www-widgetapi.vflset/www-widgetapi.js", "")
	expect_player_id(t, "/s/player/abc/x/base.js", "")
	expect_player_id(t, "//s.ytimg.com/yts/jsbin/player_ias-vfl12345/en_US/base.js", "vfl12345")
	expect_player_id(t, "/s/player/0229cd64/x/base.json", "")
	testing.expect_value(t, player_url_for_id("0229cd64", "", context.temp_allocator), "https://www.youtube.com/s/player/0229cd64/player_ias.vflset/en_US/base.js")
}

expect_sts_value :: proc(t: ^testing.T, js: string, want: u32) {
	got, ok := sts_from_js(js)
	testing.expect(t, ok, "expected sts")
	testing.expect_value(t, got, want)
}

@(test)
test_sts_from_js :: proc(t: ^testing.T) {
	expect_sts_value(t, "a,signatureTimestamp:20739,b", 20739)
	expect_sts_value(t, "{\"sts\":20111}", 20111)
	expect_sts_value(t, "x.sts=\"19999\"", 19999)
	expect_sts_value(t, "{var Qx=20512;foo(1);z.set(\"STS\",Qx)}", 20512)
	_, ok1 := sts_from_js("x.sts = 19999")
	testing.expect(t, !ok1, "spaced sts should fail")
	_, ok2 := sts_from_js("xsts:20739")
	testing.expect(t, !ok2, "xsts should fail")
	_, ok3 := sts_from_js("sts:1234")
	testing.expect(t, !ok3, "short sts should fail")
	_, ok4 := sts_from_js("sts:123456x")
	testing.expect(t, !ok4, "trailing word sts should fail")
	_, ok5 := sts_from_js("{var Qx=20512;}foo(\"STS\")")
	testing.expect(t, !ok5, "brace sts should fail")
}

innertube_order :: proc(mask: u32, logged_in: bool, tv_ready: bool) -> []int {
	steps := make([dynamic]int, 0, context.temp_allocator)
	step := 0
	for {
		index, next, ok := next_step_calc(step, mask, logged_in, tv_ready)
		if !ok {
			break
		}
		append(&steps, index)
		step = next
	}
	return steps[:]
}

expect_order :: proc(t: ^testing.T, got: []int, want: []int) {
	testing.expect_value(t, len(got), len(want))
	for value, i in got {
		if i < len(want) {
			testing.expect_value(t, value, want[i])
		}
	}
}

@(test)
test_innertube_steps :: proc(t: ^testing.T) {
	expect_order(t, innertube_order(0, false, false), []int{1, 2, 4, 9, 10})
	expect_order(t, innertube_order(0, true, false), []int{0, 1, 2, 4, 9, 10})
	expect_order(t, innertube_order(1 << 5, false, false), []int{5, 9, 10})
	expect_order(t, innertube_order((1 << 6) | (1 << 7) | (1 << 8), false, false), []int{7, 9, 10})
	expect_order(t, innertube_order((1 << 6) | (1 << 7) | (1 << 8), false, true), []int{6, 7, 8, 9, 10})
	testing.expect_value(t, CLIENTS[4].name, "VISIONOS")
	testing.expect_value(t, CLIENTS[9].ua, Ua_Kind.Safari)
}

test_var :: proc(name: string, value: string) -> Var_Pair {
	return Var_Pair{name = name, value = value, has = len(value) > 0}
}

@(test)
test_innertube_templates :: proc(t: ^testing.T) {
	vars := []Var_Pair{
		test_var("vid", "ID"),
		test_var("uag", "U\"A"),
		test_var("cln", "VISIONOS"),
		test_var("clv", "1.02"),
		test_var("osn", "visionOS"),
		test_var("vis", ""),
		test_var("tzn", "UTC"),
		test_var("tzo", "0"),
		test_var("sts", "20739"),
	}
	body := expand_template(T1, vars, true, context.temp_allocator)
	testing.expect(t, strings.has_prefix(body, "{\"videoId\":\"ID\",\"context\":{\"client\":{\"userAgent\":\"U\\\"A\",\"clientName\":\"VISIONOS\",\"clientVersion\":\"1.02\",\"osName\":\"visionOS\",\"clientFormFactor\""), "T1 prefix mismatch")
	testing.expect(t, strings.contains(body, "\"signatureTimestamp\":20739}"), "sts mismatch")
	testing.expect(t, !strings.contains(body, "visitorData") && !strings.contains(body, "%"), "T1 leftovers")
	testing.expect(t, json_parse_check(body), "T1 should be valid JSON")

	t2 := expand_template(T2, vars, true, context.temp_allocator)
	testing.expect(t, json_parse_check(t2), "T2 should be valid JSON")
	testing.expect(t, !strings.contains(t2, "serializedThirdPartyEmbedConfig"), "T2 embed config should drop")
	testing.expect(t, !strings.contains(t2, "embeddedPlayerEncryptedContext"), "T2 epc should drop")

	header_vars := []Var_Pair{
		test_var("ori", ORIGIN_FOR_TEST),
		test_var("clc", "101"),
		test_var("clv", "1.02"),
		test_var("log", "false"),
		test_var("vis", "VIS"),
	}
	headers := innertube_headers(header_vars, context.temp_allocator)
	testing.expect_value(t, len(headers), 6)
	if len(headers) == 6 {
		testing.expect_value(t, headers[0].name, "Sec-Fetch-Mode")
		testing.expect_value(t, headers[0].value, "navigate")
		testing.expect_value(t, headers[1].name, "X-Origin")
		testing.expect_value(t, headers[1].value, ORIGIN_FOR_TEST)
		testing.expect_value(t, headers[2].name, "X-Youtube-Client-Name")
		testing.expect_value(t, headers[2].value, "101")
		testing.expect_value(t, headers[3].name, "X-Youtube-Client-Version")
		testing.expect_value(t, headers[3].value, "1.02")
		testing.expect_value(t, headers[4].name, "X-Youtube-Bootstrap-Logged-In")
		testing.expect_value(t, headers[4].value, "false")
		testing.expect_value(t, headers[5].name, "X-Goog-Visitor-Id")
		testing.expect_value(t, headers[5].value, "VIS")
	}
}