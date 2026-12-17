// The TS index pass: sample tables for H.264 + AAC from one TS input,
// plus the track builders shared with the raw ADTS reader. The same
// frame builders run here and in the copy-pass cursor, so both agree.

package mux

import "core:math/bits"
import "core:strings"

saturating_mul_i64 :: proc "contextless" (a, b: i64) -> i64 {
	product, overflow := bits.overflowing_mul(a, b)
	if overflow {
		if (a < 0) != (b < 0) {
			return min(i64)
		}
		return max(i64)
	}
	return product
}

// Ts_Table_Builder builds a track sample table from timed frames.
Ts_Table_Builder :: struct {
	samples:           [dynamic]Sample,
	last:              Maybe(i64),
	first:             Maybe(i64),
	max_gap:           i64,
	default_duration:  u32,
}

ts_table_builder_new :: proc(max_gap: i64, default_duration: u32, allocator := context.allocator) -> (builder: Ts_Table_Builder, err: Error) {
	samples, aerr := make([dynamic]Sample, 0, 16, allocator)
	if aerr != nil {
		return {}, aerr
	}
	return Ts_Table_Builder{samples = samples, max_gap = max_gap, default_duration = default_duration}, nil
}

ts_table_builder_free :: proc(builder: ^Ts_Table_Builder) {
	destroy_dynamic(&builder.samples)
}

// ts_table_push_video adds one video frame: durations from the next
// frame DTS (non-positive or over-max-gap deltas keep the previous
// duration), cts clamped at zero and i32 range.
ts_table_push_video :: proc(builder: ^Ts_Table_Builder, frame: ^Ts_Video_Frame) -> Error {
	last_maybe := builder.last
	if last_maybe != nil && len(builder.samples) > 0 {
		delta_i64 := saturating_sub_i64(frame.dts, last_maybe.(i64))
		if delta_i64 > 0 && delta_i64 <= builder.max_gap && delta_i64 <= i64(max(u32)) {
			delta := u32(delta_i64)
			builder.samples[len(builder.samples) - 1].duration = delta
			builder.default_duration = delta
		}
	}
	if builder.first == nil {
		builder.first = frame.dts
	}
	builder.last = frame.dts
	cts_diff := saturating_sub_i64(frame.pts, frame.dts)
	if cts_diff < 0 {
		cts_diff = 0
	}
	cts_value: i32 = max(i32)
	if cts_diff <= i64(max(i32)) {
		cts_value = i32(cts_diff)
	}
	fitted_size, ferr := fit_u32_from_u64(u64(frame.size))
	if ferr != nil {
		return ferr
	}
	new_sample := Sample{
		pos = 0,
		size = fitted_size,
		duration = builder.default_duration,
		cts = cts_value,
		sync = frame.sync,
	}
	return safe_append(&builder.samples, new_sample)
}

// ts_table_push_audio adds one audio frame: fixed frame durations,
// and a forward timestamp jump (past one frame, up to max_gap)
// stretches the previous frame so later audio keeps its time.
ts_table_push_audio :: proc(builder: ^Ts_Table_Builder, time: Maybe(i64), duration: u32, size: int, pos: u64) -> Error {
	time_maybe := time
	last_maybe := builder.last
	if time_maybe != nil && last_maybe != nil && len(builder.samples) > 0 {
		previous_index := len(builder.samples) - 1
		expected := saturating_add_i64(last_maybe.(i64), i64(builder.samples[previous_index].duration))
		gap := saturating_sub_i64(time_maybe.(i64), expected)
		if gap > i64(builder.samples[previous_index].duration) && gap <= builder.max_gap && gap <= i64(max(u32)) {
			gap_u32 := u32(gap)
			stretched := u64(builder.samples[previous_index].duration) + u64(gap_u32)
			if stretched > u64(max(u32)) {
				builder.samples[previous_index].duration = max(u32)
			} else {
				builder.samples[previous_index].duration = u32(stretched)
			}
		}
	}
	start: i64 = 0
	if last_maybe != nil && len(builder.samples) > 0 {
		// Saturating: only timestamps are affected, never byte sizes.
		start = saturating_add_i64(last_maybe.(i64), i64(builder.samples[len(builder.samples) - 1].duration))
	} else if time_maybe != nil {
		start = time_maybe.(i64)
	}
	if len(builder.samples) == 0 {
		builder.first = time_maybe
	}
	builder.last = start
	fitted_size, ferr := fit_u32_from_u64(u64(size))
	if ferr != nil {
		return ferr
	}
	new_sample := Sample{pos = pos, size = fitted_size, duration = duration, cts = 0, sync = true}
	return safe_append(&builder.samples, new_sample)
}

ts_want_contains :: proc(want: []Kind, kind: Kind) -> bool {
	for wanted in want {
		if wanted == kind {
			return true
		}
	}
	return false
}

// ts_pick_streams returns the PIDs of the wanted H.264 video and AAC
// audio streams; protected content and other codecs are refused.
ts_choose_streams :: proc(program: ^Ts_Program, want: []Kind) -> (video_pid: Maybe(u16), audio_pid: Maybe(u16), err: Error) {
	for stream_row in program.streams {
		if ts_stream_encrypted(stream_row.stream_type) {
			return nil, nil, Mux_Error.Protected_Content
		}
	}
	found_video: Maybe(Ts_Stream)
	found_audio: Maybe(Ts_Stream)
	for stream_row in program.streams {
		if found_video == nil && ts_is_video(stream_row.stream_type) && ts_want_contains(want, Kind.Video) {
			found_video = stream_row
		}
		if found_audio == nil && ts_is_audio(stream_row.stream_type) && ts_want_contains(want, Kind.Audio) {
			found_audio = stream_row
		}
	}
	if found_video != nil {
		row := found_video.(Ts_Stream)
		if row.stream_type != TS_STREAM_H264 {
			return nil, nil, Mux_Error.Unsupported_Stream
		}
		video_pid = row.pid
	}
	if found_audio != nil {
		row := found_audio.(Ts_Stream)
		if row.stream_type != TS_STREAM_AAC {
			return nil, nil, Mux_Error.Unsupported_Stream
		}
		audio_pid = row.pid
	}
	if video_pid == nil && audio_pid == nil {
		return nil, nil, Mux_Error.No_Stream
	}
	return video_pid, audio_pid, nil
}

// ts_stsd builds a Track stsd body: entry count 1 plus the entry.
ts_stsd :: proc(entry: []byte, allocator := context.allocator) -> (stsd: []byte, err: Error) {
	if len(entry) > max(int) - 4 {
		return nil, Mux_Error.Overflow
	}
	out_values, aerr := make([]byte, 4 + len(entry), allocator)
	if aerr != nil {
		return nil, aerr
	}
	out_values[0] = 0
	out_values[1] = 0
	out_values[2] = 0
	out_values[3] = 1
	copy(out_values[4:], entry)
	return out_values, nil
}

// ts_display_width stretches the coded width by the SAR ratio.
ts_display_width :: proc(width: u32, sar: Sar) -> (displayed: u32, err: Error) {
	if sar.num == 0 || sar.den == 0 {
		return width, nil
	}
	product, mul_ok := checked_mul_u64(u64(width), u64(sar.num))
	if !mul_ok {
		return 0, Mux_Error.Overflow
	}
	return fit_u32_from_u64(product / u64(sar.den))
}

ts_clone_text :: proc(text: string, allocator := context.allocator) -> (cloned: string, err: Error) {
	value, cerr := strings.clone(text, allocator)
	if cerr != nil {
		return "", cerr
	}
	return value, nil
}

// ts_video_track builds the video Track from its sample table and the
// parameter sets seen. Builder samples ownership transfers on success.
ts_video_track :: proc(input_index: int, pid: u16, avc: ^Ts_Avc_Frames, builder: ^Ts_Table_Builder, allocator := context.allocator) -> (track: Track, err: Error) {
	entry, sps, serr := sample_entry(avc.sps[:], avc.pps[:], allocator)
	if serr != nil {
		return {}, serr
	}
	defer delete(entry)
	any_sync := false
	for sample in builder.samples {
		if sample.sync {
			any_sync = true
		}
	}
	if !any_sync && len(builder.samples) > 0 {
		// No IDR at all (open-GOP broadcast): let the first frame be
		// the seek point rather than claiming every frame is one.
		builder.samples[0].sync = true
	}
	displayed_width, werr := ts_display_width(sps.width, sps.sar)
	if werr != nil {
		return {}, werr
	}
	width16, werr2 := fit_u16(u64(displayed_width))
	if werr2 != nil {
		return {}, werr2
	}
	height16, herr := fit_u16(u64(sps.height))
	if herr != nil {
		return {}, herr
	}
	stsd_value, stsd_err := ts_stsd(entry[:], allocator)
	if stsd_err != nil {
		return {}, stsd_err
	}
	codec_text, cerr := ts_clone_text("avc1", allocator)
	if cerr != nil {
		delete(stsd_value, allocator)
		return {}, cerr
	}
	first_dts: i64 = 0
	if builder.first != nil {
		first_dts = builder.first.(i64)
	}
	result := Track{
		kind = Kind.Video,
		input = input_index,
		source = Source{kind = Source_Kind.Ts_Video, pid = pid},
		timescale = 90_000,
		stsd = stsd_value,
		codec = codec_text,
		language = LANGUAGE_UND,
		width = u32(width16) << 16,
		height = u32(height16) << 16,
		samples = builder.samples,
		first_dts = first_dts,
	}
	builder.samples = {}
	start := track_first_pts(&result)
	result.timing = Timing{start = start, at = ticks_seconds(start, 90_000)}
	return result, nil
}

// ts_bitrate is the average bit rate of bytes over seconds (an esds
// field; 0 when unknown). Saturating cast, informational only.
ts_bitrate :: proc(bytes_total: u64, seconds_value: f64) -> u32 {
	if seconds_value <= 0 {
		return 0
	}
	value := f64(bytes_total) * 8.0 / seconds_value
	if value > f64(max(u32)) {
		return max(u32)
	}
	if value < 0 {
		return 0
	}
	return u32(value)
}

// ts_audio_track builds the audio Track. Builder samples ownership
// transfers on success.
ts_audio_track :: proc(input_index: int, source: Source, header: Adts, builder: ^Ts_Table_Builder, bytes_total: u64, allocator := context.allocator) -> (track: Track, err: Error) {
	header_copy := header
	if cerr := aac_check_supported(&header_copy); cerr != nil {
		return {}, cerr
	}
	rate := adts_sample_rate(&header_copy)
	ticks: i64 = 0
	for sample in builder.samples {
		// Saturating affects only timeline ticks, never byte sizes.
		ticks = saturating_add_i64(ticks, i64(sample.duration))
	}
	asc := adts_audio_specific_config(&header_copy)
	entry, eerr := mp4a_entry(asc[:], u16(header_copy.channels), rate, ts_bitrate(bytes_total, ticks_seconds(ticks, rate)), allocator)
	if eerr != nil {
		return {}, eerr
	}
	defer delete(entry)
	stsd_value, stsd_err := ts_stsd(entry[:], allocator)
	if stsd_err != nil {
		return {}, stsd_err
	}
	codec_text, cerr2 := ts_clone_text("mp4a", allocator)
	if cerr2 != nil {
		delete(stsd_value, allocator)
		return {}, cerr2
	}
	first_value: i64 = 0
	timing_at: Maybe(f64)
	if builder.first != nil {
		first_value = builder.first.(i64)
		timing_at = ticks_seconds(first_value, rate)
	}
	result := Track{
		kind = Kind.Audio,
		input = input_index,
		source = source,
		timescale = rate,
		stsd = stsd_value,
		codec = codec_text,
		language = LANGUAGE_UND,
		samples = builder.samples,
		first_dts = first_value,
		timing = Timing{start = first_value, at = timing_at},
	}
	builder.samples = {}
	return result, nil
}

// ts_drain_adts_for_index moves every complete AAC frame into the
// audio sample table (index pass: times and sizes only).
ts_drain_adts_for_index :: proc(frames: ^Ts_Adts_Frames, at_end: bool, first_header: ^Maybe(Adts), builder: ^Ts_Table_Builder, bytes_total: ^u64) -> Error {
	for {
		audio_frame, has_frame, ferr := ts_adts_next(frames, nil, at_end)
		if ferr != nil {
			return ferr
		}
		if !has_frame {
			return nil
		}
		if first_header^ == nil {
			first_header^ = audio_frame.header
		}
		header := first_header^.(Adts)
		rate := i64(adts_sample_rate(&header))
		frame_time: Maybe(i64)
		if audio_frame.time != nil {
			// Saturating multiplication affects only timestamps.
			frame_time = saturating_mul_i64(audio_frame.time.(i64), rate) / 90_000
		}
		frame_header := audio_frame.header
		if perr := ts_table_push_audio(builder, frame_time, adts_samples(&frame_header), audio_frame.size, 0); perr != nil {
			return perr
		}
		next_total, add_ok := checked_add_u64(bytes_total^, u64(audio_frame.size))
		if !add_ok {
			return Mux_Error.Overflow
		}
		bytes_total^ = next_total
	}
}

// ts_read_with is the TS index pass: one video (H.264) and one audio
// (AAC) track, whichever exist and are wanted. position (when non-nil)
// hears how far it has read, per packet. No Rust warn spot exists in
// the TS core index pass, so warnings is always zero here today; the
// result shape matches mp4_read for the mux glue.
ts_read_with :: proc(input: Input, input_index: int, want: []Kind, position: ^Index_Position, allocator := context.allocator) -> (tracks: [dynamic]Track, warnings: Mux_Warnings, err: Error) {
	program, perr := ts_probe_program(input, allocator)
	if perr != nil {
		return {}, warnings, perr
	}
	defer free_ts_program(&program, allocator)
	video_pid, audio_pid, cerr := ts_choose_streams(&program, want)
	if cerr != nil {
		return {}, warnings, cerr
	}
	packets, pkerr := ts_packets_new(input, allocator)
	if pkerr != nil {
		return {}, warnings, pkerr
	}
	defer ts_packets_close(&packets)
	video_pes, e1 := ts_pes_assembler_new(allocator)
	if e1 != nil {
		return {}, warnings, e1
	}
	defer ts_pes_assembler_free(&video_pes)
	audio_pes, e2 := ts_pes_assembler_new(allocator)
	if e2 != nil {
		return {}, warnings, e2
	}
	defer ts_pes_assembler_free(&audio_pes)
	avc_frames, e3 := ts_avc_frames_new(true, allocator)
	if e3 != nil {
		return {}, warnings, e3
	}
	defer ts_avc_frames_free(&avc_frames)
	adts_frames, e4 := ts_adts_frames_new(allocator)
	if e4 != nil {
		return {}, warnings, e4
	}
	defer ts_adts_frames_free(&adts_frames)
	video_table, e5 := ts_table_builder_new(TS_MAX_GAP, 3000, allocator)
	if e5 != nil {
		return {}, warnings, e5
	}
	defer ts_table_builder_free(&video_table)
	audio_table, e6 := ts_table_builder_new(TS_MAX_GAP, 1024, allocator)
	if e6 != nil {
		return {}, warnings, e6
	}
	defer ts_table_builder_free(&audio_table)
	audio_header: Maybe(Adts)
	audio_bytes: u64 = 0
	packet: Ts_Packet
	for {
		has_packet, nerr := ts_packets_next(&packets, &packet)
		if nerr != nil {
			return {}, warnings, nerr
		}
		if !has_packet {
			break
		}
		if position != nil {
			if perr2 := index_position_at(position, packet.pos); perr2 != nil {
				return {}, warnings, perr2
			}
		}
		is_video_packet := video_pid != nil && packet.pid == video_pid.(u16)
		is_audio_packet := audio_pid != nil && packet.pid == audio_pid.(u16)
		if is_video_packet {
			pes_value, pes_has, perr3 := ts_pes_assembler_push(&video_pes, packet.pusi, packet.payload)
			if perr3 != nil {
				return {}, warnings, perr3
			}
			if pes_has {
				frame_value, frame_has, ferr := ts_avc_push(&avc_frames, pes_value, nil)
				if ferr != nil {
					return {}, warnings, ferr
				}
				if frame_has {
					if berr := ts_table_push_video(&video_table, &frame_value); berr != nil {
						return {}, warnings, berr
					}
				}
			}
		} else if is_audio_packet {
			pes_value, pes_has, perr3 := ts_pes_assembler_push(&audio_pes, packet.pusi, packet.payload)
			if perr3 != nil {
				return {}, warnings, perr3
			}
			if pes_has {
				aerr := ts_adts_frames_push(&adts_frames, pes_value.payload, pes_value.pts)
				destroy_pes(&pes_value, allocator)
				if aerr != nil {
					return {}, warnings, aerr
				}
				if derr := ts_drain_adts_for_index(&adts_frames, false, &audio_header, &audio_table, &audio_bytes); derr != nil {
					return {}, warnings, derr
				}
			}
		}
	}
	finish_pes, finish_has, ferr2 := ts_pes_assembler_finish(&video_pes)
	if ferr2 != nil {
		return {}, warnings, ferr2
	}
	if finish_has {
		frame_value, frame_has, ferr3 := ts_avc_push(&avc_frames, finish_pes, nil)
		if ferr3 != nil {
			return {}, warnings, ferr3
		}
		if frame_has {
			if berr := ts_table_push_video(&video_table, &frame_value); berr != nil {
				return {}, warnings, berr
			}
		}
	}
	last_frame, last_has, ferr4 := ts_avc_flush(&avc_frames, nil)
	if ferr4 != nil {
		return {}, warnings, ferr4
	}
	if last_has {
		if berr := ts_table_push_video(&video_table, &last_frame); berr != nil {
			return {}, warnings, berr
		}
	}
	audio_finish_pes, audio_finish_has, ferr5 := ts_pes_assembler_finish(&audio_pes)
	if ferr5 != nil {
		return {}, warnings, ferr5
	}
	if audio_finish_has {
		aerr := ts_adts_frames_push(&adts_frames, audio_finish_pes.payload, audio_finish_pes.pts)
		destroy_pes(&audio_finish_pes, allocator)
		if aerr != nil {
			return {}, warnings, aerr
		}
	}
	if derr := ts_drain_adts_for_index(&adts_frames, true, &audio_header, &audio_table, &audio_bytes); derr != nil {
		return {}, warnings, derr
	}
	out_values, oerr := make([dynamic]Track, 0, 2, allocator)
	if oerr != nil {
		return {}, warnings, oerr
	}
	if video_pid != nil && len(video_table.samples) > 0 {
		video_track_value, verr := ts_video_track(input_index, video_pid.(u16), &avc_frames, &video_table, allocator)
		if verr != nil {
			free_tracks(out_values, allocator)
			return {}, warnings, verr
		}
		if aerr := safe_append(&out_values, video_track_value); aerr != nil {
			free_one_track(video_track_value, allocator)
			free_tracks(out_values, allocator)
			return {}, warnings, aerr
		}
	}
	if audio_pid != nil && audio_header != nil && len(audio_table.samples) > 0 {
		audio_source := Source{kind = Source_Kind.Ts_Audio, pid = audio_pid.(u16)}
		audio_track_value, aerr2 := ts_audio_track(input_index, audio_source, audio_header.(Adts), &audio_table, audio_bytes, allocator)
		if aerr2 != nil {
			free_tracks(out_values, allocator)
			return {}, warnings, aerr2
		}
		if aerr := safe_append(&out_values, audio_track_value); aerr != nil {
			free_one_track(audio_track_value, allocator)
			free_tracks(out_values, allocator)
			return {}, warnings, aerr
		}
	}
	return out_values, warnings, nil
}