package detect

import "base:runtime"
import "core:encoding/base64"
import "core:encoding/json"
import "core:strings"

// Multi-site dispatch: hosts and player-slice sniffing for Facebook,
// Instagram and TikTok (X hosts live in x_handler.odin), the JSON and
// title helpers their body parsers share, the inline-DASH stream read
// Facebook/Instagram menus share, and the unified page_scripts /
// media_body entry points. Mirrors crates/fdm-service/src/video/
// detect.rs page_scripts routing (Instagram, TikTok, X, else Facebook)
// and detector manifest handling (HLS master/media, DASH choices).

FACEBOOK_REFERER :: "https://www.facebook.com/"
INSTAGRAM_REFERER :: "https://www.instagram.com/"
TIKTOK_REFERER :: "https://www.tiktok.com/"

Site_Kind :: enum {
	Unknown,
	Facebook,
	Instagram,
	TikTok,
	X,
}

is_facebook_host :: proc(host: string) -> bool {
	h := lower_owned(trim_space(host), context.temp_allocator)
	return h == "facebook.com" || strings.has_suffix(h, ".facebook.com") || h == "fb.watch" || strings.has_suffix(h, ".fb.watch")
}

is_facebook_url :: proc(url: string) -> bool {
	return is_facebook_host(url_host(url))
}

is_instagram_host :: proc(host: string) -> bool {
	h := lower_owned(trim_space(host), context.temp_allocator)
	return h == "instagram.com" || strings.has_suffix(h, ".instagram.com")
}

is_instagram_url :: proc(url: string) -> bool {
	return is_instagram_host(url_host(url))
}

is_instagram_cdn_host :: proc(host: string) -> bool {
	h := lower_owned(trim_space(host), context.temp_allocator)
	if h == "cdninstagram.com" || strings.has_suffix(h, ".cdninstagram.com") {
		return true
	}
	return strings.has_suffix(h, ".fbcdn.net") && (strings.has_prefix(h, "instagram.") || strings.contains(h, ".instagram."))
}

is_tiktok_host :: proc(host: string) -> bool {
	h := lower_owned(trim_space(host), context.temp_allocator)
	return h == "tiktok.com" || strings.has_suffix(h, ".tiktok.com")
}

is_tiktok_url :: proc(url: string) -> bool {
	return is_tiktok_host(url_host(url))
}

is_tiktok_cdn_host :: proc(host: string) -> bool {
	h := lower_owned(trim_space(host), context.temp_allocator)
	if strings.has_suffix(h, ".tiktokcdn.com") || strings.has_suffix(h, ".tiktokcdn-us.com") || strings.has_suffix(h, ".tiktokcdn-eu.com") || strings.has_suffix(h, ".tiktokv.com") || strings.has_suffix(h, ".muscdn.com") {
		return true
	}
	if strings.has_suffix(h, ".tiktok.com") {
		sub := h
		if dot := strings.index_byte(sub, '.'); dot >= 0 {
			sub = sub[:dot]
		}
		return len(sub) >= 2 && sub[0] == 'v' && sub[1] >= '0' && sub[1] <= '9'
	}
	return false
}

tiktok_video_id_from_url :: proc(url: string) -> (id: string, ok: bool) {
	if !is_tiktok_url(url) {
		return "", false
	}
	path := trim_space(url_path(url))
	for len(path) > 0 && path[len(path) - 1] == '/' {
		path = path[:len(path) - 1]
	}
	segs := make([dynamic]string, context.temp_allocator)
	defer delete(segs)
	rest := path
	for len(rest) > 0 {
		part := rest
		if slash := strings.index_byte(rest, '/'); slash >= 0 {
			part = rest[:slash]
			rest = rest[slash + 1:]
		} else {
			rest = ""
		}
		append(&segs, part)
	}
	candidate := ""
	if len(segs) == 4 && segs[0] == "" && len(segs[1]) > 1 && segs[1][0] == '@' && segs[2] == "video" {
		candidate = segs[3]
	} else if len(segs) == 3 && segs[0] == "" && (segs[1] == "video" || segs[1] == "v") {
		candidate = segs[2]
	} else if len(segs) == 4 && segs[0] == "" && segs[1] == "embed" && segs[2] == "v2" {
		candidate = segs[3]
	} else {
		return "", false
	}
	if len(candidate) < 10 || len(candidate) > 25 {
		return "", false
	}
	for i in 0 ..< len(candidate) {
		if candidate[i] < '0' || candidate[i] > '9' {
			return "", false
		}
	}
	return candidate, true
}

site_of_url :: proc(page_url: string) -> Site_Kind {
	if is_instagram_url(page_url) {
		return .Instagram
	}
	if is_tiktok_url(page_url) {
		return .TikTok
	}
	if is_x_url(page_url) {
		return .X
	}
	if is_facebook_url(page_url) {
		return .Facebook
	}
	return .Unknown
}

query_has_key :: proc(url, key: string) -> bool {
	query := url_query_of(url)
	for len(query) > 0 {
		pair := query
		if amp := strings.index_byte(query, '&'); amp >= 0 {
			pair = query[:amp]
			query = query[amp + 1:]
		} else {
			query = ""
		}
		name := pair
		if eq := strings.index_byte(pair, '='); eq >= 0 {
			name = pair[:eq]
		}
		if name == key {
			return true
		}
	}
	return false
}

query_key_value :: proc(url, key: string) -> (value: string, ok: bool) {
	query := url_query_of(url)
	for len(query) > 0 {
		pair := query
		if amp := strings.index_byte(query, '&'); amp >= 0 {
			pair = query[:amp]
			query = query[amp + 1:]
		} else {
			query = ""
		}
		if eq := strings.index_byte(pair, '='); eq >= 0 && pair[:eq] == key {
			return pair[eq + 1:], true
		}
	}
	return "", false
}

player_slice_ignores :: proc(path: string, ranged: bool, ext: string) -> bool {
	if (strings.has_prefix(path, "/v/t") || strings.has_prefix(path, "/o1/v/t")) && ranged {
		return true
	}
	return strings.has_prefix(path, "/hvideo-") && strings.has_prefix(ext, "M4")
}

facebook_ignores :: proc(url: string, ext: string) -> bool {
	host := url_host(url)
	if len(host) == 0 || !strings.has_suffix(lower_owned(host, context.temp_allocator), ".fbcdn.net") {
		return false
	}
	if is_instagram_cdn_host(host) {
		return false
	}
	return player_slice_ignores(url_path(url), query_has_key(url, "bytestart"), ext)
}

instagram_ignores :: proc(url: string, ext: string) -> bool {
	if !is_instagram_cdn_host(url_host(url)) {
		return false
	}
	return player_slice_ignores(url_path(url), query_has_key(url, "bytestart"), ext)
}

tiktok_ignores :: proc(url: string, page_url: string) -> bool {
	host := url_host(url)
	if is_tiktok_cdn_host(host) {
		return true
	}
	path := url_path(url)
	if is_tiktok_host(host) && (strings.has_prefix(path, "/video/tos/") || query_value_is(url, "mime_type", "video_mp4")) {
		return true
	}
	return len(page_url) > 0 && is_tiktok_url(page_url) && strings.has_prefix(path, "/video/tos/")
}

query_value_is :: proc(url, key, want: string) -> bool {
	v, ok := query_key_value(url, key)
	return ok && percent_decode(v, context.temp_allocator) == want
}

site_media_ignores :: proc(url: string, ext: string, page_url: string) -> bool {
	if facebook_ignores(url, ext) || instagram_ignores(url, ext) {
		return true
	}
	return tiktok_ignores(url, page_url)
}

site_json_roots :: proc(script: string, allocator := context.allocator) -> [dynamic]json.Value {
	out := make([dynamic]json.Value, allocator)
	rest := trim_space(script)
	for len(rest) > 0 {
		if strings.has_prefix(rest, "for (;;);") {
			rest = trim_space(rest[len("for (;;);"):])
			continue
		}
		if strings.has_prefix(rest, "for(;;);") {
			rest = trim_space(rest[len("for(;;);"):])
			continue
		}
		value, err := json.parse_string(rest, .JSON, true, allocator)
		if err == nil {
			append(&out, value)
			break
		}
		line_end := strings.index_byte(rest, '\n')
		if line_end < 0 {
			break
		}
		line := trim_space(rest[:line_end])
		if strings.has_prefix(line, "for (;;);") {
			line = trim_space(line[len("for (;;);"):])
		}
		if strings.has_prefix(line, "for(;;);") {
			line = trim_space(line[len("for(;;);"):])
		}
		rest = trim_space(rest[line_end + 1:])
		if len(line) == 0 {
			continue
		}
		line_value, line_err := json.parse_string(line, .JSON, true, allocator)
		if line_err == nil {
			append(&out, line_value)
		}
	}
	return out
}

site_json_roots_destroy :: proc(roots: [dynamic]json.Value, allocator := context.allocator) {
	for root in roots {
		json.destroy_value(root, allocator)
	}
	delete(roots)
}

site_obj_of :: proc(v: json.Value) -> (obj: json.Object, ok: bool) {
	o, is_obj := v.(json.Object)
	return o, is_obj
}

site_arr_of :: proc(v: json.Value) -> (arr: json.Array, ok: bool) {
	a, is_arr := v.(json.Array)
	return a, is_arr
}

site_get :: proc(obj: json.Object, key: string) -> json.Value {
	v, ok := obj[key]
	if !ok {
		return nil
	}
	return v
}

site_field :: proc(parent: json.Value, key: string) -> json.Value {
	obj, ok := site_obj_of(parent)
	if !ok {
		return nil
	}
	return site_get(obj, key)
}

site_str_of :: proc(v: json.Value) -> (text: string, ok: bool) {
	s, is_str := v.(json.String)
	if !is_str {
		return "", false
	}
	return string(s), true
}

site_str_field :: proc(parent: json.Value, key: string) -> (text: string, ok: bool) {
	return site_str_of(site_field(parent, key))
}

site_u64_of :: proc(v: json.Value) -> (value: u64, ok: bool) {
	#partial switch n in v {
	case json.Integer:
		if n < 0 {
			return 0, false
		}
		return u64(n), true
	case:
		return 0, false
	}
}

site_f64_of :: proc(v: json.Value) -> (value: f64, ok: bool) {
	#partial switch n in v {
	case json.Integer:
		return f64(n), true
	case json.Float:
		return n, true
	case:
		return 0, false
	}
}

site_u32_field :: proc(parent: json.Value, key: string) -> Maybe(u32) {
	n, ok := site_u64_of(site_field(parent, key))
	if !ok || n == 0 || n > u64(max(u32)) {
		return nil
	}
	return u32(n)
}

site_format_i64 :: proc(n: i64, allocator := context.allocator) -> string {
	b := strings.builder_make(allocator)
	if n < 0 {
		strings.write_byte(&b, '-')
		write_u64_to_builder(&b, u64(-(n + 1)) + 1)
	} else {
		write_u64_to_builder(&b, u64(n))
	}
	return strings.to_string(b)
}

site_id_owned :: proc(v: json.Value, allocator := context.allocator) -> (text: string, ok: bool) {
	#partial switch n in v {
	case json.String:
		if len(n) == 0 {
			return "", false
		}
		return clone_string(string(n), allocator), true
	case json.Integer:
		return site_format_i64(n, allocator), true
	case json.Float:
		if n >= 0 && n == f64(i64(n)) && n < 9.3e18 {
			return site_format_i64(i64(n), allocator), true
		}
		return "", false
	case:
		return "", false
	}
}

site_rune_count :: proc(s: string) -> int {
	count := 0
	for i in 0 ..< len(s) {
		if s[i] & 0xc0 != 0x80 {
			count += 1
		}
	}
	return count
}

site_take_runes :: proc(s: string, max_runes: int) -> string {
	if max_runes <= 0 {
		return ""
	}
	seen := 0
	cut := len(s)
	for i in 0 ..< len(s) {
		if s[i] & 0xc0 != 0x80 {
			if seen >= max_runes {
				cut = i
				break
			}
			seen += 1
		}
	}
	return s[:cut]
}

site_trim_end_punct :: proc(s: string) -> string {
	end := len(s)
	for end > 0 {
		c := s[end - 1]
		if c == ',' || c == '.' || c == ';' || c == ':' || c == '-' {
			end -= 1
		} else {
			break
		}
	}
	return s[:end]
}

site_truncate_at_word :: proc(text: string, max_runes: int, allocator := context.allocator) -> string {
	if max_runes <= 0 {
		return ""
	}
	if site_rune_count(text) <= max_runes {
		return clone_string(text, allocator)
	}
	cut := site_take_runes(text, max_runes)
	last_ws := -1
	for i in 0 ..< len(cut) {
		if cut[i] == ' ' {
			last_ws = i
		}
	}
	head := cut
	if last_ws > 0 {
		head = cut[:last_ws]
	}
	return clone_string(site_trim_end_punct(head), allocator)
}

site_join_whitespace :: proc(text: string, allocator := context.allocator) -> string {
	b := strings.builder_make(allocator)
	wrote := false
	i := 0
	for i < len(text) {
		for i < len(text) && (text[i] == ' ' || text[i] == '\t' || text[i] == '\n' || text[i] == '\r') {
			i += 1
		}
		if i >= len(text) {
			break
		}
		start := i
		for i < len(text) && text[i] != ' ' && text[i] != '\t' && text[i] != '\n' && text[i] != '\r' {
			i += 1
		}
		if wrote {
			strings.write_byte(&b, ' ')
		}
		strings.write_string(&b, text[start:i])
		wrote = true
	}
	return strings.to_string(b)
}

site_clean_title :: proc(text: string, allocator := context.allocator) -> (cleaned: string, ok: bool) {
	joined := site_join_whitespace(text, allocator)
	if len(joined) == 0 {
		return "", false
	}
	if site_rune_count(joined) <= 100 {
		return joined, true
	}
	truncated := site_truncate_at_word(joined, 100, allocator)
	free_string(joined, allocator)
	return truncated, true
}

site_efg_short_side :: proc(url: string) -> Maybe(u32) {
	raw, ok := query_key_value(url, "efg")
	if !ok {
		return nil
	}
	decoded_text := percent_decode(trim_space(raw), context.temp_allocator)
	decoded, derr := base64.decode(decoded_text, base64.DEC_TABLE, context.temp_allocator)
	if derr != nil {
		decoded, derr = base64.decode(decoded_text, base64.DEC_URL_TABLE, context.temp_allocator)
		if derr != nil {
			return nil
		}
	}
	value, jerr := json.parse_string(string(decoded), .JSON, true, context.temp_allocator)
	if jerr != nil {
		return nil
	}
	defer json.destroy_value(value, context.temp_allocator)
	tag, tok := site_str_field(value, "vencode_tag")
	if !tok {
		return nil
	}
	rest := tag
	for len(rest) > 0 {
		part := rest
		if dot := strings.index_byte(rest, '.'); dot >= 0 {
			part = rest[:dot]
			rest = rest[dot + 1:]
		} else {
			rest = ""
		}
		if len(part) >= 3 && len(part) <= 4 {
			if n, nok := parse_u32_strict(part); nok && n > 0 {
				return n
			}
		}
	}
	return nil
}

site_scaled_frame_size :: proc(side: u32, aspect_w: u32, aspect_h: u32, has_aspect: bool) -> Maybe([2]u32) {
	if !has_aspect || aspect_w == 0 || aspect_h == 0 || side == 0 {
		return nil
	}
	long_side :: proc(side: u32, a: u32, b: u32) -> u32 {
		v := f64(side) * f64(a) / f64(b) / 2.0
		return u32(round_pos_u64(v)) * 2
	}
	if aspect_w >= aspect_h {
		return [2]u32{long_side(side, aspect_w, aspect_h), side}
	}
	return [2]u32{side, long_side(side, aspect_h, aspect_w)}
}

site_codec_name :: proc(codecs: string) -> string {
	lower := lower_owned(trim_space(codecs), context.temp_allocator)
	if strings.has_prefix(lower, "av01") {
		return "AV1"
	}
	if strings.has_prefix(lower, "vp09") || strings.has_prefix(lower, "vp9") {
		return "VP9"
	}
	if strings.has_prefix(lower, "hev1") || strings.has_prefix(lower, "hvc1") {
		return "HEVC"
	}
	return ""
}

site_direct_url :: proc(url: string, ext_tag: string, allocator := context.allocator) -> string {
	base := url
	if hash := strings.index_byte(base, '#'); hash >= 0 {
		base = base[:hash]
	}
	return strings.concatenate([]string{base, "#fdm-file=", ext_tag}, allocator)
}

site_write_mib_label :: proc(b: ^strings.Builder, bytes: u64, estimated: bool) {
	strings.write_string(b, ", ")
	if estimated {
		strings.write_string(b, "~")
	}
	tenths := round_pos_u64(f64(bytes) / 1_048_576.0 * 10.0)
	write_u64_to_builder(b, tenths / 10)
	strings.write_byte(b, '.')
	strings.write_byte(b, byte('0' + tenths % 10))
	strings.write_string(b, " MB")
}

site_label_wxh :: proc(w: u32, h: u32, allocator := context.allocator) -> string {
	b := strings.builder_make(allocator)
	write_u64_to_builder(&b, u64(w))
	strings.write_byte(&b, 'x')
	write_u64_to_builder(&b, u64(h))
	return strings.to_string(b)
}

site_label_wxh_codec_mib :: proc(w: u32, h: u32, codec: string, bytes: Maybe(u64), estimated: bool, allocator := context.allocator) -> string {
	b := strings.builder_make(allocator)
	write_u64_to_builder(&b, u64(w))
	strings.write_byte(&b, 'x')
	write_u64_to_builder(&b, u64(h))
	if len(codec) > 0 {
		strings.write_byte(&b, ' ')
		strings.write_string(&b, codec)
	}
	if bytes != nil && bytes.? > 0 {
		site_write_mib_label(&b, bytes.?, estimated)
	}
	return strings.to_string(b)
}

site_ext_of_url :: proc(url: string, allocator := context.allocator) -> string {
	ext, ok := url_ext_upper(url, allocator)
	if !ok {
		return clone_string("MP4", allocator)
	}
	if len(ext) > 4 {
		free_string(ext, allocator)
		return clone_string("MP4", allocator)
	}
	return ext
}

site_valid_media_url :: proc(url: string) -> bool {
	return strings.has_prefix(url, "https://") || strings.has_prefix(url, "http://")
}

detect_page_menus :: proc(page_url: string, scripts: []string, target_id: string, target_code: string, allocator := context.allocator) -> [dynamic]Video_Menu {
	switch site_of_url(page_url) {
	case .Instagram:
		return instagram_menus(scripts, target_id, target_code, allocator)
	case .TikTok:
		return tiktok_menus(scripts, target_id, page_url, allocator)
	case .X:
		return x_site_menus(scripts, target_id, page_url, allocator)
	case .Facebook, .Unknown:
		return facebook_menus(scripts, allocator)
	}
	return make([dynamic]Video_Menu, allocator)
}

x_site_menus :: proc(scripts: []string, target_id: string, page_url: string, allocator := context.allocator) -> [dynamic]Video_Menu {
	out := make([dynamic]Video_Menu, allocator)
	x_menus := x_build_menus(scripts, target_id, 0, 0, page_url, "", "", allocator)
	defer x_menus_destroy(x_menus, allocator)
	for i in 0 ..< len(x_menus) {
		menu: Video_Menu
		menu.kind = x_menus[i].kind
		menu.items = x_menus[i].items
		x_menus[i].items = {}
		menu.subtitles = x_menus[i].subtitles
		x_menus[i].subtitles = {}
		append(&out, menu)
	}
	return out
}

@(require_results)
detect_page_scripts :: proc(page_url: string, scripts: []string, allocator := context.allocator) -> (menu: Video_Menu, ok: bool, err: Error) {
	menus := detect_page_menus(page_url, scripts, "", "", allocator)
	if len(menus) == 0 {
		delete(menus)
		return {}, false, nil
	}
	first := menus[0]
	for i in 1 ..< len(menus) {
		video_menu_destroy(menus[i], allocator)
	}
	delete(menus)
	return first, true, nil
}

menus_destroy :: proc(menus: [dynamic]Video_Menu, allocator := context.allocator) {
	for m in menus {
		video_menu_destroy(m, allocator)
	}
	delete(menus)
}

@(require_results)
detect_media_body :: proc(url: string, body: string, config: ^Panel_Config, allocator := context.allocator) -> (menu: Video_Menu, ok: bool, err: Error) {
	if looks_like_mpd(body) {
		mpd, perr := parse_mpd(url, body, allocator)
		if perr != nil {
			_, is_alloc := perr.(runtime.Allocator_Error)
			if is_alloc {
				return {}, false, perr
			}
			return {}, false, nil
		}
		defer mpd_destroy(mpd, allocator)
		if mpd.is_dynamic {
			return {}, false, nil
		}
		built := build_dash_menu(mpd, url, config, allocator)
		if len(built.items) == 0 {
			video_menu_destroy(built, allocator)
			return {}, false, nil
		}
		return built, true, nil
	}
	if !strings.contains(body, "#EXTM3U") {
		return {}, false, nil
	}
	playlist, herr := parse_hls_playlist(url, body, allocator)
	if herr != nil {
		_, is_alloc := herr.(runtime.Allocator_Error)
		if is_alloc {
			return {}, false, herr
		}
		return {}, false, nil
	}
	defer playlist_destroy(playlist, allocator)
	switch p in playlist {
	case Master_Playlist:
		built := build_hls_menu(p, nil, allocator)
		if len(built.items) == 0 {
			video_menu_destroy(built, allocator)
			return {}, false, nil
		}
		return built, true, nil
	case Media_Playlist:
		if len(p.segments) == 0 {
			return {}, false, nil
		}
		option := build_media_playlist_option(p, url, allocator)
		built: Video_Menu
		built.kind = .Video
		built.items = make([dynamic]Video_Option, allocator)
		append(&built.items, option)
		return built, true, nil
	case nil:
		return {}, false, nil
	}
	return {}, false, nil
}