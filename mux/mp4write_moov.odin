// The moov box: movie and track headers and the sample tables.
// Builders append to a caller-owned dynamic buffer and return errors;
// the top-level builder owns cleanup of its buffer.

package mux

MOVIE_TIMESCALE :: 1000

// mp4_movie_units converts a value from a track timescale to movie
// units (1000). The product uses u128; a result past u64 is an error.
mp4_movie_units :: proc(value: u64, timescale: u32) -> (units: u64, err: Error) {
	divisor := u64(timescale)
	if divisor == 0 {
		divisor = 1
	}
	product := (u128(value) * u128(MOVIE_TIMESCALE)) / u128(divisor)
	if product > u128(max(u64)) {
		return 0, Mux_Error.Does_Not_Fit
	}
	return u64(product), nil
}

// mp4_empty_units converts an empty-edit seconds value to movie units.
mp4_empty_units :: proc(seconds_value: f64) -> u64 {
	scaled := seconds_value * f64(MOVIE_TIMESCALE)
	if scaled != scaled || scaled <= 0 {
		return 0
	}
	rounded := scaled + 0.5
	if rounded >= f64(max(u64)) {
		return max(u64)
	}
	return u64(rounded)
}

mp4_matrix :: proc(out: ^[dynamic]byte) -> Error {
	matrix_values := [9]u32{0x0001_0000, 0, 0, 0, 0x0001_0000, 0, 0, 0, 0x4000_0000}
	for value in matrix_values {
		if err := put_u32_be(out, value); err != nil {
			return err
		}
	}
	return nil
}

// mp4_times writes creation/modification times as zero (unknown), as
// IDM leaves them.
mp4_times :: proc(out: ^[dynamic]byte, version: u8) -> Error {
	if version == 1 {
		return append_zeros(out, 16)
	}
	return append_zeros(out, 8)
}

// mp4_duration_field writes a version 0 (32-bit) or 1 (64-bit)
// duration field; a version-0 overflow is an error.
mp4_duration_field :: proc(out: ^[dynamic]byte, version: u8, value: u64) -> Error {
	if version == 1 {
		return put_u64_be(out, value)
	}
	fitted, ferr := fit_u32_from_u64(value)
	if ferr != nil {
		return ferr
	}
	return put_u32_be(out, fitted)
}

// Track_Timing_Units is per-track timing in movie units:
// (empty edit, media edit start, presented duration).
Track_Timing_Units :: struct {
	empty:     u64,
	media:     i64,
	presented: u64,
}

// build_mp4_moov builds the whole moov box for tracks with the given
// chunk plan, edits (from track_align), and data start offset.
build_mp4_moov :: proc(tracks: []Track, chunks: []Mp4_Chunk, data_start: u64, edits: []Align_Edit, use_co64: bool, allocator := context.allocator) -> (moov: [dynamic]byte, err: Error) {
	durations, aerr := make([dynamic]Track_Timing_Units, 0, len(tracks), allocator)
	if aerr != nil {
		return {}, aerr
	}
	defer destroy_dynamic(&durations)
	for i in 0 ..< len(tracks) {
		track := &tracks[i]
		edit := edits[i]
		presented_diff := saturating_sub_i64(track_presentation_end(track), edit.media_offset)
		if presented_diff < 0 {
			presented_diff = 0
		}
		presented_u64, ferr := fit_u64_from_i64(presented_diff)
		if ferr != nil {
			return {}, ferr
		}
		presented_units, merr := mp4_movie_units(presented_u64, track.timescale)
		if merr != nil {
			return {}, merr
		}
		entry := Track_Timing_Units{
			empty = mp4_empty_units(edit.empty_seconds),
			media = edit.media_offset,
			presented = presented_units,
		}
		if aerr2 := safe_append(&durations, entry); aerr2 != nil {
			return {}, aerr2
		}
	}
	movie_duration: u64 = 0
	for timing in durations {
		// Checked: a movie duration past u64 is a broken track table.
		total_value, add_ok := checked_add_u64(timing.empty, timing.presented)
		if !add_ok {
			return {}, Mux_Error.Overflow
		}
		if total_value > movie_duration {
			movie_duration = total_value
		}
	}
	out_values, oerr := make([dynamic]byte, 0, 1024, allocator)
	if oerr != nil {
		return {}, oerr
	}
	moov_start, berr := box_begin(&out_values, make_fourcc('m', 'o', 'o', 'v'))
	if berr != nil {
		delete(out_values)
		return {}, berr
	}
	mvhd_version: u8 = 0
	if movie_duration > u64(max(u32)) {
		mvhd_version = 1
	}
	mvhd_start, berr2 := box_begin_full(&out_values, make_fourcc('m', 'v', 'h', 'd'), mvhd_version, 0)
	if berr2 != nil {
		delete(out_values)
		return {}, berr2
	}
	mvhd_err := mp4_write_mvhd(&out_values, mvhd_version, len(tracks), movie_duration)
	if mvhd_err != nil {
		delete(out_values)
		return {}, mvhd_err
	}
	if berr3 := box_end(&out_values, mvhd_start); berr3 != nil {
		delete(out_values)
		return {}, berr3
	}
	for i in 0 ..< len(tracks) {
		own_chunks, cerr := mp4_own_chunks(chunks, i, allocator)
		if cerr != nil {
			delete(out_values)
			return {}, cerr
		}
		trak_err := mp4_write_trak(&out_values, &tracks[i], u32(i + 1), durations[i], own_chunks[:], data_start, use_co64, allocator)
		delete(own_chunks)
		if trak_err != nil {
			delete(out_values)
			return {}, trak_err
		}
	}
	if berr4 := box_end(&out_values, moov_start); berr4 != nil {
		delete(out_values)
		return {}, berr4
	}
	return out_values, nil
}

mp4_own_chunks :: proc(chunks: []Mp4_Chunk, track_index: int, allocator := context.allocator) -> (own: [dynamic]Mp4_Chunk, err: Error) {
	out_values, aerr := make([dynamic]Mp4_Chunk, 0, 4, allocator)
	if aerr != nil {
		return {}, aerr
	}
	for chunk in chunks {
		if chunk.track == track_index {
			if aerr2 := safe_append(&out_values, chunk); aerr2 != nil {
				delete(out_values)
				return {}, aerr2
			}
		}
	}
	return out_values, nil
}

mp4_write_mvhd :: proc(out: ^[dynamic]byte, version: u8, track_count: int, movie_duration: u64) -> Error {
	if err := mp4_times(out, version); err != nil {
		return err
	}
	if err := put_u32_be(out, MOVIE_TIMESCALE); err != nil {
		return err
	}
	if err := mp4_duration_field(out, version, movie_duration); err != nil {
		return err
	}
	if err := put_u32_be(out, 0x0001_0000); err != nil {
		return err
	}
	if err := put_u16_be(out, 0x0100); err != nil {
		return err
	}
	if err := append_zeros(out, 10); err != nil {
		return err
	}
	if err := mp4_matrix(out); err != nil {
		return err
	}
	if err := append_zeros(out, 24); err != nil {
		return err
	}
	if track_count < 0 || u64(track_count) + 1 > u64(max(u32)) {
		return Mux_Error.Does_Not_Fit
	}
	return put_u32_be(out, u32(track_count) + 1)
}

mp4_write_trak :: proc(out: ^[dynamic]byte, track: ^Track, track_id: u32, timing: Track_Timing_Units, chunks: []Mp4_Chunk, data_start: u64, use_co64: bool, allocator := context.allocator) -> Error {
	total_value, add_ok := checked_add_u64(timing.empty, timing.presented)
	if !add_ok {
		return Mux_Error.Overflow
	}
	trak_start, berr := box_begin(out, make_fourcc('t', 'r', 'a', 'k'))
	if berr != nil {
		return berr
	}
	tkhd_version: u8 = 0
	if total_value > u64(max(u32)) {
		tkhd_version = 1
	}
	tkhd_start, berr2 := box_begin_full(out, make_fourcc('t', 'k', 'h', 'd'), tkhd_version, 3)
	if berr2 != nil {
		return berr2
	}
	if err := mp4_write_tkhd(out, track, track_id, tkhd_version, total_value); err != nil {
		return err
	}
	if err := box_end(out, tkhd_start); err != nil {
		return err
	}
	if timing.empty > 0 || timing.media != 0 {
		if err := mp4_write_edts(out, total_value, timing); err != nil {
			return err
		}
	}
	mdia_start, berr3 := box_begin(out, make_fourcc('m', 'd', 'i', 'a'))
	if berr3 != nil {
		return berr3
	}
	media_duration := track_media_duration(track)
	mdhd_version: u8 = 0
	if media_duration > u64(max(u32)) {
		mdhd_version = 1
	}
	mdhd_start, berr4 := box_begin_full(out, make_fourcc('m', 'd', 'h', 'd'), mdhd_version, 0)
	if berr4 != nil {
		return berr4
	}
	if err := mp4_write_mdhd(out, track, mdhd_version, media_duration); err != nil {
		return err
	}
	if err := box_end(out, mdhd_start); err != nil {
		return err
	}
	if err := mp4_write_hdlr(out, track.kind); err != nil {
		return err
	}
	minf_start, berr5 := box_begin(out, make_fourcc('m', 'i', 'n', 'f'))
	if berr5 != nil {
		return berr5
	}
	if err := mp4_write_minf_header(out, track.kind); err != nil {
		return err
	}
	if err := mp4_write_dinf(out); err != nil {
		return err
	}
	if err := mp4_write_stbl(out, track, chunks, data_start, use_co64, allocator); err != nil {
		return err
	}
	if err := box_end(out, minf_start); err != nil {
		return err
	}
	if err := box_end(out, mdia_start); err != nil {
		return err
	}
	return box_end(out, trak_start)
}

mp4_write_tkhd :: proc(out: ^[dynamic]byte, track: ^Track, track_id: u32, version: u8, total_duration: u64) -> Error {
	if err := mp4_times(out, version); err != nil {
		return err
	}
	if err := put_u32_be(out, track_id); err != nil {
		return err
	}
	if err := put_u32_be(out, 0); err != nil {
		return err
	}
	if err := mp4_duration_field(out, version, total_duration); err != nil {
		return err
	}
	if err := append_zeros(out, 8); err != nil {
		return err
	}
	if err := put_u16_be(out, 0); err != nil {
		return err
	}
	if err := put_u16_be(out, 0); err != nil {
		return err
	}
	audio_volume: u16 = 0
	if track.kind == Kind.Audio {
		audio_volume = 0x0100
	}
	if err := put_u16_be(out, audio_volume); err != nil {
		return err
	}
	if err := put_u16_be(out, 0); err != nil {
		return err
	}
	if err := mp4_matrix(out); err != nil {
		return err
	}
	if err := put_u32_be(out, track.width); err != nil {
		return err
	}
	return put_u32_be(out, track.height)
}

mp4_write_edts :: proc(out: ^[dynamic]byte, total_duration: u64, timing: Track_Timing_Units) -> Error {
	edts_start, berr := box_begin(out, make_fourcc('e', 'd', 't', 's'))
	if berr != nil {
		return berr
	}
	edts_version: u8 = 0
	if total_duration > u64(max(u32)) || timing.media > i64(max(i32)) || timing.media < i64(min(i32)) {
		edts_version = 1
	}
	elst_start, berr2 := box_begin_full(out, make_fourcc('e', 'l', 's', 't'), edts_version, 0)
	if berr2 != nil {
		return berr2
	}
	entry_count: u32 = 1
	if timing.empty > 0 {
		entry_count = 2
	}
	if err := put_count(out, int(entry_count)); err != nil {
		return err
	}
	if timing.empty > 0 {
		if err := mp4_write_edit_entry(out, edts_version, timing.empty, -1); err != nil {
			return err
		}
	}
	if err := mp4_write_edit_entry(out, edts_version, timing.presented, timing.media); err != nil {
		return err
	}
	if err := box_end(out, elst_start); err != nil {
		return err
	}
	return box_end(out, edts_start)
}

mp4_write_edit_entry :: proc(out: ^[dynamic]byte, version: u8, duration_value: u64, media_value: i64) -> Error {
	if version == 1 {
		if err := put_u64_be(out, duration_value); err != nil {
			return err
		}
		if err := put_i64_be(out, media_value); err != nil {
			return err
		}
	} else {
		fitted_duration, ferr := fit_u32_from_u64(duration_value)
		if ferr != nil {
			return ferr
		}
		if err := put_u32_be(out, fitted_duration); err != nil {
			return err
		}
		fitted_media, ferr2 := fit_i32_from_i64(media_value)
		if ferr2 != nil {
			return ferr2
		}
		if err := put_i32_be(out, fitted_media); err != nil {
			return err
		}
	}
	return put_u32_be(out, 0x0001_0000)
}

mp4_write_mdhd :: proc(out: ^[dynamic]byte, track: ^Track, version: u8, media_duration: u64) -> Error {
	if err := mp4_times(out, version); err != nil {
		return err
	}
	if err := put_u32_be(out, track.timescale); err != nil {
		return err
	}
	if err := mp4_duration_field(out, version, media_duration); err != nil {
		return err
	}
	if err := put_u16_be(out, track.language); err != nil {
		return err
	}
	return put_u16_be(out, 0)
}

mp4_write_hdlr :: proc(out: ^[dynamic]byte, kind: Kind) -> Error {
	handler := make_fourcc('v', 'i', 'd', 'e')
	name := "VideoHandler"
	if kind == Kind.Audio {
		handler = make_fourcc('s', 'o', 'u', 'n')
		name = "SoundHandler"
	} else if kind == Kind.Subtitle {
		handler = make_fourcc('s', 'b', 't', 'l')
		name = "SubtitleHandler"
	}
	hdlr_start, berr := box_begin_full(out, make_fourcc('h', 'd', 'l', 'r'), 0, 0)
	if berr != nil {
		return berr
	}
	if err := put_u32_be(out, 0); err != nil {
		return err
	}
	if err := safe_append_slice(out, handler[:]); err != nil {
		return err
	}
	if err := append_zeros(out, 12); err != nil {
		return err
	}
	if err := safe_append_slice(out, transmute([]byte)name); err != nil {
		return err
	}
	if err := put_u8(out, 0); err != nil {
		return err
	}
	return box_end(out, hdlr_start)
}

mp4_write_minf_header :: proc(out: ^[dynamic]byte, kind: Kind) -> Error {
	switch kind {
	case .Video:
		vmhd_start, berr := box_begin_full(out, make_fourcc('v', 'm', 'h', 'd'), 0, 1)
		if berr != nil {
			return berr
		}
		if err := append_zeros(out, 8); err != nil {
			return err
		}
		return box_end(out, vmhd_start)
	case .Audio:
		smhd_start, berr := box_begin_full(out, make_fourcc('s', 'm', 'h', 'd'), 0, 0)
		if berr != nil {
			return berr
		}
		if err := put_u32_be(out, 0); err != nil {
			return err
		}
		return box_end(out, smhd_start)
	case .Subtitle:
		nmhd_start, berr := box_begin_full(out, make_fourcc('n', 'm', 'h', 'd'), 0, 0)
		if berr != nil {
			return berr
		}
		return box_end(out, nmhd_start)
	}
	return nil
}

// mp4_write_dinf writes dinf with one self-contained url reference.
mp4_write_dinf :: proc(out: ^[dynamic]byte) -> Error {
	dinf_start, berr := box_begin(out, make_fourcc('d', 'i', 'n', 'f'))
	if berr != nil {
		return berr
	}
	dref_start, berr2 := box_begin_full(out, make_fourcc('d', 'r', 'e', 'f'), 0, 0)
	if berr2 != nil {
		return berr2
	}
	if err := put_u32_be(out, 1); err != nil {
		return err
	}
	url_start, berr3 := box_begin_full(out, make_fourcc('u', 'r', 'l', ' '), 0, 1)
	if berr3 != nil {
		return berr3
	}
	if err := box_end(out, url_start); err != nil {
		return err
	}
	if err := box_end(out, dref_start); err != nil {
		return err
	}
	return box_end(out, dinf_start)
}

