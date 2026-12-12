package youtube

import "base:runtime"
import "core:strings"

// IDM's YouTube menu: grouping, bucket winners, audio pairing and
// labels. Port of menu.rs (menu order is IDM's first-seen pick order).

// Menu_Options are the settings that change the menu.
Menu_Options :: struct {
	show_all:          bool,
	catch_drm:         bool,
	has_enabled_types: bool,
	enabled_types:     []string,
}

menu_enabled :: proc(options: Menu_Options, ext: string) -> bool {
	if !options.has_enabled_types {
		return true
	}
	for enabled in options.enabled_types {
		if strings.equal_fold(enabled, ext) {
			return true
		}
	}
	return false
}

// menu_label is IDM's label: quality + table label, fps suffix outside
// 24..30 (video only), (audio only)/(video only), protected content.
menu_label :: proc(row: Itag_Row, fps: u32, allocator: runtime.Allocator) -> string {
	b := strings.builder_make(allocator)
	strings.write_string(&b, "quality ")
	strings.write_string(&b, row.label)
	if row.res < PM_RES {
		effective_fps := fps
		if effective_fps == 0 {
			effective_fps = u32(row.fps_or_alias)
		}
		if effective_fps != 0 && (effective_fps < 24 || effective_fps > 30) {
			strings.write_byte(&b, ' ')
			write_u64_builder(&b, u64(effective_fps))
			strings.write_string(&b, " fps")
		}
	}
	if itag_is_adaptive(row) && !row.pair {
		if row.res < PM_RES {
			strings.write_string(&b, " (video only)")
		} else {
			strings.write_string(&b, " (audio only)")
		}
	}
	if row.drm {
		strings.write_string(&b, ", protected content")
	}
	return strings.to_string(b)
}

// menu_pairing: scheme and container from the family sum.
menu_pairing :: proc(video: Itag_Row, audio: Itag_Row) -> (scheme: string, container: Container, ok: bool) {
	switch video.family + audio.family {
	case 2:
		return "ytatoidm", .Mp4, true
	case 3:
		return "yta2toidm", .Mkv, true
	case 4:
		return "yta3toidm", .Mkv, true
	case:
		return "", .Mp4, false
	}
}

Slot :: struct {
	pos:      int,
	enabled:  bool,
	adaptive: bool,
	drm:      bool,
	rank:     u8,
}

slot_beats :: proc(candidate: Slot, current: Slot) -> bool {
	if candidate.enabled != current.enabled {
		return candidate.enabled
	}
	if candidate.drm != current.drm {
		return !candidate.drm
	}
	if candidate.rank != current.rank {
		return candidate.rank > current.rank
	}
	return !candidate.adaptive && current.adaptive
}

find_present_stream :: proc(streams: []Yt_Stream, itag: u32, catch_drm: bool) -> (int, bool) {
	for stream, i in streams {
		if stream.itag == itag {
			row, found := itag_lookup(itag)
			if found && (catch_drm || !row.drm) {
				return i, true
			}
			return 0, false
		}
	}
	return 0, false
}

// menu_picks returns stream positions in menu pick order.
menu_picks :: proc(streams: []Yt_Stream, options: Menu_Options, allocator: runtime.Allocator) -> []int {
	picks := make([dynamic]int, 0, allocator)
	if options.show_all {
		all := make([dynamic]int, 0, context.temp_allocator)
		for stream, pos in streams {
			row, found := itag_lookup(stream.itag)
			if !found || row.res >= PM_RES {
				continue
			}
			if options.catch_drm || !row.drm {
				append(&all, pos)
			}
		}
		for i in 1 ..< len(all) {
			for j := i; j > 0 && streams[all[j]].itag < streams[all[j - 1]].itag; j -= 1 {
				all[j], all[j - 1] = all[j - 1], all[j]
			}
		}
		for pos in all {
			append(&picks, pos)
		}
		return picks[:]
	}
	slots := make([]Slot, int(PM_RES) * 2, context.temp_allocator)
	filled := make([]bool, int(PM_RES) * 2, context.temp_allocator)
	for stream, pos in streams {
		row, found := itag_lookup(stream.itag)
		if !found || (options.catch_drm == false && row.drm) {
			continue
		}
		if row.res >= PM_RES || (itag_is_adaptive(row) && !row.pair) {
			continue
		}
		idx := int(row.res) * 2
		if stream.fps > 30 {
			idx += 1
		}
		candidate := Slot{pos = pos, enabled = menu_enabled(options, row.container), adaptive = itag_is_adaptive(row), drm = row.drm, rank = row.rank}
		if !filled[idx] || slot_beats(candidate, slots[idx]) {
			slots[idx] = candidate
			filled[idx] = true
		}
	}
	winners := make([dynamic]Slot, 0, context.temp_allocator)
	for slot, i in slots {
		if filled[i] {
			append(&winners, slot)
		}
	}
	for i in 1 ..< len(winners) {
		for j := i; j > 0 && winners[j].pos < winners[j - 1].pos; j -= 1 {
			winners[j], winners[j - 1] = winners[j - 1], winners[j]
		}
	}
	for winner in winners {
		append(&picks, winner.pos)
	}
	return picks[:]
}

// pairing_audio finds the audio stream for an adaptive video row.
pairing_audio :: proc(streams: []Yt_Stream, row: Itag_Row, options: Menu_Options) -> (Yt_Stream, Itag_Row, bool) {
	audio_pos := -1
	found_audio := false
	for chain_row in itag_audio_chain(row, context.temp_allocator) {
		if present_pos, present := find_present_stream(streams, u32(chain_row.itag), options.catch_drm); present {
			same_family := chain_row.family == row.family
			if same_family || !found_audio {
				audio_pos = present_pos
				found_audio = true
			}
			if same_family {
				break
			}
		}
	}
	if !found_audio {
		return {}, {}, false
	}
	audio := streams[audio_pos]
	actual_row, row_ok := itag_lookup(audio.itag)
	return audio, actual_row, row_ok
}

// build_menu builds IDM's menu from a group's streams.
build_menu :: proc(streams: []Yt_Stream, options: Menu_Options, allocator: runtime.Allocator) -> []Yt_Choice {
	out := make([dynamic]Yt_Choice, 0, allocator)
	for pos in menu_picks(streams, options, context.temp_allocator) {
		video := streams[pos]
		row, found := itag_lookup(video.itag)
		if !found {
			continue
		}
		choice: Yt_Choice
		choice.label = menu_label(row, video.fps, allocator)
		choice.menu_ext = row.container
		choice.size = video.size
		choice.video = video
		if itag_is_adaptive(row) {
			audio, audio_row, audio_ok := pairing_audio(streams, row, options)
			if !audio_ok {
				continue
			}
			if scheme, container, paired := menu_pairing(row, audio_row); paired {
				choice.scheme = scheme
				choice.container = container
				choice.menu_ext = container_ext(container)
			}
			if video_size, has_video := video.size.(u64); has_video {
				if audio_size, has_audio := audio.size.(u64); has_audio {
					choice.size = video_size + audio_size
				}
			}
			choice.audio = audio
		}
		if !menu_enabled(options, choice.menu_ext) {
			continue
		}
		append(&out, choice)
	}
	return out[:]
}

// sanitize_filename cleans a title for use as a file name.
sanitize_filename :: proc(title: string, allocator: runtime.Allocator) -> string {
	b := strings.builder_make(allocator)
	written := 0
	for i in 0 ..< len(title) {
		c := title[i]
		if written >= 180 {
			break
		}
		if c < 0x20 || c == 127 || c == '\\' || c == '/' || c == ':' || c == '*' || c == '?' || c == '"' || c == '<' || c == '>' || c == '|' {
			strings.write_byte(&b, '_')
		} else {
			strings.write_byte(&b, c)
		}
		written += 1
	}
	result := strings.trim_right(strings.to_string(b), " .")
	if len(result) == 0 {
		return clone_str("video", allocator)
	}
	return clone_str(result, allocator)
}

// choice_filename is "<sanitized title>.<ext>".
choice_filename :: proc(title: string, choice: Yt_Choice, allocator: runtime.Allocator) -> string {
	base := sanitize_filename(title, context.temp_allocator)
	ext := ascii_lower(choice.menu_ext, context.temp_allocator)
	b := strings.builder_make(allocator)
	strings.write_string(&b, base)
	strings.write_byte(&b, '.')
	strings.write_string(&b, ext)
	return strings.to_string(b)
}