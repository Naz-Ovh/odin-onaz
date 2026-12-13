package detect

import "core:mem"
import "core:strings"

// HLS (.m3u8) parsing: master playlists (#EXT-X-STREAM-INF variants,
// #EXT-X-MEDIA renditions) and media playlists (#EXTINF segments,
// #EXT-X-MAP, #EXT-X-BYTERANGE, #EXT-X-KEY AES-128, #EXT-X-ENDLIST,
// #EXT-X-MEDIA-SEQUENCE), ported from crates/fdm-media/src/hls.

hls_attributes :: proc(text: string, allocator := context.allocator) -> [dynamic]Name_Value {
	out := make([dynamic]Name_Value, allocator)
	rest := trim_space(text)
	for len(rest) > 0 {
		eq := strings.index_byte(rest, '=')
		if eq < 0 {
			break
		}
		raw_name := trim_space(rest[:eq])
		after := trim_space(rest[eq + 1:])
		value := ""
		tail := ""
		if len(after) > 0 && (after[0] == '"' || after[0] == '\'') {
			quote := after[0]
			body := after[1:]
			if end := strings.index_byte(body, quote); end >= 0 {
				value = body[:end]
				tail = body[end + 1:]
			} else {
				value = body
				tail = ""
			}
		} else if comma := strings.index_byte(after, ','); comma >= 0 {
			value = after[:comma]
			tail = after[comma:]
		} else {
			value = after
			tail = ""
		}
		name := upper_owned(raw_name, allocator)
		append(&out, Name_Value{name = name, value = clone_string(trim_space(value), allocator)})
		rest = trim_space(tail)
		for len(rest) > 0 && rest[0] == ',' {
			rest = trim_space(rest[1:])
		}
		rest = trim_space(rest)
	}
	return out
}

attr_value :: proc(attrs: []Name_Value, name: string) -> Maybe(string) {
	return name_value_find(attrs, name)
}

attr_yes :: proc(attrs: []Name_Value, name: string) -> bool {
	v := name_value_find(attrs, name)
	if v == nil {
		return false
	}
	return eq_ignore_case(v.?, "YES")
}

byte_range_parse :: proc(text: string, previous_end: u64) -> Maybe(Byte_Range_Len_Off) {
	t := trim_space(text)
	if at := strings.index_byte(t, '@'); at >= 0 {
		length, ok1 := parse_u64_strict(t[:at])
		offset, ok2 := parse_u64_strict(t[at + 1:])
		if !ok1 || !ok2 {
			return nil
		}
		return Byte_Range_Len_Off{length = length, offset = offset}
	}
	length, ok := parse_u64_strict(t)
	if !ok {
		return nil
	}
	return Byte_Range_Len_Off{length = length, offset = previous_end}
}

parse_iv :: proc(text: string) -> (iv: [16]byte, ok: bool) {
	hex := trim_space(text)
	if has_prefix_ignore_case(hex, "0x") {
		hex = hex[2:]
	}
	if len(hex) == 0 || len(hex) > 32 {
		return {}, false
	}
	out: [16]byte
	for i in 0 ..< len(hex) {
		nib, nok := hex_digit_value(hex[i])
		if !nok {
			return {}, false
		}
		pos := 31 - (len(hex) - 1 - i)
		byte_idx := pos / 2
		if pos % 2 == 0 {
			out[byte_idx] |= nib << 4
		} else {
			out[byte_idx] |= nib
		}
	}
	return out, true
}

parse_hls_key :: proc(base: string, attrs: []Name_Value, allocator := context.allocator) -> (key: Key, present: bool, err: Error) {
	method_raw := "NONE"
	if v := attr_value(attrs[:], "METHOD"); v != nil {
		method_raw = v.?
	}
	if eq_ignore_case(method_raw, "NONE") {
		return {}, false, nil
	}
	format := "identity"
	if v := attr_value(attrs[:], "KEYFORMAT"); v != nil {
		format = v.?
	}
	key.method = .Other
	if !eq_ignore_case(format, "identity") {
		key.other = clone_string(format, allocator)
	} else if eq_ignore_case(method_raw, "AES-128") {
		key.method = .Aes128
	} else if eq_ignore_case(method_raw, "SAMPLE-AES") || eq_ignore_case(method_raw, "SAMPLE-AES-CTR") {
		key.method = .Sample_Aes
	} else {
		key.other = clone_string(method_raw, allocator)
	}
	if v := attr_value(attrs[:], "URI"); v != nil {
		resolved, rerr := resolve_url(base, v.?, allocator)
		if rerr != nil {
			key_destroy(key, allocator)
			return {}, false, rerr
		}
		key.uri = resolved
		key.has_uri = true
	}
	if v := attr_value(attrs[:], "IV"); v != nil {
		if iv, ok := parse_iv(v.?); ok {
			key.iv = iv
			key.has_iv = true
		}
	}
	return key, true, nil
}

resolution_parse :: proc(attrs: []Name_Value) -> (width, height: Maybe(u32)) {
	v := attr_value(attrs[:], "RESOLUTION")
	if v == nil {
		return nil, nil
	}
	text := v.?
	split := -1
	for i in 0 ..< len(text) {
		if text[i] == 'x' || text[i] == 'X' {
			split = i
			break
		}
	}
	if split < 0 {
		return nil, nil
	}
	w, ok1 := parse_u32_strict(text[:split])
	h, ok2 := parse_u32_strict(text[split + 1:])
	if !ok1 || !ok2 {
		return nil, nil
	}
	return w, h
}

make_variant :: proc(base_uri: string, attrs: []Name_Value, allocator := context.allocator) -> Variant {
	v: Variant
	v.uri = clone_string(base_uri, allocator)
	if bw := attr_value(attrs[:], "BANDWIDTH"); bw != nil {
		if n, ok := parse_u64_strict(bw.?); ok {
			v.bandwidth = n
		}
	}
	if bw := attr_value(attrs[:], "AVERAGE-BANDWIDTH"); bw != nil {
		if n, ok := parse_u64_strict(bw.?); ok {
			v.average_bandwidth = n
		}
	}
	v.width, v.height = resolution_parse(attrs)
	if c := attr_value(attrs[:], "CODECS"); c != nil {
		v.codecs = clone_string(c.?, allocator)
		v.has_codecs = true
	}
	if fr := attr_value(attrs[:], "FRAME-RATE"); fr != nil {
		if n, ok := leading_number(fr.?); ok {
			v.frame_rate = n
		}
	}
	if a := attr_value(attrs[:], "AUDIO"); a != nil {
		v.audio_group = clone_string(a.?, allocator)
		v.has_audio_group = true
	}
	return v
}

make_rendition :: proc(base: string, value: string, allocator := context.allocator) -> (rendition: Rendition, present: bool, err: Error) {
	attrs := hls_attributes(value, allocator)
	defer name_value_destroy_list(attrs, allocator)
	kind := Rendition_Kind.Unknown
	if t := attr_value(attrs[:], "TYPE"); t != nil {
		if eq_ignore_case(t.?, "AUDIO") {
			kind = .Audio
		} else if eq_ignore_case(t.?, "VIDEO") {
			kind = .Video
		} else if eq_ignore_case(t.?, "SUBTITLES") {
			kind = .Subtitles
		} else if eq_ignore_case(t.?, "CLOSED-CAPTIONS") {
			kind = .Closed_Captions
		} else {
			return {}, false, nil
		}
	} else {
		return {}, false, nil
	}
	rendition.kind = kind
	if g := attr_value(attrs[:], "GROUP-ID"); g != nil {
		rendition.group_id = clone_string(g.?, allocator)
	}
	if n := attr_value(attrs[:], "NAME"); n != nil {
		rendition.name = clone_string(n.?, allocator)
		rendition.has_name = true
	}
	if l := attr_value(attrs[:], "LANGUAGE"); l != nil {
		rendition.language = clone_string(l.?, allocator)
		rendition.has_lang = true
	}
	rendition.is_default = attr_yes(attrs[:], "DEFAULT")
	rendition.autoselect = attr_yes(attrs[:], "AUTOSELECT")
	if u := attr_value(attrs[:], "URI"); u != nil {
		resolved, rerr := resolve_hls_url(base, u.?, allocator)
		if rerr != nil {
			rendition_destroy(rendition, allocator)
			return {}, false, rerr
		}
		rendition.uri = resolved
		rendition.has_uri = true
	}
	return rendition, true, nil
}

fix_byte_ranges :: proc(segments: []Segment) {
	count: u64 = 0
	total: u64 = 0
	run_count: u64 = 0
	run_sum: u64 = 0
	previous_end: u64 = 0
	for i in 0 ..< len(segments) {
		count += 1
		run_count += 1
		last := i + 1 == len(segments)
		run_ends := !last && segments[i + 1].uri != segments[i].uri
		rng := segments[i].byte_range
		length := u64(0)
		offset := u64(0)
		if rng != nil {
			length = rng.?.length
			offset = rng.?.offset
		}
		if (last || run_ends) && offset < length && offset == previous_end && run_count > 1 && offset > 0 {
			denom := count - 1
			if denom == 0 {
				denom = 1
			}
			average := total / denom
			ten_fold, _ := checked_mul_u64(average, 10)
			if ten_fold < length || (run_ends && run_sum < length) {
				segments[i].fallback_range = Byte_Range_Len_Off{length = length - offset, offset = offset}
			}
		}
		if run_ends {
			run_count = 0
			run_sum = 0
		}
		rng = segments[i].byte_range
		length = 0
		offset = 0
		if rng != nil {
			length = rng.?.length
			offset = rng.?.offset
		}
		total = saturating_add_u64(total, length)
		run_sum = saturating_add_u64(run_sum, length)
		previous_end = saturating_add_u64(offset, length)
	}
}

Hls_Parse_State :: struct {
	base:           string,
	allocator:      mem.Allocator,
	master:         Master_Playlist,
	media:          Media_Playlist,
	stream_inf:     [dynamic]Name_Value,
	has_stream_inf: bool,
	duration:       f64,
	range:          Maybe(Byte_Range_Len_Off),
	previous_end:   u64,
	cur_key:        Key,
	has_cur_key:    bool,
	sequence:       u64,
	failed:         Error,
}

hls_handle_uri_line :: proc(state: ^Hls_Parse_State, line: string) {
	allocator := state.allocator
	uri, rerr := resolve_hls_url(state.base, line, allocator)
	if rerr != nil {
		state.failed = rerr
		return
	}
	if state.has_stream_inf {
		append(&state.master.variants, make_variant(uri, state.stream_inf[:], allocator))
		free_string(uri, allocator)
		name_value_destroy_list(state.stream_inf, allocator)
		state.stream_inf = {}
		state.has_stream_inf = false
		return
	}
	if state.range != nil {
		state.previous_end = saturating_add_u64(state.range.?.offset, state.range.?.length)
	}
	seg: Segment
	seg.uri = uri
	seg.duration = state.duration
	state.duration = 0
	seg.byte_range = state.range
	state.range = nil
	if state.has_cur_key {
		seg.key = key_clone(state.cur_key, allocator)
		seg.has_key = true
	}
	seg.sequence = state.sequence
	append(&state.media.segments, seg)
	state.sequence = saturating_add_u64(state.sequence, 1)
}

hls_handle_tag :: proc(state: ^Hls_Parse_State, name_upper, value_part: string) {
	allocator := state.allocator
	switch {
	case eq_ignore_case(name_upper, "EXT-X-STREAM-INF"):
		if state.has_stream_inf {
			name_value_destroy_list(state.stream_inf, allocator)
		}
		state.stream_inf = hls_attributes(value_part, allocator)
		state.has_stream_inf = true
	case eq_ignore_case(name_upper, "EXT-X-MEDIA"):
		rendition, present, rerr := make_rendition(state.base, value_part, allocator)
		if rerr != nil {
			state.failed = rerr
			return
		}
		if present {
			append(&state.master.renditions, rendition)
		}
	case eq_ignore_case(name_upper, "EXTINF"):
		dur_text := value_part
		if comma := strings.index_byte(value_part, ','); comma >= 0 {
			dur_text = value_part[:comma]
		}
		if n, ok := leading_number(dur_text); ok {
			state.duration = n
		} else {
			state.duration = 0
		}
	case eq_ignore_case(name_upper, "EXT-X-BYTERANGE"):
		state.range = byte_range_parse(value_part, state.previous_end)
	case eq_ignore_case(name_upper, "EXT-X-TARGETDURATION"):
		if n, ok := leading_number(value_part); ok {
			state.media.target_duration = n
		} else {
			state.media.target_duration = 0
		}
	case eq_ignore_case(name_upper, "EXT-X-MEDIA-SEQUENCE"):
		if n, ok := parse_u64_strict(value_part); ok {
			state.media.media_sequence = n
		} else {
			state.media.media_sequence = 0
		}
		state.sequence = state.media.media_sequence
	case eq_ignore_case(name_upper, "EXT-X-ENDLIST"):
		state.media.end_list = true
	case eq_ignore_case(name_upper, "EXT-X-KEY"):
		attrs := hls_attributes(value_part, allocator)
		new_key, present, kerr := parse_hls_key(state.base, attrs[:], allocator)
		name_value_destroy_list(attrs, allocator)
		if kerr != nil {
			state.failed = kerr
			return
		}
		if state.has_cur_key {
			key_destroy(state.cur_key, allocator)
		}
		state.cur_key = new_key
		state.has_cur_key = present
		if present {
			state.media.encrypted = true
		}
	case eq_ignore_case(name_upper, "EXT-X-MAP"):
		attrs := hls_attributes(value_part, allocator)
		uri_attr := attr_value(attrs[:], "URI")
		if uri_attr == nil {
			name_value_destroy_list(attrs, allocator)
			return
		}
		map_range: Maybe(Byte_Range_Len_Off)
		if br := attr_value(attrs[:], "BYTERANGE"); br != nil {
			map_range = byte_range_parse(br.?, 0)
		}
		if map_range != nil {
			state.previous_end = saturating_add_u64(map_range.?.offset, map_range.?.length)
		}
		uri, rerr := resolve_hls_url(state.base, uri_attr.?, allocator)
		name_value_destroy_list(attrs, allocator)
		if rerr != nil {
			state.failed = rerr
			return
		}
		seg: Segment
		seg.uri = uri
		seg.byte_range = map_range
		if state.has_cur_key {
			seg.key = key_clone(state.cur_key, allocator)
			seg.has_key = true
		}
		seg.sequence = state.sequence
		seg.init = true
		append(&state.media.segments, seg)
	case:
	}
}

@(require_results)
parse_hls_playlist :: proc(base, text: string, allocator := context.allocator) -> (playlist: Playlist, err: Error) {
	body := text
	if strings.has_prefix(body, "\xef\xbb\xbf") {
		body = body[3:]
	}
	state: Hls_Parse_State
	state.base = base
	state.allocator = allocator
	rest := body
	for len(rest) > 0 && state.failed == nil {
		line_raw := rest
		if nl := strings.index_byte(rest, '\n'); nl >= 0 {
			line_raw = rest[:nl]
			rest = rest[nl + 1:]
		} else {
			rest = ""
		}
		line := trim_space(line_raw)
		if len(line) == 0 {
			continue
		}
		if line[0] != '#' {
			hls_handle_uri_line(&state, line)
			continue
		}
		tag := line[1:]
		name_part := tag
		value_part := ""
		if colon := strings.index_byte(tag, ':'); colon >= 0 {
			name_part = tag[:colon]
			value_part = tag[colon + 1:]
		}
		name_upper := upper_owned(name_part, context.temp_allocator)
		hls_handle_tag(&state, name_upper, value_part)
	}
	if state.has_stream_inf {
		name_value_destroy_list(state.stream_inf, allocator)
	}
	if state.has_cur_key {
		key_destroy(state.cur_key, allocator)
	}
	if state.failed != nil {
		master_destroy(state.master, allocator)
		media_destroy(state.media, allocator)
		return nil, state.failed
	}
	if len(state.master.variants) > 0 {
		media_destroy(state.media, allocator)
		return Playlist(state.master), nil
	}
	if len(state.media.segments) == 0 {
		master_destroy(state.master, allocator)
		media_destroy(state.media, allocator)
		return nil, Detect_Error.No_Segments
	}
	fix_byte_ranges(state.media.segments[:])
	return Playlist(state.media), nil
}

parse_playlist :: proc(base, text: string, allocator := context.allocator) -> (Playlist, Error) {
	return parse_hls_playlist(base, text, allocator)
}

media_container_ext :: proc(m: Media_Playlist) -> string {
	if len(m.container) > 0 {
		return m.container
	}
	for seg in m.segments {
		if seg.init {
			if ext := container_of_url(seg.uri); len(ext) > 0 {
				return ext
			}
		}
	}
	for seg in m.segments {
		if !seg.init {
			if ext := container_of_url(seg.uri); len(ext) > 0 {
				return ext
			}
		}
	}
	if media_is_fmp4(m) {
		return "mp4"
	}
	return "ts"
}

audio_rendition_index :: proc(master: Master_Playlist, variant: Variant) -> int {
	if !variant.has_audio_group {
		return -1
	}
	group := variant.audio_group
	for pass in 0 ..< 3 {
		for i in 0 ..< len(master.renditions) {
			r := master.renditions[i]
			if r.kind != .Audio || r.group_id != group || !r.has_uri {
				continue
			}
			if pass == 0 && r.is_default {
				return i
			}
			if pass == 1 && r.autoselect {
				return i
			}
			if pass == 2 {
				return i
			}
		}
	}
	return -1
}

best_variant_index :: proc(master: Master_Playlist) -> int {
	best := -1
	best_bw: u64 = 0
	best_h: u32 = 0
	for i := len(master.variants) - 1; i >= 0; i -= 1 {
		v := master.variants[i]
		bw := u64(0)
		if v.bandwidth != nil {
			bw = v.bandwidth.?
		}
		h := u32(0)
		if v.height != nil {
			h = v.height.?
		}
		if best < 0 || bw > best_bw || (bw == best_bw && h > best_h) {
			best = i
			best_bw = bw
			best_h = h
		}
	}
	return best
}

Hls_Choice :: struct {
	video:       string,
	audio:       string,
	has_audio:   bool,
	height:      Maybe(u32),
	width:       Maybe(u32),
	bandwidth:   Maybe(u64),
	rate:        Maybe(u64),
	audio_only:  bool,
	label:       string,
}

hls_choice_destroy :: proc(c: Hls_Choice, allocator := context.allocator) {
	free_string(c.video, allocator)
	free_string(c.audio, allocator)
	free_string(c.label, allocator)
}

hls_choices_destroy :: proc(list: [dynamic]Hls_Choice, allocator := context.allocator) {
	for c in list {
		hls_choice_destroy(c, allocator)
	}
	delete(list)
}

choice_label :: proc(variant: Variant, allocator := context.allocator) -> string {
	b := strings.builder_make(allocator)
	if variant.height != nil {
		strings.write_string(&b, "quality ")
		write_u64_to_builder(&b, u64(variant.height.?))
		strings.write_byte(&b, 'p')
		return strings.to_string(b)
	}
	if variant.bandwidth != nil {
		write_u64_to_builder(&b, variant.bandwidth.? / 1000)
		strings.write_string(&b, " kbps")
		return strings.to_string(b)
	}
	strings.builder_destroy(&b)
	return file_name_of_url(variant.uri, allocator)
}

hls_choices :: proc(master: Master_Playlist, allocator := context.allocator) -> [dynamic]Hls_Choice {
	out := make([dynamic]Hls_Choice, allocator)
	for v in master.variants {
		c: Hls_Choice
		c.video = clone_string(v.uri, allocator)
		idx := audio_rendition_index(master, v)
		if idx >= 0 {
			c.audio = clone_string(master.renditions[idx].uri, allocator)
			c.has_audio = true
		}
		c.height = v.height
		c.width = v.width
		c.bandwidth = v.bandwidth
		c.rate = v.average_bandwidth != nil ? v.average_bandwidth : v.bandwidth
		c.label = choice_label(v, allocator)
		append(&out, c)
	}
	for r in master.renditions {
		if r.kind != .Audio || !r.has_uri {
			continue
		}
		dup := false
		for c in out {
			if c.audio_only && c.video == r.uri {
				dup = true
				break
			}
		}
		if dup {
			continue
		}
		c: Hls_Choice
		c.video = clone_string(r.uri, allocator)
		c.audio_only = true
		name := ""
		if r.has_name {
			name = r.name
		} else if r.has_lang {
			name = r.language
		}
		if len(name) == 0 {
			c.label = clone_string("(audio only)", allocator)
		} else {
			b := strings.builder_make(allocator)
			strings.write_string(&b, name)
			strings.write_string(&b, " (audio only)")
			c.label = strings.to_string(b)
		}
		append(&out, c)
	}
	return out
}

master_subtitles :: proc(master: Master_Playlist, allocator := context.allocator) -> [dynamic]Subtitle_Track {
	out := make([dynamic]Subtitle_Track, allocator)
	for r in master.renditions {
		if r.kind != .Subtitles || !r.has_uri {
			continue
		}
		dup := false
		for s in out {
			if s.url == r.uri {
				dup = true
				break
			}
		}
		if dup {
			continue
		}
		track: Subtitle_Track
		if r.has_lang {
			track.language = clone_string(r.language, allocator)
		} else {
			track.language = clone_string("und", allocator)
		}
		if r.has_name {
			track.name = clone_string(r.name, allocator)
			track.has_name = true
		}
		track.is_default = r.is_default
		track.url = clone_string(r.uri, allocator)
		track.format = .Hls_Vtt
		append(&out, track)
	}
	return out
}

subtitle_tracks_destroy :: proc(list: [dynamic]Subtitle_Track, allocator := context.allocator) {
	for s in list {
		subtitle_track_destroy(s, allocator)
	}
	delete(list)
}
