// tx3g text tracks appended to a finished MP4. Crash-safe order: the
// samples and a new moov (old boxes plus one trak per language) are
// written after the end of the file and flushed; only then is the old
// moov renamed free. A failure before that leaves the original file
// playable (a reader takes the first moov); the tail is cut back on
// error.

package mux

import "core:os"

SUBS_TIMESCALE :: 1000
SUBS_IN_MOVIE :: 0x2
SUBS_ENABLED :: 0x1
SUBS_GROUP :: 2

// Subs_Top_Box is one top-level box of the finished MP4.
Subs_Top_Box :: struct {
	kind:       [4]byte,
	start:      u64,
	header:     u64,
	len:        u64,
	open_ended: bool,
}

// Subs_Movie is what new tracks need from the existing moov.
Subs_Movie :: struct {
	timescale: u32,
	duration:  u64,
	next_id:   u32,
}

// Subs_Built_Sample is one text sample: duration (ms) and its bytes.
Subs_Built_Sample :: struct {
	duration: u32,
	bytes:    [dynamic]byte,
}

// Subs_Built_Track is one language's built samples.
Subs_Built_Track :: struct {
	samples:     [dynamic]Subs_Built_Sample,
	track_index: int,
}

subs_free_built :: proc(built: ^[dynamic]Subs_Built_Track) {
	for built_index in 0 ..< len(built^) {
		subs_free_built_samples(&built^[built_index].samples)
	}
	destroy_dynamic(built)
}

// mux_add_subtitles adds one text track per entry of tracks to the
// MP4 at path. Cues are on the presentation timeline and cut at the
// movie's end. Tracks without cues in the movie are skipped.
mux_add_subtitles :: proc(path: string, tracks: []Subtitle_Track, allocator := context.allocator) -> Error {
	input_value, ierr := input_file(path, allocator)
	if ierr != nil {
		return ierr
	}
	input_format, perr := probe_input(input_value, allocator)
	input_free(input_value, allocator)
	if perr != nil {
		return perr
	}
	if input_format == Format.Matroska {
		return Mux_Error.Not_Matroska
	}
	if input_format != Format.Mp4 {
		return Mux_Error.Bad_Descriptor
	}
	file_value, ferr := os.open(path, {.Read, .Write})
	if ferr != nil {
		return ferr
	}
	defer _ = os.close(file_value)
	raw_end, lerr := os.file_size(file_value)
	if lerr != nil {
		return lerr
	}
	if raw_end < 0 {
		return Mux_Error.Overflow
	}
	end_pos := u64(raw_end)
	boxes, berr := subs_top_boxes(file_value, end_pos, allocator)
	if berr != nil {
		return berr
	}
	defer destroy_dynamic(&boxes)
	moov_box: Subs_Top_Box
	moov_count := 0
	for box_view in boxes {
		if equal_fourcc(box_view.kind, "moov") {
			moov_box = box_view
			moov_count += 1
		}
	}
	if moov_count != 1 {
		return Mux_Error.Bad_Box_Size
	}
	body_len_i64 := i64(moov_box.len - moov_box.header)
	if body_len_i64 < 0 || u64(body_len_i64) > u64(max(i64)) {
		return Mux_Error.Overflow
	}
	body_value, berr2 := make([]byte, int(body_len_i64), allocator)
	if berr2 != nil {
		return berr2
	}
	defer delete(body_value, allocator)
	body_at, add_ok := checked_add_u64(moov_box.start, moov_box.header)
	if !add_ok {
		return Mux_Error.Overflow
	}
	if rerr := fmp4_read_at_exact(file_value, body_value, body_at); rerr != nil {
		return rerr
	}
	movie_value, merr := subs_movie_read(body_value, allocator)
	if merr != nil {
		return merr
	}
	limit_value := subs_movie_duration_ms(&movie_value)
	built_values, berr3 := make([dynamic]Subs_Built_Track, 0, len(tracks), allocator)
	if berr3 != nil {
		return berr3
	}
	defer subs_free_built(&built_values)
	for track_value, track_index in tracks {
		samples_value, serr := subs_samples_for_track(track_value.cues[:], limit_value, allocator)
		if serr != nil {
			return serr
		}
		if len(samples_value) == 0 {
			destroy_dynamic(&samples_value)
			continue
		}
		built_entry := Subs_Built_Track{samples = samples_value, track_index = track_index}
		if aerr := safe_append(&built_values, built_entry); aerr != nil {
			destroy_dynamic(&samples_value)
			return aerr
		}
	}
	if len(built_values) == 0 {
		return nil
	}
	data_len: u64 = 0
	for built_track in built_values {
		for sample in built_track.samples {
			next_len, add_ok2 := checked_add_u64(data_len, u64(len(sample.bytes)))
			if !add_ok2 {
				return Mux_Error.Overflow
			}
			data_len = next_len
		}
	}
	total_with_header, total_add_ok := checked_add_u64(data_len, 8)
	small_size_value: u32 = 0
	small_err: Error = nil
	has_small_mdat := false
	if total_add_ok {
		small_size_value, small_err = fit_u32_from_u64(total_with_header)
		has_small_mdat = small_err == nil
	}
	mdat_header_len: u64 = 16
	if has_small_mdat {
		mdat_header_len = 8
	}
	moov_size_write: Maybe(u32)
	if moov_box.open_ended {
		fitted_size, ferr2 := fit_u32_from_u64(moov_box.len)
		if ferr2 != nil {
			return ferr2
		}
		moov_size_write = fitted_size
	}
	offset_value, add_ok3 := checked_add_u64(end_pos, mdat_header_len)
	if !add_ok3 {
		return Mux_Error.Overflow
	}
	trak_boxes, terr := make([dynamic]byte, 0, 1024, allocator)
	if terr != nil {
		return terr
	}
	defer destroy_dynamic(&trak_boxes)
	next_track_id := movie_value.next_id
	for built_track in built_values {
		track_value := &tracks[built_track.track_index]
		if terr2 := subs_mp4_trak(&trak_boxes, track_value, next_track_id, built_track.samples[:], offset_value, &movie_value, allocator); terr2 != nil {
			return terr2
		}
		id_next, id_ok := checked_add_u64(u64(next_track_id), 1)
		if !id_ok || id_next > u64(max(u32)) {
			return Mux_Error.Overflow
		}
		next_track_id = u32(id_next)
		track_bytes: u64 = 0
		for sample in built_track.samples {
			next_bytes, add_ok4 := checked_add_u64(track_bytes, u64(len(sample.bytes)))
			if !add_ok4 {
				return Mux_Error.Overflow
			}
			track_bytes = next_bytes
		}
		next_offset, add_ok5 := checked_add_u64(offset_value, track_bytes)
		if !add_ok5 {
			return Mux_Error.Overflow
		}
		offset_value = next_offset
	}
	new_moov, nerr := subs_with_tracks(body_value, trak_boxes[:], next_track_id, allocator)
	if nerr != nil {
		return nerr
	}
	defer destroy_dynamic(&new_moov)
	append_err := subs_mp4_append(file_value, end_pos, built_values[:], new_moov[:], data_len, has_small_mdat, small_size_value, mdat_header_len, moov_box, moov_size_write)
	if append_err != nil {
		// Cut the tail back off; the original file is playable again.
		_ = os.truncate(file_value, i64(end_pos))
		return append_err
	}
	return nil
}

subs_mp4_append :: proc(file: ^os.File, end_pos: u64, built: []Subs_Built_Track, new_moov: []byte, data_len: u64, has_small_mdat: bool, small_size: u32, mdat_header_len: u64, moov_box: Subs_Top_Box, moov_size_write: Maybe(u32)) -> Error {
	pos := end_pos
	if has_small_mdat {
		header_bytes := [8]byte{byte(small_size >> 24), byte(small_size >> 16), byte(small_size >> 8), byte(small_size), 'm', 'd', 'a', 't'}
		if werr := fmp4_write_at_exact(file, header_bytes[:], pos); werr != nil {
			return werr
		}
	} else {
		wide_total, add_ok := checked_add_u64(data_len, 16)
		if !add_ok {
			return Mux_Error.Overflow
		}
		header_bytes: [16]byte
		header_bytes[3] = 1
		header_bytes[4] = 'm'
		header_bytes[5] = 'd'
		header_bytes[6] = 'a'
		header_bytes[7] = 't'
		be_put_u64(header_bytes[8:16], wide_total)
		if werr := fmp4_write_at_exact(file, header_bytes[:], pos); werr != nil {
			return werr
		}
	}
	pos += mdat_header_len
	for built_track in built {
		for sample in built_track.samples {
			if werr := fmp4_write_at_exact(file, sample.bytes[:], pos); werr != nil {
				return werr
			}
			next_pos, add_ok := checked_add_u64(pos, u64(len(sample.bytes)))
			if !add_ok {
				return Mux_Error.Overflow
			}
			pos = next_pos
		}
	}
	if werr := fmp4_write_at_exact(file, new_moov, pos); werr != nil {
		return werr
	}
	if serr := os.sync(file); serr != nil {
		return serr
	}
	if moov_size_write != nil {
		size_bytes := [4]byte{byte(moov_size_write.(u32) >> 24), byte(moov_size_write.(u32) >> 16), byte(moov_size_write.(u32) >> 8), byte(moov_size_write.(u32))}
		if werr := fmp4_write_at_exact(file, size_bytes[:], moov_box.start); werr != nil {
			return werr
		}
	}
	free_at, add_ok := checked_add_u64(moov_box.start, 4)
	if !add_ok {
		return Mux_Error.Overflow
	}
	if werr := fmp4_write_at_exact(file, []byte{'f', 'r', 'e', 'e'}, free_at); werr != nil {
		return werr
	}
	return os.sync(file)
}

subs_top_boxes :: proc(file: ^os.File, end_pos: u64, allocator := context.allocator) -> (boxes: [dynamic]Subs_Top_Box, err: Error) {
	out_values, aerr := make([dynamic]Subs_Top_Box, 0, 8, allocator)
	if aerr != nil {
		return {}, aerr
	}
	pos: u64 = 0
	for end_pos - pos >= 8 {
		head_bytes: [16]byte
		read_len := 8
		if end_pos - pos >= 16 {
			read_len = 16
		}
		if rerr := fmp4_read_at_exact(file, head_bytes[:read_len], pos); rerr != nil {
			delete(out_values)
			return {}, rerr
		}
		parsed_header, header_ok := box_header_parse(head_bytes[:read_len])
		if !header_ok {
			delete(out_values)
			return {}, Mux_Error.Bad_Box_Size
		}
		kind_value := parsed_header.kind
		header_size := parsed_header.header_size
		box_len := parsed_header.total
		open_ended := parsed_header.open_ended
		if open_ended {
			box_len = end_pos - pos
		}
		box_end_pos, add_ok := checked_add_u64(pos, box_len)
		if box_len < header_size || !add_ok || box_end_pos > end_pos {
			delete(out_values)
			return {}, Mux_Error.Bad_Box_Size
		}
		box_entry := Subs_Top_Box{
			kind = kind_value,
			start = pos,
			header = header_size,
			len = box_len,
			open_ended = open_ended,
		}
		if aerr2 := safe_append(&out_values, box_entry); aerr2 != nil {
			delete(out_values)
			return {}, aerr2
		}
		pos = box_end_pos
	}
	return out_values, nil
}

subs_movie_read :: proc(body: []byte, allocator := context.allocator) -> (movie: Subs_Movie, err: Error) {
	reader := buf_new(body)
	children, berr := buf_boxes(&reader, allocator)
	if berr != nil {
		return {}, berr
	}
	defer delete(children)
	for child_view in children {
		if equal_fourcc(child_view.kind, "mvex") {
			return {}, Mux_Error.Unsupported
		}
	}
	mvhd_body, mvhd_found := find_box(children[:], make_fourcc('m', 'v', 'h', 'd'))
	if !mvhd_found {
		return {}, Mux_Error.Missing_Box
	}
	mvhd_reader := buf_new(mvhd_body)
	mvhd_version, _, ferr := buf_full(&mvhd_reader)
	if ferr != nil {
		return {}, ferr
	}
	skip_count := 8
	if mvhd_version == 1 {
		skip_count = 16
	}
	if serr := buf_skip(&mvhd_reader, skip_count); serr != nil {
		return {}, serr
	}
	timescale_value, e1 := buf_u32(&mvhd_reader)
	if e1 != nil {
		return {}, e1
	}
	duration_value: u64 = 0
	if mvhd_version == 1 {
		duration_wide, e2 := buf_u64(&mvhd_reader)
		if e2 != nil {
			return {}, e2
		}
		duration_value = duration_wide
	} else {
		duration32, e2 := buf_u32(&mvhd_reader)
		if e2 != nil {
			return {}, e2
		}
		duration_value = u64(duration32)
	}
	if len(mvhd_body) < 4 {
		return {}, Mux_Error.Truncated
	}
	next_id_value := be_u32_at(mvhd_body, len(mvhd_body) - 4)
	highest_id: u32 = 0
	for child_view in children {
		if !equal_fourcc(child_view.kind, "trak") {
			continue
		}
		trak_reader := buf_new(child_view.body)
		trak_children, terr := buf_boxes(&trak_reader, allocator)
		if terr != nil {
			return {}, terr
		}
		tkhd_body, tkhd_found := find_box(trak_children[:], make_fourcc('t', 'k', 'h', 'd'))
		if tkhd_found {
			tkhd_reader := buf_new(tkhd_body)
			tkhd_version, _, ferr2 := buf_full(&tkhd_reader)
			if ferr2 != nil {
				delete(trak_children)
				return {}, ferr2
			}
			tkhd_skip := 8
			if tkhd_version == 1 {
				tkhd_skip = 16
			}
			if serr2 := buf_skip(&tkhd_reader, tkhd_skip); serr2 != nil {
				delete(trak_children)
				return {}, serr2
			}
			id_value, e3 := buf_u32(&tkhd_reader)
			if e3 != nil {
				delete(trak_children)
				return {}, e3
			}
			if id_value > highest_id {
				highest_id = id_value
			}
		}
		delete(trak_children)
	}
	after_highest_u64 := u64(highest_id) + 1
	if after_highest_u64 > u64(max(u32)) {
		return {}, Mux_Error.Does_Not_Fit
	}
	after_highest := u32(after_highest_u64)
	next_id_final := next_id_value
	if after_highest > next_id_final {
		next_id_final = after_highest
	}
	if next_id_final < 1 {
		next_id_final = 1
	}
	return Subs_Movie{timescale = timescale_value, duration = duration_value, next_id = next_id_final}, nil
}

subs_movie_duration_ms :: proc(movie: ^Subs_Movie) -> u64 {
	if movie.duration == 0 {
		return max(u64)
	}
	divisor := u128(max(movie.timescale, u32(1)))
	product := (u128(movie.duration) * 1000) / divisor
	if product > u128(max(u64)) {
		return max(u64)
	}
	return u64(product)
}

subs_movie_units :: proc(movie: ^Subs_Movie, ms_value: u64) -> (units: u64, err: Error) {
	product := (u128(ms_value) * u128(movie.timescale)) / 1000
	if product > u128(max(u64)) {
		return 0, Mux_Error.Does_Not_Fit
	}
	return u64(product), nil
}

// subs_with_tracks builds the new moov: old children (mvhd's next
// track id set to next_id) then the new traks.
subs_with_tracks :: proc(body: []byte, trak_boxes: []byte, next_id: u32, allocator := context.allocator) -> (new_moov: [dynamic]byte, err: Error) {
	reader := buf_new(body)
	children, berr := buf_boxes(&reader, allocator)
	if berr != nil {
		return {}, berr
	}
	defer delete(children)
	out_values, oerr := make([dynamic]byte, 0, len(body) + len(trak_boxes) + 8, allocator)
	if oerr != nil {
		return {}, oerr
	}
	moov_start, berr2 := box_begin(&out_values, make_fourcc('m', 'o', 'o', 'v'))
	if berr2 != nil {
		delete(out_values)
		return {}, berr2
	}
	for child_view in children {
		child_start, berr3 := box_begin(&out_values, child_view.kind)
		if berr3 != nil {
			delete(out_values)
			return {}, berr3
		}
		if aerr := safe_append_slice(&out_values, child_view.body); aerr != nil {
			delete(out_values)
			return {}, aerr
		}
		if equal_fourcc(child_view.kind, "mvhd") {
			at := len(out_values) - 4
			be_put_u32(out_values[at:at + 4], next_id)
		}
		if berr4 := box_end(&out_values, child_start); berr4 != nil {
			delete(out_values)
			return {}, berr4
		}
	}
	if aerr := safe_append_slice(&out_values, trak_boxes); aerr != nil {
		delete(out_values)
		return {}, aerr
	}
	if berr5 := box_end(&out_values, moov_start); berr5 != nil {
		delete(out_values)
		return {}, berr5
	}
	return out_values, nil
}

// subs_samples_for_track builds (duration ms, bytes) samples from a
// track's cues: empty samples fill the gaps (tx3g has no holes).
subs_samples_for_track :: proc(cues: []Subs_Cue, limit: u64, allocator := context.allocator) -> (samples: [dynamic]Subs_Built_Sample, err: Error) {
	segments, serr := subs_segments(cues, limit, allocator)
	if serr != nil {
		return {}, serr
	}
	defer free_subs_segments(&segments, allocator)
	out_values, aerr := make([dynamic]Subs_Built_Sample, 0, len(segments) * 2 + 1, allocator)
	if aerr != nil {
		return {}, aerr
	}
	at_value: u64 = 0
	for segment in segments {
		if segment.start > at_value {
			gap_duration, ferr := fit_u32_from_u64(segment.start - at_value)
			if ferr != nil {
				subs_free_built_samples(&out_values)
				return {}, ferr
			}
			gap_bytes, berr := make([dynamic]byte, 0, 2, allocator)
			if berr != nil {
				subs_free_built_samples(&out_values)
				return {}, berr
			}
			if aerr := safe_append_slice(&gap_bytes, []byte{0, 0}); aerr != nil {
				delete(gap_bytes)
				subs_free_built_samples(&out_values)
				return {}, aerr
			}
			gap_sample := Subs_Built_Sample{duration = gap_duration, bytes = gap_bytes}
			if aerr2 := safe_append(&out_values, gap_sample); aerr2 != nil {
				destroy_dynamic(&gap_bytes)
				subs_free_built_samples(&out_values)
				return {}, aerr2
			}
		}
		cue_duration, ferr2 := fit_u32_from_u64(segment.end - segment.start)
		if ferr2 != nil {
			subs_free_built_samples(&out_values)
			return {}, ferr2
		}
		text_bytes, terr := subs_text_sample(segment.text, allocator)
		if terr != nil {
			subs_free_built_samples(&out_values)
			return {}, terr
		}
		cue_sample := Subs_Built_Sample{duration = cue_duration, bytes = text_bytes}
		if aerr2 := safe_append(&out_values, cue_sample); aerr2 != nil {
			destroy_dynamic(&text_bytes)
			subs_free_built_samples(&out_values)
			return {}, aerr2
		}
		at_value = segment.end
	}
	return out_values, nil
}

subs_free_built_samples :: proc(samples: ^[dynamic]Subs_Built_Sample) {
	for sample in samples^ {
		sample_copy := sample
		destroy_dynamic(&sample_copy.bytes)
	}
	destroy_dynamic(samples)
}

// subs_text_sample is a tx3g sample: 16-bit length then UTF-8, cut at
// 65535 bytes on a character boundary.
subs_text_sample :: proc(text: string, allocator := context.allocator) -> (sample_bytes: [dynamic]byte, err: Error) {
	text_bytes := transmute([]byte)text
	cut := min(len(text_bytes), 65535)
	for cut > 0 && cut < len(text_bytes) && (text_bytes[cut] & 0xc0) == 0x80 {
		cut -= 1
	}
	out_values, aerr := make([dynamic]byte, 0, cut + 2, allocator)
	if aerr != nil {
		return {}, aerr
	}
	if write_err := put_u16_be(&out_values, u16(cut)); write_err != nil {
		delete(out_values)
		return {}, write_err
	}
	if write_err := safe_append_slice(&out_values, text_bytes[:cut]); write_err != nil {
		delete(out_values)
		return {}, write_err
	}
	return out_values, nil
}
