// moov: tracks, their sample descriptions and sample tables
// (progressive MP4). Sample-table counts that disagree are handled as
// in Rust: durations and composition offsets are capped or repeated
// to the stsz count, chunk tables covering fewer samples yield a
// shorter sample list, and out-of-range sync entries are ignored.

package mux

// Trex_Entry is one mvex/trex defaults record keyed by track id.
Trex_Entry :: struct {
	id:       u32,
	defaults: Defaults,
}

parse_mp4_moov :: proc(body: []byte, file_size: u64, traks: ^[dynamic]Mp4_Trak, warnings: ^Mux_Warnings, allocator := context.allocator) -> (movie_timescale: u32, err: Error) {
	movie_timescale = 1000
	trex_entries, terr := make([dynamic]Trex_Entry, 0, 4, allocator)
	if terr != nil {
		return 1000, terr
	}
	defer destroy_dynamic(&trex_entries)
	reader := buf_new(body)
	boxes, berr := buf_boxes(&reader, allocator)
	if berr != nil {
		return 1000, berr
	}
	defer delete(boxes)
	for box_view in boxes {
		if equal_fourcc(box_view.kind, "mvhd") {
			mvhd_reader := buf_new(box_view.body)
			version, _, ferr := buf_full(&mvhd_reader)
			if ferr != nil {
				return 1000, ferr
			}
			skip_count := 8
			if version == 1 {
				skip_count = 16
			}
			if serr := buf_skip(&mvhd_reader, skip_count); serr != nil {
				return 1000, serr
			}
			timescale_value, terr2 := buf_u32(&mvhd_reader)
			if terr2 != nil {
				return 1000, terr2
			}
			movie_timescale = timescale_value
		} else if equal_fourcc(box_view.kind, "trak") {
			parsed_trak, perr := parse_mp4_trak(box_view.body, file_size, warnings, allocator)
			if perr != nil {
				return 1000, perr
			}
			if aerr := safe_append(traks, parsed_trak); aerr != nil {
				destroy_mp4_trak(&parsed_trak, allocator)
				return 1000, aerr
			}
		} else if equal_fourcc(box_view.kind, "mvex") {
			mvex_reader := buf_new(box_view.body)
			mvex_boxes, merr := buf_boxes(&mvex_reader, allocator)
			if merr != nil {
				return 1000, merr
			}
			defer delete(mvex_boxes)
			for inner_view in mvex_boxes {
				if !equal_fourcc(inner_view.kind, "trex") {
					continue
				}
				trex_reader := buf_new(inner_view.body)
				if _, _, ferr := buf_full(&trex_reader); ferr != nil {
					return 1000, ferr
				}
				trex_id, e1 := buf_u32(&trex_reader)
				if e1 != nil {
					return 1000, e1
				}
				if _, e2 := buf_u32(&trex_reader); e2 != nil {
					return 1000, e2
				}
				duration_value, e3 := buf_u32(&trex_reader)
				if e3 != nil {
					return 1000, e3
				}
				size_value, e4 := buf_u32(&trex_reader)
				if e4 != nil {
					return 1000, e4
				}
				flags_value, e5 := buf_u32(&trex_reader)
				if e5 != nil {
					return 1000, e5
				}
				defaults_value := Defaults{duration = duration_value, size = size_value, flags = flags_value}
				replaced := false
				for i in 0 ..< len(trex_entries) {
					if trex_entries[i].id == trex_id {
						trex_entries[i].defaults = defaults_value
						replaced = true
					}
				}
				if !replaced {
					if aerr := safe_append(&trex_entries, Trex_Entry{id = trex_id, defaults = defaults_value}); aerr != nil {
						return 1000, aerr
					}
				}
			}
		}
	}
	for i in 0 ..< len(traks^) {
		for entry in trex_entries {
			if entry.id == traks^[i].id {
				traks^[i].trex = entry.defaults
			}
		}
	}
	return movie_timescale, nil
}

parse_mp4_trak :: proc(body: []byte, file_size: u64, warnings: ^Mux_Warnings, allocator := context.allocator) -> (trak: Mp4_Trak, err: Error) {
	trak = Mp4_Trak{language = LANGUAGE_UND}
	samples_dyn, serr := make([dynamic]Sample, 0, 16, allocator)
	if serr != nil {
		return {}, serr
	}
	trak.samples = samples_dyn
	edits_dyn, eerr := make([dynamic]Edit_Entry, 0, 4, allocator)
	if eerr != nil {
		destroy_mp4_trak(&trak, allocator)
		return {}, eerr
	}
	trak.edits = edits_dyn
	fragments_dyn, ferr := make([dynamic]Fragment_Entry, 0, 4, allocator)
	if ferr != nil {
		destroy_mp4_trak(&trak, allocator)
		return {}, ferr
	}
	trak.fragments = fragments_dyn
	reader := buf_new(body)
	boxes, berr := buf_boxes(&reader, allocator)
	if berr != nil {
		destroy_mp4_trak(&trak, allocator)
		return {}, berr
	}
	defer delete(boxes)
	tkhd_body, tkhd_found := find_box(boxes[:], make_fourcc('t', 'k', 'h', 'd'))
	if !tkhd_found {
		destroy_mp4_trak(&trak, allocator)
		return {}, Mux_Error.Missing_Box
	}
	tkhd_reader := buf_new(tkhd_body)
	version, _, ferr2 := buf_full(&tkhd_reader)
	if ferr2 != nil {
		destroy_mp4_trak(&trak, allocator)
		return {}, ferr2
	}
	skip_count := 8
	if version == 1 {
		skip_count = 16
	}
	if serr2 := buf_skip(&tkhd_reader, skip_count); serr2 != nil {
		destroy_mp4_trak(&trak, allocator)
		return {}, serr2
	}
	track_id, e1 := buf_u32(&tkhd_reader)
	if e1 != nil {
		destroy_mp4_trak(&trak, allocator)
		return {}, e1
	}
	trak.id = track_id
	if serr3 := buf_skip(&tkhd_reader, 4); serr3 != nil {
		destroy_mp4_trak(&trak, allocator)
		return {}, serr3
	}
	skip_count2 := 4
	if version == 1 {
		skip_count2 = 8
	}
	if serr4 := buf_skip(&tkhd_reader, skip_count2); serr4 != nil {
		destroy_mp4_trak(&trak, allocator)
		return {}, serr4
	}
	if serr5 := buf_skip(&tkhd_reader, 52); serr5 != nil {
		destroy_mp4_trak(&trak, allocator)
		return {}, serr5
	}
	width_value, e2 := buf_u32(&tkhd_reader)
	if e2 != nil {
		destroy_mp4_trak(&trak, allocator)
		return {}, e2
	}
	height_value, e3 := buf_u32(&tkhd_reader)
	if e3 != nil {
		destroy_mp4_trak(&trak, allocator)
		return {}, e3
	}
	trak.width = width_value
	trak.height = height_value
	edts_body, edts_found := find_box(boxes[:], make_fourcc('e', 'd', 't', 's'))
	if edts_found {
		edts_reader := buf_new(edts_body)
		edts_boxes, edts_err := buf_boxes(&edts_reader, allocator)
		if edts_err != nil {
			destroy_mp4_trak(&trak, allocator)
			return {}, edts_err
		}
		defer delete(edts_boxes)
		elst_body, elst_found := find_box(edts_boxes[:], make_fourcc('e', 'l', 's', 't'))
		if elst_found {
			elst_reader := buf_new(elst_body)
			elst_version, _, ferr3 := buf_full(&elst_reader)
			if ferr3 != nil {
				destroy_mp4_trak(&trak, allocator)
				return {}, ferr3
			}
			entry_count, e4 := buf_u32(&elst_reader)
			if e4 != nil {
				destroy_mp4_trak(&trak, allocator)
				return {}, e4
			}
			entry_total, ierr := index_from_u64(u64(entry_count))
			if ierr != nil {
				destroy_mp4_trak(&trak, allocator)
				return {}, ierr
			}
			for _ in 0 ..< entry_total {
				edit_duration: u64 = 0
				edit_media: i64 = 0
				if elst_version == 1 {
					duration_wide, e5 := buf_u64(&elst_reader)
					if e5 != nil {
						destroy_mp4_trak(&trak, allocator)
						return {}, e5
					}
					edit_duration = duration_wide
					media_wide, e6 := buf_i64(&elst_reader)
					if e6 != nil {
						destroy_mp4_trak(&trak, allocator)
						return {}, e6
					}
					edit_media = media_wide
				} else {
					duration32, e5 := buf_u32(&elst_reader)
					if e5 != nil {
						destroy_mp4_trak(&trak, allocator)
						return {}, e5
					}
					edit_duration = u64(duration32)
					media32, e6 := buf_i32(&elst_reader)
					if e6 != nil {
						destroy_mp4_trak(&trak, allocator)
						return {}, e6
					}
					edit_media = i64(media32)
				}
				if serr6 := buf_skip(&elst_reader, 4); serr6 != nil {
					destroy_mp4_trak(&trak, allocator)
					return {}, serr6
				}
				if aerr := safe_append(&trak.edits, Edit_Entry{duration = edit_duration, media = edit_media}); aerr != nil {
					destroy_mp4_trak(&trak, allocator)
					return {}, aerr
				}
			}
		}
	}
	mdia_body, mdia_found := find_box(boxes[:], make_fourcc('m', 'd', 'i', 'a'))
	if !mdia_found {
		destroy_mp4_trak(&trak, allocator)
		return {}, Mux_Error.Missing_Box
	}
	mdia_reader := buf_new(mdia_body)
	mdia_boxes, mdia_err := buf_boxes(&mdia_reader, allocator)
	if mdia_err != nil {
		destroy_mp4_trak(&trak, allocator)
		return {}, mdia_err
	}
	defer delete(mdia_boxes)
	mdhd_body, mdhd_found := find_box(mdia_boxes[:], make_fourcc('m', 'd', 'h', 'd'))
	if mdhd_found {
		mdhd_reader := buf_new(mdhd_body)
		mdhd_version, _, ferr4 := buf_full(&mdhd_reader)
		if ferr4 != nil {
			destroy_mp4_trak(&trak, allocator)
			return {}, ferr4
		}
		skip_count3 := 8
		if mdhd_version == 1 {
			skip_count3 = 16
		}
		if serr7 := buf_skip(&mdhd_reader, skip_count3); serr7 != nil {
			destroy_mp4_trak(&trak, allocator)
			return {}, serr7
		}
		timescale_value, e7 := buf_u32(&mdhd_reader)
		if e7 != nil {
			destroy_mp4_trak(&trak, allocator)
			return {}, e7
		}
		trak.timescale = timescale_value
		skip_count4 := 4
		if mdhd_version == 1 {
			skip_count4 = 8
		}
		if serr8 := buf_skip(&mdhd_reader, skip_count4); serr8 != nil {
			destroy_mp4_trak(&trak, allocator)
			return {}, serr8
		}
		language_value, e8 := buf_u16(&mdhd_reader)
		if e8 != nil {
			destroy_mp4_trak(&trak, allocator)
			return {}, e8
		}
		trak.language = language_value
	}
	hdlr_body, hdlr_found := find_box(mdia_boxes[:], make_fourcc('h', 'd', 'l', 'r'))
	if hdlr_found {
		hdlr_reader := buf_new(hdlr_body)
		if _, _, ferr5 := buf_full(&hdlr_reader); ferr5 != nil {
			destroy_mp4_trak(&trak, allocator)
			return {}, ferr5
		}
		if _, e9 := buf_u32(&hdlr_reader); e9 != nil {
			destroy_mp4_trak(&trak, allocator)
			return {}, e9
		}
		handler_raw, e10 := buf_take(&hdlr_reader, 4)
		if e10 != nil {
			destroy_mp4_trak(&trak, allocator)
			return {}, e10
		}
		if bytes_equal_string(handler_raw, "vide") {
			trak.kind = Kind.Video
		} else if bytes_equal_string(handler_raw, "soun") {
			trak.kind = Kind.Audio
		} else {
			trak.kind = nil
		}
	}
	minf_body, minf_found := find_box(mdia_boxes[:], make_fourcc('m', 'i', 'n', 'f'))
	if !minf_found {
		return trak, nil
	}
	minf_reader := buf_new(minf_body)
	minf_boxes, minf_err := buf_boxes(&minf_reader, allocator)
	if minf_err != nil {
		destroy_mp4_trak(&trak, allocator)
		return {}, minf_err
	}
	defer delete(minf_boxes)
	stbl_body, stbl_found := find_box(minf_boxes[:], make_fourcc('s', 't', 'b', 'l'))
	if !stbl_found {
		return trak, nil
	}
	if serr9 := parse_mp4_stbl(&trak, stbl_body, file_size, warnings, allocator); serr9 != nil {
		destroy_mp4_trak(&trak, allocator)
		return {}, serr9
	}
	return trak, nil
}
