// The muxer (IDM's jts): copy the video file's packets, regenerate
// PAT/PMT listing the new audio stream (dropping the video file's own
// audio), and interleave audio PES packets by time. Video packets
// pass through untouched except PAT/PMT; TS audio packets keep their
// payloads and continuity counters, only their PID changes.

package mux

import "core:os"

TS_PAT_PID :: 0
TS_FRAMES_PER_PES :: 4

// ts_crc32_mpeg is CRC-32/MPEG-2 (poly 0x04C11DB7, no reflection,
// init 0xFFFFFFFF).
ts_crc32_mpeg :: proc(data: []byte) -> u32 {
	crc_value: u32 = 0xffff_ffff
	for byte_value in data {
		crc_value = crc_value ~ (u32(byte_value) << 24)
		for _ in 0 ..< 8 {
			if crc_value & 0x8000_0000 != 0 {
				crc_value = (crc_value << 1) ~ 0x04c1_1db7
			} else {
				crc_value <<= 1
			}
		}
	}
	return crc_value
}

// ts_pes_time returns the PTS (or DTS when present) of a PES header at
// the start of payload.
ts_pes_time :: proc(payload: []byte) -> (time_value: u64, ok: bool) {
	if len(payload) < 14 || payload[0] != 0 || payload[1] != 0 || payload[2] != 1 || payload[7] & 0x80 == 0 {
		return 0, false
	}
	at := 9
	if payload[7] & 0xc0 == 0xc0 && len(payload) >= 19 {
		at = 14
	}
	return ts_pes_timestamp(payload[at:at + 5]), true
}

ts_first_pes_time :: proc(input: Input, pid: u16, allocator := context.allocator) -> (first_time: u64, err: Error) {
	packets_value, perr := ts_packets_new(input, allocator)
	if perr != nil {
		return 0, perr
	}
	defer ts_packets_close(&packets_value)
	packet: Ts_Packet
	for {
		has_packet, nerr := ts_packets_next(&packets_value, &packet)
		if nerr != nil {
			return 0, nerr
		}
		if !has_packet {
			break
		}
		if packet.pid == pid && packet.pusi {
			if time_value, time_ok := ts_pes_time(packet.payload); time_ok {
				return time_value, nil
			}
		}
		if packets_value.pos > 64 << 20 {
			break
		}
	}
	return 0, Mux_Error.No_Stream
}

// Ts_Pid_Picker picks the output PID for the new audio stream.
Ts_Pid_Picker :: struct {
	used: [dynamic]u16,
}

ts_pid_picker_new :: proc(program: ^Ts_Program, allocator := context.allocator) -> (picker: Ts_Pid_Picker, err: Error) {
	used_values, aerr := make([dynamic]u16, 0, len(program.streams) + 3, allocator)
	if aerr != nil {
		return {}, aerr
	}
	for stream_row in program.streams {
		if aerr2 := safe_append(&used_values, stream_row.pid); aerr2 != nil {
			delete(used_values)
			return {}, aerr2
		}
	}
	reserved_pids := [3]u16{TS_PAT_PID, program.pmt_pid, program.pcr_pid}
	for reserved_pid in reserved_pids {
		if aerr := safe_append(&used_values, reserved_pid); aerr != nil {
			delete(used_values)
			return {}, aerr
		}
	}
	// Insertion sort (the list is a handful of PIDs).
	for i in 1 ..< len(used_values) {
		j := i
		for j > 0 && used_values[j - 1] > used_values[j] {
			used_values[j - 1], used_values[j] = used_values[j], used_values[j - 1]
			j -= 1
		}
	}
	return Ts_Pid_Picker{used = used_values}, nil
}

ts_pid_picker_free :: proc(picker: ^Ts_Pid_Picker) {
	destroy_dynamic(&picker.used)
}

ts_pid_is_used :: proc(picker: ^Ts_Pid_Picker, wanted: u16) -> bool {
	for used_pid in picker.used {
		if used_pid == wanted {
			return true
		}
	}
	return false
}

// ts_pid_pick returns the wanted PID when free and valid, else the
// first free PID from 0x100.
ts_pid_pick :: proc(picker: ^Ts_Pid_Picker, wanted: u16) -> u16 {
	if !ts_pid_is_used(picker, wanted) && wanted >= 0x10 && wanted < 0x1fff {
		return wanted
	}
	for candidate: u32 = 0x100; candidate < 0x1fff; candidate += 1 {
		if !ts_pid_is_used(picker, u16(candidate)) {
			return u16(candidate)
		}
	}
	return 0x1ffe
}

// ts_clone_stream copies a stream row including its descriptors.
ts_clone_stream :: proc(row: ^Ts_Stream, allocator := context.allocator) -> (cloned: Ts_Stream, err: Error) {
	info_copy, cerr := copy_bytes(row.info, allocator)
	if cerr != nil {
		return {}, cerr
	}
	return Ts_Stream{stream_type = row.stream_type, pid = row.pid, info = info_copy}, nil
}

// ts_audio_feed builds the audio feed for a mux: the audio stream of
// a TS input, or a raw ADTS input packetised here; with the stream
// entry it gets in the PMT (info owned by the returned stream).
ts_audio_feed :: proc(audio: Input, picker: ^Ts_Pid_Picker, first_time: u64, allocator := context.allocator) -> (feed: Ts_Audio_Feed, stream: Ts_Stream, err: Error) {
	audio_format, perr := probe_input(audio, allocator)
	if perr != nil {
		return {}, {}, perr
	}
	if audio_format == Format.MpegTs {
		program, prog_err := ts_probe_program(audio, allocator)
		if prog_err != nil {
			return {}, {}, prog_err
		}
		defer free_ts_program(&program, allocator)
		found_row: Maybe(Ts_Stream)
		for stream_row in program.streams {
			if ts_is_audio(stream_row.stream_type) {
				found_row = stream_row
				break
			}
		}
		if found_row == nil {
			return {}, {}, Mux_Error.No_Stream
		}
		source_row := found_row.(Ts_Stream)
		out_pid := ts_pid_pick(picker, source_row.pid)
		stream_value, serr := ts_clone_stream(&source_row, allocator)
		if serr != nil {
			return {}, {}, serr
		}
		stream_value.pid = out_pid
		ts_feed_value, terr := ts_ts_audio_new(audio, source_row.pid, out_pid, first_time, allocator)
		if terr != nil {
			if len(stream_value.info) > 0 {
				delete(stream_value.info, allocator)
			}
			return {}, {}, terr
		}
		return Ts_Audio_Feed{ts = ts_feed_value}, stream_value, nil
	}
	if audio_format == Format.Adts {
		out_pid := ts_pid_pick(picker, 0x101)
		adts_feed_value, aerr := ts_adts_audio_new(audio, out_pid, first_time, allocator)
		if aerr != nil {
			return {}, {}, aerr
		}
		stream_value := Ts_Stream{stream_type = TS_STREAM_AAC, pid = out_pid}
		return Ts_Audio_Feed{is_adts = true, adts = adts_feed_value}, stream_value, nil
	}
	return {}, {}, Mux_Error.Unsupported_Stream
}

// Ts_Tables is the PAT and PMT of the output.
Ts_Tables :: struct {
	program: u16,
	pmt_pid: u16,
	pcr_pid: u16,
	streams: [dynamic]Ts_Stream,
}

ts_tables_new :: proc(program: ^Ts_Program, streams: [dynamic]Ts_Stream) -> Ts_Tables {
	return Ts_Tables{
		program = program.number,
		pmt_pid = program.pmt_pid,
		pcr_pid = program.pcr_pid,
		streams = streams,
	}
}

ts_tables_free :: proc(tables: ^Ts_Tables, allocator := context.allocator) {
	for i in 0 ..< len(tables.streams) {
		if len(tables.streams[i].info) > 0 {
			delete(tables.streams[i].info, allocator)
		}
	}
	destroy_dynamic(&tables.streams)
}

// ts_section_packet finishes a PSI section (length + CRC) into one
// packet. The section dynamic is borrowed and CRC is appended to it.
ts_section_packet :: proc(pid: u16, section: ^[dynamic]byte, cc: ^u8, packet_out: ^Ts_Raw_Packet) -> Error {
	if len(section^) + 4 > TS_PACKET - 5 {
		return Mux_Error.Bad_Box_Size
	}
	section_len := len(section^) - 3 + 4
	section^[1] = 0xb0 | byte(section_len >> 8)
	section^[2] = byte(section_len)
	crc_value := ts_crc32_mpeg(section^[:])
	if err := put_u32_be(section, crc_value); err != nil {
		return err
	}
	for i in 0 ..< TS_PACKET {
		packet_out^[i] = 0xff
	}
	packet_out^[0] = TS_SYNC
	packet_out^[1] = 0x40 | byte(pid >> 8)
	packet_out^[2] = byte(pid)
	packet_out^[3] = 0x10 | (cc^ & 0x0f)
	cc^ += 1
	packet_out^[4] = 0
	copy(packet_out^[5:], section^[:])
	return nil
}

ts_tables_pat :: proc(tables: ^Ts_Tables, cc: ^u8, packet_out: ^Ts_Raw_Packet, allocator := context.allocator) -> Error {
	section_value, aerr := make([dynamic]byte, 0, 16, allocator)
	if aerr != nil {
		return aerr
	}
	defer destroy_dynamic(&section_value)
	if err := safe_append_slice(&section_value, []byte{0x00, 0, 0, 0x00, 0x01, 0xc1, 0x00, 0x00}); err != nil {
		return err
	}
	if err := put_u16_be(&section_value, tables.program); err != nil {
		return err
	}
	if err := put_u16_be(&section_value, 0xe000 | tables.pmt_pid); err != nil {
		return err
	}
	return ts_section_packet(TS_PAT_PID, &section_value, cc, packet_out)
}

ts_tables_pmt :: proc(tables: ^Ts_Tables, cc: ^u8, packet_out: ^Ts_Raw_Packet, allocator := context.allocator) -> Error {
	section_value, aerr := make([dynamic]byte, 0, 64, allocator)
	if aerr != nil {
		return aerr
	}
	defer destroy_dynamic(&section_value)
	if err := safe_append_slice(&section_value, []byte{0x02, 0, 0}); err != nil {
		return err
	}
	if err := put_u16_be(&section_value, tables.program); err != nil {
		return err
	}
	if err := safe_append_slice(&section_value, []byte{0xc1, 0x00, 0x00}); err != nil {
		return err
	}
	if err := put_u16_be(&section_value, 0xe000 | tables.pcr_pid); err != nil {
		return err
	}
	if err := safe_append_slice(&section_value, []byte{0xf0, 0x00}); err != nil {
		return err
	}
	for stream_row in tables.streams {
		if err := put_u8(&section_value, stream_row.stream_type); err != nil {
			return err
		}
		if err := put_u16_be(&section_value, 0xe000 | stream_row.pid); err != nil {
			return err
		}
		info_len, ferr := fit_u32_from_u64(u64(len(stream_row.info)))
		if ferr != nil {
			return ferr
		}
		if info_len > 0x3ff {
			return Mux_Error.Does_Not_Fit
		}
		if err := put_u16_be(&section_value, 0xf000 | u16(info_len)); err != nil {
			return err
		}
		if err := safe_append_slice(&section_value, stream_row.info); err != nil {
			return err
		}
	}
	return ts_section_packet(tables.pmt_pid, &section_value, cc, packet_out)
}

// ts_format_stream_type names a stream type for reports ("ts:0x1b").
ts_format_stream_type :: proc(stream_type: u8, allocator := context.allocator) -> (text: string, err: Error) {
	hex_digits := "0123456789abcdef"
	out_values, aerr := make([]byte, 7, allocator)
	if aerr != nil {
		return "", aerr
	}
	out_values[0] = 't'
	out_values[1] = 's'
	out_values[2] = ':'
	out_values[3] = '0'
	out_values[4] = 'x'
	out_values[5] = hex_digits[int(stream_type >> 4)]
	out_values[6] = hex_digits[int(stream_type & 0x0f)]
	return string(out_values), nil
}

ts_seconds_90k :: proc(ticks: i64) -> f64 {
	return f64(ticks) / 90_000.0
}

// ts_mux_report builds what tsmux wrote: (first, last, count) tuples
// for both streams in 90 kHz units (seconds in the report).
ts_mux_report :: proc(size: u64, video_stream_type: u8, audio_stream_type: u8, video_first: Maybe(i64), video_last: Maybe(i64), video_pes_count: int, audio_stats: Ts_Feed_Stats, allocator := context.allocator) -> (report: Report, err: Error) {
	video_seconds := 0.0
	if video_first != nil && video_last != nil {
		diff := saturating_sub_i64(video_last.(i64), video_first.(i64))
		if diff < 0 {
			diff = 0
		}
		video_seconds = ts_seconds_90k(diff)
	}
	audio_seconds := 0.0
	if audio_stats.first != nil && audio_stats.last != nil {
		diff := saturating_sub_i64(audio_stats.last.(i64), audio_stats.first.(i64))
		if diff < 0 {
			diff = 0
		}
		audio_seconds = ts_seconds_90k(diff)
	}
	audio_delay := 0.0
	if audio_stats.first != nil && video_first != nil {
		audio_delay = ts_seconds_90k(saturating_sub_i64(audio_stats.first.(i64), video_first.(i64)))
	}
	video_codec, verr := ts_format_stream_type(video_stream_type, allocator)
	if verr != nil {
		return {}, verr
	}
	audio_codec, aerr := ts_format_stream_type(audio_stream_type, allocator)
	if aerr != nil {
		if len(video_codec) > 0 {
			delete(video_codec, allocator)
		}
		return {}, aerr
	}
	report_tracks, terr := make([dynamic]Track_Report, 0, 2, allocator)
	if terr != nil {
		delete(video_codec, allocator)
		delete(audio_codec, allocator)
		return {}, terr
	}
	video_entry := Track_Report{
		kind = Kind.Video,
		codec = video_codec,
		samples = video_pes_count,
		seconds = video_seconds,
		delay = 0,
	}
	if aerr2 := safe_append(&report_tracks, video_entry); aerr2 != nil {
		delete(video_codec, allocator)
		delete(audio_codec, allocator)
		delete(report_tracks)
		return {}, aerr2
	}
	audio_entry := Track_Report{
		kind = Kind.Audio,
		codec = audio_codec,
		samples = audio_stats.count,
		seconds = audio_seconds,
		delay = audio_delay,
	}
	if aerr2 := safe_append(&report_tracks, audio_entry); aerr2 != nil {
		delete(video_codec, allocator)
		delete(audio_codec, allocator)
		delete(report_tracks)
		return {}, aerr2
	}
	return Report{size = size, tracks = report_tracks}, nil
}

// ts_mux is IDM's jts muxer: video and audio inputs muxed into one
// MPEG-TS at out_path. Returns what was written.
ts_mux :: proc(video: Input, audio: Input, out_path: string, progress: ^Progress_Sink, allocator := context.allocator) -> (report: Report, warnings: Mux_Warnings, err: Error) {
	program, perr := ts_probe_program(video, allocator)
	if perr != nil {
		return {}, warnings, perr
	}
	defer free_ts_program(&program, allocator)
	video_stream_type: u8 = 0
	video_pid_value: u16 = 0
	has_video := false
	dropped_pids, derr := make([dynamic]u16, 0, 4, allocator)
	if derr != nil {
		return {}, warnings, derr
	}
	defer destroy_dynamic(&dropped_pids)
	for stream_row in program.streams {
		if ts_is_audio(stream_row.stream_type) {
			if aerr := safe_append(&dropped_pids, stream_row.pid); aerr != nil {
				return {}, warnings, aerr
			}
		} else if ts_is_video(stream_row.stream_type) && !has_video {
			has_video = true
			video_stream_type = stream_row.stream_type
			video_pid_value = stream_row.pid
		}
	}
	if !has_video {
		return {}, warnings, Mux_Error.No_Stream
	}
	first_time, ferr := ts_first_pes_time(video, video_pid_value, allocator)
	if ferr != nil {
		return {}, warnings, ferr
	}
	picker, pkerr := ts_pid_picker_new(&program, allocator)
	if pkerr != nil {
		return {}, warnings, pkerr
	}
	defer ts_pid_picker_free(&picker)
	video_len, verr := input_len(video)
	if verr != nil {
		return {}, warnings, verr
	}
	audio_len, aerr := input_len(audio)
	if aerr != nil {
		return {}, warnings, aerr
	}
	total_len, add_ok := checked_add_u64(video_len, audio_len)
	if !add_ok {
		return {}, warnings, Mux_Error.Overflow
	}
	if progress != nil {
		progress_sink_set_total(progress, total_len)
	}
	feed_value, audio_stream, ferr2 := ts_audio_feed(audio, &picker, first_time, allocator)
	if ferr2 != nil {
		return {}, warnings, ferr2
	}
	defer ts_audio_feed_free(&feed_value)
	tables_streams, sterr := make([dynamic]Ts_Stream, 0, len(program.streams) + 1, allocator)
	if sterr != nil {
		if len(audio_stream.info) > 0 {
			delete(audio_stream.info, allocator)
		}
		return {}, warnings, sterr
	}
	for &stream_row in program.streams {
		if ts_is_audio(stream_row.stream_type) {
			continue
		}
		cloned_row, cerr := ts_clone_stream(&stream_row, allocator)
		if cerr != nil {
			for i in 0 ..< len(tables_streams) {
				if len(tables_streams[i].info) > 0 {
					delete(tables_streams[i].info, allocator)
				}
			}
			delete(tables_streams)
			if len(audio_stream.info) > 0 {
				delete(audio_stream.info, allocator)
			}
			return {}, warnings, cerr
		}
		if aerr2 := safe_append(&tables_streams, cloned_row); aerr2 != nil {
			if len(cloned_row.info) > 0 {
				delete(cloned_row.info, allocator)
			}
			for i in 0 ..< len(tables_streams) {
				if len(tables_streams[i].info) > 0 {
					delete(tables_streams[i].info, allocator)
				}
			}
			delete(tables_streams)
			if len(audio_stream.info) > 0 {
				delete(audio_stream.info, allocator)
			}
			return {}, warnings, aerr2
		}
	}
	if tables_append_err := safe_append(&tables_streams, audio_stream); tables_append_err != nil {
		for i in 0 ..< len(tables_streams) {
			if len(tables_streams[i].info) > 0 {
				delete(tables_streams[i].info, allocator)
			}
		}
		delete(tables_streams)
		return {}, warnings, tables_append_err
	}
	tables_value := ts_tables_new(&program, tables_streams)
	defer ts_tables_free(&tables_value, allocator)
	file_value, ferr3 := os.create(out_path)
	if ferr3 != nil {
		return {}, warnings, ferr3
	}
	defer {
		close_err := os.close(file_value)
		if err == nil && close_err != nil {
			err = close_err
		}
	}
	writer: Paced_Writer
	if perr2 := paced_new(file_value, &writer, allocator); perr2 != nil {
		return {}, warnings, perr2
	}
	defer paced_abort(&writer)
	pat_cc: u8 = 0
	pmt_cc: u8 = 0
	pat_packet: Ts_Raw_Packet
	if terr := ts_tables_pat(&tables_value, &pat_cc, &pat_packet, allocator); terr != nil {
		return {}, warnings, terr
	}
	if werr := paced_write(&writer, pat_packet[:]); werr != nil {
		return {}, warnings, werr
	}
	pmt_packet: Ts_Raw_Packet
	if terr := ts_tables_pmt(&tables_value, &pmt_cc, &pmt_packet, allocator); terr != nil {
		return {}, warnings, terr
	}
	if werr := paced_write(&writer, pmt_packet[:]); werr != nil {
		return {}, warnings, werr
	}
	packets_reader, pkerr2 := ts_packets_new(video, allocator)
	if pkerr2 != nil {
		return {}, warnings, pkerr2
	}
	defer ts_packets_close(&packets_reader)
	unwrap_value: Ts_Unwrap
	video_pes_count := 0
	video_first: Maybe(i64)
	video_last: Maybe(i64)
	last_offset: u64 = 0
	packet: Ts_Packet
	for {
		has_packet, nerr := ts_packets_next(&packets_reader, &packet)
		if nerr != nil {
			return {}, warnings, nerr
		}
		if !has_packet {
			break
		}
		packet_pid := packet.pid
		if packet_pid == TS_PAT_PID {
			if packet.pusi {
				if terr := ts_tables_pat(&tables_value, &pat_cc, &pat_packet, allocator); terr != nil {
					return {}, warnings, terr
				}
				if werr := paced_write(&writer, pat_packet[:]); werr != nil {
					return {}, warnings, werr
				}
			}
		} else if packet_pid == program.pmt_pid {
			if packet.pusi {
				if terr := ts_tables_pmt(&tables_value, &pmt_cc, &pmt_packet, allocator); terr != nil {
					return {}, warnings, terr
				}
				if werr := paced_write(&writer, pmt_packet[:]); werr != nil {
					return {}, warnings, werr
				}
			}
		} else if ts_pid_in_list(dropped_pids[:], packet_pid) || packet_pid == 0x1fff {
			// Audio of the video file (replaced) and null packets.
		} else {
			if packet_pid == video_pid_value && packet.pusi {
				if raw_time, time_ok := ts_pes_time(packet.payload); time_ok {
					raw_unwrapped := ts_unwrap(&unwrap_value, raw_time)
					if video_first == nil {
						video_first = raw_unwrapped
					}
					video_last = raw_unwrapped
					video_pes_count += 1
					if werr := ts_audio_feed_write_until(&feed_value, raw_unwrapped, &writer, allocator); werr != nil {
						return {}, warnings, werr
					}
				}
			}
			if werr := paced_write(&writer, packet.raw); werr != nil {
				return {}, warnings, werr
			}
		}
		offset_now := ts_packets_offset(&packets_reader)
		if progress != nil {
			delta_now := offset_now - last_offset
			read_now := ts_audio_feed_take_read(&feed_value)
			progress_delta, add_ok2 := checked_add_u64(delta_now, read_now)
			if !add_ok2 {
				return {}, warnings, Mux_Error.Overflow
			}
			if perr3 := progress_sink_add(progress, progress_delta); perr3 != nil {
				return {}, warnings, perr3
			}
		} else {
			_ = ts_audio_feed_take_read(&feed_value)
		}
		last_offset = offset_now
	}
	if werr := ts_audio_feed_write_until(&feed_value, max(i64), &writer, allocator); werr != nil {
		return {}, warnings, werr
	}
	if ferr4 := paced_finish(&writer); ferr4 != nil {
		return {}, warnings, ferr4
	}
	raw_size, serr2 := os.file_size(file_value)
	if serr2 != nil {
		return {}, warnings, serr2
	}
	if raw_size < 0 {
		return {}, warnings, Mux_Error.Overflow
	}
	if progress != nil {
		if report_err := progress_sink_report(progress); report_err != nil {
			return {}, warnings, report_err
		}
	}
	audio_stats := ts_audio_feed_stats(&feed_value)
	report_value, rerr := ts_mux_report(u64(raw_size), video_stream_type, audio_stream.stream_type, video_first, video_last, video_pes_count, audio_stats, allocator)
	if rerr != nil {
		return {}, warnings, rerr
	}
	return report_value, warnings, nil
}

ts_pid_in_list :: proc(pids: []u16, wanted: u16) -> bool {
	for pid_value in pids {
		if pid_value == wanted {
			return true
		}
	}
	return false
}