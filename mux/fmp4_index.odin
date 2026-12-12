// The start of a fragmented MP4 file: ftyp, moov (with mvex) and the
// sidx that lists every fragment.

package mux

// FMP4_MAX_HEAD bounds how much of a file's start read_head asks for
// (a 38-hour video's sidx is ~330 KB).
FMP4_MAX_HEAD :: 16 << 20

// Fmp4_Fragment is one sidx reference: a run of moof + mdat in the
// source file.
Fmp4_Fragment :: struct {
	offset:   u64,
	size:     u64,
	start:    u64,
	duration: u64,
	sap:      u32,
}

// Fmp4_Indexed is a fragmented MP4 file with its index. ftyp and moov
// are whole-box owned copies; fragments is an owned dynamic array.
Fmp4_Indexed :: struct {
	ftyp:            [dynamic]byte,
	moov:            [dynamic]byte,
	media_timescale: u32,
	timescale:       u32,
	fragments:       [dynamic]Fmp4_Fragment,
}

// Fmp4_More asks for at least this many bytes from the start.
Fmp4_More :: distinct u64
// Fmp4_Unindexed means: not a fragmented MP4 with a sidx before its
// first fragment; use the remux instead.
Fmp4_Unindexed :: struct {}

// Fmp4_Head is the read_head result: Indexed, More(n), or Unindexed.
Fmp4_Head :: union {
	Fmp4_Indexed,
	Fmp4_More,
	Fmp4_Unindexed,
}

free_fmp4_indexed :: proc(indexed: ^Fmp4_Indexed) {
	destroy_dynamic(&indexed.ftyp)
	destroy_dynamic(&indexed.moov)
	destroy_dynamic(&indexed.fragments)
}

// fmp4_indexed_end is the end of the last fragment (sidx timescale).
// Saturating affects only fragment times, never byte offsets.
fmp4_indexed_end :: proc(indexed: ^Fmp4_Indexed) -> u64 {
	if len(indexed.fragments) == 0 {
		return 0
	}
	last := indexed.fragments[len(indexed.fragments) - 1]
	return saturating_add_u64(last.start, last.duration)
}

fmp4_more_head :: proc(needed: u64) -> Fmp4_Head {
	if needed > FMP4_MAX_HEAD {
		return Fmp4_Unindexed{}
	}
	return Fmp4_More(needed)
}

fmp4_copy_span :: proc(data: []byte, from: u64, end: u64, allocator := context.allocator) -> (span: [dynamic]byte, err: Error) {
	from_index, ierr := index_from_u64(from)
	if ierr != nil {
		return {}, ierr
	}
	end_index, ierr2 := index_from_u64(end)
	if ierr2 != nil {
		return {}, ierr2
	}
	if from_index > end_index || end_index > len(data) {
		return {}, Mux_Error.Box_Overruns_Parent
	}
	out_values, aerr := make([dynamic]byte, 0, end_index - from_index, allocator)
	if aerr != nil {
		return {}, aerr
	}
	if aerr2 := safe_append_slice(&out_values, data[from_index:end_index]); aerr2 != nil {
		delete(out_values)
		return {}, aerr2
	}
	return out_values, nil
}

// fmp4_read_head reads data, the first bytes of a file, and reports
// whether it is an indexed fragmented MP4. A broken box size (smaller
// than its header, or past u64) or a malformed sidx/moov is an error.
fmp4_read_head :: proc(data: []byte, allocator := context.allocator) -> (head: Fmp4_Head, err: Error) {
	at: u64 = 0
	ftyp_box: [dynamic]byte
	moov_box: [dynamic]byte
	has_ftyp := false
	has_moov := false
	for {
		// Need 16 header bytes from at (checked, as in Rust).
		avail_ok := false
		if at <= u64(len(data)) && u64(len(data)) - at >= 16 {
			avail_ok = true
		}
		if !avail_ok {
			destroy_dynamic(&ftyp_box)
			destroy_dynamic(&moov_box)
			return fmp4_more_head(saturating_add_u64(at, 16)), nil
		}
		at_index := int(at)
		parsed_header, header_ok := box_header_parse(data[at_index:at_index + 16])
		if !header_ok {
			destroy_dynamic(&ftyp_box)
			destroy_dynamic(&moov_box)
			return nil, Mux_Error.Bad_Box_Size
		}
		if parsed_header.open_ended {
			destroy_dynamic(&ftyp_box)
			destroy_dynamic(&moov_box)
			return Fmp4_Unindexed{}, nil
		}
		kind := parsed_header.kind
		header_size := parsed_header.header_size
		box_size := parsed_header.total
		if box_size < header_size {
			destroy_dynamic(&ftyp_box)
			destroy_dynamic(&moov_box)
			return nil, Mux_Error.Bad_Box_Size
		}
		end_pos, end_ok := checked_add_u64(at, box_size)
		if !end_ok {
			destroy_dynamic(&ftyp_box)
			destroy_dynamic(&moov_box)
			return nil, Mux_Error.Bad_Box_Size
		}
		wanted := equal_fourcc(kind, "ftyp") || equal_fourcc(kind, "moov") || equal_fourcc(kind, "sidx")
		if wanted && end_pos > u64(len(data)) {
			destroy_dynamic(&ftyp_box)
			destroy_dynamic(&moov_box)
			return fmp4_more_head(end_pos), nil
		}
		if equal_fourcc(kind, "ftyp") {
			span_value, serr := fmp4_copy_span(data, at, end_pos, allocator)
			if serr != nil {
				destroy_dynamic(&ftyp_box)
				destroy_dynamic(&moov_box)
				return nil, serr
			}
			destroy_dynamic(&ftyp_box)
			ftyp_box = span_value
			has_ftyp = true
		} else if equal_fourcc(kind, "moov") {
			span_value, serr := fmp4_copy_span(data, at, end_pos, allocator)
			if serr != nil {
				destroy_dynamic(&ftyp_box)
				destroy_dynamic(&moov_box)
				return nil, serr
			}
			destroy_dynamic(&moov_box)
			moov_box = span_value
			has_moov = true
		} else if equal_fourcc(kind, "sidx") {
			if !has_ftyp || !has_moov {
				destroy_dynamic(&ftyp_box)
				destroy_dynamic(&moov_box)
				return Fmp4_Unindexed{}, nil
			}
			sidx_body_start, add_ok := checked_add_u64(at, header_size)
			if !add_ok || sidx_body_start > end_pos {
				destroy_dynamic(&ftyp_box)
				destroy_dynamic(&moov_box)
				return nil, Mux_Error.Bad_Box_Size
			}
			// sidx body slices into the caller's data (present: the
			// wanted check above proved end_pos <= len(data)).
			body_from, ferr := index_from_u64(sidx_body_start)
			if ferr != nil {
				destroy_dynamic(&ftyp_box)
				destroy_dynamic(&moov_box)
				return nil, ferr
			}
			body_to, ferr2 := index_from_u64(end_pos)
			if ferr2 != nil {
				destroy_dynamic(&ftyp_box)
				destroy_dynamic(&moov_box)
				return nil, ferr2
			}
			return fmp4_indexed_from_sidx(ftyp_box, moov_box, data[body_from:body_to], end_pos, allocator)
		} else if equal_fourcc(kind, "moof") || equal_fourcc(kind, "mdat") {
			destroy_dynamic(&ftyp_box)
			destroy_dynamic(&moov_box)
			return Fmp4_Unindexed{}, nil
		}
		at = end_pos
	}
}

fmp4_indexed_from_sidx :: proc(ftyp_box: [dynamic]byte, moov_box: [dynamic]byte, sidx_body: []byte, sidx_end: u64, allocator := context.allocator) -> (head: Fmp4_Head, err: Error) {
	owned_ftyp := ftyp_box
	owned_moov := moov_box
	media_timescale, timescale_ok, terr := fmp4_fragmented_track(owned_moov[:], allocator)
	if terr != nil {
		destroy_dynamic(&owned_ftyp)
		destroy_dynamic(&owned_moov)
		return nil, terr
	}
	if !timescale_ok {
		destroy_dynamic(&owned_ftyp)
		destroy_dynamic(&owned_moov)
		return Fmp4_Unindexed{}, nil
	}
	reader := buf_new(sidx_body)
	sidx_version, _, ferr := buf_full(&reader)
	if ferr != nil {
		destroy_dynamic(&owned_ftyp)
		destroy_dynamic(&owned_moov)
		return nil, ferr
	}
	if _, e1 := buf_u32(&reader); e1 != nil {
		destroy_dynamic(&owned_ftyp)
		destroy_dynamic(&owned_moov)
		return nil, e1
	}
	timescale_value, e2 := buf_u32(&reader)
	if e2 != nil {
		destroy_dynamic(&owned_ftyp)
		destroy_dynamic(&owned_moov)
		return nil, e2
	}
	if timescale_value < 1 {
		timescale_value = 1
	}
	earliest: u64 = 0
	first_offset: u64 = 0
	if sidx_version == 0 {
		earliest32, e3 := buf_u32(&reader)
		if e3 != nil {
			destroy_dynamic(&owned_ftyp)
			destroy_dynamic(&owned_moov)
			return nil, e3
		}
		earliest = u64(earliest32)
		first32, e4 := buf_u32(&reader)
		if e4 != nil {
			destroy_dynamic(&owned_ftyp)
			destroy_dynamic(&owned_moov)
			return nil, e4
		}
		first_offset = u64(first32)
	} else {
		earliest_wide, e3 := buf_u64(&reader)
		if e3 != nil {
			destroy_dynamic(&owned_ftyp)
			destroy_dynamic(&owned_moov)
			return nil, e3
		}
		earliest = earliest_wide
		first_wide, e4 := buf_u64(&reader)
		if e4 != nil {
			destroy_dynamic(&owned_ftyp)
			destroy_dynamic(&owned_moov)
			return nil, e4
		}
		first_offset = first_wide
	}
	if _, e5 := buf_u16(&reader); e5 != nil {
		destroy_dynamic(&owned_ftyp)
		destroy_dynamic(&owned_moov)
		return nil, e5
	}
	count16, e6 := buf_u16(&reader)
	if e6 != nil {
		destroy_dynamic(&owned_ftyp)
		destroy_dynamic(&owned_moov)
		return nil, e6
	}
	fragment_count := int(count16)
	fragments, aerr := make([dynamic]Fmp4_Fragment, 0, fragment_count, allocator)
	if aerr != nil {
		destroy_dynamic(&owned_ftyp)
		destroy_dynamic(&owned_moov)
		return nil, aerr
	}
	offset_value, add_ok := checked_add_u64(sidx_end, first_offset)
	if !add_ok {
		delete(fragments)
		destroy_dynamic(&owned_ftyp)
		destroy_dynamic(&owned_moov)
		return nil, Mux_Error.Overflow
	}
	start_value := earliest
	for _ in 0 ..< fragment_count {
		reference_value, e7 := buf_u32(&reader)
		if e7 != nil {
			delete(fragments)
			destroy_dynamic(&owned_ftyp)
			destroy_dynamic(&owned_moov)
			return nil, e7
		}
		duration_value, e8 := buf_u32(&reader)
		if e8 != nil {
			delete(fragments)
			destroy_dynamic(&owned_ftyp)
			destroy_dynamic(&owned_moov)
			return nil, e8
		}
		sap_value, e9 := buf_u32(&reader)
		if e9 != nil {
			delete(fragments)
			destroy_dynamic(&owned_ftyp)
			destroy_dynamic(&owned_moov)
			return nil, e9
		}
		if reference_value & 0x8000_0000 != 0 {
			// A sidx of sidx boxes: not planned.
			delete(fragments)
			destroy_dynamic(&owned_ftyp)
			destroy_dynamic(&owned_moov)
			return Fmp4_Unindexed{}, nil
		}
		fragment_size := u64(reference_value & 0x7fff_ffff)
		fragment := Fmp4_Fragment{
			offset = offset_value,
			size = fragment_size,
			start = start_value,
			duration = u64(duration_value),
			sap = sap_value,
		}
		if aerr2 := safe_append(&fragments, fragment); aerr2 != nil {
			delete(fragments)
			destroy_dynamic(&owned_ftyp)
			destroy_dynamic(&owned_moov)
			return nil, aerr2
		}
		next_offset, ok1 := checked_add_u64(offset_value, fragment_size)
		if !ok1 {
			delete(fragments)
			destroy_dynamic(&owned_ftyp)
			destroy_dynamic(&owned_moov)
			return nil, Mux_Error.Overflow
		}
		offset_value = next_offset
		next_start, ok2 := checked_add_u64(start_value, u64(duration_value))
		if !ok2 {
			delete(fragments)
			destroy_dynamic(&owned_ftyp)
			destroy_dynamic(&owned_moov)
			return nil, Mux_Error.Overflow
		}
		start_value = next_start
	}
	if len(fragments) == 0 {
		delete(fragments)
		destroy_dynamic(&owned_ftyp)
		destroy_dynamic(&owned_moov)
		return Fmp4_Unindexed{}, nil
	}
	indexed := Fmp4_Indexed{
		ftyp = owned_ftyp,
		moov = owned_moov,
		media_timescale = media_timescale,
		timescale = timescale_value,
		fragments = fragments,
	}
	return indexed, nil
}

// fmp4_box_payload returns a whole box's payload after its header.
fmp4_box_payload :: proc(whole: []byte) -> (payload: []byte, ok: bool, err: Error) {
	if len(whole) < 4 {
		return nil, false, Mux_Error.Truncated
	}
	header_size := 8
	if whole[0] == 0 && whole[1] == 0 && whole[2] == 0 && whole[3] == 1 {
		header_size = 16
	}
	if len(whole) < header_size {
		return nil, false, Mux_Error.Truncated
	}
	return whole[header_size:], true, nil
}

// fmp4_fragmented_track returns the mdhd timescale when the moov has
// exactly one trak and an mvex (a fragmented file of one track).
fmp4_fragmented_track :: proc(moov_whole: []byte, allocator := context.allocator) -> (timescale: u32, ok: bool, err: Error) {
	payload, payload_ok, perr := fmp4_box_payload(moov_whole)
	if perr != nil {
		return 0, false, perr
	}
	_ = payload_ok
	reader := buf_new(payload)
	children, berr := buf_boxes(&reader, allocator)
	if berr != nil {
		return 0, false, berr
	}
	defer delete(children)
	trak_count := 0
	trak_body: []byte
	has_mvex := false
	for child_view in children {
		if equal_fourcc(child_view.kind, "trak") {
			trak_count += 1
			trak_body = child_view.body
		}
		if equal_fourcc(child_view.kind, "mvex") {
			has_mvex = true
		}
	}
	if trak_count != 1 || !has_mvex {
		return 0, false, nil
	}
	trak_reader := buf_new(trak_body)
	trak_boxes, terr := buf_boxes(&trak_reader, allocator)
	if terr != nil {
		return 0, false, terr
	}
	defer delete(trak_boxes)
	mdia_body, mdia_found := find_box(trak_boxes[:], make_fourcc('m', 'd', 'i', 'a'))
	if !mdia_found {
		return 0, false, Mux_Error.Missing_Box
	}
	mdia_reader := buf_new(mdia_body)
	mdia_boxes, merr := buf_boxes(&mdia_reader, allocator)
	if merr != nil {
		return 0, false, merr
	}
	defer delete(mdia_boxes)
	mdhd_body, mdhd_found := find_box(mdia_boxes[:], make_fourcc('m', 'd', 'h', 'd'))
	if !mdhd_found {
		return 0, false, Mux_Error.Missing_Box
	}
	mdhd_reader := buf_new(mdhd_body)
	mdhd_version, _, ferr := buf_full(&mdhd_reader)
	if ferr != nil {
		return 0, false, ferr
	}
	skip_count := 8
	if mdhd_version == 1 {
		skip_count = 16
	}
	if serr := buf_skip(&mdhd_reader, skip_count); serr != nil {
		return 0, false, serr
	}
	timescale_value, e1 := buf_u32(&mdhd_reader)
	if e1 != nil {
		return 0, false, e1
	}
	if timescale_value < 1 {
		timescale_value = 1
	}
	return timescale_value, true, nil
}