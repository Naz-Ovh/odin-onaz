package detect

import "core:strings"

// DASH menu entries, entry URLs (#selected_id=), MPD sniffing and sidx
// subsegments, ported from crates/fdm-media/src/dash/entries.rs.

mime_subtype :: proc(mime: string, allocator := context.allocator) -> string {
	base := mime
	if semi := strings.index_byte(base, ';'); semi >= 0 {
		base = base[:semi]
	}
	if slash := strings.index_byte(base, '/'); slash >= 0 {
		return clone_string(trim_space(base[slash + 1:]), allocator)
	}
	return ""
}

rep_container_ext :: proc(rep: Representation) -> string {
	subtype := mime_subtype(rep.mime_type, context.temp_allocator)
	lower := lower_owned(subtype, context.temp_allocator)
	switch lower {
	case "mp2t":
		return "ts"
	case "webm":
		return "webm"
	case "vtt":
		return "vtt"
	case "ttml+xml":
		return "ttml"
	}
	if rep.kind == .Audio {
		return "m4a"
	}
	return "mp4"
}

rep_menu_ext :: proc(rep: Representation, audio_menu: bool, allocator := context.allocator) -> string {
	subtype := mime_subtype(rep.mime_type, allocator)
	defer free_string(subtype, allocator)
	lower := lower_owned(subtype, context.temp_allocator)
	switch lower {
	case "", "mp4":
		return clone_string(audio_menu ? "M4A" : "MP4", allocator)
	case "mp2t":
		return clone_string(audio_menu ? "TSA" : "TS", allocator)
	case "webm":
		return clone_string(audio_menu ? "OGG" : "MKV", allocator)
	}
	return upper_owned(subtype, allocator)
}

rep_is_av1 :: proc(rep: Representation) -> bool {
	return has_prefix_ignore_case(trim_space(rep.codecs), "av01")
}

entry_url :: proc(manifest, id: string, allocator := context.allocator) -> string {
	base := manifest
	if frag := strings.index_byte(base, '#'); frag >= 0 {
		base = base[:frag]
	}
	encoded := percent_encode(id, allocator)
	defer free_string(encoded, allocator)
	return strings.concatenate([]string{base, "#selected_id=", encoded}, allocator)
}

parse_entry_url :: proc(url: string, allocator := context.allocator) -> (manifest: string, id: string, has_id: bool) {
	base := url
	frag := ""
	if hash := strings.index_byte(url, '#'); hash >= 0 {
		base = url[:hash]
		frag = url[hash + 1:]
	}
	manifest = clone_string(base, allocator)
	if strings.has_prefix(frag, "selected_id=") {
		id = percent_decode(frag[len("selected_id="):], allocator)
		has_id = true
	}
	return manifest, id, has_id
}

looks_like_mpd :: proc(text: string) -> bool {
	body := text
	if strings.has_prefix(body, "\xef\xbb\xbf") {
		body = body[3:]
	}
	head := body
	if len(head) > 4096 {
		head = head[:4096]
	}
	trimmed := trim_space(head)
	if !strings.has_prefix(trimmed, "<") {
		return false
	}
	return strings.contains(head, "<MPD") || strings.contains(head, ":MPD")
}

dash_choices :: proc(mpd: Mpd, manifest: string, allocator := context.allocator) -> [dynamic]Dash_Choice {
	chosen := make([dynamic]^Representation, context.temp_allocator)
	defer delete(chosen)
	kinds := [2]Track_Kind{.Video, .Audio}
	for kind in kinds {
		for &period in mpd.periods {
			for &set in period.sets {
				for &rep in set.representations {
					if rep.kind != kind {
						continue
					}
					dup := false
					for existing in chosen {
						if existing.id == rep.id {
							dup = true
							break
						}
					}
					if !dup {
						append(&chosen, &rep)
					}
				}
			}
		}
		if len(chosen) > 0 {
			break
		}
	}
	audio_url := ""
	has_audio_url := false
	if da := mpd_default_audio(mpd); da != nil {
		audio_url = entry_url(manifest, da.id, allocator)
		has_audio_url = true
	}
	defer free_string(audio_url, allocator)
	out := make([dynamic]Dash_Choice, allocator)
	for rep_ptr in chosen {
		rep := rep_ptr^
		c: Dash_Choice
		c.id = clone_string(rep.id, allocator)
		c.url = entry_url(manifest, rep.id, allocator)
		c.audio_only = rep.kind == .Audio
		if has_audio_url && !c.audio_only {
			c.audio = clone_string(audio_url, allocator)
			c.has_audio = true
		}
		if rep.height != nil && rep.height.? > 0 {
			c.height = rep.height
		}
		c.bandwidth = rep.bandwidth
		c.av1 = rep_is_av1(rep)
		c.protected = rep.protected
		c.menu_ext = rep_menu_ext(rep, c.audio_only, allocator)
		c.duration = mpd_total_duration(mpd)
		append(&out, c)
	}
	return out
}

Sidx_Ref :: struct {
	length:   u64,
	offset:   u64,
	duration: f64,
}

sidx_refs_destroy :: proc(list: [dynamic]Sidx_Ref, allocator := context.allocator) {
	delete(list)
}

read_be32 :: proc(data: []u8, at: int) -> (u64, bool) {
	if at < 0 || at + 4 > len(data) {
		return 0, false
	}
	return u64(data[at]) << 24 | u64(data[at + 1]) << 16 | u64(data[at + 2]) << 8 | u64(data[at + 3]), true
}

read_be64 :: proc(data: []u8, at: int) -> (u64, bool) {
	if at < 0 || at + 8 > len(data) {
		return 0, false
	}
	v: u64 = 0
	for i in 0 ..< 8 {
		v = v << 8 | u64(data[at + i])
	}
	return v, true
}

sidx_parse_body :: proc(body: []u8, at: int, size: u64, data_offset: u64, allocator := context.allocator) -> (refs: [dynamic]Sidx_Ref, err: Error) {
	version := body[0]
	timescale, ok2 := read_be32(body, 8)
	if !ok2 {
		return {}, Detect_Error.Bad_Value
	}
	if timescale == 0 {
		timescale = 1
	}
	first_offset: u64 = 0
	p := 0
	if version == 0 {
		v, ok := read_be32(body, 16)
		if !ok {
			return {}, Detect_Error.Bad_Value
		}
		first_offset = v
		p = 20
	} else {
		v, ok := read_be64(body, 20)
		if !ok {
			return {}, Detect_Error.Bad_Value
		}
		first_offset = v
		p = 28
	}
	p += 2
	if p + 2 > len(body) {
		return {}, Detect_Error.Bad_Value
	}
	count := int(body[p]) << 8 | int(body[p + 1])
	p += 2
	offset, ok3 := checked_add_u64(data_offset, u64(at))
	if !ok3 {
		return {}, Detect_Error.Overflow
	}
	offset, ok3 = checked_add_u64(offset, size)
	if !ok3 {
		return {}, Detect_Error.Overflow
	}
	offset, ok3 = checked_add_u64(offset, first_offset)
	if !ok3 {
		return {}, Detect_Error.Overflow
	}
	out := make([dynamic]Sidx_Ref, allocator)
	for _ in 0 ..< count {
		reference, rok1 := read_be32(body, p)
		duration, rok2 := read_be32(body, p + 4)
		if !rok1 || !rok2 {
			sidx_refs_destroy(out, allocator)
			return {}, Detect_Error.Bad_Value
		}
		p += 12
		if reference & 0x80000000 != 0 {
			sidx_refs_destroy(out, allocator)
			return {}, Detect_Error.Bad_Value
		}
		length := reference & 0x7fffffff
		append(&out, Sidx_Ref{length = length, offset = offset, duration = f64(duration) / f64(timescale)})
		next_off, ok4 := checked_add_u64(offset, length)
		if !ok4 {
			sidx_refs_destroy(out, allocator)
			return {}, Detect_Error.Overflow
		}
		offset = next_off
	}
	return out, nil
}

@(require_results)
sidx_segments :: proc(data: []u8, data_offset: u64, allocator := context.allocator) -> (refs: [dynamic]Sidx_Ref, err: Error) {
	at := 0
	for len(data) - at >= 8 {
		size, ok1 := read_be32(data, at)
		if !ok1 {
			return {}, Detect_Error.Bad_Value
		}
		kind := string(data[at + 4:at + 8])
		header: u64 = 8
		if size == 1 {
			size64, ok := read_be64(data, at + 8)
			if !ok {
				return {}, Detect_Error.Bad_Value
			}
			size = size64
			header = 16
		} else if size == 0 {
			size = u64(len(data) - at)
		}
		if size < header || size > u64(max(int)) {
			return {}, Detect_Error.Bad_Value
		}
		if kind != "sidx" {
			next := at + int(size)
			if next < at {
				return {}, Detect_Error.Bad_Value
			}
			at = next
			continue
		}
		start := at + int(header)
		if start > len(data) || len(data) - start < 1 {
			return {}, Detect_Error.Bad_Value
		}
		return sidx_parse_body(data[start:], at, size, data_offset, allocator)
	}
	return {}, Detect_Error.Bad_Value
}
