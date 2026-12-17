package detect

import "core:slice"
import "core:strings"

// Generic media sniffing, panel gating and menu building, ported from
// crates/fdm-detect (media.rs, dash.rs menu side, detector manifest
// choices). Pure value transforms: fetching and per-tab hold timers
// stay with the caller/app layer; is_segment_url and the builders here
// are the pieces those decisions need.

Min_Size :: struct {
	ext:  string,
	size: u64,
}

Panel_Config :: struct {
	types:      [dynamic]string,
	min_sizes:  [dynamic]Min_Size,
	exceptions: [dynamic]string,
}

panel_config_destroy :: proc(c: Panel_Config, allocator := context.allocator) {
	for s in c.types {
		free_string(s, allocator)
	}
	delete(c.types)
	for ms in c.min_sizes {
		free_string(ms.ext, allocator)
	}
	delete(c.min_sizes)
	for s in c.exceptions {
		free_string(s, allocator)
	}
	delete(c.exceptions)
}

panel_shows :: proc(c: ^Panel_Config, ext: string) -> bool {
	if c == nil {
		return true
	}
	for t in c.types {
		if eq_ignore_case(t, ext) {
			return true
		}
	}
	return false
}

panel_big_enough :: proc(c: ^Panel_Config, ext: string, size: Maybe(u64)) -> bool {
	if c == nil || size == nil {
		return true
	}
	for ms in c.min_sizes {
		if eq_ignore_case(ms.ext, ext) {
			return size.? >= ms.size
		}
	}
	return true
}

panel_excluded :: proc(c: ^Panel_Config, host: string) -> bool {
	if c == nil || len(host) == 0 {
		return false
	}
	for pattern in c.exceptions {
		if host_matches(pattern, host) {
			return true
		}
	}
	return false
}

glob_match :: proc(pattern, text: string) -> bool {
	pi := 0
	ti := 0
	star := -1
	mark := 0
	for ti < len(text) {
		if pi < len(pattern) && (pattern[pi] == '?' || pattern[pi] == text[ti]) {
			pi += 1
			ti += 1
		} else if pi < len(pattern) && pattern[pi] == '*' {
			star = pi
			mark = ti
			pi += 1
		} else if star >= 0 {
			pi = star + 1
			mark += 1
			ti = mark
		} else {
			return false
		}
	}
	for pi < len(pattern) {
		if pattern[pi] != '*' {
			return false
		}
		pi += 1
	}
	return true
}

host_matches :: proc(pattern, host: string, allocator := context.allocator) -> bool {
	pat := lower_owned(trim_space(pattern), context.temp_allocator)
	h := lower_owned(host, context.temp_allocator)
	_ = allocator
	if strings.has_prefix(pat, "~") {
		rest := pat[1:]
		if glob_match(rest, h) {
			return true
		}
		dotted := strings.concatenate([]string{"*.", rest}, context.temp_allocator)
		suffix := strings.concatenate([]string{".", rest}, context.temp_allocator)
		return strings.has_suffix(h, suffix) && glob_match(dotted, h)
	}
	return glob_match(pat, h)
}

estimate_size :: proc(rate: Maybe(u64), seconds: Maybe(f64)) -> Maybe(u64) {
	if rate == nil || seconds == nil {
		return nil
	}
	if rate.? == 0 || !(seconds.? > 0) {
		return nil
	}
	return f64_to_u64_saturating(f64(rate.?) * seconds.? / 8.0)
}

duration_label :: proc(seconds: f64, allocator := context.allocator) -> string {
	s := round_pos_u64(seconds)
	b := strings.builder_make(allocator)
	hours := s / 3600
	mins := (s / 60) % 60
	secs := s % 60
	if hours > 0 {
		write_u64_to_builder(&b, hours)
		strings.write_string(&b, " hours ")
		write_u64_to_builder(&b, mins)
		strings.write_string(&b, " min")
	} else if mins > 0 {
		write_u64_to_builder(&b, mins)
		strings.write_string(&b, " min ")
		write_u64_to_builder(&b, secs)
		strings.write_string(&b, " sec")
	} else {
		write_u64_to_builder(&b, secs)
		strings.write_string(&b, " sec")
	}
	return strings.to_string(b)
}

AUDIO_EXTS :: []string{"MP3", "M4A", "AAC", "WAV", "WMA", "RA", "OGG", "OPUS"}
SUBTITLE_EXTS :: []string{"SRT", "VTT", "TTML", "TTML2", "DFXP"}
VIDEO_EXTS :: []string{"MP4", "WEBM", "MOV", "MKV", "AVI", "FLV", "WMV", "MPG", "MPEG", "M4V", "3GP", "TS", "M2TS", "VOB", "OGV", "RM", "ASF", "F4V"}
CHUNK_EXTS :: []string{"TS", "M4S", "AAC", "AC3", "EAC3", "M4V"}

ext_in_list :: proc(ext: string, list: []string) -> bool {
	for item in list {
		if eq_ignore_case(item, ext) {
			return true
		}
	}
	return false
}

kind_of_ext :: proc(ext: string) -> Media_Kind {
	if ext_in_list(ext, AUDIO_EXTS) {
		return .Audio
	}
	if ext_in_list(ext, SUBTITLE_EXTS) {
		return .Subtitles
	}
	return .Video
}

ext_for_mime :: proc(mime: string) -> Maybe(string) {
	base := mime
	if semi := strings.index_byte(base, ';'); semi >= 0 {
		base = base[:semi]
	}
	m := lower_owned(trim_space(base), context.temp_allocator)
	switch m {
	case "video/mp4":
		return "MP4"
	case "video/webm":
		return "WEBM"
	case "video/x-flv":
		return "FLV"
	case "video/mp2t":
		return "TS"
	case "video/quicktime":
		return "MOV"
	case "video/x-matroska":
		return "MKV"
	case "video/ogg":
		return "OGV"
	case "video/3gpp":
		return "3GP"
	case "audio/mpeg", "audio/mp3":
		return "MP3"
	case "audio/mp4", "audio/x-m4a":
		return "M4A"
	case "audio/aac":
		return "AAC"
	case "audio/ogg":
		return "OGG"
	case "audio/wav", "audio/x-wav":
		return "WAV"
	case "application/dash+xml", "video/vnd.mpeg.dash.mpd":
		return "MPD"
	}
	if strings.has_suffix(m, "mpegurl") {
		return "M3U8"
	}
	return nil
}

is_hls_url :: proc(url: string) -> bool {
	ext, ok := url_ext_upper(url, context.temp_allocator)
	return ok && ext == "M3U8"
}

is_dash_url :: proc(url: string) -> bool {
	ext, ok := url_ext_upper(url, context.temp_allocator)
	return ok && ext == "MPD"
}

is_subtitle_url :: proc(url: string) -> bool {
	ext, ok := url_ext_upper(url, context.temp_allocator)
	return ok && ext_in_list(ext, SUBTITLE_EXTS)
}

is_manifest_url :: proc(url: string) -> bool {
	return is_hls_url(url) || is_dash_url(url)
}

is_media_url :: proc(url: string) -> bool {
	ext, ok := url_ext_upper(url, context.temp_allocator)
	if !ok || ext == "M3U8" || ext == "MPD" {
		return false
	}
	return ext_in_list(ext, VIDEO_EXTS) || ext_in_list(ext, AUDIO_EXTS) || ext_in_list(ext, SUBTITLE_EXTS)
}

is_media_mime :: proc(mime: string) -> bool {
	return ext_for_mime(mime) != nil
}

media_kind_of_url :: proc(url: string, mime: string = "") -> Maybe(Media_Kind) {
	ext, ok := url_ext_upper(url, context.temp_allocator)
	if ok {
		if ext_in_list(ext, SUBTITLE_EXTS) {
			return Media_Kind.Subtitles
		}
		if ext_in_list(ext, AUDIO_EXTS) {
			return Media_Kind.Audio
		}
		if ext_in_list(ext, VIDEO_EXTS) {
			return Media_Kind.Video
		}
	}
	if len(mime) > 0 {
		if mext := ext_for_mime(mime); mext != nil {
			if mext.? == "M3U8" || mext.? == "MPD" {
				return nil
			}
			return kind_of_ext(mext.?)
		}
	}
	return nil
}

is_chunk_ext :: proc(ext: string) -> bool {
	return ext_in_list(ext, CHUNK_EXTS)
}

is_chunk_url :: proc(url: string) -> bool {
	ext, ok := url_ext_upper(url, context.temp_allocator)
	return ok && is_chunk_ext(ext)
}

host_of_url :: proc(url: string, allocator := context.allocator) -> string {
	return clone_string(url_host(url), allocator)
}

dedup_key :: proc(url: string) -> string {
	if hash := strings.index_byte(url, '#'); hash >= 0 {
		if !strings.has_prefix(url[hash:], "#!") {
			return url[:hash]
		}
	}
	return url
}

is_drive_playback_url :: proc(url: string) -> bool {
	host := url_host(url)
	host_ok := host == "content-workspacevideo-pa.googleapis.com" ||
		(strings.has_prefix(host, "workspacevideo-") && strings.has_suffix(host, ".google.com"))
	if !host_ok {
		return false
	}
	segs := path_segments(url)
	if len(segs) != 5 {
		return false
	}
	return segs[0] == "v1" && segs[1] == "drive" && segs[2] == "media" && len(segs[3]) > 0 && segs[4] == "playback"
}

path_segments :: proc(url: string) -> []string {
	// Borrowed slices into url's path, split on '/'; leading empty
	// segment (before the first slash) is dropped. Backing storage is
	// context.temp_allocator: valid for the current frame/event batch.
	path := url_path(url)
	out := make([dynamic]string, context.temp_allocator)
	rest := path
	for len(rest) > 0 {
		slash := strings.index_byte(rest, '/')
		seg := rest
		if slash >= 0 {
			seg = rest[:slash]
			rest = rest[slash + 1:]
		} else {
			rest = ""
		}
		if len(seg) > 0 || len(out) > 0 {
			append(&out, seg)
		}
	}
	return out[:]
}

without_signing_params :: proc(url: string, allocator := context.allocator) -> string {
	q := strings.index_byte(url, '?')
	if q < 0 {
		return clone_string(url, allocator)
	}
	base := url[:q]
	query := url[q + 1:]
	if len(query) == 0 {
		return clone_string(url, allocator)
	}
	b := strings.builder_make(allocator)
	wrote := false
	rest := query
	for len(rest) > 0 {
		pair := rest
		has_more := false
		if amp := strings.index_byte(rest, '&'); amp >= 0 {
			pair = rest[:amp]
			rest = rest[amp + 1:]
			has_more = true
		} else {
			rest = ""
		}
		key := pair
		if eq := strings.index_byte(pair, '='); eq >= 0 {
			key = pair[:eq]
		}
		if key != "Policy" && key != "Signature" && key != "Key-Pair-Id" {
			if !wrote {
				strings.write_string(&b, base)
				strings.write_byte(&b, '?')
				strings.write_string(&b, pair)
				wrote = true
			} else {
				strings.write_byte(&b, '&')
				strings.write_string(&b, pair)
			}
		}
		if !has_more {
			break
		}
	}
	if !wrote {
		strings.builder_destroy(&b)
		return clone_string(base, allocator)
	}
	return strings.to_string(b)
}

without_query_str :: proc(url: string, allocator := context.allocator) -> string {
	end := len(url)
	if q := strings.index_byte(url, '?'); q >= 0 && q < end {
		end = q
	}
	if h := strings.index_byte(url, '#'); h >= 0 && h < end {
		end = h
	}
	return clone_string(url[:end], allocator)
}

Candidate :: struct {
	url:       string,
	mime:      string,
	ext_hint:  string,
	page_url:  string,
	size:      Maybe(u64),
}

candidate_ext :: proc(cand: Candidate, allocator := context.allocator) -> string {
	if len(cand.ext_hint) > 0 {
		return upper_owned(trim_space(cand.ext_hint), allocator)
	}
	if ext, ok := url_ext_upper(cand.url, allocator); ok {
		return ext
	}
	if mext := ext_for_mime(cand.mime); mext != nil {
		return clone_string(mext.?, allocator)
	}
	return ""
}

candidate_offerable :: proc(cand: Candidate, config: ^Panel_Config, allocator := context.allocator) -> bool {
	ext := candidate_ext(cand, allocator)
	defer free_string(ext, allocator)
	if len(ext) == 0 || ext == "M3U8" || ext == "MPD" {
		return false
	}
	if !panel_shows(config, ext) {
		return false
	}
	if panel_excluded(config, url_host(cand.url)) || panel_excluded(config, url_host(cand.page_url)) {
		return false
	}
	return panel_big_enough(config, ext, cand.size)
}

make_direct_option :: proc(cand: Candidate, config: ^Panel_Config, allocator := context.allocator) -> (option: Video_Option, ok: bool) {
	if !candidate_offerable(cand, config, allocator) {
		return {}, false
	}
	option.ext = candidate_ext(cand, allocator)
	option.size = cand.size
	option.source = Direct_Source{url = clone_string(cand.url, allocator)}
	return option, true
}

source_url_of :: proc(option: Video_Option) -> string {
	switch v in option.source {
	case Direct_Source:
		return v.url
	case Hls_Source:
		return v.playlist
	case nil:
		return ""
	}
	return ""
}

option_sort_less :: proc(a, b: Video_Option) -> bool {
	aw: u64 = 0
	ah: u64 = 0
	if a.info.width != nil {
		aw = u64(a.info.width.?)
	}
	if a.info.height != nil {
		ah = u64(a.info.height.?)
	}
	bw: u64 = 0
	bh: u64 = 0
	if b.info.width != nil {
		bw = u64(b.info.width.?)
	}
	if b.info.height != nil {
		bh = u64(b.info.height.?)
	}
	area_a := aw * ah
	area_b := bw * bh
	if area_a != area_b {
		return area_a > area_b
	}
	return ah > bh
}

sort_video_options :: proc(options: []Video_Option) {
	slice.stable_sort_by(options, option_sort_less)
}

dedup_video_options :: proc(menu: ^Video_Menu, allocator := context.allocator) {
	kept := make([dynamic]string, context.temp_allocator)
	defer delete(kept)
	write := 0
	for read in 0 ..< len(menu.items) {
		key := source_url_of(menu.items[read])
		_, is_direct := menu.items[read].source.(Direct_Source)
		if is_direct {
			key = dedup_key(key)
		}
		dup := false
		for existing in kept {
			if existing == key {
				dup = true
				break
			}
		}
		if dup {
			video_option_destroy(menu.items[read], allocator)
			continue
		}
		append(&kept, key)
		if write != read {
			menu.items[write] = menu.items[read]
		}
		write += 1
	}
	resize(&menu.items, write)
}

build_hls_menu :: proc(master: Master_Playlist, duration: Maybe(f64), allocator := context.allocator) -> Video_Menu {
	menu: Video_Menu
	menu.kind = .Video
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
		if !choice.audio_only && hide_single && i < len(multi) && !multi[i] {
			variant := master.variants[i]
			if variant.has_codecs {
				continue
			}
		}
		option: Video_Option
		option.label = clone_string(choice.label, allocator)
		option.ext = clone_string(choice.audio_only ? "M4A" : "MP4", allocator)
		option.info.width = choice.width
		option.info.height = choice.height
		option.info.duration = duration
		option.size = estimate_size(choice.rate, duration)
		option.info.estimated = option.size != nil
		hs: Hls_Source
		hs.playlist = clone_string(choice.video, allocator)
		if choice.has_audio {
			hs.audio = clone_string(choice.audio, allocator)
			hs.has_audio = true
		}
		option.source = hs
		append(&menu.items, option)
	}
	subs := master_subtitles(master, allocator)
	for s in subs {
		append(&menu.subtitles, s)
	}
	delete(subs)
	sort_video_options(menu.items[:])
	dedup_video_options(&menu, allocator)
	return menu
}

build_media_playlist_option :: proc(media: Media_Playlist, playlist_url: string, allocator := context.allocator) -> Video_Option {
	option: Video_Option
	dur := media_duration(media)
	option.label = duration_label(dur, allocator)
	container := media_container_ext(media)
	if container == "ts" {
		option.ext = clone_string("MP4", allocator)
	} else {
		option.ext = upper_owned(container, allocator)
	}
	if dur > 0 {
		option.info.duration = dur
	}
	option.source = Hls_Source{playlist = clone_string(playlist_url, allocator)}
	return option
}

dash_choice_label :: proc(choice: Dash_Choice, allocator := context.allocator) -> string {
	b := strings.builder_make(allocator)
	wrote := false
	add_sep := proc(b: ^strings.Builder, wrote: ^bool) {
		if wrote^ {
			strings.write_string(b, ", ")
		}
	}
	if choice.duration > 0 {
		text := duration_label(choice.duration, allocator)
		strings.write_string(&b, text)
		free_string(text, allocator)
		wrote = true
	}
	if choice.height != nil {
		add_sep(&b, &wrote)
		strings.write_string(&b, "quality ")
		write_u64_to_builder(&b, u64(choice.height.?))
		strings.write_byte(&b, 'p')
		wrote = true
	}
	if choice.av1 {
		if choice.height != nil {
			strings.write_string(&b, " AV1")
		} else {
			add_sep(&b, &wrote)
			strings.write_string(&b, "AV1")
		}
		wrote = true
	}
	if choice.bandwidth >= 1000 {
		add_sep(&b, &wrote)
		write_u64_to_builder(&b, choice.bandwidth / 1000)
		strings.write_string(&b, " kbps")
		wrote = true
	}
	if choice.protected {
		add_sep(&b, &wrote)
		strings.write_string(&b, "protected content")
	}
	return strings.to_string(b)
}

dash_stream_title :: proc(mpd: Mpd) -> Maybe(string) {
	if !mpd.has_title {
		return nil
	}
	t := trim_space(mpd.title)
	if len(t) == 0 || strings.has_suffix(t, " generated by GPAC") || strings.has_prefix(t, "/") {
		return nil
	}
	return t
}

build_dash_menu :: proc(mpd: Mpd, manifest: string, config: ^Panel_Config, allocator := context.allocator) -> Video_Menu {
	menu: Video_Menu
	choices := dash_choices(mpd, manifest, allocator)
	defer dash_choices_destroy(choices, allocator)
	menu.kind = .Audio
	for c in choices {
		if !c.audio_only {
			menu.kind = .Video
			break
		}
	}
	title := dash_stream_title(mpd)
	for choice in choices {
		if choice.protected {
			continue
		}
		if config != nil && !panel_shows(config, choice.menu_ext) {
			continue
		}
		option: Video_Option
		option.info.height = choice.height
		if choice.duration > 0 {
			option.info.duration = choice.duration
		}
		option.info.estimated = true
		option.label = dash_choice_label(choice, allocator)
		option.size = estimate_size(choice.bandwidth, choice.duration)
		option.ext = clone_string(choice.menu_ext, allocator)
		hs: Hls_Source
		hs.playlist = clone_string(choice.url, allocator)
		if choice.has_audio {
			hs.audio = clone_string(choice.audio, allocator)
			hs.has_audio = true
		}
		option.source = hs
		if title != nil {
			option.title = clone_string(title.?, allocator)
			option.has_title = true
		}
		append(&menu.items, option)
	}
	sort_video_options(menu.items[:])
	dedup_video_options(&menu, allocator)
	return menu
}
