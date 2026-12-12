package youtube

import "base:runtime"
import "core:strings"

// The player JavaScript (base.js): its id, the download URL and the STS.
// Port of crates/fdm-youtube/src/player.rs (no on-disk cache here; the
// resolve layer owns caching).

BASE_JS_URL :: "https://www.youtube.com/s/player/%s/player_ias.vflset/en_US/base.js"
YOUTUBE_ORIGIN :: "https://www.youtube.com"

player_url_for_id :: proc(id: string, origin: string, allocator: runtime.Allocator) -> string {
	base := origin
	if len(base) == 0 {
		base = YOUTUBE_ORIGIN
	}
	b := strings.builder_make(allocator)
	strings.write_string(&b, base)
	strings.write_string(&b, "/s/player/")
	strings.write_string(&b, id)
	strings.write_string(&b, "/player_ias.vflset/en_US/base.js")
	return strings.to_string(b)
}

player_is_id_char :: proc "contextless" (c: byte) -> bool {
	return is_alpha_byte(c) || is_digit_byte(c) || c == '_' || c == '-'
}

player_is_word :: proc "contextless" (s: string) -> bool {
	if len(s) == 0 {
		return false
	}
	for i in 0 ..< len(s) {
		if !is_word_byte(s[i]) {
			return false
		}
	}
	return true
}

// player_id_from_url extracts the player id from a player URL.
player_id_from_url :: proc(url: string) -> (string, bool) {
	for marker_index in 0 ..< 2 {
		marker := "/s/player/"
		legacy := false
		if marker_index == 1 {
			marker = "/yts/jsbin/player_"
			legacy = true
		}
		from := 0
		for from < len(url) {
			rel := strings.index(url[from:], marker)
			if rel < 0 {
				break
			}
			start := from + rel + len(marker)
			from = start
			rest := url[start:]
			if legacy {
				dash := -1
				for i in 0 ..< len(rest) {
					if !(is_alpha_byte(rest[i]) || is_digit_byte(rest[i]) || rest[i] == '_') {
						dash = i
						break
					}
				}
				if dash <= 0 || rest[dash] != '-' {
					continue
				}
				rest = rest[dash + 1:]
			}
			id_len := 0
			for id_len < len(rest) && player_is_id_char(rest[id_len]) {
				id_len += 1
			}
			if id_len < 8 || id_len > 9 {
				continue
			}
			id := rest[:id_len]
			tail := rest[id_len:]
			if strings.has_prefix(tail, "/player_") {
				seg_full := tail[len("/player_"):]
				seg_end := strings.index_byte(seg_full, '/')
				seg := seg_full
				if seg_end >= 0 {
					seg = seg_full[:seg_end]
				}
				dot := strings.index_byte(seg, '.')
				if dot >= 0 && player_is_word(seg[:dot]) && player_is_word(seg[dot + 1:]) {
					tail = seg_full[len(seg):]
				}
			}
			if len(tail) == 0 || tail[0] != '/' {
				continue
			}
			after_slash := tail[1:]
			seg_end := strings.index_byte(after_slash, '/')
			seg := after_slash
			if seg_end >= 0 {
				seg = after_slash[:seg_end]
			}
			if !player_is_word(seg) {
				continue
			}
			after_seg := after_slash[len(seg):]
			if !strings.has_prefix(after_seg, "/base.js") {
				continue
			}
			after := after_seg[len("/base.js"):]
			if len(after) > 0 && is_word_byte(after[0]) {
				continue
			}
			return id, true
		}
	}
	return "", false
}

// sts_from_js finds the signature timestamp in a player.
sts_from_js :: proc(js: string) -> (u32, bool) {
	keys := [2]string{"signatureTimestamp", "sts"}
	for key_index in 0 ..< 2 {
		key := keys[key_index]
		from := 0
		for from < len(js) {
			rel := strings.index(js[from:], key)
			if rel < 0 {
				break
			}
			at := from + rel
			from = at + len(key)
			if at > 0 && is_word_byte(js[at - 1]) {
				continue
			}
			j := at + len(key)
			if j < len(js) && js[j] == '"' {
				j += 1
			}
			if j >= len(js) || (js[j] != ':' && js[j] != '=') {
				continue
			}
			j += 1
			for j < len(js) && is_space_byte(js[j]) {
				j += 1
			}
			if j < len(js) && js[j] == '"' {
				j += 1
			}
			if value, ok := sts_digits_at(js, j); ok {
				return value, true
			}
		}
	}
	return sts_second_form(js)
}

is_space_byte :: proc "contextless" (c: byte) -> bool {
	return c == ' ' || c == '\t' || c == '\n' || c == '\r'
}

sts_digits_at :: proc "contextless" (js: string, i: int) -> (u32, bool) {
	if i >= len(js) {
		return 0, false
	}
	end := i
	for end < len(js) && is_digit_byte(js[end]) {
		end += 1
	}
	if end - i < 5 {
		return 0, false
	}
	if end < len(js) && is_word_byte(js[end]) {
		return 0, false
	}
	return parse_u32_str(js[i:end])
}

sts_second_form :: proc(js: string) -> (u32, bool) {
	from := 0
	for from < len(js) {
		rel := strings.index(js[from:], "(\"STS\"")
		if rel < 0 {
			break
		}
		at := from + rel
		from = at + 1
		window_start := 0
		for i := at - 1; i >= 0; i -= 1 {
			if js[i] == '{' || js[i] == '}' {
				window_start = i + 1
				break
			}
		}
		search := window_start
		for search < at {
			vrel := strings.index(js[search:at], "var ")
			if vrel < 0 {
				break
			}
			p := search + vrel
			search = p + 4
			if p > 0 && is_word_byte(js[p - 1]) {
				continue
			}
			j := skip_js_space(js, p + 3)
			name_start := j
			for j < len(js) && is_word_byte(js[j]) {
				j += 1
			}
			if j == name_start || j >= len(js) || js[j] != '=' {
				continue
			}
			j = skip_js_space(js, j + 1)
			value, ok := sts_digits_at(js, j)
			if !ok {
				continue
			}
			digit_end := j
			for digit_end < len(js) && is_digit_byte(js[digit_end]) {
				digit_end += 1
			}
			if digit_end < len(js) && js[digit_end] == ';' && digit_end + 1 < at {
				return value, true
			}
		}
	}
	return 0, false
}

// fetch_player_js downloads a player and checks it is one.
fetch_player_js :: proc(url: string, user_agent: string, allocator: runtime.Allocator) -> (string, Youtube_Error) {
	req := Http_Fetch{url = url, method = .GET, user_agent = user_agent, limit = 32 << 20}
	text, err := fetch_text(req, allocator)
	if err != .None {
		return "", err
	}
	if !strings.contains(text, "_yt_player") {
		delete(text, allocator)
		return "", .Player_Scan
	}
	return text, .None
}

// current_player_id reads the current player id from /iframe_api.
current_player_id :: proc(origin: string, allocator: runtime.Allocator) -> (string, Youtube_Error) {
	base := origin
	if len(base) == 0 {
		base = YOUTUBE_ORIGIN
	}
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, base)
	strings.write_string(&b, "/iframe_api")
	url := strings.to_string(b)
	req := Http_Fetch{url = url, method = .GET, limit = 1 << 20}
	text, err := fetch_text(req, context.temp_allocator)
	if err != .None {
		return "", err
	}
	cleaned, _ := strings.replace_all(text, "\\/", "/", context.temp_allocator)
	marker := "/s/player/"
	found := strings.index(cleaned, marker)
	if found < 0 {
		return "", .No_Player
	}
	rest := cleaned[found + len(marker):]
	id_len := 0
	for id_len < len(rest) && player_is_id_char(rest[id_len]) {
		id_len += 1
	}
	if id_len < 8 || id_len > 9 {
		return "", .No_Player
	}
	return clone_str(rest[:id_len], allocator), .None
}