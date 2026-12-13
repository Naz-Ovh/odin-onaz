package youtube

import "base:runtime"
import "core:strings"

// Caption tracks as IDM offers them. Port of captions.rs.

first_dash_lower :: proc(s: string, allocator: runtime.Allocator) -> string {
	head := s
	if dash := strings.index_byte(head, '-'); dash >= 0 {
		head = head[:dash]
	}
	return ascii_lower(head, allocator)
}

// offer_captions filters tracks by UI language and rewrites URLs.
// want_vtt/want_ttml mirror IDM's enabled panel types; VTT wins.
offer_captions :: proc(tracks: []Raw_Caption, ui_language: string, want_vtt: bool, want_ttml: bool, allocator: runtime.Allocator) -> []Yt_Caption {
	out := make([dynamic]Yt_Caption, 0, allocator)
	fmt_value := ""
	ext := ""
	if want_vtt {
		fmt_value = "vtt"
		ext = "VTT"
	} else if want_ttml {
		fmt_value = "ttml"
		ext = "TTML"
	} else {
		return out[:]
	}
	want := ""
	if len(ui_language) > 0 {
		want = first_dash_lower(ui_language, context.temp_allocator)
	}
	for track in tracks {
		lang := first_dash_lower(track.language, context.temp_allocator)
		if len(want) > 0 && want != lang {
			continue
		}
		url, _ := strings.replace_all(track.base_url, ",", "%2C", context.temp_allocator)
		url = urlq_remove(url, []string{"xorb", "xobt", "xovt"}, context.temp_allocator)
		url = urlq_set(url, "fmt", fmt_value, context.temp_allocator)
		name := ""
		keys := [3]string{"tlang", "lang", "hl"}
		for key_index in 0 ..< 3 {
			key := keys[key_index]
			if value, found := urlq_get(url, key, context.temp_allocator); found && len(value) > 0 {
				name = value
				break
			}
		}
		if len(name) == 0 {
			name = track.language
		}
		name = ascii_upper(name, context.temp_allocator)
		kind_value, has_kind := urlq_get(url, "kind", context.temp_allocator)
		asr := (has_kind && kind_value == "asr") || track.kind == "asr"
		label_b := strings.builder_make(context.temp_allocator)
		strings.write_string(&label_b, name)
		strings.write_string(&label_b, " subtitles")
		if asr {
			strings.write_string(&label_b, " (ASR)")
		}
		label := strings.to_string(label_b)
		duplicate := false
		for existing in out {
			if existing.url == url {
				duplicate = true
			}
		}
		if duplicate {
			continue
		}
		append(&out, Yt_Caption{
			label = clone_str(label, allocator),
			ext = ext,
			url = clone_str(url, allocator),
			language = clone_str(track.language, allocator),
			asr = asr,
		})
	}
	return out[:]
}