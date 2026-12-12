package detect

import "core:encoding/json"
import "core:slice"
import "core:strings"

// TikTok handler: rehydration / feed / detail JSON (playAddr,
// bitrateInfo PlayAddr UrlList, downloadAddr), watermark-free URL
// preference, title cleanup, and WxH menu rows. Port of
// crates/fdm-detect/src/tiktok.

TT_MAX_WALK_DEPTH :: 48
TT_MAX_TITLE :: 100

TikTok_Stream :: struct {
	width:       Maybe(u32),
	height:      Maybe(u32),
	bitrate:     Maybe(u64),
	data_size:   Maybe(u64),
	codec:       string,
	watermarked: bool,
	url:         string,
}

tiktok_stream_destroy :: proc(s: TikTok_Stream, allocator := context.allocator) {
	free_string(s.codec, allocator)
	free_string(s.url, allocator)
}

TikTok_Video :: struct {
	id:            string,
	title:         string,
	has_title:     bool,
	duration_secs: Maybe(u64),
	streams:       [dynamic]TikTok_Stream,
}

tiktok_video_destroy :: proc(video: TikTok_Video, allocator := context.allocator) {
	free_string(video.id, allocator)
	free_string(video.title, allocator)
	for s in video.streams {
		tiktok_stream_destroy(s, allocator)
	}
	delete(video.streams)
}

tiktok_videos_destroy :: proc(list: [dynamic]TikTok_Video, allocator := context.allocator) {
	for v in list {
		tiktok_video_destroy(v, allocator)
	}
	delete(list)
}

tiktok_videos :: proc(scripts: []string, allocator := context.allocator) -> [dynamic]TikTok_Video {
	out := make([dynamic]TikTok_Video, allocator)
	for script in scripts {
		roots := site_json_roots(script, allocator)
		for root in roots {
			tt_walk(root, 0, &out, allocator)
		}
		site_json_roots_destroy(roots, allocator)
	}
	write := 0
	for read in 0 ..< len(out) {
		if len(out[read].streams) == 0 {
			tiktok_video_destroy(out[read], allocator)
			continue
		}
		if write != read {
			out[write] = out[read]
		}
		write += 1
	}
	resize(&out, write)
	return out
}

tt_walk :: proc(value: json.Value, depth: int, out: ^[dynamic]TikTok_Video, allocator := context.allocator) {
	if depth >= TT_MAX_WALK_DEPTH {
		return
	}
	if _, is_obj := site_obj_of(value); is_obj {
		if video, ok := tt_extract_item(value, allocator); ok {
			tt_merge_or_push(out, &video, allocator)
		}
		obj, _ := site_obj_of(value)
		for _, child in obj {
			tt_walk(child, depth + 1, out, allocator)
		}
		return
	}
	if arr, is_arr := site_arr_of(value); is_arr {
		for item in arr {
			tt_walk(item, depth + 1, out, allocator)
		}
	}
}

tt_extract_item :: proc(object: json.Value, allocator := context.allocator) -> (video: TikTok_Video, ok: bool) {
	id, id_ok := tt_extract_id(object, allocator)
	if !id_ok {
		return {}, false
	}
	video_obj := site_field(object, "video")
	if _, is_obj := site_obj_of(video_obj); !is_obj {
		video_obj = object
	}
	video.streams = tt_extract_streams(video_obj, allocator)
	if len(video.streams) == 0 {
		delete(video.streams)
		free_string(id, allocator)
		return {}, false
	}
	video.id = id
	video.duration_secs = tt_extract_duration_secs(video_obj, object)
	video.title, video.has_title = tt_extract_title(object, id, allocator)
	return video, true
}

tt_extract_id :: proc(object: json.Value, allocator := context.allocator) -> (string, bool) {
	for key in ([]string{"id", "aweme_id", "itemId"}) {
		v := site_field(object, key)
		candidate := ""
		owned := ""
		if text, ok := site_str_of(v); ok {
			candidate = trim_space(text)
			owned = clone_string(candidate, allocator)
			candidate = owned
		} else if _, is_num := v.(json.Integer); is_num {
			owned, _ = site_id_owned(v, allocator)
			candidate = owned
		} else {
			continue
		}
		if len(candidate) >= 10 && len(candidate) <= 25 && fb_all_digits(candidate) {
			return owned, true
		}
		free_string(owned, allocator)
	}
	return "", false
}

tt_json_u64 :: proc(v: json.Value) -> Maybe(u64) {
	if n, ok := site_u64_of(v); ok {
		if n == 0 {
			return nil
		}
		return n
	}
	if text, ok := site_str_of(v); ok {
		if n, pok := parse_u64_strict(text); pok && n > 0 {
			return n
		}
	}
	return nil
}

tt_json_u32 :: proc(v: json.Value) -> Maybe(u32) {
	n := tt_json_u64(v)
	if n == nil || n.? > u64(max(u32)) {
		return nil
	}
	return u32(n.?)
}

tt_field_u64 :: proc(parent: json.Value, key: string) -> Maybe(u64) {
	return tt_json_u64(site_field(parent, key))
}

tt_first_u64 :: proc(parent: json.Value, key_a: string, key_b: string) -> Maybe(u64) {
	if v := tt_field_u64(parent, key_a); v != nil {
		return v
	}
	return tt_field_u64(parent, key_b)
}

tt_first_u32 :: proc(parent: json.Value, key_a: string, key_b: string) -> Maybe(u32) {
	n := tt_first_u64(parent, key_a, key_b)
	if n == nil || n.? > u64(max(u32)) {
		return nil
	}
	return u32(n.?)
}

tt_push_unique :: proc(streams: ^[dynamic]TikTok_Stream, candidate: ^TikTok_Stream) {
	for s in streams^ {
		if s.url == candidate.url {
			candidate.url = ""
			candidate.codec = ""
			return
		}
	}
	append(streams, candidate^)
}

tt_extract_streams :: proc(video_obj: json.Value, allocator := context.allocator) -> [dynamic]TikTok_Stream {
	out := make([dynamic]TikTok_Stream, allocator)
	bitrate_list := site_field(video_obj, "bitrateInfo")
	if bitrate_list == nil {
		bitrate_list = site_field(video_obj, "bit_rate")
	}
	if arr, is_arr := site_arr_of(bitrate_list); is_arr {
		for entry in arr {
			if _, is_obj := site_obj_of(entry); !is_obj {
				continue
			}
			play_addr := site_field(entry, "PlayAddr")
			if play_addr == nil {
				play_addr = site_field(entry, "play_addr")
			}
			if _, is_obj := site_obj_of(play_addr); !is_obj {
				continue
			}
			urls := tt_url_list(play_addr)
			best_url, watermarked, bok := tt_pick_best_url(urls[:], allocator)
			if !bok {
				continue
			}
			stream: TikTok_Stream
			stream.width = tt_first_u32(play_addr, "Width", "width")
			stream.height = tt_first_u32(play_addr, "Height", "height")
			stream.data_size = tt_first_u64(play_addr, "DataSize", "data_size")
			stream.bitrate = tt_first_u64(entry, "Bitrate", "bitrate")
			if codec, cok := site_str_field(entry, "CodecType"); cok && len(codec) > 0 {
				stream.codec = clone_string(codec, allocator)
			} else if codec2, cok2 := site_str_field(entry, "codec_type"); cok2 && len(codec2) > 0 {
				stream.codec = clone_string(codec2, allocator)
			}
			stream.watermarked = watermarked
			stream.url = best_url
			tt_push_unique(&out, &stream)
		}
	}
	fallback_w := site_u32_field(video_obj, "width")
	fallback_h := site_u32_field(video_obj, "height")
	fallback_bitrate := tt_field_u64(video_obj, "bitrate")
	play_addr_val := site_field(video_obj, "playAddr")
	if play_addr_val == nil {
		play_addr_val = site_field(video_obj, "play_addr")
	}
	if play_addr_val != nil {
		if url, wm, ok := tt_pick_from_addr(play_addr_val, allocator); ok {
			stream: TikTok_Stream
			stream.width = fallback_w
			stream.height = fallback_h
			stream.bitrate = fallback_bitrate
			stream.watermarked = wm
			stream.url = url
			tt_push_unique(&out, &stream)
		}
	}
	download_val := site_field(video_obj, "downloadAddr")
	if download_val == nil {
		download_val = site_field(video_obj, "download_addr")
	}
	if download_val != nil {
		if url, _, ok := tt_pick_from_addr(download_val, allocator); ok {
			stream: TikTok_Stream
			stream.width = fallback_w
			stream.height = fallback_h
			stream.bitrate = fallback_bitrate
			stream.watermarked = true
			stream.url = url
			tt_push_unique(&out, &stream)
		}
	}
	return out
}

tt_url_list :: proc(play_addr: json.Value) -> [dynamic]string {
	out := make([dynamic]string, context.temp_allocator)
	list := site_field(play_addr, "UrlList")
	if list == nil {
		list = site_field(play_addr, "url_list")
	}
	if arr, is_arr := site_arr_of(list); is_arr {
		for item in arr {
			if text, ok := site_str_of(item); ok {
				append(&out, text)
			}
		}
	}
	return out
}

tt_pick_from_addr :: proc(v: json.Value, allocator := context.allocator) -> (url: string, watermarked: bool, ok: bool) {
	if text, is_str := site_str_of(v); is_str {
		urls := make([dynamic]string, context.temp_allocator)
		defer delete(urls)
		append(&urls, text)
		return tt_pick_best_url(urls[:], allocator)
	}
	if _, is_obj := site_obj_of(v); is_obj {
		urls := tt_url_list(v)
		defer delete(urls)
		return tt_pick_best_url(urls[:], allocator)
	}
	return "", false, false
}

tt_is_watermarked_url :: proc(url: string) -> bool {
	lower := lower_owned(url, context.temp_allocator)
	return strings.contains(lower, "/playwm/") || strings.contains(lower, "watermark=1")
}

tt_pick_best_url :: proc(urls: []string, allocator := context.allocator) -> (url: string, watermarked: bool, ok: bool) {
	valid := make([dynamic]string, context.temp_allocator)
	defer delete(valid)
	for u in urls {
		if site_valid_media_url(u) {
			append(&valid, u)
		}
	}
	if len(valid) == 0 {
		return "", false, false
	}
	for u in valid {
		if !tt_is_watermarked_url(u) && is_tiktok_host(url_host(u)) {
			return clone_string(u, allocator), false, true
		}
	}
	for u in valid {
		if !tt_is_watermarked_url(u) {
			return clone_string(u, allocator), false, true
		}
	}
	return clone_string(valid[0], allocator), true, true
}

tt_positive_units :: proc(v: json.Value) -> Maybe(u64) {
	if n, ok := site_u64_of(v); ok {
		if n == 0 {
			return nil
		}
		return n
	}
	if f, is_float := v.(json.Float); is_float {
		if !(f > 0) || f != f {
			return nil
		}
		capped := f * 1.0
		if capped > 86_400_000.0 {
			capped = 86_400_000.0
		}
		n := round_pos_u64(capped)
		if n == 0 {
			return nil
		}
		return n
	}
	return nil
}

tt_ms_to_secs :: proc(ms: u64) -> u64 {
	v := saturating_add_u64(ms, 500) / 1000
	if v == 0 {
		return 1
	}
	return v
}

tt_extract_duration_secs :: proc(video_obj: json.Value, item_obj: json.Value) -> Maybe(u64) {
	for parent in ([]json.Value{video_obj, item_obj}) {
		for key in ([]string{"durationMs", "duration_ms"}) {
			if ms := tt_positive_units(site_field(parent, key)); ms != nil {
				return tt_ms_to_secs(ms.?)
			}
		}
	}
	raw_val := site_field(video_obj, "duration")
	if raw_val == nil {
		raw_val = site_field(item_obj, "duration")
	}
	raw := tt_positive_units(raw_val)
	if raw == nil {
		return nil
	}
	vobj, _ := site_obj_of(video_obj)
	iobj, _ := site_obj_of(item_obj)
	_, has_bit_rate := vobj["bit_rate"]
	_, has_play_addr_low := vobj["play_addr"]
	_, has_aweme := iobj["aweme_id"]
	_, has_bitrate_info := vobj["bitrateInfo"]
	_, has_play_addr_camel := vobj["playAddr"]
	is_aweme_ms := has_bit_rate || has_play_addr_low || has_aweme
	is_web_secs := has_bitrate_info || has_play_addr_camel
	if is_aweme_ms && !is_web_secs {
		return tt_ms_to_secs(raw.?)
	}
	if is_web_secs {
		if raw.? > 86_400 {
			return tt_ms_to_secs(raw.?)
		}
		return raw
	}
	if raw.? > 3_600 {
		return tt_ms_to_secs(raw.?)
	}
	return raw
}

tt_token_all_punct :: proc(token: string) -> bool {
	if len(token) == 0 {
		return false
	}
	for i in 0 ..< len(token) {
		c := token[i]
		if c == ',' || c == ';' || c == '|' || c == '-' || c == 0xc2 || c == 0xb7 {
			continue
		}
		return false
	}
	return true
}

tt_strip_trailing_hashtags :: proc(text: string, allocator := context.allocator) -> string {
	words := make([dynamic]string, context.temp_allocator)
	defer delete(words)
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
		append(&words, text[start:i])
	}
	stripped := false
	for len(words) > 0 {
		last := words[len(words) - 1]
		if strings.has_prefix(last, "#") || (stripped && tt_token_all_punct(last)) {
			pop(&words)
			stripped = true
		} else {
			break
		}
	}
	b := strings.builder_make(allocator)
	for idx in 0 ..< len(words) {
		if idx > 0 {
			strings.write_byte(&b, ' ')
		}
		strings.write_string(&b, words[idx])
	}
	joined := strings.to_string(b)
	if !stripped {
		return joined
	}
	trimmed := joined
	for len(trimmed) > 0 {
		c := trimmed[len(trimmed) - 1]
		if c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == ',' || c == ';' || c == '|' || c == '-' {
			trimmed = trimmed[:len(trimmed) - 1]
			continue
		}
		if c == 0xb7 && len(trimmed) >= 2 && trimmed[len(trimmed) - 2] == 0xc2 {
			trimmed = trimmed[:len(trimmed) - 2]
			continue
		}
		break
	}
	result := clone_string(trimmed, allocator)
	free_string(joined, allocator)
	return result
}

tt_extract_author :: proc(object: json.Value, allocator := context.allocator) -> (string, bool) {
	author := site_field(object, "author")
	raw := ""
	if text, ok := site_str_of(author); ok {
		raw = text
	} else if _, is_obj := site_obj_of(author); is_obj {
		for key in ([]string{"uniqueId", "unique_id", "nickname"}) {
			if atext, aok := site_str_field(author, key); aok {
				raw = atext
				break
			}
		}
	}
	if len(raw) == 0 {
		return "", false
	}
	joined := site_join_whitespace(raw, allocator)
	clean := joined
	for len(clean) > 0 && clean[0] == '@' {
		clean = clean[1:]
	}
	if len(clean) == 0 {
		free_string(joined, allocator)
		return "", false
	}
	if clean != joined {
		result := clone_string(clean, allocator)
		free_string(joined, allocator)
		return result, true
	}
	return joined, true
}

tt_extract_title :: proc(object: json.Value, id: string, allocator := context.allocator) -> (string, bool) {
	desc, _ := site_str_field(object, "desc")
	caption := tt_strip_trailing_hashtags(desc, allocator)
	defer free_string(caption, allocator)
	author, has_author := tt_extract_author(object, allocator)
	defer free_string(author, allocator)
	if len(caption) > 0 && has_author {
		suffix := strings.concatenate([]string{" (@", author, ")"}, allocator)
		defer free_string(suffix, allocator)
		if site_rune_count(caption) + site_rune_count(suffix) <= TT_MAX_TITLE {
			return strings.concatenate([]string{caption, suffix}, allocator), true
		}
		if site_rune_count(suffix) + 12 <= TT_MAX_TITLE {
			head := site_truncate_at_word(caption, TT_MAX_TITLE - site_rune_count(suffix), allocator)
			defer free_string(head, allocator)
			return strings.concatenate([]string{head, suffix}, allocator), true
		}
		joined := strings.concatenate([]string{caption, suffix}, allocator)
		defer free_string(joined, allocator)
		return site_truncate_at_word(joined, TT_MAX_TITLE, allocator), true
	}
	if len(caption) > 0 {
		return site_truncate_at_word(caption, TT_MAX_TITLE, allocator), true
	}
	if has_author {
		joined := strings.concatenate([]string{"@", author, " ", id}, allocator)
		defer free_string(joined, allocator)
		return site_truncate_at_word(joined, TT_MAX_TITLE, allocator), true
	}
	return "", false
}

tt_merge_or_push :: proc(out: ^[dynamic]TikTok_Video, video: ^TikTok_Video, allocator := context.allocator) {
	for i in 0 ..< len(out^) {
		if out^[i].id != video.id {
			continue
		}
		if !out^[i].has_title && video.has_title {
			out^[i].title = video.title
			out^[i].has_title = true
			video.title = ""
			video.has_title = false
		}
		if out^[i].duration_secs == nil && video.duration_secs != nil {
			out^[i].duration_secs = video.duration_secs
		}
		for stream in video.streams {
			dup := false
			for existing in out^[i].streams {
				if existing.url == stream.url {
					dup = true
				}
			}
			if dup {
				tiktok_stream_destroy(stream, allocator)
			} else {
				append(&out^[i].streams, stream)
			}
		}
		delete(video.streams)
		free_string(video.id, allocator)
		free_string(video.title, allocator)
		return
	}
	append(out, video^)
}

tt_codec_label :: proc(raw: string) -> string {
	lower := lower_owned(trim_space(raw), context.temp_allocator)
	if strings.contains(lower, "h265") || strings.contains(lower, "hevc") || strings.contains(lower, "bytevc1") {
		return "HEVC"
	}
	if strings.contains(lower, "av1") || strings.contains(lower, "bytevc2") {
		return "AV1"
	}
	return ""
}

tt_stream_better :: proc(candidate: TikTok_Stream, current: TikTok_Stream) -> bool {
	cand_bw: u64 = 0
	curr_bw: u64 = 0
	if candidate.bitrate != nil {
		cand_bw = candidate.bitrate.?
	}
	if current.bitrate != nil {
		curr_bw = current.bitrate.?
	}
	if cand_bw != curr_bw {
		return cand_bw > curr_bw
	}
	cand_size: u64 = 0
	curr_size: u64 = 0
	if candidate.data_size != nil {
		cand_size = candidate.data_size.?
	}
	if current.data_size != nil {
		curr_size = current.data_size.?
	}
	if cand_size != curr_size {
		return cand_size > curr_size
	}
	cand_h264 := len(tt_codec_label(candidate.codec)) == 0
	curr_h264 := len(tt_codec_label(current.codec)) == 0
	return cand_h264 && !curr_h264
}

TikTok_Entry :: struct {
	width:     Maybe(u32),
	height:    Maybe(u32),
	bytes:     Maybe(u64),
	estimated: bool,
	duration:  Maybe(f64),
	label:     string,
	source:    Media_Source,
	url:       string,
}

tiktok_entry_destroy :: proc(entry: TikTok_Entry, allocator := context.allocator) {
	free_string(entry.label, allocator)
	free_string(entry.url, allocator)
	media_source_destroy(entry.source, allocator)
}

tiktok_entries_destroy :: proc(list: [dynamic]TikTok_Entry, allocator := context.allocator) {
	for e in list {
		tiktok_entry_destroy(e, allocator)
	}
	delete(list)
}

tt_entry_less :: proc(a, b: TikTok_Entry) -> bool {
	area_a: u64 = 0
	area_b: u64 = 0
	if a.width != nil && a.height != nil {
		area_a = u64(a.width.?) * u64(a.height.?)
	}
	if b.width != nil && b.height != nil {
		area_b = u64(b.width.?) * u64(b.height.?)
	}
	return area_a > area_b
}

tiktok_entries :: proc(video: TikTok_Video, allocator := context.allocator) -> [dynamic]TikTok_Entry {
	clean_exists := false
	for s in video.streams {
		if !s.watermarked {
			clean_exists = true
		}
	}
	chosen_idx := make([dynamic]int, context.temp_allocator)
	defer delete(chosen_idx)
	chosen_w := make([dynamic]Maybe(u32), context.temp_allocator)
	defer delete(chosen_w)
	chosen_h := make([dynamic]Maybe(u32), context.temp_allocator)
	defer delete(chosen_h)
	for i in 0 ..< len(video.streams) {
		stream := video.streams[i]
		if clean_exists && stream.watermarked {
			continue
		}
		w: Maybe(u32)
		h: Maybe(u32)
		if stream.width != nil && stream.height != nil && stream.width.? > 0 && stream.height.? > 0 {
			w = stream.width
			h = stream.height
		}
		found := -1
		for j in 0 ..< len(chosen_idx) {
			if chosen_w[j] == w && chosen_h[j] == h {
				found = j
				break
			}
		}
		if found >= 0 {
			if tt_stream_better(stream, video.streams[chosen_idx[found]]) {
				chosen_idx[found] = i
			}
		} else {
			append(&chosen_idx, i)
			append(&chosen_w, w)
			append(&chosen_h, h)
		}
	}
	any_sized := false
	for w in chosen_w {
		if w != nil {
			any_sized = true
		}
	}
	duration_s: Maybe(f64)
	if video.duration_secs != nil && video.duration_secs.? > 0 {
		duration_s = f64(video.duration_secs.?)
	}
	out := make([dynamic]TikTok_Entry, allocator)
	for j in 0 ..< len(chosen_idx) {
		if any_sized && chosen_w[j] == nil {
			continue
		}
		tt_append_entry(&out, video.streams[chosen_idx[j]], chosen_w[j], chosen_h[j], duration_s, allocator)
	}
	slice.stable_sort_by(out[:], tt_entry_less)
	return out
}

tt_append_entry :: proc(out: ^[dynamic]TikTok_Entry, stream: TikTok_Stream, w: Maybe(u32), h: Maybe(u32), duration_s: Maybe(f64), allocator := context.allocator) {
	entry: TikTok_Entry
	entry.width = w
	entry.height = h
	entry.duration = duration_s
	bytes: Maybe(u64)
	estimated := true
	if stream.data_size != nil && stream.data_size.? > 0 {
		bytes = stream.data_size
		estimated = false
	} else {
		bytes = estimate_size(stream.bitrate, duration_s)
	}
	entry.bytes = bytes
	entry.estimated = estimated && bytes != nil
	codec := tt_codec_label(stream.codec)
	if w != nil && h != nil {
		entry.label = site_label_wxh_codec_mib(w.?, h.?, codec, bytes, estimated, allocator)
	} else {
		b := strings.builder_make(allocator)
		strings.write_string(&b, "MP4")
		if len(codec) > 0 {
			strings.write_byte(&b, ' ')
			strings.write_string(&b, codec)
		}
		if bytes != nil && bytes.? > 0 {
			site_write_mib_label(&b, bytes.?, estimated)
		}
		entry.label = strings.to_string(b)
	}
	entry.url = clone_string(stream.url, allocator)
	entry.source = Direct_Source{url = clone_string(stream.url, allocator)}
	append(out, entry)
}

tt_video_menu :: proc(video: TikTok_Video, allocator := context.allocator) -> (menu: Video_Menu, ok: bool) {
	entries := tiktok_entries(video, allocator)
	defer tiktok_entries_destroy(entries, allocator)
	if len(entries) == 0 {
		return {}, false
	}
	title := video.title
	if !video.has_title {
		title = strings.concatenate([]string{"tiktok_", video.id}, context.temp_allocator)
	}
	menu.kind = .Video
	menu.items = make([dynamic]Video_Option, allocator)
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
		item.title = clone_string(title, allocator)
		item.has_title = true
		append(&menu.items, item)
	}
	return menu, true
}

tiktok_menus :: proc(scripts: []string, target_id: string, page_url: string, allocator := context.allocator) -> [dynamic]Video_Menu {
	out := make([dynamic]Video_Menu, allocator)
	target := trim_space(target_id)
	if len(target) == 0 {
		if url_id, ok := tiktok_video_id_from_url(page_url); ok {
			target = url_id
		}
	}
	if len(target) == 0 {
		return out
	}
	videos := tiktok_videos(scripts, allocator)
	defer tiktok_videos_destroy(videos, allocator)
	for video in videos {
		if video.id != target {
			continue
		}
		if menu, ok := tt_video_menu(video, allocator); ok {
			append(&out, menu)
		}
	}
	return out
}