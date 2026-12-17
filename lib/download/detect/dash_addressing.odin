package detect

import "core:strings"

f64_to_u64_saturating :: proc(x: f64) -> u64 {
	if !(x > 0) {
		return 0
	}
	if x >= 18446744073709551615.0 {
		return max(u64)
	}
	return u64(x)
}

ceil_div_u64 :: proc(a, d: u64) -> u64 {
	if d == 0 {
		return 0
	}
	q := a / d
	if a % d != 0 {
		q = saturating_add_u64(q, 1)
	}
	return q
}

write_template_number :: proc(b: ^strings.Builder, value: u64, width: u64, hex_mode: int) {
	digits: [20]byte
	n := 0
	v := value
	if hex_mode == 0 {
		v = value
		for {
			digits[n] = byte('0' + v % 10)
			n += 1
			v /= 10
			if v == 0 {
				break
			}
		}
	} else {
		for {
			d := v & 0x0f
			digits[n] = d < 10 ? byte('0') + byte(d) : (hex_mode == 2 ? byte('A') : byte('a')) + byte(d) - 10
			n += 1
			v >>= 4
			if v == 0 {
				break
			}
		}
	}
	cap_width := width
	if cap_width > 128 {
		cap_width = 128
	}
	for pad := u64(n); pad < cap_width; pad += 1 {
		strings.write_byte(b, '0')
	}
	for i := n - 1; i >= 0; i -= 1 {
		strings.write_byte(b, digits[i])
	}
}

fill_template :: proc(template, id: string, number, bandwidth, time: u64, allocator := context.allocator) -> string {
	b := strings.builder_make(allocator)
	rest := template
	for {
		start := strings.index_byte(rest, '$')
		if start < 0 {
			strings.write_string(&b, rest)
			break
		}
		strings.write_string(&b, rest[:start])
		after := rest[start + 1:]
		end := strings.index_byte(after, '$')
		if end < 0 {
			strings.write_string(&b, rest[start:])
			break
		}
		token := after[:end]
		rest = after[end + 1:]
		if len(token) == 0 {
			strings.write_byte(&b, '$')
			continue
		}
		name := token
		format: string
		has_format := false
		if pct := strings.index_byte(token, '%'); pct >= 0 {
			name = token[:pct]
			format = token[pct + 1:]
			has_format = true
		}
		if name == "RepresentationID" {
			strings.write_string(&b, id)
			continue
		}
		value: u64 = 0
		known := true
		switch name {
		case "Number":
			value = number
		case "Time":
			value = time
		case "Bandwidth":
			value = bandwidth
		case:
			known = false
		}
		if !known {
			strings.write_byte(&b, '$')
			strings.write_string(&b, token)
			strings.write_byte(&b, '$')
			continue
		}
		width: u64 = 0
		hex_mode := 0
		if has_format {
			f := format
			for len(f) > 0 && f[0] == '0' {
				f = f[1:]
			}
			for len(f) > 0 {
				c := f[len(f) - 1]
				if c == 'd' || c == 'i' || c == 'u' || c == 'x' || c == 'X' {
					f = f[:len(f) - 1]
				} else {
					break
				}
			}
			if w, ok := parse_u64_strict(f); ok {
				width = w
			}
			if len(format) > 0 {
				if format[len(format) - 1] == 'x' {
					hex_mode = 1
				} else if format[len(format) - 1] == 'X' {
					hex_mode = 2
				}
			}
		}
		write_template_number(&b, value, width, hex_mode)
	}
	return strings.to_string(b)
}

init_ref_of :: proc(init_el: ^Xml_Element, base: string, allocator := context.allocator) -> (seg: Segment_Ref, present: bool, err: Error) {
	source := xml_attr(init_el, "sourceURL")
	url := ""
	if source != nil {
		url = resolve_url(base, source.?, allocator) or_return
	} else {
		url = clone_string(base, allocator)
	}
	range: Maybe(Byte_Range_Len_Off)
	if rv := xml_attr(init_el, "range"); rv != nil {
		if incl := byte_range_inclusive(rv.?); incl != nil {
			range = incl_to_len_off(incl.?)
		}
	}
	if source == nil && range == nil {
		free_string(url, allocator)
		return {}, false, nil
	}
	return Segment_Ref{url = url, range = range, duration = 0}, true, nil
}

template_push :: proc(media_list: ^[dynamic]Segment_Ref, ctx: Rep_Context, media_template: string, number, time, ticks, timescale: u64, allocator := context.allocator) -> Error {
	if len(media_list^) >= MAX_SEGMENTS {
		return Detect_Error.Too_Many_Segments
	}
	filled := fill_template(media_template, ctx.id, number, ctx.bandwidth, time, allocator)
	defer free_string(filled, allocator)
	url, rerr := resolve_url(ctx.base, filled, allocator)
	if rerr != nil {
		return rerr
	}
	append(media_list, Segment_Ref{url = url, duration = f64(ticks) / f64(timescale)})
	return nil
}

timeline_addressing_segments :: proc(timeline: ^Xml_Element, ctx: Rep_Context, media_template: string, start_number: u64, end_of_period: Maybe(u64), media_list: ^[dynamic]Segment_Ref, timescale: u64, allocator := context.allocator) -> Error {
	entries := make([dynamic]^Xml_Element, context.temp_allocator)
	defer delete(entries)
	for &child in timeline.children {
		if child.name == "S" {
			append(&entries, &child)
		}
	}
	sequence := start_number
	time: u64 = 0
	for i in 0 ..< len(entries) {
		entry := entries[i]
		if tv := elem_u64(entry, "t"); tv != nil {
			time = tv.?
		}
		dv := elem_u64(entry, "d")
		if dv == nil || dv.? == 0 {
			return Detect_Error.Bad_Template
		}
		d := dv.?
		r: i64 = 0
		if rv := xml_attr(entry, "r"); rv != nil {
			if n, ok := parse_i64_strict(rv.?); ok {
				r = n
			}
		}
		repeats: u64 = 0
		if r >= 0 {
			repeats = u64(r)
		} else {
			until: Maybe(u64)
			if i + 1 < len(entries) {
				until = elem_u64(entries[i + 1], "t")
			}
			if until == nil {
				until = end_of_period
			}
			if until == nil {
				return Detect_Error.Bad_Template
			}
			repeats = saturating_sub_u64(ceil_div_u64(saturating_sub_u64(until.?, time), d), 1)
		}
		for _ in 0 ..= repeats {
			if err := template_push(media_list, ctx, media_template, sequence, time, d, timescale, allocator); err != nil {
				return err
			}
			next_seq, ok1 := checked_add_u64(sequence, 1)
			next_time, ok2 := checked_add_u64(time, d)
			if !ok1 || !ok2 {
				return Detect_Error.Overflow
			}
			sequence = next_seq
			time = next_time
		}
	}
	return nil
}

template_number_segments :: proc(t: ^Inherited, ctx: Rep_Context, media_template: string, start_number, offset, timescale: u64, segments: ^[dynamic]Segment_Ref, allocator := context.allocator) -> Error {
	dur := inherited_number(t^, "duration")
	if dur == nil || dur.? == 0 {
		return Detect_Error.Bad_Template
	}
	d := dur.?
	count: u64 = 0
	if end_n := inherited_number(t^, "endNumber"); end_n != nil && end_n.? >= start_number {
		count = (end_n.? - start_number) + 1
	} else if ctx.period == nil {
		return Detect_Error.Bad_Template
	} else {
		raw := (ctx.period.? * f64(timescale)) / f64(d) - 1e-9
		count = ceil_pos_u64(raw)
		if count == 0 {
			count = 1
		}
	}
	total: Maybe(u64)
	if ctx.period != nil {
		total = round_pos_u64(ctx.period.? * f64(timescale))
	}
	for i: u64 = 0; i < count; i += 1 {
		ticks := d
		if total != nil && i + 1 == count {
			left := saturating_sub_u64(total.?, saturating_mul_down(i, d))
			if left < 1 {
				ticks = 1
			} else if left > d {
				ticks = d
			} else {
				ticks = left
			}
		}
		number_v, ok1 := checked_add_u64(start_number, i)
		prod, ok2 := checked_mul_u64(i, d)
		time_v, ok3 := checked_add_u64(prod, offset)
		if !ok1 || !ok2 || !ok3 {
			return Detect_Error.Overflow
		}
		if perr := template_push(segments, ctx, media_template, number_v, time_v, ticks, timescale, allocator); perr != nil {
			return perr
		}
	}
	return nil
}

template_addressing :: proc(t: ^Inherited, ctx: Rep_Context, allocator := context.allocator) -> (Addressing, Error) {
	timescale: u64 = 1
	if n := inherited_number(t^, "timescale"); n != nil && n.? > 0 {
		timescale = n.?
	}
	start_number: u64 = 1
	if n := inherited_number(t^, "startNumber"); n != nil {
		start_number = n.?
	}
	offset: u64 = 0
	if n := inherited_number(t^, "presentationTimeOffset"); n != nil {
		offset = n.?
	}
	media_attr := name_value_find(t.attributes[:], "media")
	if media_attr == nil {
		return nil, Detect_Error.Bad_Template
	}
	media_template := media_attr.?
	init_seg: Segment_Ref
	has_init := false
	if init_attr := name_value_find(t.attributes[:], "initialization"); init_attr != nil {
		filled := fill_template(init_attr.?, ctx.id, start_number, ctx.bandwidth, 0, allocator)
		defer free_string(filled, allocator)
		url, rerr := resolve_url(ctx.base, filled, allocator)
		if rerr != nil {
			return nil, rerr
		}
		init_seg = Segment_Ref{url = url, duration = 0}
		has_init = true
	} else if t.initialization != nil {
		seg, present, ierr := init_ref_of(t.initialization, ctx.base, allocator)
		if ierr != nil {
			return nil, ierr
		}
		init_seg = seg
		has_init = present
	}
	segments := make([dynamic]Segment_Ref, allocator)
	end_of_period: Maybe(u64)
	if ctx.period != nil {
		end_of_period = saturating_add_u64(offset, round_pos_u64(ctx.period.? * f64(timescale)))
	}
	fail: Error = nil
	if t.timeline != nil {
		fail = timeline_addressing_segments(t.timeline, ctx, media_template, start_number, end_of_period, &segments, timescale, allocator)
	} else {
		fail = template_number_segments(t, ctx, media_template, start_number, offset, timescale, &segments, allocator)
	}
	if fail != nil {
		if has_init {
			segment_ref_destroy(init_seg, allocator)
		}
		for seg in segments {
			segment_ref_destroy(seg, allocator)
		}
		delete(segments)
		return nil, fail
	}
	return Segments_Addressing{init = init_seg, has_init = has_init, media = segments}, nil
}

saturating_mul_down :: proc(a, b: u64) -> u64 {
	if a != 0 && b > max(u64) / a {
		return max(u64)
	}
	return a * b
}

round_pos :: proc(x: f64) -> f64 {
	if !(x > 0) {
		return 0
	}
	return f64(f64_to_u64_saturating(x + 0.5))
}

round_pos_u64 :: proc(x: f64) -> u64 {
	if !(x > 0) {
		return 0
	}
	return f64_to_u64_saturating(x + 0.5)
}

ceil_pos_u64 :: proc(x: f64) -> u64 {
	if !(x > 0) {
		return 0
	}
	base := f64_to_u64_saturating(x)
	if f64(base) < x {
		return saturating_add_u64(base, 1)
	}
	return base
}

list_addressing :: proc(l: ^Inherited, ctx: Rep_Context, allocator := context.allocator) -> (Addressing, Error) {
	timescale: u64 = 1
	if n := inherited_number(l^, "timescale"); n != nil && n.? > 0 {
		timescale = n.?
	}
	each := 0.0
	if dur := inherited_number(l^, "duration"); dur != nil {
		each = f64(dur.?) / f64(timescale)
	}
	count := f64(len(l.urls))
	if count < 1 {
		count = 1
	}
	if inherited_number(l^, "duration") == nil && ctx.period != nil {
		each = ctx.period.? / count
	}
	segments := make([dynamic]Segment_Ref, allocator)
	for u in l.urls {
		seg: Segment_Ref
		if mv := xml_attr(u, "media"); mv != nil {
			resolved, rerr := resolve_url(ctx.base, mv.?, allocator)
			if rerr != nil {
				for existing in segments {
					segment_ref_destroy(existing, allocator)
				}
				delete(segments)
				return nil, rerr
			}
			seg.url = resolved
		} else {
			seg.url = clone_string(ctx.base, allocator)
		}
		if rv := xml_attr(u, "mediaRange"); rv != nil {
			if incl := byte_range_inclusive(rv.?); incl != nil {
				seg.range = incl_to_len_off(incl.?)
			}
		}
		seg.duration = each
		append(&segments, seg)
	}
	if len(segments) == 0 {
		delete(segments)
		return nil, Detect_Error.Bad_Template
	}
	init_seg: Segment_Ref
	has_init := false
	if l.initialization != nil {
		seg, present, ierr := init_ref_of(l.initialization, ctx.base, allocator)
		if ierr != nil {
			for s in segments {
				segment_ref_destroy(s, allocator)
			}
			delete(segments)
			return nil, ierr
		}
		init_seg = seg
		has_init = present
	}
	return Segments_Addressing{init = init_seg, has_init = has_init, media = segments}, nil
}

base_addressing :: proc(b: ^Inherited, ctx: Rep_Context, allocator := context.allocator) -> Addressing {
	init_range: Maybe(Inclusive_Range)
	if b.initialization != nil {
		if rv := xml_attr(b.initialization, "range"); rv != nil {
			init_range = byte_range_inclusive(rv.?)
		}
	}
	url := clone_string(ctx.base, allocator)
	if iv := name_value_find(b.attributes[:], "indexRange"); iv != nil {
		if incl := byte_range_inclusive(iv.?); incl != nil {
			return Indexed_Addressing{url = url, init = init_range, index = incl.?}
		}
	}
	return File_Addressing{url = url}
}
