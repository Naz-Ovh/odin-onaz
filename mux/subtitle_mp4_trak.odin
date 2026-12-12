// The tx3g track box for one subtitle language in MP4 output.

package mux

subs_mp4_trak :: proc(out: ^[dynamic]byte, track: ^Subtitle_Track, track_id: u32, samples: []Subs_Built_Sample, offset: u64, movie: ^Subs_Movie, allocator := context.allocator) -> Error {
	media_total: u64 = 0
	for sample in samples {
		next_total, add_ok := checked_add_u64(media_total, u64(sample.duration))
		if !add_ok {
			return Mux_Error.Overflow
		}
		media_total = next_total
	}
	total_value, uerr := subs_movie_units(movie, media_total)
	if uerr != nil {
		return uerr
	}
	trak_start, berr := box_begin(out, make_fourcc('t', 'r', 'a', 'k'))
	if berr != nil {
		return berr
	}
	tkhd_version: u8 = 0
	if total_value > u64(max(u32)) {
		tkhd_version = 1
	}
	flags_value: u32 = SUBS_IN_MOVIE
	if track.default {
		flags_value |= SUBS_ENABLED
	}
	tkhd_start, berr2 := box_begin_full(out, make_fourcc('t', 'k', 'h', 'd'), tkhd_version, flags_value)
	if berr2 != nil {
		return berr2
	}
	if err := mp4_times(out, tkhd_version); err != nil {
		return err
	}
	if err := put_u32_be(out, track_id); err != nil {
		return err
	}
	if err := put_u32_be(out, 0); err != nil {
		return err
	}
	if err := mp4_duration_field(out, tkhd_version, total_value); err != nil {
		return err
	}
	if err := append_zeros(out, 8); err != nil {
		return err
	}
	if err := put_u16_be(out, 0); err != nil {
		return err
	}
	if err := put_u16_be(out, SUBS_GROUP); err != nil {
		return err
	}
	if err := put_u16_be(out, 0); err != nil {
		return err
	}
	if err := put_u16_be(out, 0); err != nil {
		return err
	}
	if err := mp4_matrix(out); err != nil {
		return err
	}
	if err := put_u32_be(out, 0); err != nil {
		return err
	}
	if err := put_u32_be(out, 0); err != nil {
		return err
	}
	if err := box_end(out, tkhd_start); err != nil {
		return err
	}
	mdia_start, berr3 := box_begin(out, make_fourcc('m', 'd', 'i', 'a'))
	if berr3 != nil {
		return berr3
	}
	mdhd_version: u8 = 0
	if media_total > u64(max(u32)) {
		mdhd_version = 1
	}
	mdhd_start, berr4 := box_begin_full(out, make_fourcc('m', 'd', 'h', 'd'), mdhd_version, 0)
	if berr4 != nil {
		return berr4
	}
	if err := mp4_times(out, mdhd_version); err != nil {
		return err
	}
	if err := put_u32_be(out, SUBS_TIMESCALE); err != nil {
		return err
	}
	if err := mp4_duration_field(out, mdhd_version, media_total); err != nil {
		return err
	}
	packed_language, perr := subs_packed_language(track.language, allocator)
	if perr != nil {
		return perr
	}
	if err := put_u16_be(out, packed_language); err != nil {
		return err
	}
	if err := put_u16_be(out, 0); err != nil {
		return err
	}
	if err := box_end(out, mdhd_start); err != nil {
		return err
	}
	hdlr_start, berr5 := box_begin_full(out, make_fourcc('h', 'd', 'l', 'r'), 0, 0)
	if berr5 != nil {
		return berr5
	}
	if err := put_u32_be(out, 0); err != nil {
		return err
	}
	handler_kind := make_fourcc('s', 'b', 't', 'l')
	if err := safe_append_slice(out, handler_kind[:]); err != nil {
		return err
	}
	if err := append_zeros(out, 12); err != nil {
		return err
	}
	handler_name := "SubtitleHandler"
	if track.name != nil {
		handler_name = track.name.(string)
	}
	if err := safe_append_slice(out, transmute([]byte)handler_name); err != nil {
		return err
	}
	if err := put_u8(out, 0); err != nil {
		return err
	}
	if err := box_end(out, hdlr_start); err != nil {
		return err
	}
	minf_start, berr6 := box_begin(out, make_fourcc('m', 'i', 'n', 'f'))
	if berr6 != nil {
		return berr6
	}
	nmhd_start, berr7 := box_begin_full(out, make_fourcc('n', 'm', 'h', 'd'), 0, 0)
	if berr7 != nil {
		return berr7
	}
	if err := box_end(out, nmhd_start); err != nil {
		return err
	}
	if err := mp4_write_dinf(out); err != nil {
		return err
	}
	if err := subs_mp4_stbl(out, samples, offset, allocator); err != nil {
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

subs_mp4_stbl :: proc(out: ^[dynamic]byte, samples: []Subs_Built_Sample, offset: u64, allocator := context.allocator) -> Error {
	stbl_start, berr := box_begin(out, make_fourcc('s', 't', 'b', 'l'))
	if berr != nil {
		return berr
	}
	stsd_start, berr2 := box_begin_full(out, make_fourcc('s', 't', 's', 'd'), 0, 0)
	if berr2 != nil {
		return berr2
	}
	if err := put_u32_be(out, 1); err != nil {
		return err
	}
	if err := subs_tx3g(out); err != nil {
		return err
	}
	if err := box_end(out, stsd_start); err != nil {
		return err
	}
	duration_values, verr := make([]u32, len(samples), allocator)
	if verr != nil {
		return verr
	}
	for sample, i in samples {
		duration_values[i] = sample.duration
	}
	runs_value, rerr := run_length_durations(duration_values, allocator)
	delete(duration_values, allocator)
	if rerr != nil {
		return rerr
	}
	defer delete(runs_value)
	stts_start, berr3 := box_begin_full(out, make_fourcc('s', 't', 't', 's'), 0, 0)
	if berr3 != nil {
		return berr3
	}
	if err := put_count(out, len(runs_value)); err != nil {
		return err
	}
	for run in runs_value {
		if err := put_u32_be(out, run.count); err != nil {
			return err
		}
		if err := put_u32_be(out, run.value); err != nil {
			return err
		}
	}
	if err := box_end(out, stts_start); err != nil {
		return err
	}
	stsc_start, berr4 := box_begin_full(out, make_fourcc('s', 't', 's', 'c'), 0, 0)
	if berr4 != nil {
		return berr4
	}
	if err := put_u32_be(out, 1); err != nil {
		return err
	}
	if err := put_u32_be(out, 1); err != nil {
		return err
	}
	if err := put_count(out, len(samples)); err != nil {
		return err
	}
	if err := put_u32_be(out, 1); err != nil {
		return err
	}
	if err := box_end(out, stsc_start); err != nil {
		return err
	}
	stsz_start, berr5 := box_begin_full(out, make_fourcc('s', 't', 's', 'z'), 0, 0)
	if berr5 != nil {
		return berr5
	}
	if err := put_u32_be(out, 0); err != nil {
		return err
	}
	if err := put_count(out, len(samples)); err != nil {
		return err
	}
	for sample in samples {
		if err := put_count(out, len(sample.bytes)); err != nil {
			return err
		}
	}
	if err := box_end(out, stsz_start); err != nil {
		return err
	}
	if offset <= u64(max(u32)) {
		stco_start, berr6 := box_begin_full(out, make_fourcc('s', 't', 'c', 'o'), 0, 0)
		if berr6 != nil {
			return berr6
		}
		if err := put_u32_be(out, 1); err != nil {
			return err
		}
		if err := put_u32_be(out, u32(offset)); err != nil {
			return err
		}
		if err := box_end(out, stco_start); err != nil {
			return err
		}
	} else {
		co64_start, berr6 := box_begin_full(out, make_fourcc('c', 'o', '6', '4'), 0, 0)
		if berr6 != nil {
			return berr6
		}
		if err := put_u32_be(out, 1); err != nil {
			return err
		}
		if err := put_u64_be(out, offset); err != nil {
			return err
		}
		if err := box_end(out, co64_start); err != nil {
			return err
		}
	}
	return box_end(out, stbl_start)
}

// subs_tx3g writes the 3GPP TextSampleEntry with the style ffmpeg's
// mov_text writes (so its readers see plain text): centred at the
// bottom, white 16 px Arial; no background box.
subs_tx3g :: proc(out: ^[dynamic]byte) -> Error {
	tx3g_start, berr := box_begin(out, make_fourcc('t', 'x', '3', 'g'))
	if berr != nil {
		return berr
	}
	if err := append_zeros(out, 6); err != nil {
		return err
	}
	if err := put_u16_be(out, 1); err != nil {
		return err
	}
	if err := put_u32_be(out, 0); err != nil {
		return err
	}
	if err := put_u8(out, 1); err != nil {
		return err
	}
	if err := put_u8(out, 0xff); err != nil {
		return err
	}
	if err := put_u32_be(out, 0); err != nil {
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
	if err := put_u16_be(out, 1); err != nil {
		return err
	}
	if err := put_u8(out, 0); err != nil {
		return err
	}
	if err := put_u8(out, 0x10); err != nil {
		return err
	}
	if err := put_u32_be(out, 0xffff_ffff); err != nil {
		return err
	}
	ftab_start, berr2 := box_begin(out, make_fourcc('f', 't', 'a', 'b'))
	if berr2 != nil {
		return berr2
	}
	if err := put_u16_be(out, 1); err != nil {
		return err
	}
	if err := put_u16_be(out, 1); err != nil {
		return err
	}
	if err := put_u8(out, 5); err != nil {
		return err
	}
	if err := safe_append_slice(out, []byte{'A', 'r', 'i', 'a', 'l'}); err != nil {
		return err
	}
	if err := box_end(out, ftab_start); err != nil {
		return err
	}
	return box_end(out, tx3g_start)
}