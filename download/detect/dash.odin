package detect

import "core:strings"

// DASH (.mpd) parsing: Period/AdaptationSet/Representation walk with
// inherited SegmentTemplate/SegmentList/SegmentBase addressing, ported
// from crates/fdm-media/src/dash. MAX_SEGMENTS caps template expansion.

parse_duration_iso :: proc(text: string) -> (value: f64, ok: bool) {
	t := trim_space(text)
	negative := false
	if len(t) > 0 && t[0] == '-' {
		negative = true
		t = t[1:]
	}
	if len(t) == 0 || (t[0] != 'P' && t[0] != 'p') {
		return 0, false
	}
	body := t[1:]
	seconds := 0.0
	time := false
	number := make([dynamic]byte, context.temp_allocator)
	defer delete(number)
	for i in 0 ..< len(body) {
		c := body[i]
		upper := c
		if c >= 'a' && c <= 'z' {
			upper -= 'a' - 'A'
		}
		switch {
		case upper == 'T':
			time = true
		case (c >= '0' && c <= '9') || c == '.' || c == ',':
			append(&number, c == ',' ? byte('.') : c)
		case:
			v, vok := strconv_parse_bytes(number[:])
			if !vok {
				return 0, false
			}
			clear(&number)
			mult := 0.0
			switch {
			case !time && upper == 'Y':
				mult = 365.0 * 86400.0
			case !time && upper == 'M':
				mult = 30.0 * 86400.0
			case !time && upper == 'W':
				mult = 7.0 * 86400.0
			case !time && upper == 'D':
				mult = 86400.0
			case time && upper == 'H':
				mult = 3600.0
			case time && upper == 'M':
				mult = 60.0
			case time && upper == 'S':
				mult = 1.0
			case:
				return 0, false
			}
			seconds += v * mult
		}
	}
	if len(number) != 0 {
		return 0, false
	}
	if negative {
		return -seconds, true
	}
	return seconds, true
}

strconv_parse_bytes :: proc(bytes: []byte) -> (f64, bool) {
	return parse_f64_strict(string(bytes))
}

byte_range_inclusive :: proc(text: string) -> Maybe(Inclusive_Range) {
	t := trim_space(text)
	dash := strings.index_byte(t, '-')
	if dash < 0 {
		return nil
	}
	a, ok1 := parse_u64_strict(t[:dash])
	b, ok2 := parse_u64_strict(t[dash + 1:])
	if !ok1 || !ok2 || b < a {
		return nil
	}
	return Inclusive_Range{first = a, last = b}
}

incl_to_len_off :: proc(r: Inclusive_Range) -> Byte_Range_Len_Off {
	return Byte_Range_Len_Off{length = saturating_add_u64(r.last - r.first, 1), offset = r.first}
}

elem_u64 :: proc(el: ^Xml_Element, name: string) -> Maybe(u64) {
	v := xml_attr(el, name)
	if v == nil {
		return nil
	}
	n, ok := parse_u64_strict(v.?)
	if !ok {
		return nil
	}
	return n
}

elem_u32 :: proc(el: ^Xml_Element, name: string) -> Maybe(u32) {
	v := xml_attr(el, name)
	if v == nil {
		return nil
	}
	n, ok := parse_u32_strict(v.?)
	if !ok {
		return nil
	}
	return n
}

elem_duration :: proc(el: ^Xml_Element, name: string) -> Maybe(f64) {
	v := xml_attr(el, name)
	if v == nil {
		return nil
	}
	n, ok := parse_duration_iso(v.?)
	if !ok {
		return nil
	}
	return n
}

contains_ignore_case :: proc(s, sub: string, allocator := context.allocator) -> bool {
	if len(sub) == 0 {
		return true
	}
	hay := lower_owned(s, allocator)
	defer free_string(hay, allocator)
	needle := lower_owned(sub, allocator)
	defer free_string(needle, allocator)
	return strings.contains(hay, needle)
}

kind_by_prefix :: proc(text: string) -> (Track_Kind, bool) {
	if has_prefix_ignore_case(trim_space(text), "video") {
		return .Video, true
	}
	if has_prefix_ignore_case(trim_space(text), "audio") {
		return .Audio, true
	}
	if has_prefix_ignore_case(trim_space(text), "text") ||
	   contains_ignore_case(text, "ttml", context.temp_allocator) ||
	   contains_ignore_case(text, "vtt", context.temp_allocator) {
		return .Text, true
	}
	return .Other, false
}

kind_of_track :: proc(content_type, mime, codecs: string, allocator := context.allocator) -> Track_Kind {
	if k, ok := kind_by_prefix(content_type); ok {
		return k
	}
	if k, ok := kind_by_prefix(mime); ok {
		return k
	}
	first := codecs
	if comma := strings.index_byte(first, ','); comma >= 0 {
		first = first[:comma]
	}
	first = trim_space(first)
	video_codecs := []string{"avc", "hvc", "hev", "vp8", "vp9", "vp09", "av01", "dvh", "mp4v"}
	audio_codecs := []string{"mp4a", "opus", "vorbis", "ac-3", "ec-3", "flac", "mp3", "dtsc", "alac"}
	text_codecs := []string{"wvtt", "stpp", "tx3g"}
	for p in video_codecs {
		if has_prefix_ignore_case(first, p) {
			return .Video
		}
	}
	for p in audio_codecs {
		if has_prefix_ignore_case(first, p) {
			return .Audio
		}
	}
	for p in text_codecs {
		if has_prefix_ignore_case(first, p) {
			return .Text
		}
	}
	return .Other
}

base_url_of :: proc(parent: string, el: ^Xml_Element, allocator := context.allocator) -> (string, Error) {
	child := xml_first(el, "BaseURL")
	if child != nil {
		text := trim_space(child.text)
		if len(text) > 0 {
			return resolve_url(parent, text, allocator)
		}
	}
	return clone_string(parent, allocator), nil
}

Inherited :: struct {
	level:         int,
	attributes:    [dynamic]Name_Value,
	timeline:      ^Xml_Element,
	initialization: ^Xml_Element,
	urls:          [dynamic]^Xml_Element,
}

inherited_destroy :: proc(inh: Inherited, allocator := context.allocator) {
	name_value_destroy_list(inh.attributes, allocator)
	delete(inh.urls)
}

inherited_merge :: proc(parent: Inherited, el: ^Xml_Element, level: int, allocator := context.allocator) -> Inherited {
	if el == nil {
		out: Inherited
		out.level = parent.level
		out.timeline = parent.timeline
		out.initialization = parent.initialization
		for pair in parent.attributes {
			append(&out.attributes, Name_Value{name = clone_string(pair.name, allocator), value = clone_string(pair.value, allocator)})
		}
		for u in parent.urls {
			append(&out.urls, u)
		}
		return out
	}
	out: Inherited
	out.level = level
	out.timeline = parent.timeline
	out.initialization = parent.initialization
	for pair in parent.attributes {
		append(&out.attributes, Name_Value{name = clone_string(pair.name, allocator), value = clone_string(pair.value, allocator)})
	}
	for pair in el.attributes {
		replaced := false
		for &existing in out.attributes {
			if existing.name == pair.name {
				free_string(existing.value, allocator)
				existing.value = clone_string(pair.value, allocator)
				replaced = true
				break
			}
		}
		if !replaced {
			append(&out.attributes, Name_Value{name = clone_string(pair.name, allocator), value = clone_string(pair.value, allocator)})
		}
	}
	if tl := xml_first(el, "SegmentTimeline"); tl != nil {
		out.timeline = tl
	}
	if init := xml_first(el, "Initialization"); init != nil {
		out.initialization = init
	}
	urls := make([dynamic]^Xml_Element, allocator)
	for &child in el.children {
		if child.name == "SegmentURL" {
			append(&urls, &child)
		}
	}
	if len(urls) > 0 {
		out.urls = urls
	} else {
		delete(urls)
		for u in parent.urls {
			append(&out.urls, u)
		}
	}
	return out
}

inherited_number :: proc(inh: Inherited, name: string) -> Maybe(u64) {
	v := name_value_find(inh.attributes[:], name)
	if v == nil {
		return nil
	}
	n, ok := parse_u64_strict(v.?)
	if !ok {
		return nil
	}
	return n
}

Segmenting :: struct {
	base:     Inherited,
	list:     Inherited,
	template: Inherited,
}

segmenting_destroy :: proc(seg: Segmenting, allocator := context.allocator) {
	inherited_destroy(seg.base, allocator)
	inherited_destroy(seg.list, allocator)
	inherited_destroy(seg.template, allocator)
}

segmenting_merge :: proc(parent: Segmenting, el: ^Xml_Element, level: int, allocator := context.allocator) -> Segmenting {
	out: Segmenting
	out.base = inherited_merge(parent.base, xml_first(el, "SegmentBase"), level, allocator)
	out.list = inherited_merge(parent.list, xml_first(el, "SegmentList"), level, allocator)
	out.template = inherited_merge(parent.template, xml_first(el, "SegmentTemplate"), level, allocator)
	return out
}

Rep_Context :: struct {
	id:        string,
	bandwidth: u64,
	base:      string,
	period:    Maybe(f64),
}


inherit_attr :: proc(rep_el, set_el: ^Xml_Element, name: string, allocator := context.allocator) -> (string, bool) {
	if v := xml_attr(rep_el, name); v != nil {
		return clone_string(v.?, allocator), true
	}
	if v := xml_attr(set_el, name); v != nil {
		return clone_string(v.?, allocator), true
	}
	return "", false
}

make_representation :: proc(rep_el, set_el: ^Xml_Element, set_base: string, set_seg: Segmenting, set_protected: bool, period_duration: Maybe(f64), is_dynamic: bool, allocator := context.allocator) -> (rep: Representation, err: Error) {
	id := ""
	if v := xml_attr(rep_el, "id"); v != nil {
		id = clone_string(trim_space(v.?), allocator)
	}
	mime_type, has_mime := inherit_attr(rep_el, set_el, "mimeType", allocator)
	codecs, has_codecs := inherit_attr(rep_el, set_el, "codecs", allocator)
	content_type, _ := inherit_attr(rep_el, set_el, "contentType", allocator)
	defer free_string(content_type, allocator)
	frame_rate, has_frame_rate := inherit_attr(rep_el, set_el, "frameRate", allocator)
	lang, has_lang := inherit_attr(rep_el, set_el, "lang", allocator)
	kind := kind_of_track(content_type, mime_type, codecs, allocator)
	base, berr := base_url_of(set_base, rep_el, allocator)
	if berr != nil {
		free_string(id, allocator)
		free_string(mime_type, allocator)
		free_string(codecs, allocator)
		free_string(frame_rate, allocator)
		free_string(lang, allocator)
		return {}, berr
	}
	bandwidth: u64 = 0
	if bw := elem_u64(rep_el, "bandwidth"); bw != nil {
		bandwidth = bw.?
	}
	seg := segmenting_merge(set_seg, rep_el, 3, allocator)
	defer segmenting_destroy(seg, allocator)
	ctx := Rep_Context{id = id, bandwidth = bandwidth, base = base, period = period_duration}
	pick_template := seg.template.level > 0
	pick_list := seg.list.level > 0
	pick_base := seg.base.level > 0
	best_level := -1
	choice := 0
	if pick_template && seg.template.level >= best_level {
		best_level = seg.template.level
		choice = 1
	}
	if pick_list && seg.list.level >= best_level {
		best_level = seg.list.level
		choice = 2
	}
	if pick_base && seg.base.level >= best_level {
		best_level = seg.base.level
		choice = 3
	}
	addressing: Addressing = nil
	aerr: Error = nil
	switch choice {
	case 1:
		addressing, aerr = template_addressing(&seg.template, ctx, allocator)
	case 2:
		addressing, aerr = list_addressing(&seg.list, ctx, allocator)
	case 3:
		addressing = base_addressing(&seg.base, ctx, allocator)
	case:
		addressing = File_Addressing{url = clone_string(base, allocator)}
	}
	if aerr != nil {
		if is_dynamic {
			addressing_destroy(addressing, allocator)
			addressing = Segments_Addressing{media = make([dynamic]Segment_Ref, allocator)}
		} else {
			addressing_destroy(addressing, allocator)
			free_string(id, allocator)
			free_string(mime_type, allocator)
			free_string(codecs, allocator)
			free_string(frame_rate, allocator)
			free_string(lang, allocator)
			free_string(base, allocator)
			return {}, aerr
		}
	}
	rep.id = id
	rep.kind = kind
	rep.bandwidth = bandwidth
	rep.width = elem_u32(rep_el, "width")
	if rep.width == nil {
		rep.width = elem_u32(set_el, "width")
	}
	rep.height = elem_u32(rep_el, "height")
	if rep.height == nil {
		rep.height = elem_u32(set_el, "height")
	}
	rep.codecs = codecs
	rep.has_codecs = has_codecs
	rep.mime_type = mime_type
	rep.has_mime = has_mime
	rep.lang = lang
	rep.has_lang = has_lang
	rep.frame_rate = frame_rate
	rep.has_frame_rate = has_frame_rate
	rep.protected = set_protected || xml_first(rep_el, "ContentProtection") != nil
	rep.base = base
	rep.period_duration = period_duration
	rep.addressing = addressing
	return rep, nil
}

mpd_representation :: proc(m: Mpd, id: string) -> ^Representation {
	for &period in m.periods {
		for &set in period.sets {
			for &rep in set.representations {
				if rep.id == id {
					return &rep
				}
			}
		}
	}
	return nil
}

mpd_default_audio :: proc(m: Mpd) -> ^Representation {
	if len(m.periods) == 0 {
		return nil
	}
	for &set in m.periods[0].sets {
		has_audio := false
		for rep in set.representations {
			if rep.kind == .Audio {
				has_audio = true
				break
			}
		}
		if !has_audio {
			continue
		}
		for i := len(set.representations) - 1; i >= 0; i -= 1 {
			if set.representations[i].kind == .Audio {
				return &set.representations[i]
			}
		}
	}
	return nil
}

mpd_best :: proc(m: Mpd, kind: Track_Kind) -> ^Representation {
	best: ^Representation = nil
	best_bw: u64 = 0
	best_h := u32(0)
	for &period in m.periods {
		for &set in period.sets {
			for &rep in set.representations {
				if rep.kind != kind {
					continue
				}
				h := u32(0)
				if rep.height != nil {
					h = rep.height.?
				}
				better := best == nil || rep.bandwidth > best_bw || (rep.bandwidth == best_bw && h >= best_h)
				if better {
					best = &rep
					best_bw = rep.bandwidth
					best_h = h
				}
			}
		}
	}
	return best
}

mpd_track_ids :: proc(m: Mpd, id: string, allocator := context.allocator) -> [dynamic]string {
	out := make([dynamic]string, allocator)
	first := mpd_representation(m, id)
	if first == nil {
		return out
	}
	first_kind := first.kind
	first_bw := first.bandwidth
	for period in m.periods {
		found := ""
		has_found := false
		best_bw: u64 = 0
		for set in period.sets {
			for rep in set.representations {
				if rep.id == id {
					found = rep.id
					has_found = true
					break
				}
			}
			if has_found {
				break
			}
		}
		if !has_found {
			best_diff: u64 = max(u64)
			have_best := false
			for set in period.sets {
				for rep in set.representations {
					if rep.kind != first_kind {
						continue
					}
					diff := rep.bandwidth >= first_bw ? rep.bandwidth - first_bw : first_bw - rep.bandwidth
					if !have_best || diff < best_diff {
						best_diff = diff
						found = rep.id
						best_bw = rep.bandwidth
						_ = best_bw
						have_best = true
						has_found = true
					}
				}
			}
		}
		if has_found {
			append(&out, clone_string(found, allocator))
		}
	}
	return out
}

string_list_destroy :: proc(list: [dynamic]string, allocator := context.allocator) {
	for s in list {
		free_string(s, allocator)
	}
	delete(list)
}

parse_adaptation_set :: proc(set_el: ^Xml_Element, period_base: string, period_seg: Segmenting, length: Maybe(f64), is_dynamic: bool, allocator := context.allocator) -> (set: Adaptation_Set, err: Error) {
	set_base, serr := base_url_of(period_base, set_el, allocator)
	if serr != nil {
		return {}, serr
	}
	defer free_string(set_base, allocator)
	set_seg := segmenting_merge(period_seg, set_el, 2, allocator)
	defer segmenting_destroy(set_seg, allocator)
	set_protected := xml_first(set_el, "ContentProtection") != nil
	if sid := xml_attr(set_el, "id"); sid != nil {
		set.id = clone_string(sid.?, allocator)
		set.has_id = true
	}
	if sl := xml_attr(set_el, "lang"); sl != nil {
		set.lang = clone_string(sl.?, allocator)
		set.has_lang = true
	}
	for &rep_el in set_el.children {
		if rep_el.name != "Representation" {
			continue
		}
		rep, rerr := make_representation(&rep_el, set_el, set_base, set_seg, set_protected, length, is_dynamic, allocator)
		if rerr != nil {
			return set, rerr
		}
		append(&set.representations, rep)
	}
	if len(set.representations) > 0 {
		set.kind = set.representations[0].kind
	}
	return set, nil
}

parse_period_element :: proc(pel: ^Xml_Element, mpd_base: string, start: f64, length_in: Maybe(f64), next_start: Maybe(f64), total_duration: Maybe(f64), is_dynamic: bool, allocator := context.allocator) -> (period: Period, err: Error) {
	length := length_in
	if length == nil && next_start != nil {
		length = next_start.? - start
	}
	if length == nil && total_duration != nil {
		length = total_duration.? - start
	}
	if length != nil && !(length.? > 0) {
		length = nil
	}
	period_base, perr := base_url_of(mpd_base, pel, allocator)
	if perr != nil {
		return {}, perr
	}
	defer free_string(period_base, allocator)
	period_seg := segmenting_merge(Segmenting{}, pel, 1, allocator)
	defer segmenting_destroy(period_seg, allocator)
	period.start = start
	period.duration = length
	if pid := xml_attr(pel, "id"); pid != nil {
		period.id = clone_string(pid.?, allocator)
		period.has_id = true
	}
	for &set_el in pel.children {
		if set_el.name != "AdaptationSet" {
			continue
		}
		set, serr := parse_adaptation_set(&set_el, period_base, period_seg, length, is_dynamic, allocator)
		append(&period.sets, set)
		if serr != nil {
			return period, serr
		}
	}
	return period, nil
}

period_starts :: proc(period_els: []^Xml_Element) -> (starts: [dynamic]f64, lengths: [dynamic]Maybe(f64)) {
	starts = make([dynamic]f64, context.temp_allocator)
	lengths = make([dynamic]Maybe(f64), context.temp_allocator)
	previous_end: Maybe(f64) = 0.0
	for pel in period_els {
		start := 0.0
		if sv := elem_duration(pel, "start"); sv != nil {
			start = sv.?
		} else if previous_end != nil {
			start = previous_end.?
		}
		length := elem_duration(pel, "duration")
		if length != nil {
			previous_end = start + length.?
		} else {
			previous_end = nil
		}
		append(&starts, start)
		append(&lengths, length)
	}
	return starts, lengths
}

@(require_results)
parse_mpd :: proc(manifest, text: string, allocator := context.allocator) -> (mpd: Mpd, err: Error) {
	root, xerr := xml_parse_document(text, allocator)
	if xerr != nil {
		return {}, Detect_Error.Bad_Mpd
	}
	defer xml_element_destroy(root, allocator)
	if root.name != "MPD" {
		return {}, Detect_Error.Bad_Mpd
	}
	if tv := xml_attr(&root, "type"); tv != nil {
		if eq_ignore_case(tv.?, "dynamic") || eq_ignore_case(tv.?, "Live") {
			mpd.is_dynamic = true
		}
	}
	mpd.duration = elem_duration(&root, "mediaPresentationDuration")
	if info := xml_first(&root, "ProgramInformation"); info != nil {
		if title_el := xml_first(info, "Title"); title_el != nil {
			t := trim_space(title_el.text)
			if len(t) > 0 {
				mpd.title = clone_string(t, allocator)
				mpd.has_title = true
			}
		}
	}
	mpd_base, berr := base_url_of(manifest, &root, allocator)
	if berr != nil {
		mpd_destroy(mpd, allocator)
		return {}, berr
	}
	defer free_string(mpd_base, allocator)
	period_els := make([dynamic]^Xml_Element, context.temp_allocator)
	defer delete(period_els)
	for &child in root.children {
		if child.name == "Period" {
			append(&period_els, &child)
		}
	}
	starts, lengths := period_starts(period_els[:])
	defer delete(starts)
	defer delete(lengths)
	for i in 0 ..< len(period_els) {
		next_start: Maybe(f64)
		if i + 1 < len(starts) {
			next_start = starts[i + 1]
		}
		period, perr := parse_period_element(period_els[i], mpd_base, starts[i], lengths[i], next_start, mpd.duration, mpd.is_dynamic, allocator)
		append(&mpd.periods, period)
		if perr != nil {
			mpd_destroy(mpd, allocator)
			return {}, perr
		}
	}
	if len(mpd.periods) == 0 {
		mpd_destroy(mpd, allocator)
		return {}, Detect_Error.No_Period
	}
	return mpd, nil
}
