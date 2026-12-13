package detect

import "core:encoding/json"
import "core:slice"
import "core:strings"

// Facebook handler: page-data JSON (anchors, progressive HD/SD files,
// inline DASH manifest, story/own titles) and one menu entry per real
// frame size, largest first. Port of crates/fdm-detect/src/facebook.

FB_MAX_TITLE :: 100

Fb_File :: struct {
	quality:    string,
	short_side: Maybe(u32),
	url:        string,
}

fb_file_destroy :: proc(f: Fb_File, allocator := context.allocator) {
	free_string(f.quality, allocator)
	free_string(f.url, allocator)
}

Fb_Video :: struct {
	id:           string,
	title:        string,
	has_title:    bool,
	files:        [dynamic]Fb_File,
	manifest:     string,
	has_manifest: bool,
}

fb_video_destroy :: proc(video: Fb_Video, allocator := context.allocator) {
	free_string(video.id, allocator)
	free_string(video.title, allocator)
	for f in video.files {
		fb_file_destroy(f, allocator)
	}
	delete(video.files)
	free_string(video.manifest, allocator)
}

fb_videos_destroy :: proc(list: [dynamic]Fb_Video, allocator := context.allocator) {
	for v in list {
		fb_video_destroy(v, allocator)
	}
	delete(list)
}

FB_ANCHORS :: []string{"node", "video", "data", "media", "playback_video", "payload", "videoData", "channel_tab_popular_video"}
FB_HD_KEYS :: []string{"browser_native_hd_url", "playable_url_quality_hd", "hd_src_no_ratelimit", "hd_src"}
FB_SD_KEYS :: []string{"browser_native_sd_url", "playable_url", "sd_src_no_ratelimit", "sd_src"}
FB_VIDEO_KEYS :: []string{"augments", "dash_manifest_url", "dash_manifest", "dash_manifests", "videoDeliveryResponseFragment", "videoDeliveryLegacyFields", "progressive_urls", "browser_native_hd_url", "browser_native_sd_url", "playable_url", "playable_url_quality_hd", "hd_src", "sd_src"}

facebook_videos :: proc(scripts: []string, allocator := context.allocator) -> [dynamic]Fb_Video {
	out := make([dynamic]Fb_Video, allocator)
	parents := make([dynamic]json.Value, context.temp_allocator)
	defer delete(parents)
	for script in scripts {
		roots := site_json_roots(script, allocator)
		for root in roots {
			fb_walk(root, &parents, &out, allocator, 0)
		}
		site_json_roots_destroy(roots, allocator)
	}
	write := 0
	for read in 0 ..< len(out) {
		if len(out[read].files) == 0 && !out[read].has_manifest {
			fb_video_destroy(out[read], allocator)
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

fb_walk :: proc(value: json.Value, parents: ^[dynamic]json.Value, out: ^[dynamic]Fb_Video, allocator := context.allocator, depth: int) {
	if depth >= 128 {
		return
	}
	obj, is_obj := site_obj_of(value)
	if is_obj {
		for key, child in obj {
			if fb_is_anchor(key) {
				fb_anchored_add(key, child, parents^[:], value, out, allocator)
			}
		}
		append(parents, value)
		for _, child in obj {
			fb_walk(child, parents, out, allocator, depth + 1)
		}
		pop(parents)
		return
	}
	arr, is_arr := site_arr_of(value)
	if is_arr {
		for item in arr {
			fb_walk(item, parents, out, allocator, depth + 1)
		}
	}
}

fb_is_anchor :: proc(key: string) -> bool {
	for a in FB_ANCHORS {
		if key == a {
			return true
		}
	}
	return false
}

fb_video_object :: proc(o: json.Value) -> (video: json.Value, ok: bool) {
	obj, _ := site_obj_of(o)
	if _, has := obj["video_status_type"]; has {
		return o, true
	}
	for inner_key in ([]string{"media", "playback_video"}) {
		inner := site_field(o, inner_key)
		if iobj, iok := site_obj_of(inner); iok {
			if _, has := iobj["video_status_type"]; has {
				return inner, true
			}
		}
	}
	for k in FB_VIDEO_KEYS {
		if _, has := obj[k]; has {
			return o, true
		}
	}
	return nil, false
}

fb_anchored_add :: proc(key: string, child: json.Value, parents: []json.Value, holder: json.Value, out: ^[dynamic]Fb_Video, allocator := context.allocator) {
	if key == "videoData" || key == "payload" {
		if arr, is_arr := site_arr_of(child); is_arr {
			for item in arr {
				if _, is_obj := site_obj_of(item); is_obj {
					fb_add_video(item, true, parents, holder, out, allocator)
				}
			}
			return
		}
	}
	if key == "payload" {
		if _, is_obj := site_obj_of(child); is_obj {
			fb_add_video(child, true, parents, holder, out, allocator)
		}
		return
	}
	if key == "node" {
		if _, is_obj := site_obj_of(child); is_obj {
			typename, _ := site_str_field(child, "__typename")
			if eq_ignore_case(typename, "video") {
				fb_add_video(child, false, parents, holder, out, allocator)
			} else if video, ok := fb_video_object(child); ok {
				fb_add_video(video, false, parents, holder, out, allocator)
			}
		}
		return
	}
	if _, is_obj := site_obj_of(child); is_obj {
		if video, ok := fb_video_object(child); ok {
			fb_add_video(video, false, parents, holder, out, allocator)
		}
	}
}

fb_add_video :: proc(object: json.Value, legacy: bool, parents: []json.Value, holder: json.Value, out: ^[dynamic]Fb_Video, allocator := context.allocator) {
	id, id_ok := fb_video_id(object, legacy, allocator)
	if !id_ok {
		return
	}
	defer free_string(id, allocator)
	title, has_title := fb_own_title(object, allocator)
	if !has_title {
		title, has_title = fb_story_title(holder, allocator)
	}
	if !has_title {
		for i := len(parents) - 1; i >= 0 && !has_title; i -= 1 {
			title, has_title = fb_story_title(parents[i], allocator)
		}
	}
	for i in 0 ..< len(out^) {
		if out^[i].id == id {
			fb_merge_into(&out^[i], title, has_title, object, allocator)
			free_string(title, allocator)
			return
		}
	}
	video: Fb_Video
	video.id = clone_string(id, allocator)
	video.title = title
	video.has_title = has_title
	video.files = fb_files(object, allocator)
	video.manifest, video.has_manifest = fb_manifest(object, allocator)
	append(out, video)
}

fb_merge_into :: proc(known: ^Fb_Video, title: string, has_title: bool, object: json.Value, allocator := context.allocator) {
	if !known.has_title && has_title {
		known.title = clone_string(title, allocator)
		known.has_title = true
	}
	if len(known.files) == 0 {
		known.files = fb_files(object, allocator)
	}
	if !known.has_manifest {
		known.manifest, known.has_manifest = fb_manifest(object, allocator)
	}
}

fb_story_title :: proc(o: json.Value, allocator := context.allocator) -> (string, bool) {
	message := site_field(o, "message")
	text, ok := site_str_field(message, "text")
	if !ok {
		return "", false
	}
	return site_clean_title(text, allocator)
}

fb_own_title :: proc(o: json.Value, allocator := context.allocator) -> (string, bool) {
	if name, ok := site_str_field(o, "name"); ok {
		if cleaned, cok := site_clean_title(name, allocator); cok {
			return cleaned, true
		}
	}
	for key in ([]string{"savable_title", "savable_description", "title", "message"}) {
		inner := site_field(o, key)
		if text, ok := site_str_field(inner, "text"); ok {
			if cleaned, cok := site_clean_title(text, allocator); cok {
				return cleaned, true
			}
		}
	}
	return "", false
}

fb_video_id :: proc(o: json.Value, legacy: bool, allocator := context.allocator) -> (string, bool) {
	keys := []string{"videoId", "video_id", "legacy_fbid", "id"}
	if legacy {
		keys = []string{"videoId", "video_id"}
	}
	fallback := ""
	has_fallback := false
	for key in keys {
		id, ok := site_id_owned(site_field(o, key), allocator)
		if !ok {
			continue
		}
		if len(id) >= 5 && fb_all_digits(id) {
			if has_fallback {
				free_string(fallback, allocator)
			}
			return id, true
		}
		if !has_fallback {
			fallback = id
			has_fallback = true
		} else {
			free_string(id, allocator)
		}
	}
	return fallback, has_fallback
}

fb_all_digits :: proc(s: string) -> bool {
	if len(s) == 0 {
		return false
	}
	for i in 0 ..< len(s) {
		if s[i] < '0' || s[i] > '9' {
			return false
		}
	}
	return true
}

fb_find :: proc(o: json.Value, key: string) -> json.Value {
	obj, ok := site_obj_of(o)
	if !ok {
		return nil
	}
	if v, has := obj[key]; has && v != nil {
		if _, is_null := v.(json.Null); !is_null {
			return v
		}
	}
	for _, child in obj {
		if _, is_obj := site_obj_of(child); is_obj {
			if found := fb_find(child, key); found != nil {
				return found
			}
		}
	}
	return nil
}

fb_manifest :: proc(o: json.Value, allocator := context.allocator) -> (string, bool) {
	if listed_arr, is_arr := site_arr_of(fb_find(o, "dash_manifests")); is_arr {
		for entry in listed_arr {
			if text, ok := site_str_field(entry, "manifest_xml"); ok && len(text) > 0 {
				return clone_string(text, allocator), true
			}
		}
	}
	for key in ([]string{"manifest_xml", "playlist", "dash_manifest"}) {
		if text, ok := site_str_of(fb_find(o, key)); ok && fb_looks_like_mpd_text(text) {
			return clone_string(text, allocator), true
		}
	}
	return "", false
}

fb_looks_like_mpd_text :: proc(text: string) -> bool {
	head := text
	if len(head) > 300 {
		head = head[:300]
	}
	return strings.contains(head, "<MPD") || strings.contains(head, ":dash:schema:mpd:")
}

fb_files :: proc(o: json.Value, allocator := context.allocator) -> [dynamic]Fb_File {
	out := make([dynamic]Fb_File, allocator)
	if arr, is_arr := site_arr_of(fb_find(o, "progressive_urls")); is_arr {
		for entry in arr {
			if _, is_obj := site_obj_of(entry); !is_obj {
				continue
			}
			url, ok := site_str_field(entry, "progressive_url")
			if !ok || !site_valid_media_url(url) {
				continue
			}
			quality := ""
			if qv := fb_find(entry, "quality"); qv != nil {
				if qs, qok := site_str_of(qv); qok {
					quality = qs
				}
			}
			file: Fb_File
			file.quality = upper_owned(quality, allocator)
			file.short_side = site_efg_short_side(url)
			file.url = clone_string(url, allocator)
			append(&out, file)
		}
		if len(out) > 0 {
			return out
		}
	}
	for row in 0 ..< 2 {
		label := "HD"
		keys := FB_HD_KEYS
		if row == 1 {
			label = "SD"
			keys = FB_SD_KEYS
		}
		found_url := ""
		for k in keys {
			if text, ok := site_str_of(fb_find(o, k)); ok && site_valid_media_url(text) {
				found_url = text
				break
			}
		}
		if len(found_url) == 0 {
			continue
		}
		dup := false
		for f in out {
			if f.url == found_url {
				dup = true
			}
		}
		if dup {
			continue
		}
		file: Fb_File
		file.quality = clone_string(label, allocator)
		file.short_side = site_efg_short_side(found_url)
		file.url = clone_string(found_url, allocator)
		append(&out, file)
	}
	return out
}

Fb_Entry :: struct {
	width:     Maybe(u32),
	height:    Maybe(u32),
	label:     string,
	source:    Media_Source,
	url:       string,
}

fb_entry_destroy :: proc(entry: Fb_Entry, allocator := context.allocator) {
	free_string(entry.label, allocator)
	free_string(entry.url, allocator)
	media_source_destroy(entry.source, allocator)
}

fb_entries_destroy :: proc(list: [dynamic]Fb_Entry, allocator := context.allocator) {
	for e in list {
		fb_entry_destroy(e, allocator)
	}
	delete(list)
}

fb_entry_less :: proc(a, b: Fb_Entry) -> bool {
	area_a: u64 = 0
	area_b: u64 = 0
	h_a: u64 = 0
	h_b: u64 = 0
	if a.width != nil && a.height != nil {
		area_a = u64(a.width.?) * u64(a.height.?)
		h_a = u64(a.height.?)
	}
	if b.width != nil && b.height != nil {
		area_b = u64(b.width.?) * u64(b.height.?)
		h_b = u64(b.height.?)
	}
	if area_a != area_b {
		return area_a > area_b
	}
	return h_a > h_b
}

facebook_entries :: proc(video: Fb_Video, allocator := context.allocator) -> [dynamic]Fb_Entry {
	manifest_text := video.manifest
	streams := site_read_dash_streams(manifest_text, "https://www.facebook.com/", allocator)
	defer site_dash_streams_destroy(&streams, allocator)
	out := make([dynamic]Fb_Entry, allocator)
	for file in video.files {
		entry: Fb_Entry
		size: Maybe([2]u32)
		if file.short_side != nil {
			size = site_scaled_frame_size(file.short_side.?, streams.aspect_w, streams.aspect_h, streams.has_aspect)
		}
		dup := false
		if size != nil {
			for existing in out {
				if existing.width == size.?[0] && existing.height == size.?[1] {
					dup = true
				}
			}
		}
		if dup {
			continue
		}
		if size != nil {
			entry.width = size.?[0]
			entry.height = size.?[1]
			entry.label = site_label_wxh(size.?[0], size.?[1], allocator)
		} else if file.short_side != nil {
			b := strings.builder_make(allocator)
			write_u64_to_builder(&b, u64(file.short_side.?))
			strings.write_byte(&b, 'p')
			entry.label = strings.to_string(b)
		} else {
			entry.label = strings.concatenate([]string{"quality ", file.quality}, allocator)
		}
		entry.url = clone_string(file.url, allocator)
		entry.source = Direct_Source{url = clone_string(file.url, allocator)}
		append(&out, entry)
	}
	if streams.has_audio {
		for stream in streams.video {
			dup := false
			for existing in out {
				if existing.width == stream.width && existing.height == stream.height {
					dup = true
				}
			}
			if dup {
				continue
			}
			entry: Fb_Entry
			entry.width = stream.width
			entry.height = stream.height
			total_bw := saturating_add_u64(stream.bandwidth, streams.audio.bandwidth)
			bytes := estimate_size(total_bw, streams.duration)
			entry.label = site_label_wxh_codec_mib(stream.width, stream.height, stream.codec, bytes, true, allocator)
			hs: Hls_Source
			hs.playlist = site_direct_url(stream.url, "mp4", allocator)
			hs.audio = site_direct_url(streams.audio.url, "m4a", allocator)
			hs.has_audio = true
			entry.source = hs
			entry.url = clone_string(stream.url, allocator)
			append(&out, entry)
		}
	}
	slice.stable_sort_by(out[:], fb_entry_less)
	return out
}

facebook_menu :: proc(video: Fb_Video, allocator := context.allocator) -> (menu: Video_Menu, ok: bool) {
	entries := facebook_entries(video, allocator)
	defer fb_entries_destroy(entries, allocator)
	if len(entries) == 0 {
		return {}, false
	}
	menu.kind = .Video
	menu.items = make([dynamic]Video_Option, allocator)
	for entry in entries {
		item: Video_Option
		item.info.width = entry.width
		item.info.height = entry.height
		item.label = clone_string(entry.label, allocator)
		_, is_direct := entry.source.(Direct_Source)
		if is_direct {
			item.ext = site_ext_of_url(entry.url, allocator)
		} else {
			item.ext = clone_string("MP4", allocator)
		}
		item.source = media_source_clone(entry.source, allocator)
		if video.has_title {
			item.title = clone_string(video.title, allocator)
			item.has_title = true
		}
		append(&menu.items, item)
	}
	return menu, true
}

facebook_menus :: proc(scripts: []string, allocator := context.allocator) -> [dynamic]Video_Menu {
	out := make([dynamic]Video_Menu, allocator)
	videos := facebook_videos(scripts, allocator)
	defer fb_videos_destroy(videos, allocator)
	for video in videos {
		if menu, ok := facebook_menu(video, allocator); ok {
			append(&out, menu)
		}
	}
	return out
}