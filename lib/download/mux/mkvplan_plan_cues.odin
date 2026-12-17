// Track cloning and the Cues element for the pair plan.

package mux

// mkvplan_clone_track deep-copies a writer track (codec, entry, frames,
// extras and in-memory bytes).
mkvplan_clone_track :: proc(source: ^Mkv_Track, allocator := context.allocator) -> (cloned: Mkv_Track, err: Error) {
	codec_clone, cerr := strings_clone_view(source.codec, allocator)
	if cerr != nil {
		return {}, cerr
	}
	cloned = Mkv_Track{
		kind          = source.kind,
		input         = source.input,
		source        = source.source,
		codec         = codec_clone,
		last_duration = source.last_duration,
		lacing        = source.lacing,
		anchored      = source.anchored,
		has_memory    = source.has_memory,
	}
	entry_value, eerr := make([dynamic]byte, 0, len(source.entry), allocator)
	if eerr != nil {
		free_mkv_track(&cloned, allocator)
		return {}, eerr
	}
	cloned.entry = entry_value
	if aerr := safe_append_slice(&cloned.entry, source.entry[:]); aerr != nil {
		free_mkv_track(&cloned, allocator)
		return {}, aerr
	}
	frames_value, ferr := make([dynamic]Mkv_Frame, 0, len(source.frames), allocator)
	if ferr != nil {
		free_mkv_track(&cloned, allocator)
		return {}, ferr
	}
	cloned.frames = frames_value
	if aerr := safe_append_slice(&cloned.frames, source.frames[:]); aerr != nil {
		free_mkv_track(&cloned, allocator)
		return {}, aerr
	}
	extras_value, xerr := make([dynamic]Mkv_Extra_At, 0, len(source.extras), allocator)
	if xerr != nil {
		free_mkv_track(&cloned, allocator)
		return {}, xerr
	}
	cloned.extras = extras_value
	for extra_index in 0 ..< len(source.extras) {
		source_extra := &source.extras[extra_index].extra
		raw_value, rerr := make([dynamic]byte, 0, len(source_extra.raw), allocator)
		if rerr != nil {
			free_mkv_track(&cloned, allocator)
			return {}, rerr
		}
		if aerr := safe_append_slice(&raw_value, source_extra.raw[:]); aerr != nil {
			delete(raw_value)
			free_mkv_track(&cloned, allocator)
			return {}, aerr
		}
		extra_entry := Mkv_Extra_At{
			index = source.extras[extra_index].index,
			extra = Mkv_Extra{duration = source_extra.duration, reference = source_extra.reference, raw = raw_value},
		}
		if aerr := safe_append(&cloned.extras, extra_entry); aerr != nil {
			delete(raw_value)
			free_mkv_track(&cloned, allocator)
			return {}, aerr
		}
	}
	memory_value, merr := make([dynamic]byte, 0, len(source.memory), allocator)
	if merr != nil {
		free_mkv_track(&cloned, allocator)
		return {}, merr
	}
	cloned.memory = memory_value
	if aerr := safe_append_slice(&cloned.memory, source.memory[:]); aerr != nil {
		free_mkv_track(&cloned, allocator)
		return {}, aerr
	}
	return cloned, nil
}

// mkvplan_cues builds the Cues element: one point per video span, both
// fields 8 bytes so the size is known before the positions are.
mkvplan_cues :: proc(points: []Mkvplan_Cue_Point, allocator := context.allocator) -> (cues_bytes: [dynamic]byte, err: Error) {
	inner, ierr := make([dynamic]byte, 0, 256, allocator)
	if ierr != nil {
		return {}, ierr
	}
	defer destroy_dynamic(&inner)
	for point in points {
		point_inner, perr := make([dynamic]byte, 0, 64, allocator)
		if perr != nil {
			return {}, perr
		}
		point_err: Error = nil
		if point_err = ebml_put_uint8(&point_inner, CUE_TIME, point.time); point_err == nil {
			position_inner, qerr := make([dynamic]byte, 0, 32, allocator)
			if qerr != nil {
				point_err = qerr
			} else {
				if point_err = ebml_put_uint(&position_inner, CUE_TRACK, MKVPLAN_VIDEO_TRACK); point_err == nil {
					point_err = ebml_put_uint8(&position_inner, CUE_CLUSTER_POSITION, point.cluster)
				}
				if point_err == nil {
					point_err = ebml_binary(&point_inner, CUE_TRACK_POSITIONS, position_inner[:])
				}
				delete(position_inner)
			}
		}
		if point_err != nil {
			delete(point_inner)
			return {}, point_err
		}
		if write_err := ebml_binary(&inner, CUE_POINT, point_inner[:]); write_err != nil {
			delete(point_inner)
			return {}, write_err
		}
		delete(point_inner)
	}
	out_values, oerr := make([dynamic]byte, 0, len(inner) + 16, allocator)
	if oerr != nil {
		return {}, oerr
	}
	if write_err := ebml_binary(&out_values, CUES, inner[:]); write_err != nil {
		delete(out_values)
		return {}, write_err
	}
	return out_values, nil
}

