// The start of a WebM file: its one track and the clusters its Cues
// point to.

package mux

// MKVPLAN_MAX_HEAD: more than this before the first Cluster is not a
// file to plan.
MKVPLAN_MAX_HEAD :: 16 << 20

// Mkvplan_More asks to read this many bytes from the start.
Mkvplan_More :: distinct u64
// Mkvplan_Unindexed: no Cues before the clusters, unknown sizes, or
// not a WebM file.
Mkvplan_Unindexed :: struct {}

// Mkvplan_Head is the read_head result.
Mkvplan_Head :: union {
	Mkvplan_Indexed,
	Mkvplan_More,
	Mkvplan_Unindexed,
}

// Mkv_Span is one or more whole clusters, from a cue position to the next.
Mkv_Span :: struct {
	offset: u64,
	len:    u64,
	// Start, in timestamp units.
	time: u64,
}

// Mkvplan_Cue_At is one cue's cluster position and its earliest time.
Mkvplan_Cue_At :: struct {
	cluster: u64,
	time:   u64,
}

// Mkvplan_Indexed is a file's track and its clusters, as its Cues give
// them. track is owned.
Mkvplan_Indexed :: struct {
	// Nanoseconds per timestamp unit.
	scale:    u64,
	// In timestamp units, when the Info has it.
	duration: Maybe(f64),
	// The track's number in the file's blocks.
	number:   u64,
	track:    Mkv_Track,
	// Bytes from each cued cluster to the next, in file order.
	spans: [dynamic]Mkv_Span,
}

free_mkvplan_indexed :: proc(indexed: ^Mkvplan_Indexed, allocator := context.allocator) {
	free_mkv_track(&indexed.track, allocator)
	destroy_dynamic(&indexed.spans)
}

// mkvplan_element parses one element header at data[at:]:
// (id, body offset, body size when known). ok is false when the
// header is not all in data.
mkvplan_element :: proc(data: []byte, at: int) -> (id: u32, body_at: int, size: Maybe(u64), ok: bool) {
	if at < 0 || at >= len(data) {
		return 0, 0, nil, false
	}
	element_id_value, id_len, id_ok := ebml_element_id(data[at:])
	if !id_ok {
		return 0, 0, nil, false
	}
	size_value, size_len, unknown, size_ok := ebml_vint(data[at + id_len:])
	if !size_ok {
		return 0, 0, nil, false
	}
	size_maybe: Maybe(u64)
	if !unknown {
		size_maybe = size_value
	}
	return element_id_value, at + id_len + size_len, size_maybe, true
}

// mkvplan_body_end is body + size as an index; ok is false when it
// does not fit (a size from the file that cannot be a head).
mkvplan_body_end :: proc(body: int, size: u64) -> (end: int, ok: bool) {
	size_int, ierr := index_from_u64(size)
	if ierr != nil {
		return 0, false
	}
	end_value, add_ok := checked_add_u64(u64(body), u64(size_int))
	if !add_ok || end_value > u64(max(int)) {
		return 0, false
	}
	return int(end_value), true
}

mkvplan_more_head :: proc(at: u64) -> Mkvplan_Head {
	want, want_ok := checked_add_u64(at, 64 * 1024)
	if !want_ok || want > MKVPLAN_MAX_HEAD {
		return Mkvplan_Unindexed{}
	}
	return Mkvplan_More(want)
}

// mkvplan_read_head reads the head of a WebM file with one track of
// kind. A malformed Info, Tracks, or Cues element is an error.
mkvplan_read_head :: proc(data: []byte, kind: Kind, allocator := context.allocator) -> (head: Mkvplan_Head, err: Error) {
	ebml_id, ebml_body, ebml_size, ebml_ok := mkvplan_element(data, 0)
	if !ebml_ok || ebml_id != EBML || ebml_size == nil {
		return Mkvplan_Unindexed{}, nil
	}
	segment_at, seg_ok := mkvplan_body_end(ebml_body, ebml_size.(u64))
	if !seg_ok {
		return Mkvplan_Unindexed{}, nil
	}
	segment_id, segment_body, segment_size, segment_ok := mkvplan_element(data, segment_at)
	if !segment_ok {
		return mkvplan_more_head(u64(segment_at)), nil
	}
	if segment_id != SEGMENT || segment_size == nil {
		return Mkvplan_Unindexed{}, nil
	}
	segment_end_u64, seg_end_ok := checked_add_u64(u64(segment_body), segment_size.(u64))
	if !seg_end_ok {
		return Mkvplan_Unindexed{}, nil
	}
	scale_value: u64 = 1_000_000
	duration_value: Maybe(f64)
	track_value: Mkv_Track
	has_track := false
	track_number: u64 = 0
	cues_start: int = 0
	cues_end: int = 0
	has_cues := false
	at := segment_body
	first_cluster: u64 = 0
	defer {
		if err != nil && has_track {
			free_mkv_track(&track_value, allocator)
		}
	}
	for {
		element_id, element_body, element_size, element_ok := mkvplan_element(data, at)
		if !element_ok {
			if has_track {
				free_mkv_track(&track_value, allocator)
			}
			return mkvplan_more_head(u64(at)), nil
		}
		if element_size == nil {
			if has_track {
				free_mkv_track(&track_value, allocator)
			}
			return Mkvplan_Unindexed{}, nil
		}
		body_end, end_ok := mkvplan_body_end(element_body, element_size.(u64))
		if !end_ok {
			if has_track {
				free_mkv_track(&track_value, allocator)
			}
			return Mkvplan_Unindexed{}, nil
		}
		if element_id == CLUSTER {
			first_cluster = u64(at)
			break
		}
		is_meta := element_id == INFO || element_id == TRACKS || element_id == CUES
		if is_meta && body_end > len(data) {
			if has_track {
				free_mkv_track(&track_value, allocator)
			}
			return mkvplan_more_head(u64(body_end)), nil
		}
		if element_id == INFO {
			elements, cerr := ebml_children(data[element_body:body_end], allocator)
			if cerr != nil {
				err = cerr
				return nil, err
			}
			scale_body, scale_found := ebml_find(elements[:], TIMESTAMP_SCALE)
			if scale_found {
				raw_scale := ebml_uint(scale_body)
				if raw_scale < 1 {
					raw_scale = 1
				}
				scale_value = raw_scale
			}
			duration_body, duration_found := ebml_find(elements[:], DURATION)
			if duration_found {
				if float_value, float_ok := ebml_float(duration_body); float_ok {
					duration_value = float_value
				} else {
					duration_value = nil
				}
			}
			delete(elements)
		} else if element_id == TRACKS {
			found_number, found_track, found_ok, terr := mkv_track_of(data[element_body:body_end], kind, allocator)
			if terr != nil {
				err = terr
				return nil, err
			}
			if found_ok {
				if has_track {
					free_mkv_track(&track_value, allocator)
				}
				track_value = found_track
				track_number = found_number
				has_track = true
			}
		} else if element_id == CUES {
			cues_start = element_body
			cues_end = body_end
			has_cues = true
		}
		at = body_end
	}
	if !has_track || !has_cues {
		if has_track {
			free_mkv_track(&track_value, allocator)
		}
		return Mkvplan_Unindexed{}, nil
	}
	spans_value, spans_ok, serr := mkvplan_spans(data[cues_start:cues_end], track_number, u64(segment_body), segment_end_u64, allocator)
	if serr != nil {
		err = serr
		free_mkv_track(&track_value, allocator)
		return nil, err
	}
	if !spans_ok {
		free_mkv_track(&track_value, allocator)
		return Mkvplan_Unindexed{}, nil
	}
	if len(spans_value) == 0 || spans_value[0].offset != first_cluster {
		destroy_dynamic(&spans_value)
		free_mkv_track(&track_value, allocator)
		return Mkvplan_Unindexed{}, nil
	}
	indexed_value := Mkvplan_Indexed{
		scale = scale_value,
		duration = duration_value,
		number = track_number,
		track = track_value,
		spans = spans_value,
	}
	return indexed_value, nil
}

// mkvplan_spans returns the spans the Cues of track number give, or
// ok=false when they do not cover the file in order.
mkvplan_spans :: proc(cues_body: []byte, number: u64, segment_at: u64, segment_end: u64, allocator := context.allocator) -> (spans: [dynamic]Mkv_Span, ok: bool, err: Error) {
	entries, aerr := make([dynamic]Mkvplan_Cue_At, 0, 16, allocator)
	if aerr != nil {
		return {}, false, aerr
	}
	defer destroy_dynamic(&entries)
	cue_points, cerr := ebml_children(cues_body, allocator)
	if cerr != nil {
		return {}, false, cerr
	}
	defer delete(cue_points)
	for point_element in cue_points {
		if point_element.id != CUE_POINT {
			continue
		}
		point_children, perr := ebml_children(point_element.body, allocator)
		if perr != nil {
			return {}, false, perr
		}
		time_body, time_found := ebml_find(point_children[:], CUE_TIME)
		if !time_found {
			delete(point_children)
			continue
		}
		cue_time := ebml_uint(time_body)
		for positions_element in point_children {
			if positions_element.id != CUE_TRACK_POSITIONS {
				continue
			}
			fields, ferr := ebml_children(positions_element.body, allocator)
			if ferr != nil {
				delete(point_children)
				return {}, false, ferr
			}
			track_body, track_found := ebml_find(fields[:], CUE_TRACK)
			cluster_body, cluster_found := ebml_find(fields[:], CUE_CLUSTER_POSITION)
			if track_found && cluster_found && ebml_uint(track_body) == number {
				cluster_pos := ebml_uint(cluster_body)
				found_existing := false
				for i in 0 ..< len(entries) {
					if entries[i].cluster == cluster_pos {
						if cue_time < entries[i].time {
							entries[i].time = cue_time
						}
						found_existing = true
					}
				}
				if !found_existing {
					new_entry := Mkvplan_Cue_At{cluster = cluster_pos, time = cue_time}
					if aerr2 := safe_append(&entries, new_entry); aerr2 != nil {
						delete(fields)
						delete(point_children)
						return {}, false, aerr2
					}
				}
			}
			delete(fields)
		}
		delete(point_children)
	}
	// Convert to absolute starts, sorted by cluster position (the
	// BTreeMap order in Rust), with checked addition.
	starts, serr := make([dynamic]Mkvplan_Cue_At, 0, len(entries), allocator)
	if serr != nil {
		return {}, false, serr
	}
	defer destroy_dynamic(&starts)
	for entry in entries {
		absolute_pos, add_ok := checked_add_u64(segment_at, entry.cluster)
		if !add_ok {
			return {}, false, nil
		}
		if aerr := safe_append(&starts, Mkvplan_Cue_At{cluster = absolute_pos, time = entry.time}); aerr != nil {
			return {}, false, aerr
		}
	}
	// Insertion sort by cluster position (cue counts are small here).
	for i in 1 ..< len(starts) {
		j := i
		for j > 0 && starts[j - 1].cluster > starts[j].cluster {
			starts[j - 1], starts[j] = starts[j], starts[j - 1]
			j -= 1
		}
	}
	out_values, oerr := make([dynamic]Mkv_Span, 0, len(starts), allocator)
	if oerr != nil {
		return {}, false, oerr
	}
	for i in 0 ..< len(starts) {
		offset_value := starts[i].cluster
		next_value := segment_end
		if i + 1 < len(starts) {
			next_value = starts[i + 1].cluster
		}
		if next_value <= offset_value {
			delete(out_values)
			return {}, false, nil
		}
		if len(out_values) > 0 && out_values[len(out_values) - 1].time > starts[i].time {
			delete(out_values)
			return {}, false, nil
		}
		span_value := Mkv_Span{offset = offset_value, len = next_value - offset_value, time = starts[i].time}
		if aerr := safe_append(&out_values, span_value); aerr != nil {
			delete(out_values)
			return {}, false, aerr
		}
	}
	if len(out_values) == 0 {
		delete(out_values)
		return {}, false, nil
	}
	return out_values, true, nil
}