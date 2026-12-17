package detect

import "core:encoding/json"
import "core:slice"
import "core:strings"

// Instagram handler: page/API JSON (nested Relay JSON strings,
// carousel children, video_versions / video_url, inline DASH
// manifest, caption titles) and one menu entry per frame size.
// Port of crates/fdm-detect/src/instagram.

IG_MAX_WALK_DEPTH :: 48
IG_MAX_NESTED_DEPTH :: 3

Ig_File :: struct {
	width:       Maybe(u32),
	height:      Maybe(u32),
	short_side:  Maybe(u32),
	format_type: Maybe(u32),
	url:         string,
}

ig_file_destroy :: proc(f: Ig_File, allocator := context.allocator) {
	free_string(f.url, allocator)
}

Ig_Video :: struct {
	pk:             string,
	has_pk:         bool,
	parent_pk:      string,
	has_parent_pk:  bool,
	code:           string,
	has_code:       bool,
	title:          string,
	has_title:      bool,
	duration_ms:    Maybe(u64),
	carousel_index: Maybe(u32),
	files:          [dynamic]Ig_File,
	manifest:       string,
	has_manifest:   bool,
}

ig_video_destroy :: proc(video: Ig_Video, allocator := context.allocator) {
	free_string(video.pk, allocator)
	free_string(video.parent_pk, allocator)
	free_string(video.code, allocator)
	free_string(video.title, allocator)
	for f in video.files {
		ig_file_destroy(f, allocator)
	}
	delete(video.files)
	free_string(video.manifest, allocator)
}

ig_videos_destroy :: proc(list: [dynamic]Ig_Video, allocator := context.allocator) {
	for v in list {
		ig_video_destroy(v, allocator)
	}
	delete(list)
}

ig_normalize_pk :: proc(raw: string) -> (head: string, ok: bool) {
	head = raw
	if us := strings.index_byte(raw, '_'); us >= 0 {
		head = raw[:us]
	}
	if len(head) == 0 || !fb_all_digits(head) {
		return "", false
	}
	return head, true
}

ig_video_matches_own_pk :: proc(video: Ig_Video, target: string) -> bool {
	t := trim_space(target)
	if len(t) == 0 || !video.has_pk {
		return false
	}
	if video.pk == t {
		return true
	}
	head, ok := ig_normalize_pk(t)
	return ok && head == video.pk
}

ig_video_matches_parent_pk :: proc(video: Ig_Video, target: string) -> bool {
	t := trim_space(target)
	if len(t) == 0 || !video.has_parent_pk {
		return false
	}
	if video.parent_pk == t {
		return true
	}
	head, ok := ig_normalize_pk(t)
	return ok && head == video.parent_pk
}

ig_video_matches_code :: proc(video: Ig_Video, target: string) -> bool {
	t := trim_space(target)
	return len(t) > 0 && video.has_code && video.code == t
}

ig_video_matches_id :: proc(video: Ig_Video, target: string) -> bool {
	return ig_video_matches_own_pk(video, target) || ig_video_matches_parent_pk(video, target) || ig_video_matches_code(video, target)
}

ig_video_canonical_id :: proc(video: Ig_Video) -> (id: string, ok: bool) {
	if video.has_pk {
		return video.pk, true
	}
	if video.has_code {
		return video.code, true
	}
	return "", false
}

Ig_Walk_Ctx :: struct {
	code:           string,
	has_code:       bool,
	title:          string,
	has_title:      bool,
	parent_pk:      string,
	has_parent_pk:  bool,
	carousel_index: Maybe(u32),
	nested_depth:   int,
}

instagram_videos :: proc(scripts: []string, allocator := context.allocator) -> [dynamic]Ig_Video {
	out := make([dynamic]Ig_Video, allocator)
	for script in scripts {
		roots := site_json_roots(script, allocator)
		for root in roots {
			ctx: Ig_Walk_Ctx
			ig_walk(root, ctx, 0, &out, allocator)
		}
		site_json_roots_destroy(roots, allocator)
	}
	write := 0
	for read in 0 ..< len(out) {
		if len(out[read].files) == 0 && !out[read].has_manifest {
			ig_video_destroy(out[read], allocator)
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

ig_walk :: proc(value: json.Value, ctx: Ig_Walk_Ctx, depth: int, out: ^[dynamic]Ig_Video, allocator := context.allocator) {
	if depth >= IG_MAX_WALK_DEPTH {
		return
	}
	if _, is_obj := site_obj_of(value); is_obj {
		ig_walk_object(value, ctx, depth, out, allocator)
		return
	}
	if arr, is_arr := site_arr_of(value); is_arr {
		for item in arr {
			ig_walk(item, ctx, depth + 1, out, allocator)
		}
		return
	}
	if text, is_str := site_str_of(value); is_str {
		ig_maybe_walk_nested(text, ctx, depth, out, allocator)
	}
}

ig_walk_object :: proc(object: json.Value, ctx: Ig_Walk_Ctx, depth: int, out: ^[dynamic]Ig_Video, allocator := context.allocator) {
	own_pk, has_own_pk := ig_extract_pk(object, allocator)
	defer free_string(own_pk, allocator)
	own_code, has_own_code := ig_extract_code(object)
	own_title, has_own_title := ig_extract_title(object, allocator)
	defer free_string(own_title, allocator)
	if video, ok := ig_extract_video(object, ctx, own_pk, has_own_pk, own_code, has_own_code, own_title, has_own_title, allocator); ok {
		ig_merge_or_push(out, &video, allocator)
	}
	carousel_ctx := ctx
	if has_own_code {
		carousel_ctx.code = own_code
		carousel_ctx.has_code = true
	}
	if has_own_title {
		carousel_ctx.title = own_title
		carousel_ctx.has_title = true
	}
	if has_own_pk {
		carousel_ctx.parent_pk = own_pk
		carousel_ctx.has_parent_pk = true
	}
	media_child_ctx := carousel_ctx
	media_child_ctx.parent_pk = ctx.parent_pk
	media_child_ctx.has_parent_pk = ctx.has_parent_pk
	neutral_ctx: Ig_Walk_Ctx
	neutral_ctx.nested_depth = ctx.nested_depth
	if arr, is_arr := site_arr_of(site_field(object, "carousel_media")); is_arr {
		ig_walk_carousel(arr, carousel_ctx, depth, out, allocator)
	}
	if edges_obj := site_field(object, "edge_sidecar_to_children"); edges_obj != nil {
		if arr, is_arr := site_arr_of(site_field(edges_obj, "edges")); is_arr {
			ig_walk_carousel(arr, carousel_ctx, depth, out, allocator)
		}
	}
	obj, _ := site_obj_of(object)
	for key, child in obj {
		if key == "carousel_media" || key == "edge_sidecar_to_children" || key == "video_dash_manifest" || key == "video_versions" {
			continue
		}
		child_ctx := neutral_ctx
		if key == "media" || key == "media_or_ad" || key == "original_media" || key == "explore_story" || key == "shortcode_media" || key == "node" {
			child_ctx = media_child_ctx
		}
		ig_walk(child, child_ctx, depth + 1, out, allocator)
	}
}

ig_walk_carousel :: proc(items: json.Array, ctx: Ig_Walk_Ctx, depth: int, out: ^[dynamic]Ig_Video, allocator := context.allocator) {
	for idx in 0 ..< len(items) {
		item_ctx := ctx
		item_ctx.carousel_index = u32(idx + 1)
		target := json.Value(items[idx])
		if node := site_field(target, "node"); node != nil {
			target = node
		}
		ig_walk(target, item_ctx, depth + 1, out, allocator)
	}
}

ig_maybe_walk_nested :: proc(text: string, ctx: Ig_Walk_Ctx, depth: int, out: ^[dynamic]Ig_Video, allocator := context.allocator) {
	if ctx.nested_depth >= IG_MAX_NESTED_DEPTH {
		return
	}
	trimmed := trim_space(text)
	if !(strings.has_prefix(trimmed, "{") || strings.has_prefix(trimmed, "[")) {
		return
	}
	if !strings.contains(trimmed, "video_versions") && !strings.contains(trimmed, "video_dash_manifest") && !strings.contains(trimmed, "video_url") && !strings.contains(trimmed, "GraphVideo") {
		return
	}
	parsed, err := json.parse_string(trimmed, .JSON, true, allocator)
	if err != nil {
		return
	}
	defer json.destroy_value(parsed, allocator)
	nested_ctx: Ig_Walk_Ctx
	nested_ctx.nested_depth = ctx.nested_depth + 1
	ig_walk(parsed, nested_ctx, depth + 1, out, allocator)
}

ig_extract_video :: proc(object: json.Value, ctx: Ig_Walk_Ctx, own_pk: string, has_own_pk: bool, own_code: string, has_own_code: bool, own_title: string, has_own_title: bool, allocator := context.allocator) -> (video: Ig_Video, ok: bool) {
	video.files = ig_extract_files(object, allocator)
	video.manifest, video.has_manifest = ig_extract_manifest(object, allocator)
	if len(video.files) == 0 && !video.has_manifest {
		delete(video.files)
		return {}, false
	}
	if has_own_pk {
		video.pk = clone_string(own_pk, allocator)
		video.has_pk = true
	}
	if ctx.has_parent_pk {
		video.parent_pk = clone_string(ctx.parent_pk, allocator)
		video.has_parent_pk = true
	}
	video.code, video.has_code = ig_clone_or_inherited(own_code, has_own_code, ctx.code, ctx.has_code, allocator)
	title_text := own_title
	title_has := has_own_title
	if !title_has && ctx.has_title {
		title_text = ctx.title
		title_has = true
	}
	if title_has {
		video.title = clone_string(title_text, allocator)
		video.has_title = true
		if ctx.carousel_index != nil {
			suffix := strings.concatenate([]string{" (", site_format_i64(i64(ctx.carousel_index.?), context.temp_allocator), ")"}, context.temp_allocator)
			if !strings.has_suffix(video.title, suffix) {
				with_suffix := strings.concatenate([]string{video.title, suffix}, allocator)
				free_string(video.title, allocator)
				video.title = with_suffix
			}
		}
	}
	video.duration_ms = ig_extract_duration_ms(object)
	video.carousel_index = ctx.carousel_index
	return video, true
}

ig_clone_or_inherited :: proc(own: string, has_own: bool, inherited: string, has_inherited: bool, allocator := context.allocator) -> (string, bool) {
	if has_own {
		return clone_string(own, allocator), true
	}
	if has_inherited {
		return clone_string(inherited, allocator), true
	}
	return "", false
}

ig_extract_files :: proc(object: json.Value, allocator := context.allocator) -> [dynamic]Ig_File {
	out := make([dynamic]Ig_File, allocator)
	if arr, is_arr := site_arr_of(site_field(object, "video_versions")); is_arr {
		for entry in arr {
			if _, is_obj := site_obj_of(entry); !is_obj {
				continue
			}
			url, ok := site_str_field(entry, "url")
			if !ok || !site_valid_media_url(url) {
				continue
			}
			dup := false
			for f in out {
				if f.url == url {
					dup = true
				}
			}
			if dup {
				continue
			}
			file: Ig_File
			file.width = site_u32_field(entry, "width")
			file.height = site_u32_field(entry, "height")
			file.short_side = site_efg_short_side(url)
			file.format_type = site_u32_field(entry, "type")
			file.url = clone_string(url, allocator)
			append(&out, file)
		}
	}
	if url, ok := site_str_field(object, "video_url"); ok && site_valid_media_url(url) {
		dup := false
		for f in out {
			if f.url == url {
				dup = true
			}
		}
		if !dup {
			file: Ig_File
			dims := site_field(object, "dimensions")
			file.width = site_u32_field(dims, "width")
			file.height = site_u32_field(dims, "height")
			file.short_side = site_efg_short_side(url)
			file.url = clone_string(url, allocator)
			append(&out, file)
		}
	}
	return out
}

ig_extract_manifest :: proc(object: json.Value, allocator := context.allocator) -> (string, bool) {
	text, ok := site_str_field(object, "video_dash_manifest")
	if !ok || !fb_looks_like_mpd_text(text) {
		return "", false
	}
	return clone_string(text, allocator), true
}

ig_extract_pk :: proc(object: json.Value, allocator := context.allocator) -> (string, bool) {
	for key in ([]string{"pk", "id"}) {
		v := site_field(object, key)
		if text, ok := site_str_of(v); ok && len(text) > 0 {
			if head, hok := ig_normalize_pk(text); hok {
				return clone_string(head, allocator), true
			}
			continue
		}
		if _, is_int := v.(json.Integer); is_int {
			return site_id_owned(v, allocator)
		}
	}
	return "", false
}

ig_extract_code :: proc(object: json.Value) -> (string, bool) {
	for key in ([]string{"code", "shortcode"}) {
		if text, ok := site_str_field(object, key); ok && len(text) > 0 {
			return text, true
		}
	}
	return "", false
}

ig_extract_duration_ms :: proc(object: json.Value) -> Maybe(u64) {
	v := site_field(object, "video_duration")
	if n, ok := site_u64_of(v); ok {
		if n == 0 {
			return nil
		}
		if n > max(u64) / 1000 {
			return max(u64)
		}
		return n * 1000
	}
	seconds, is_float := v.(json.Float)
	if !is_float || !(seconds > 0) || seconds != seconds {
		return nil
	}
	if seconds * 1000.0 > 86_400_000.0 {
		return nil
	}
	ms := round_pos_u64(seconds * 1000.0)
	if ms == 0 {
		return nil
	}
	return ms
}

ig_extract_title :: proc(object: json.Value, allocator := context.allocator) -> (string, bool) {
	if text, ok := site_str_field(object, "title"); ok && !eq_ignore_case(text, "title") {
		if cleaned, cok := site_clean_title(text, allocator); cok {
			return cleaned, true
		}
	}
	if text, ok := site_str_field(site_field(object, "caption"), "text"); ok {
		if cleaned, cok := site_clean_title(text, allocator); cok {
			return cleaned, true
		}
	}
	edges := site_field(site_field(object, "edge_media_to_caption"), "edges")
	if arr, is_arr := site_arr_of(edges); is_arr && len(arr) > 0 {
		if text, ok := site_str_field(site_field(arr[0], "node"), "text"); ok {
			if cleaned, cok := site_clean_title(text, allocator); cok {
				return cleaned, true
			}
		}
	}
	if text, ok := site_str_field(site_field(object, "highlights_info"), "title"); ok {
		if cleaned, cok := site_clean_title(text, allocator); cok {
			return cleaned, true
		}
	}
	if text, ok := site_str_field(object, "song_name"); ok {
		return site_clean_title(text, allocator)
	}
	return "", false
}

ig_merge_or_push :: proc(out: ^[dynamic]Ig_Video, video: ^Ig_Video, allocator := context.allocator) {
	for i in 0 ..< len(out^) {
		known := &out^[i]
		same := false
		if known.has_pk && video.has_pk {
			same = known.pk == video.pk
		} else if known.carousel_index == nil && video.carousel_index == nil && known.has_code && video.has_code && known.code == video.code {
			same = true
		}
		if !same {
			continue
		}
		if !known.has_pk && video.has_pk {
			known.pk = video.pk
			known.has_pk = true
			video.pk = ""
			video.has_pk = false
		}
		if !known.has_parent_pk && video.has_parent_pk {
			known.parent_pk = video.parent_pk
			known.has_parent_pk = true
			video.parent_pk = ""
			video.has_parent_pk = false
		}
		if !known.has_code && video.has_code {
			known.code = video.code
			known.has_code = true
			video.code = ""
			video.has_code = false
		}
		if !known.has_title && video.has_title {
			known.title = video.title
			known.has_title = true
			video.title = ""
			video.has_title = false
		}
		if known.duration_ms == nil && video.duration_ms != nil {
			known.duration_ms = video.duration_ms
		}
		if !known.has_manifest && video.has_manifest {
			known.manifest = video.manifest
			known.has_manifest = true
			video.manifest = ""
			video.has_manifest = false
		}
		for file in video.files {
			dup := false
			for existing in known.files {
				if existing.url == file.url {
					dup = true
				}
			}
			if dup {
				ig_file_destroy(file, allocator)
			} else {
				append(&known.files, file)
			}
		}
		delete(video.files)
		free_string(video.pk, allocator)
		free_string(video.parent_pk, allocator)
		free_string(video.code, allocator)
		free_string(video.title, allocator)
		free_string(video.manifest, allocator)
		return
	}
	append(out, video^)
}

Ig_Entry :: struct {
	width:     Maybe(u32),
	height:    Maybe(u32),
	bytes:     Maybe(u64),
	duration:  Maybe(f64),
	label:     string,
	source:    Media_Source,
	url:       string,
}

ig_entry_destroy :: proc(entry: Ig_Entry, allocator := context.allocator) {
	free_string(entry.label, allocator)
	free_string(entry.url, allocator)
	media_source_destroy(entry.source, allocator)
}

ig_entries_destroy :: proc(list: [dynamic]Ig_Entry, allocator := context.allocator) {
	for e in list {
		ig_entry_destroy(e, allocator)
	}
	delete(list)
}

ig_entry_less :: proc(a, b: Ig_Entry) -> bool {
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

ig_format_rank :: proc(f: Ig_File) -> int {
	if f.format_type != nil && f.format_type.? == 101 {
		return 0
	}
	if f.format_type != nil && f.format_type.? == 102 {
		return 1
	}
	return 2
}

instagram_entries :: proc(video: Ig_Video, allocator := context.allocator) -> [dynamic]Ig_Entry {
	streams := site_read_dash_streams(video.manifest, "https://www.instagram.com/", allocator)
	defer site_dash_streams_destroy(&streams, allocator)
	duration_s: Maybe(f64)
	if streams.duration > 0 {
		duration_s = streams.duration
	} else if video.duration_ms != nil {
		d := f64(video.duration_ms.?) / 1000.0
		if d > 0 {
			duration_s = d
		}
	}
	out := make([dynamic]Ig_Entry, allocator)
	ig_push_progressive(&out, video, &streams, duration_s, allocator)
	ig_push_dash(&out, &streams, duration_s, allocator)
	slice.stable_sort_by(out[:], ig_entry_less)
	return out
}

ig_push_progressive :: proc(out: ^[dynamic]Ig_Entry, video: Ig_Video, streams: ^Site_Dash_Streams, duration_s: Maybe(f64), allocator := context.allocator) {
	ranked := make([dynamic]int, context.temp_allocator)
	defer delete(ranked)
	for i in 0 ..< len(video.files) {
		append(&ranked, i)
	}
	for i in 0 ..< len(ranked) {
		for j := i + 1; j < len(ranked); j += 1 {
			if ig_format_rank(video.files[ranked[j]]) < ig_format_rank(video.files[ranked[i]]) {
				ranked[i], ranked[j] = ranked[j], ranked[i]
			}
		}
	}
	seen_heights := make([dynamic]u32, context.temp_allocator)
	defer delete(seen_heights)
	for idx in ranked {
		file := video.files[idx]
		size: Maybe([2]u32)
		if file.width != nil && file.height != nil && file.width.? > 0 && file.height.? > 0 {
			size = [2]u32{file.width.?, file.height.?}
		} else if file.short_side != nil {
			size = site_scaled_frame_size(file.short_side.?, streams.aspect_w, streams.aspect_h, streams.has_aspect)
		}
		if size != nil {
			dup := false
			for existing in out^ {
				if existing.width == size.?[0] && existing.height == size.?[1] {
					dup = true
				}
			}
			if dup {
				continue
			}
		}
		height_hint: Maybe(u32)
		if file.height != nil {
			height_hint = file.height
		} else {
			height_hint = file.short_side
		}
		if size == nil && height_hint != nil {
			h := height_hint.?
			seen := false
			for seen_h in seen_heights {
				if seen_h == h {
					seen = true
				}
			}
			for existing in out^ {
				if existing.width != nil && existing.height != nil && (existing.height.? == h || min(existing.width.?, existing.height.?) == h) {
					seen = true
				}
			}
			if seen {
				continue
			}
			append(&seen_heights, h)
		}
		entry: Ig_Entry
		entry.duration = duration_s
		if size != nil {
			entry.width = size.?[0]
			entry.height = size.?[1]
			entry.label = site_label_wxh(size.?[0], size.?[1], allocator)
		} else if height_hint != nil {
			b := strings.builder_make(allocator)
			write_u64_to_builder(&b, u64(height_hint.?))
			strings.write_byte(&b, 'p')
			entry.label = strings.to_string(b)
		} else if file.format_type != nil && file.format_type.? == 101 {
			entry.label = clone_string("quality HD", allocator)
		} else if file.format_type != nil && file.format_type.? == 103 {
			entry.label = clone_string("quality LD", allocator)
		} else {
			entry.label = clone_string("quality SD", allocator)
		}
		entry.url = clone_string(file.url, allocator)
		entry.source = Direct_Source{url = clone_string(file.url, allocator)}
		append(out, entry)
	}
}

ig_push_dash :: proc(out: ^[dynamic]Ig_Entry, streams: ^Site_Dash_Streams, duration_s: Maybe(f64), allocator := context.allocator) {
	for stream in streams.video {
		dup := false
		for existing in out^ {
			if existing.width == stream.width && existing.height == stream.height {
				dup = true
			}
		}
		if dup {
			continue
		}
		entry: Ig_Entry
		entry.width = stream.width
		entry.height = stream.height
		entry.duration = duration_s
		total_bw: u64 = stream.bandwidth
		if streams.has_audio {
			total_bw = saturating_add_u64(stream.bandwidth, streams.audio.bandwidth)
			hs: Hls_Source
			hs.playlist = site_direct_url(stream.url, "mp4", allocator)
			hs.audio = site_direct_url(streams.audio.url, "m4a", allocator)
			hs.has_audio = true
			entry.source = hs
		} else {
			entry.source = Direct_Source{url = clone_string(stream.url, allocator)}
		}
		bytes := estimate_size(total_bw, duration_s)
		if bytes != nil && bytes.? == 0 {
			bytes = nil
		}
		entry.bytes = bytes
		entry.label = site_label_wxh_codec_mib(stream.width, stream.height, stream.codec, bytes, true, allocator)
		entry.url = clone_string(stream.url, allocator)
		append(out, entry)
	}
}

ig_video_menu :: proc(video: Ig_Video, allocator := context.allocator) -> (menu: Video_Menu, ok: bool) {
	entries := instagram_entries(video, allocator)
	defer ig_entries_destroy(entries, allocator)
	if len(entries) == 0 {
		return {}, false
	}
	menu.kind = .Video
	menu.items = make([dynamic]Video_Option, allocator)
	for entry in entries {
		item: Video_Option
		item.info.width = entry.width
		item.info.height = entry.height
		item.info.duration = entry.duration
		item.info.estimated = entry.bytes != nil
		item.label = clone_string(entry.label, allocator)
		item.size = entry.bytes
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

ig_filter_indices :: proc(videos: []Ig_Video, target_id: string, target_code: string, allocator := context.allocator) -> [dynamic]int {
	_ = allocator
	out := make([dynamic]int, context.temp_allocator)
	tid := trim_space(target_id)
	tcode := trim_space(target_code)
	if len(tid) == 0 {
		if len(tcode) > 0 {
			for i in 0 ..< len(videos) {
				if ig_video_matches_code(videos[i], tcode) {
					append(&out, i)
				}
			}
		} else {
			for i in 0 ..< len(videos) {
				append(&out, i)
			}
		}
		return out
	}
	for i in 0 ..< len(videos) {
		if ig_video_matches_own_pk(videos[i], tid) {
			append(&out, i)
		}
	}
	if len(out) > 0 {
		return out
	}
	for i in 0 ..< len(videos) {
		if ig_video_matches_parent_pk(videos[i], tid) {
			append(&out, i)
		}
	}
	if len(out) > 0 {
		return out
	}
	for i in 0 ..< len(videos) {
		if ig_video_matches_code(videos[i], tid) {
			append(&out, i)
		}
	}
	if len(out) > 0 {
		return out
	}
	if len(tcode) > 0 {
		for i in 0 ..< len(videos) {
			if ig_video_matches_code(videos[i], tcode) {
				append(&out, i)
			}
		}
	}
	return out
}

instagram_menus :: proc(scripts: []string, target_id: string, target_code: string, allocator := context.allocator) -> [dynamic]Video_Menu {
	out := make([dynamic]Video_Menu, allocator)
	videos := instagram_videos(scripts, allocator)
	defer ig_videos_destroy(videos, allocator)
	indices := ig_filter_indices(videos[:], target_id, target_code, allocator)
	defer delete(indices)
	for idx in indices {
		if menu, ok := ig_video_menu(videos[idx], allocator); ok {
			append(&out, menu)
		}
	}
	return out
}