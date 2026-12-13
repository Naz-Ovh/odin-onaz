package youtube

import "base:runtime"
import http "onaz:net/http"
import "core:strings"

// IDM's own player requests when the page gave nothing usable: the
// 12-entry client table, the step order, the body templates T1-T3 and
// the header template. Port of crates/fdm-youtube/src/innertube.rs.

Kind :: enum {
	Player,
	Embed_Page,
	Tv_Page,
	Hls,
	End,
}

Ua_Kind :: enum {
	Browser,
	Cobalt,
	Visionos,
	Quest,
	Safari,
}

UA_COBALT :: "Mozilla/5.0 (ChromiumStylePlatform) Cobalt/Version"
UA_VISIONOS :: "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"
UA_QUEST_TEMPLATE :: "com.google.android.apps.youtube.vr.oculus/%s (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip"
UA_SAFARI :: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/15.5 Safari/605.1.15,gzip(gfe)"

PLAYER_PATH :: "/youtubei/v1/player?prettyPrint=false"

FLAG_TV_CONTEXT :: u8(0x01)
FLAG_NEEDS_TV :: u8(0x02)
FLAG_BROWSER :: u8(0x04)
FLAG_COOKIES :: u8(0x08)
FLAG_MARK :: u8(0x10)
FLAG_LOGGED_IN :: u8(0x40)
FLAG_DISABLED :: u8(0x80)

Client_Row :: struct {
	flags:        u8,
	kind:         Kind,
	template:     string,
	ua:           Ua_Kind,
	name:         string,
	id:           string,
	version:      string,
	os_name:      string,
	os_version:   string,
	device_make:  string,
	device_model: string,
}

make_client :: proc "contextless" (flags: u8, kind: Kind, template: string, ua: Ua_Kind, name: string, id: string, version: string, os_name: string, os_version: string, device_make: string, device_model: string) -> Client_Row {
	return Client_Row{
		flags = flags,
		kind = kind,
		template = template,
		ua = ua,
		name = name,
		id = id,
		version = version,
		os_name = os_name,
		os_version = os_version,
		device_make = device_make,
		device_model = device_model,
	}
}

T1 :: "{\"videoId\":\"%{vid}\",\"context\":{\"client\":{\"userAgent\":\"%{uag}\",\"clientName\":\"%{cln}\",\"clientVersion\":\"%{clv}\",%[\"osName\":\"%{osn}\",]%%[\"osVersion\":\"%{osv}\",]%%[\"deviceMake\":\"%{dmk}\",]%%[\"deviceModel\":\"%{dmd}\",]%%[\"visitorData\":\"%{vis}\",]%%[\"deviceExperimentId\":\"%{exp}\",]%%[\"rolloutToken\":\"%{rol}\",]%%[\"androidSdkVersion\":%{asv},]%\"clientFormFactor\":\"UNKNOWN_FORM_FACTOR\",\"screenPixelDensity\":1,\"screenDensityFloat\":1.0,\"timeZone\":\"%{tzn}\",\"utcOffsetMinutes\":%{tzo},\"hl\":\"en\"}},\"playbackContext\":{\"contentPlaybackContext\":{\"html5Preference\":\"HTML5_PREF_WANTS\",\"signatureTimestamp\":%{sts}}},\"contentCheckOk\":true,\"racyCheckOk\":true}"

T2 :: "{\"videoId\":\"%{vid}\",%[\"serializedThirdPartyEmbedConfig\":\"{\\\"enc\\\":\\\"%{eec}\\\"}\",]%%[\"serviceIntegrityDimensions\":{\"poToken\":\"%{pot}\"},]%\"contentCheckOk\":true,\"racyCheckOk\":true,\"context\":{\"client\":{\"remoteHost\":\"%{rmh}\",\"userAgent\":\"%{uag}\",\"browserName\":\"%{brn}\",\"browserVersion\":\"%{brv}\",\"clientName\":\"%{cln}\",\"clientVersion\":\"%{clv}\",\"osName\":\"%{osn}\",\"osVersion\":\"%{osv}\",\"deviceMake\":\"%{dmk}\",\"deviceModel\":\"%{dmd}\",\"visitorData\":\"%{vis}\",\"deviceExperimentId\":\"%{exp}\",\"rolloutToken\":\"%{rol}\",\"originalUrl\":\"%{ref}\",\"platform\":\"DESKTOP\",\"clientFormFactor\":\"UNKNOWN_FORM_FACTOR\",\"screenPixelDensity\":1,\"screenDensityFloat\":1.0,\"userInterfaceTheme\":\"USER_INTERFACE_THEME_LIGHT\",\"acceptHeader\":\"text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8\",\"timeZone\":\"%{tzn}\",\"utcOffsetMinutes\":%{tzo},\"gl\":\"US\",\"hl\":\"en\"},\"user\":{\"lockedSafetyMode\":false},\"request\":{\"useSsl\":true},\"thirdParty\":{\"embedUrl\":\"https://www.google.com/\",\"embeddedPlayerContext\":{%[\"embeddedPlayerEncryptedContext\":\"%{epc}\",]%\"ancestorOriginsSupported\":false}}},\"playbackContext\":{\"contentPlaybackContext\":{%[\"encryptedHostFlags\":\"%{ehf}\",]%\"signatureTimestamp\":%{sts},\"html5Preference\":\"HTML5_PREF_WANTS\"},\"devicePlaybackCapabilities\":{\"supportsVp9Encoding\":true,\"supportXhr\":false}}}"

// The stray `},}` after "user" is IDM's original T3 bytes (fdm rea/youtube.md, T3); keep it.
T3 :: "{\"videoId\":\"%{vid}\",\"context\":{\"client\":{\"userAgent\":\"%{uag}\",\"clientName\":\"%{cln}\",\"clientVersion\":\"%{clv}\",\"osVersion\":\"%{osv}\",\"deviceMake\":\"%{dmk}\",\"deviceModel\":\"%{dmd}\",\"visitorData\":\"%{vis}\",\"deviceExperimentId\":\"%{exp}\",\"rolloutToken\":\"%{rol}\",\"originalUrl\":\"https://www.youtube.com/tv\",\"theme\":\"CLASSIC\",\"platform\":\"DESKTOP\",\"clientFormFactor\":\"UNKNOWN_FORM_FACTOR\",\"screenPixelDensity\":1,\"screenDensityFloat\":1.0,\"webpSupport\":false,\"configInfo\":{},\"tvAppInfo\":{\"appQuality\":\"TV_APP_QUALITY_FULL_ANIMATION\"},\"timeZone\":\"%{tzn}\",\"gl\":\"US\",\"hl\":\"en\"},\"user\":{\"lockedSafetyMode\":false},},\"playbackContext\":{\"contentPlaybackContext\":{\"html5Preference\":\"HTML5_PREF_WANTS\",\"signatureTimestamp\":%{sts}}},\"contentCheckOk\":true,\"racyCheckOk\":true}"

HEADERS_TEMPLATE :: "%[Authorization: %{aut}\r\n]%%[Referer: %{ref}\r\n]%Sec-Fetch-Mode: navigate\r\nX-Origin: %{ori}\r\nX-Youtube-Client-Name: %{clc}\r\nX-Youtube-Client-Version: %{clv}\r\n%[X-Youtube-Bootstrap-Logged-In: %{log}\r\n]%%[X-Goog-AuthUser: %{usr}\r\n]%%[X-Goog-PageId: %{pid}\r\n]%%[X-Goog-Visitor-Id: %{vis}\r\n]%"

CLIENTS := []Client_Row{
	make_client(0x5c, .Player, T1, .Browser, "WEB_CREATOR", "62", "1.20260708.06.00", "Windows", "10.0", "", ""),
	make_client(0x0c, .Embed_Page, "", .Browser, "WEB_EMBEDDED_PLAYER", "", "", "", "", "", ""),
	make_client(0x1c, .Player, T2, .Browser, "WEB_EMBEDDED_PLAYER", "56", "2.20260918.01.00", "Windows", "10.0", "", ""),
	make_client(0x8d, .Player, T1, .Cobalt, "TVHTML5", "7", "5.20260114", "", "", "", ""),
	make_client(0x00, .Player, T1, .Visionos, "VISIONOS", "101", "1.02", "visionOS", "26.5.23O471", "Apple", "RealityDevice17,1"),
	make_client(0x88, .Player, T1, .Quest, "ANDROID_VR", "28", "1.65.12", "Android", "12L", "Oculus", "Quest 3"),
	make_client(0x83, .Player, T3, .Cobalt, "TVHTML5", "7", "7.20260114.12.00", "", "", "", ""),
	make_client(0x81, .Tv_Page, "", .Cobalt, "TVHTML5", "", "", "", "", "", ""),
	make_client(0x83, .Player, T3, .Cobalt, "TVHTML5", "7", "7.20260114.12.00", "", "", "", ""),
	make_client(0x08, .Player, T1, .Safari, "WEB", "1", "2.20260918.00.00", "", "", "", ""),
	make_client(0x00, .Hls, "", .Safari, "WEB", "", "", "", "", "", ""),
	make_client(0x00, .End, "", .Browser, "", "", "", "", "", "", ""),
}

// next_step picks IDM's next client entry.
next_step_calc :: proc(step_in: int, mask: u32, logged_in: bool, tv_ready: bool) -> (index: int, next: int, ok: bool) {
	skip: u8 = FLAG_DISABLED
	if !logged_in {
		skip |= FLAG_LOGGED_IN
	}
	step := step_in
	for {
		i := 0
		if mask == 0 {
			for {
				i = step
				step += 1
				if i >= len(CLIENTS) || CLIENTS[i].flags & skip == 0 {
					break
				}
			}
		} else {
			for {
				i = step
				step += 1
				if (i < 32 && mask & (1 << uint(i)) != 0) || step >= 10 {
					break
				}
			}
		}
		if i >= len(CLIENTS) || CLIENTS[i].kind == .End {
			return 0, step, false
		}
		if !tv_ready && CLIENTS[i].flags & FLAG_NEEDS_TV != 0 {
			continue
		}
		return i, step, true
	}
}

// Var_Pair is one template variable (has=false means unset).
Var_Pair :: struct {
	name:  string,
	value: string,
	has:   bool,
}

var_lookup :: proc(vars: []Var_Pair, name: string) -> (string, bool) {
	for pair in vars {
		if pair.name == name && pair.has && len(pair.value) > 0 {
			return pair.value, true
		}
	}
	return "", false
}

json_escape_into :: proc(b: ^strings.Builder, value: string) {
	hex := "0123456789abcdef"
	for i in 0 ..< len(value) {
		c := value[i]
		switch c {
		case '"':
			strings.write_string(b, "\\\"")
		case '\\':
			strings.write_string(b, "\\\\")
		case '\n':
			strings.write_string(b, "\\n")
		case '\r':
			strings.write_string(b, "\\r")
		case '\t':
			strings.write_string(b, "\\t")
		case:
			if c < 0x20 {
				strings.write_string(b, "\\u00")
				strings.write_byte(b, hex[c >> 4])
				strings.write_byte(b, hex[c & 15])
			} else {
				strings.write_byte(b, c)
			}
		}
	}
}

write_var_value :: proc(b: ^strings.Builder, vars: []Var_Pair, name: string, as_json: bool) -> bool {
	value, found := var_lookup(vars, name)
	if !found {
		return false
	}
	if as_json {
		json_escape_into(b, value)
	} else {
		strings.write_string(b, value)
	}
	return true
}

// expand_template runs IDM's template engine: %{xxx} is a variable,
// %[ ... ]% an optional section dropped when a variable inside is unset.
expand_template :: proc(template: string, vars: []Var_Pair, as_json: bool, allocator: runtime.Allocator) -> string {
	b := strings.builder_make(allocator)
	rest := template
	for len(rest) > 0 {
		if strings.has_prefix(rest, "%[") {
			body := rest[2:]
			end := strings.index(body, "]%")
			if end < 0 {
				strings.write_string(&b, rest)
				break
			}
			section := body[:end]
			section_b := strings.builder_make(context.temp_allocator)
			section_ok := true
			s := section
			for len(s) > 0 {
				if strings.has_prefix(s, "%{") {
					close_rel := strings.index_byte(s[2:], '}')
					if close_rel < 0 {
						strings.write_byte(&section_b, s[0])
						s = s[1:]
						continue
					}
					name := s[2:2 + close_rel]
					if !write_var_value(&section_b, vars, name, as_json) {
						section_ok = false
					}
					s = s[2 + close_rel + 1:]
				} else {
					strings.write_byte(&section_b, s[0])
					s = s[1:]
				}
			}
			if section_ok {
				strings.write_string(&b, strings.to_string(section_b))
			}
			rest = body[end + 2:]
		} else if strings.has_prefix(rest, "%{") {
			close_rel := strings.index_byte(rest[2:], '}')
			if close_rel < 0 {
				strings.write_string(&b, rest)
				break
			}
			name := rest[2:2 + close_rel]
			write_var_value(&b, vars, name, as_json)
			rest = rest[2 + close_rel + 1:]
		} else {
			strings.write_byte(&b, rest[0])
			rest = rest[1:]
		}
	}
	return strings.to_string(b)
}

// innertube_headers expands HEADERS_TEMPLATE into header pairs.
innertube_headers :: proc(vars: []Var_Pair, allocator: runtime.Allocator) -> []http.Header {
	text := expand_template(HEADERS_TEMPLATE, vars, false, context.temp_allocator)
	headers := make([dynamic]http.Header, 0, allocator)
	start := 0
	for start <= len(text) {
		end := len(text)
		if rel := strings.index(text[start:], "\r\n"); rel >= 0 {
			end = start + rel
		}
		line := text[start:end]
		if len(line) > 0 {
			colon := strings.index(line, ": ")
			if colon >= 0 {
				append(&headers, http.Header{
					name = clone_str(line[:colon], allocator),
					value = clone_str(line[colon + 2:], allocator),
				})
			}
		}
		if rel := strings.index(text[start:], "\r\n"); rel < 0 {
			break
		}
		start = end + 2
	}
	return headers[:]
}

quest_user_agent :: proc(version: string, allocator: runtime.Allocator) -> string {
	template := UA_QUEST_TEMPLATE
	b := strings.builder_make(allocator)
	at := strings.index(UA_QUEST_TEMPLATE, "%s")
	strings.write_string(&b, template[:at])
	strings.write_string(&b, version)
	strings.write_string(&b, template[at + 2:])
	return strings.to_string(b)
}