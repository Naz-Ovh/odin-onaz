// Turning an MP4/TS/ADTS track into a Matroska writer track
// (mkvcodec.from_track in Rust).

package mux

import "core:math/bits"

// mkv_clock_ns converts seconds on the shared clock to nanoseconds,
// saturating at i64 limits.
mkv_clock_ns :: proc(seconds_value: f64) -> i64 {
	scaled := seconds_value * 1e9
	if scaled != scaled {
		return 0
	}
	rounded := scaled
	// Round half away from zero, like Rust f64::round.
	if rounded >= 0 {
		rounded += 0.5
	} else {
		rounded -= 0.5
	}
	if rounded >= f64(max(i64)) {
		return max(i64)
	}
	if rounded <= f64(min(i64)) {
		return min(i64)
	}
	return i64(rounded)
}

mkv_fit_i64_from_i128 :: proc(value: i128) -> (fitted: i64, err: Error) {
	if value > i128(max(i64)) || value < i128(min(i64)) {
		return 0, Mux_Error.Does_Not_Fit
	}
	return i64(value), nil
}

// mkv_from_track turns an MP4/TS/ADTS track into a track for the
// Matroska writer, completing the phase-1 codec extraction.
mkv_from_track :: proc(track: ^Track, allocator := context.allocator) -> (mkv_track: Mkv_Track, err: Error) {
	codec_value, cerr := codec_from_track_stsd(track, allocator)
	if cerr != nil {
		return {}, cerr
	}
	defer codec_destroy(&codec_value, allocator)
	timescale_value := i128(max(track.timescale, u32(1)))
	ns_convert :: proc(ticks: i64, timescale: i128) -> (ns_value: i64, err: Error) {
		return mkv_fit_i64_from_i128(i128(ticks) * 1_000_000_000 / timescale)
	}
	offset_value := mkv_clock_ns(track.timing.at.(f64)) if track.timing.at != nil else 0
	frames_value, ferr := make([dynamic]Mkv_Frame, 0, len(track.samples), allocator)
	if ferr != nil {
		return {}, ferr
	}
	dts_value := track.first_dts
	for sample in track.samples {
		pts_value, add_ok1 := bits.overflowing_add(dts_value, i64(sample.cts))
		if add_ok1 {
			delete(frames_value)
			return {}, Mux_Error.Overflow
		}
		key_flag := sample.sync || track.kind == Kind.Audio
		media_value, sub_ok := bits.overflowing_sub(pts_value, track.timing.start)
		if sub_ok {
			delete(frames_value)
			return {}, Mux_Error.Overflow
		}
		media_ns, nerr := ns_convert(media_value, timescale_value)
		if nerr != nil {
			delete(frames_value)
			return {}, nerr
		}
		frame_time, add_ok2 := bits.overflowing_add(media_ns, offset_value)
		if add_ok2 {
			delete(frames_value)
			return {}, Mux_Error.Overflow
		}
		frame_flags: u8 = 0
		if key_flag {
			frame_flags = FRAME_KEY
		}
		frame_value := Mkv_Frame{pos = sample.pos, size = sample.size, flags = frame_flags, time = frame_time}
		if aerr := safe_append(&frames_value, frame_value); aerr != nil {
			delete(frames_value)
			return {}, aerr
		}
		next_dts, add_ok3 := bits.overflowing_add(dts_value, i64(sample.duration))
		if add_ok3 {
			delete(frames_value)
			return {}, Mux_Error.Overflow
		}
		dts_value = next_dts
	}
	last_duration_value: i64 = 0
	if len(track.samples) > 0 {
		last_ns, nerr := ns_convert(i64(track.samples[len(track.samples) - 1].duration), timescale_value)
		if nerr != nil {
			delete(frames_value)
			return {}, nerr
		}
		last_duration_value = last_ns
	}
	// A constant frame duration becomes DefaultDuration, as other
	// muxers do (over all but the last sample, as in Rust).
	default_duration_value: Maybe(u64)
	prefix_count := 0
	if len(track.samples) > 0 {
		prefix_count = len(track.samples) - 1
	}
	if prefix_count > 0 && track.samples[0].duration > 0 {
		constant := true
		for i in 1 ..< prefix_count {
			if track.samples[i].duration != track.samples[0].duration {
				constant = false
			}
		}
		if constant {
			duration_ns, nerr := ns_convert(i64(track.samples[0].duration), timescale_value)
			if nerr != nil {
				delete(frames_value)
				return {}, nerr
			}
			fitted_duration, ferr2 := fit_u64_from_i64(duration_ns)
			if ferr2 != nil {
				delete(frames_value)
				return {}, ferr2
			}
			default_duration_value = fitted_duration
		}
	}
	entry_value, eerr := make([dynamic]byte, 0, 128, allocator)
	if eerr != nil {
		delete(frames_value)
		return {}, eerr
	}
	language_text, lerr := codec_language(track.language, allocator)
	if lerr != nil {
		delete(frames_value)
		delete(entry_value)
		return {}, lerr
	}
	write_err: Error = nil
	if write_err = ebml_put_string(&entry_value, LANGUAGE, language_text); write_err == nil {
		write_err = ebml_put_string(&entry_value, CODEC_ID, codec_value.id)
	}
	if len(language_text) > 0 {
		delete(language_text, allocator)
	}
	if write_err == nil && codec_value.private_data != nil {
		write_err = ebml_binary(&entry_value, CODEC_PRIVATE, codec_value.private_data)
	}
	if write_err == nil && default_duration_value != nil {
		write_err = ebml_put_uint(&entry_value, DEFAULT_DURATION, default_duration_value.(u64))
	}
	if write_err == nil && codec_value.delay != nil {
		write_err = ebml_put_uint(&entry_value, CODEC_DELAY, codec_value.delay.(u64))
	}
	if write_err == nil && codec_value.seek_pre_roll != nil {
		write_err = ebml_put_uint(&entry_value, SEEK_PRE_ROLL, codec_value.seek_pre_roll.(u64))
	}
	params_id: u32 = VIDEO
	if track.kind == Kind.Audio {
		params_id = AUDIO
	} else if track.kind == Kind.Subtitle {
		write_err = Mux_Error.Unsupported
	}
	if write_err == nil {
		write_err = ebml_binary(&entry_value, params_id, codec_value.params[:])
	}
	if write_err != nil {
		delete(frames_value)
		delete(entry_value)
		return {}, write_err
	}
	codec_clone, cerr2 := strings_clone_view(codec_value.id, allocator)
	if cerr2 != nil {
		delete(frames_value)
		delete(entry_value)
		return {}, cerr2
	}
	extras_value, xerr := make([dynamic]Mkv_Extra_At, 0, 0, allocator)
	if xerr != nil {
		if len(codec_clone) > 0 {
			delete(codec_clone, allocator)
		}
		delete(frames_value)
		delete(entry_value)
		return {}, xerr
	}
	return Mkv_Track{
		kind = track.kind,
		input = track.input,
		source = track.source,
		codec = codec_clone,
		entry = entry_value,
		frames = frames_value,
		extras = extras_value,
		last_duration = last_duration_value,
		anchored = track.timing.at != nil,
	}, nil
}