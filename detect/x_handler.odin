package detect

import "core:encoding/json"
import "core:slice"
import "core:strings"

// X/Twitter handler: click-time player JSON (direct MP4 variants),
// HLS master playlist variants + subtitle renditions, caption title
// cleanup, and menu entries (one per WxH, largest first, progressive
// MP4 preferred over HLS at the same size), from crates/fdm-detect/src/x.

X_REFERER :: "https://x.com/"
X_MAX_TITLE :: 100

is_x_host :: proc(host: string) -> bool {
	h := lower_owned(trim_space(host), context.temp_allocator)
	return h == "x.com" || strings.has_suffix(h, ".x.com") || h == "twitter.com" || strings.has_suffix(h, ".twitter.com")
}

is_x_url :: proc(url: string) -> bool {
	return is_x_host(url_host(url))
}

is_x_cdn_host :: proc(host: string) -> bool {
	h := lower_owned(trim_space(host), context.temp_allocator)
	return h == "twimg.com" || strings.has_suffix(h, ".twimg.com") || h == "pscp.tv" || strings.has_suffix(h, ".pscp.tv")
}

X_Variant :: struct {
	width:      Maybe(u32),
	height:     Maybe(u32),
	bitrate:    Maybe(u64),
	url:        string,
	audio_url:  string,
	has_audio:  bool,
	is_hls:     bool,
}

x_variant_destroy :: proc(v: X_Variant, allocator := context.allocator) {
	free_string(v.url, allocator)
	free_string(v.audio_url, allocator)
}

X_Video :: struct {
	id:            string,
	title:         string,
	has_title:     bool,
	duration_secs: Maybe(f64),
	variants:      [dynamic]X_Variant,
	subtitles:     [dynamic]Subtitle_Track,
}

x_video_destroy :: proc(video: X_Video, allocator := context.allocator) {
	free_string(video.id, allocator)
	free_string(video.title, allocator)
	for v in video.variants {
		x_variant_destroy(v, allocator)
	}
	delete(video.variants)
	subtitle_tracks_destroy(video.subtitles, allocator)
}

x_videos_destroy :: proc(list: [dynamic]X_Video, allocator := context.allocator) {
	for v in list {
		x_video_destroy(v, allocator)
	}
	delete(list)
}

parse_x_size_from_url :: proc(url: string) -> Maybe([2]u32) {
	segs := path_segments(url)
	after_vid := false
	for seg in segs {
		if seg == "vid" {
			after_vid = true
			continue
		}
		if !after_vid {
			continue
		}
		x := strings.index_byte(seg, 'x')
		if x < 0 {
			continue
		}
		w, ok1 := parse_u32_strict(seg[:x])
		h, ok2 := parse_u32_strict(seg[x + 1:])
		if ok1 && ok2 && w >= 16 && h >= 16 {
			return [2]u32{w, h}
		}
	}
	return nil
}

trim_right_space :: proc(s: string) -> string {
	end := len(s)
	for end > 0 && (s[end - 1] == ' ' || s[end - 1] == '\t' || s[end - 1] == '\n' || s[end - 1] == '\r') {
		end -= 1
	}
	return s[:end]
}

is_tco_link :: proc(token: string) -> bool {
	t := token
	for len(t) > 0 {
		c := t[len(t) - 1]
		if c == '.' || c == ',' || c == ')' || c == ']' || c == '!' || c == '?' {
			t = t[:len(t) - 1]
		} else {
			break
		}
	}
	return has_prefix_ignore_case(t, "https://t.co/") || has_prefix_ignore_case(t, "http://t.co/")
}

truncate_words :: proc(text: string, max_chars: int, allocator := context.allocator) -> string {
	count := 0
	for i in 0 ..< len(text) {
		if text[i] & 0xc0 != 0x80 {
			count += 1
		}
	}
	if count <= max_chars {
		return clone_string(text, allocator)
	}
	cut := 0
	seen := 0
	for i in 0 ..< len(text) {
		if text[i] & 0xc0 != 0x80 {
			if seen >= max_chars {
				break
			}
			seen += 1
			cut = i
		}
	}
	slice_text := text[:cut]
	last_ws := -1
	for i in 0 ..< len(slice_text) {
		if slice_text[i] == ' ' || slice_text[i] == '\t' || slice_text[i] == '\n' || slice_text[i] == '\r' {
			last_ws = i
		}
	}
	if last_ws > len(slice_text) / 2 {
		return clone_string(trim_right_space(slice_text[:last_ws]), allocator)
	}
	return clone_string(trim_right_space(slice_text), allocator)
}

clean_caption :: proc(raw: string, allocator := context.allocator) -> string {
	tokens := make([dynamic]string, context.temp_allocator)
	defer delete(tokens)
	rest := raw
	for len(rest) > 0 {
		rest = trim_space(rest)
		if len(rest) == 0 {
			break
		}
		end := 0
		for end < len(rest) && rest[end] != ' ' && rest[end] != '\t' && rest[end] != '\n' && rest[end] != '\r' {
			end += 1
		}
		token := rest[:end]
		rest = rest[end:]
		if !is_tco_link(token) {
			append(&tokens, token)
		}
	}
	for len(tokens) > 0 && strings.has_prefix(tokens[len(tokens) - 1], "#") {
		pop(&tokens)
	}
	b := strings.builder_make(allocator)
	for i in 0 ..< len(tokens) {
		if i > 0 {
			strings.write_byte(&b, ' ')
		}
		strings.write_string(&b, tokens[i])
	}
	joined := strings.to_string(b)
	defer free_string(joined, allocator)
	text := joined
	for {
		text = trim_right_space(text)
		if len(text) == 0 {
			break
		}
		if strings.has_suffix(text, "\xe2\x80\x94") || strings.has_suffix(text, "\xe2\x80\x93") {
			text = text[:len(text) - 3]
			continue
		}
		last := text[len(text) - 1]
		if last == ':' || last == '-' {
			text = text[:len(text) - 1]
			continue
		}
		break
	}
	return truncate_words(text, X_MAX_TITLE, allocator)
}

format_x_title :: proc(raw_title: string, author: string, id: string, allocator := context.allocator) -> string {
	cleaned := clean_caption(raw_title, allocator)
	defer free_string(cleaned, allocator)
	clean_author := trim_space(author)
	if len(cleaned) > 0 && len(clean_author) > 0 {
		suffix := strings.concatenate([]string{"(", clean_author, ")"}, context.temp_allocator)
		if strings.has_suffix(cleaned, suffix) {
			return clone_string(cleaned, allocator)
		}
		return strings.concatenate([]string{cleaned, " (", clean_author, ")"}, allocator)
	}
	if len(cleaned) > 0 {
		return clone_string(cleaned, allocator)
	}
	if len(clean_author) > 0 {
		return strings.concatenate([]string{clean_author, " ", id}, allocator)
	}
	return strings.concatenate([]string{"x_", id}, allocator)
}

X_Payload_Variant :: struct {
	url:          string `json:"url"`,
	content_type: string `json:"contentType"`,
	bitrate:      u64    `json:"bitrate"`,
}

X_Payload :: struct {
	id:           string              `json:"id"`,
	title:        string              `json:"title"`,
	author:       string              `json:"author"`,
	duration_ms:  f64                 `json:"durationMs"`,
	manifest_url: string              `json:"manifestUrl"`,
	m3u8_text:    string              `json:"m3u8Text"`,
	variants:     []X_Payload_Variant `json:"variants"`,
}

x_payload_destroy :: proc(payload: X_Payload, allocator := context.allocator) {
	free_string(payload.id, allocator)
	free_string(payload.title, allocator)
	free_string(payload.author, allocator)
	free_string(payload.manifest_url, allocator)
	free_string(payload.m3u8_text, allocator)
	for v in payload.variants {
		free_string(v.url, allocator)
		free_string(v.content_type, allocator)
	}
	if len(payload.variants) > 0 {
		delete(payload.variants, allocator)
	}
}

parse_x_hls_master :: proc(manifest_url, m3u8_text: string, allocator := context.allocator) -> (variants: [dynamic]X_Variant, subtitles: [dynamic]Subtitle_Track) {
	variants = make([dynamic]X_Variant, allocator)
	subtitles = make([dynamic]Subtitle_Track, allocator)
	playlist, err := parse_hls_playlist(manifest_url, m3u8_text, allocator)
	if err != nil {
		return variants, subtitles
	}
	defer playlist_destroy(playlist, allocator)
	master, is_master := playlist.(Master_Playlist)
	if !is_master {
		return variants, subtitles
	}
	multi := make([dynamic]bool, context.temp_allocator)
	defer delete(multi)
	hide_single := len(master.renditions) > 0
	for v in master.variants {
		is_multi := v.has_codecs && strings.contains(v.codecs, ",")
		append(&multi, is_multi)
		if is_multi {
			hide_single = true
		}
	}
	choices := hls_choices(master, allocator)
	defer hls_choices_destroy(choices, allocator)
	for i in 0 ..< len(choices) {
		choice := choices[i]
		if choice.audio_only {
			continue
		}
		if hide_single && i < len(multi) && i < len(master.variants) && !multi[i] && master.variants[i].has_codecs {
			continue
		}
		variant: X_Variant
		variant.width = choice.width
		variant.height = choice.height
		variant.bitrate = choice.rate
		variant.url = clone_string(choice.video, allocator)
		if choice.has_audio {
			variant.audio_url = clone_string(choice.audio, allocator)
			variant.has_audio = true
		}
		variant.is_hls = true
		append(&variants, variant)
	}
	subs := master_subtitles(master, allocator)
	for s in subs {
		append(&subtitles, s)
	}
	delete(subs)
	return variants, subtitles
}

x_video_from_payload :: proc(payload: X_Payload, allocator := context.allocator) -> (video: X_Video, ok: bool) {
	id := trim_space(payload.id)
	if len(id) == 0 {
		return {}, false
	}
	video.id = clone_string(id, allocator)
	video.title = format_x_title(payload.title, payload.author, id, allocator)
	video.has_title = true
	if payload.duration_ms > 0 {
		video.duration_secs = payload.duration_ms / 1000.0
	}
	video.variants = make([dynamic]X_Variant, allocator)
	video.subtitles = make([dynamic]Subtitle_Track, allocator)
	for item in payload.variants {
		url := trim_space(item.url)
		if !strings.has_prefix(url, "http://") && !strings.has_prefix(url, "https://") {
			continue
		}
		content_type := trim_space(item.content_type)
		if len(content_type) > 0 && !eq_ignore_case(content_type, "video/mp4") {
			continue
		}
		variant: X_Variant
		if size := parse_x_size_from_url(url); size != nil {
			variant.width = size.?.x
			variant.height = size.?.y
		}
		if item.bitrate > 0 {
			variant.bitrate = item.bitrate
		}
		variant.url = clone_string(url, allocator)
		append(&video.variants, variant)
	}
	manifest_url := trim_space(payload.manifest_url)
	m3u8_text := trim_space(payload.m3u8_text)
	if len(manifest_url) > 0 && len(m3u8_text) > 0 {
		hls_variants, hls_subs := parse_x_hls_master(manifest_url, payload.m3u8_text, allocator)
		for v in hls_variants {
			append(&video.variants, v)
		}
		delete(hls_variants)
		for s in hls_subs {
			append(&video.subtitles, s)
		}
		delete(hls_subs)
	}
	if len(video.variants) == 0 {
		x_video_destroy(video, allocator)
		return {}, false
	}
	return video, true
}

x_videos :: proc(scripts: []string, allocator := context.allocator) -> [dynamic]X_Video {
	out := make([dynamic]X_Video, allocator)
	for script in scripts {
		payload: X_Payload
		uerr := json.unmarshal_string(script, &payload, json.Specification.JSON, allocator)
		if uerr != nil {
			x_payload_destroy(payload, allocator)
			continue
		}
		video, ok := x_video_from_payload(payload, allocator)
		x_payload_destroy(payload, allocator)
		if ok {
			append(&out, video)
		}
	}
	return out
}

X_Entry :: struct {
	width:     Maybe(u32),
	height:    Maybe(u32),
	bytes:     Maybe(u64),
	estimated: bool,
	duration:  Maybe(f64),
	label:     string,
	source:    Media_Source,
	url:       string,
}

x_entry_destroy :: proc(entry: X_Entry, allocator := context.allocator) {
	free_string(entry.label, allocator)
	free_string(entry.url, allocator)
	media_source_destroy(entry.source, allocator)
}

x_entries_destroy :: proc(list: [dynamic]X_Entry, allocator := context.allocator) {
	for e in list {
		x_entry_destroy(e, allocator)
	}
	delete(list)
}

x_size_of :: proc(variant: X_Variant) -> Maybe([2]u32) {
	if variant.width == nil || variant.height == nil {
		return nil
	}
	w := variant.width.?
	h := variant.height.?
	if w == 0 || h == 0 {
		return nil
	}
	return [2]u32{w, h}
}

x_size_equal :: proc(a, b: Maybe([2]u32)) -> bool {
	if a == nil || b == nil {
		return a == nil && b == nil
	}
	return a.?[0] == b.?[0] && a.?[1] == b.?[1]
}

x_variant_better :: proc(candidate, current: X_Variant) -> bool {
	cand_direct := !candidate.is_hls
	curr_direct := !current.is_hls
	if cand_direct != curr_direct {
		return cand_direct
	}
	cand_rate: u64 = 0
	if candidate.bitrate != nil {
		cand_rate = candidate.bitrate.?
	}
	curr_rate: u64 = 0
	if current.bitrate != nil {
		curr_rate = current.bitrate.?
	}
	return cand_rate > curr_rate
}

x_hls_rate_for_size :: proc(variants: []X_Variant, size: Maybe([2]u32)) -> Maybe(u64) {
	if size == nil {
		return nil
	}
	best: Maybe(u64)
	for v in variants {
		if !v.is_hls {
			continue
		}
		vs := x_size_of(v)
		if vs == nil || !x_size_equal(vs, size) {
			continue
		}
		if v.bitrate == nil || v.bitrate.? == 0 {
			continue
		}
		if best == nil || v.bitrate.? > best.? {
			best = v.bitrate.?
		}
	}
	return best
}

x_entry_less :: proc(a, b: X_Entry) -> bool {
	area_a: u64 = 0
	height_a: u64 = 0
	if a.width != nil && a.height != nil {
		area_a = u64(a.width.?) * u64(a.height.?)
		height_a = u64(a.height.?)
	}
	area_b: u64 = 0
	height_b: u64 = 0
	if b.width != nil && b.height != nil {
		area_b = u64(b.width.?) * u64(b.height.?)
		height_b = u64(b.height.?)
	}
	if area_a != area_b {
		return area_a > area_b
	}
	return height_a > height_b
}

x_entries :: proc(video: X_Video, allocator := context.allocator) -> [dynamic]X_Entry {
	chosen_idx := make([dynamic]int, context.temp_allocator)
	defer delete(chosen_idx)
	chosen_size := make([dynamic]Maybe([2]u32), context.temp_allocator)
	defer delete(chosen_size)
	for i in 0 ..< len(video.variants) {
		size := x_size_of(video.variants[i])
		found := -1
		for j in 0 ..< len(chosen_idx) {
			if x_size_equal(chosen_size[j], size) {
				found = j
				break
			}
		}
		if found >= 0 {
			if x_variant_better(video.variants[i], video.variants[chosen_idx[found]]) {
				chosen_idx[found] = i
			}
		} else {
			append(&chosen_idx, i)
			append(&chosen_size, size)
		}
	}
	any_size := false
	for s in chosen_size {
		if s != nil {
			any_size = true
			break
		}
	}
	out := make([dynamic]X_Entry, allocator)
	duration_s: Maybe(f64)
	if video.duration_secs != nil && video.duration_secs.? > 0 {
		duration_s = video.duration_secs.?
	}
	for j in 0 ..< len(chosen_idx) {
		size := chosen_size[j]
		if any_size && size == nil {
			continue
		}
		variant := video.variants[chosen_idx[j]]
		entry: X_Entry
		if size != nil {
			entry.width = size.?[0]
			entry.height = size.?[1]
			b := strings.builder_make(allocator)
			write_u64_to_builder(&b, u64(size.?[0]))
			strings.write_byte(&b, 'x')
			write_u64_to_builder(&b, u64(size.?[1]))
			entry.label = strings.to_string(b)
		} else {
			entry.label = clone_string("MP4", allocator)
		}
		rate := x_hls_rate_for_size(video.variants[:], size)
		if rate == nil {
			rate = variant.bitrate
		}
		entry.bytes = estimate_size(rate, duration_s)
		if entry.bytes != nil && entry.bytes.? == 0 {
			entry.bytes = nil
		}
		entry.estimated = entry.bytes != nil
		entry.duration = duration_s
		if variant.is_hls {
			hs: Hls_Source
			hs.playlist = clone_string(variant.url, allocator)
			if variant.has_audio {
				hs.audio = clone_string(variant.audio_url, allocator)
				hs.has_audio = true
			}
			entry.source = hs
		} else {
			entry.source = Direct_Source{url = clone_string(variant.url, allocator)}
		}
		entry.url = clone_string(variant.url, allocator)
		append(&out, entry)
	}
	slice.stable_sort_by(out[:], x_entry_less)
	return out
}

media_source_clone :: proc(src: Media_Source, allocator := context.allocator) -> Media_Source {
	switch v in src {
	case Direct_Source:
		return Direct_Source{url = clone_string(v.url, allocator)}
	case Hls_Source:
		out: Hls_Source
		out.playlist = clone_string(v.playlist, allocator)
		if v.has_audio {
			out.audio = clone_string(v.audio, allocator)
			out.has_audio = true
		}
		return out
	case nil:
		return nil
	}
	return nil
}

subtitle_track_clone :: proc(s: Subtitle_Track, allocator := context.allocator) -> Subtitle_Track {
	out := s
	out.language = clone_string(s.language, allocator)
	out.name = clone_string(s.name, allocator)
	out.url = clone_string(s.url, allocator)
	return out
}

X_Menu :: struct {
	tab:         i64,
	frame:       i64,
	video_id:    string,
	title:       string,
	media_url:   string,
	page_url:    string,
	referrer:    string,
	user_agent:  string,
	kind:        Media_Kind,
	items:       [dynamic]Video_Option,
	subtitles:   [dynamic]Subtitle_Track,
}

x_menu_destroy :: proc(menu: X_Menu, allocator := context.allocator) {
	free_string(menu.video_id, allocator)
	free_string(menu.title, allocator)
	free_string(menu.media_url, allocator)
	free_string(menu.page_url, allocator)
	free_string(menu.referrer, allocator)
	free_string(menu.user_agent, allocator)
	for item in menu.items {
		video_option_destroy(item, allocator)
	}
	delete(menu.items)
	subtitle_tracks_destroy(menu.subtitles, allocator)
}

x_menus_destroy :: proc(list: [dynamic]X_Menu, allocator := context.allocator) {
	for m in list {
		x_menu_destroy(m, allocator)
	}
	delete(list)
}

x_build_menus :: proc(scripts: []string, target_id: string, tab: i64, frame: i64, page_url: string, referrer: string, user_agent: string, allocator := context.allocator) -> [dynamic]X_Menu {
	out := make([dynamic]X_Menu, allocator)
	target := trim_space(target_id)
	if len(target) == 0 {
		return out
	}
	effective_referrer := referrer
	if len(effective_referrer) == 0 {
		effective_referrer = X_REFERER
	}
	videos := x_videos(scripts, allocator)
	defer x_videos_destroy(videos, allocator)
	for video in videos {
		if video.id != target {
			continue
		}
		entries := x_entries(video, allocator)
		if len(entries) == 0 {
			x_entries_destroy(entries, allocator)
			continue
		}
		menu: X_Menu
		menu.tab = tab
		menu.frame = frame
		menu.kind = .Video
		menu.video_id = clone_string(video.id, allocator)
		if video.has_title {
			menu.title = clone_string(video.title, allocator)
		} else {
			menu.title = strings.concatenate([]string{"x_", video.id}, allocator)
		}
		menu.media_url = clone_string(entries[0].url, allocator)
		menu.page_url = clone_string(page_url, allocator)
		menu.referrer = clone_string(effective_referrer, allocator)
		menu.user_agent = clone_string(user_agent, allocator)
		menu.items = make([dynamic]Video_Option, allocator)
		menu.subtitles = make([dynamic]Subtitle_Track, allocator)
		for entry in entries {
			item: Video_Option
			item.info.width = entry.width
			item.info.height = entry.height
			item.info.duration = entry.duration
			item.info.estimated = entry.estimated
			item.label = clone_string(entry.label, allocator)
			item.size = entry.bytes
			item.ext = clone_string("MP4", allocator)
			item.source = media_source_clone(entry.source, allocator)
			item.title = clone_string(menu.title, allocator)
			item.has_title = true
			append(&menu.items, item)
		}
		for sub in video.subtitles {
			append(&menu.subtitles, subtitle_track_clone(sub, allocator))
		}
		x_entries_destroy(entries, allocator)
		append(&out, menu)
	}
	return out
}
