// Feeding segments into the streaming converter: in-memory packet
// iteration, PES/frame building per batch, batch writing, and the
// per-segment journal/table updates, then checkpointing.

package mux

// ts_segment_packets iterates one in-memory segment's packets.
Ts_Segment_Packets :: struct {
	data: []byte,
	at:   int,
}

ts_segment_packets_next :: proc(packets: ^Ts_Segment_Packets, packet_out: ^Ts_Packet) -> bool {
	for {
		if packets.at + TS_PACKET > len(packets.data) {
			return false
		}
		packet_bytes := packets.data[packets.at:packets.at + TS_PACKET]
		if packet_bytes[0] != TS_SYNC {
			skip_found := -1
			for i in 1 ..< TS_PACKET {
				if packet_bytes[i] == TS_SYNC {
					skip_found = i - 1
					break
				}
			}
			if skip_found < 0 {
				packets.at += TS_PACKET
			} else {
				packets.at += 1 + skip_found
			}
			continue
		}
		packets.at += TS_PACKET
		if packet_bytes[1] & 0x80 != 0 {
			continue
		}
		pid_value := ((u16(packet_bytes[1]) & 0x1f) << 8) | u16(packet_bytes[2])
		pusi_value := packet_bytes[1] & 0x40 != 0
		afc := (packet_bytes[3] >> 4) & 3
		start := 4
		if afc & 2 != 0 {
			start += 1 + int(packet_bytes[4])
		}
		payload: []byte = []byte{}
		if afc & 1 != 0 && start < TS_PACKET {
			payload = packet_bytes[start:]
		}
		packet_out^ = Ts_Packet{
			raw = packet_bytes,
			pos = u64(packets.at - TS_PACKET),
			pid = pid_value,
			pusi = pusi_value,
			payload = payload,
		}
		return true
	}
}

ts_stream_find_program :: proc(data: []byte, allocator := context.allocator) -> (program: Ts_Program, err: Error) {
	packets_value := Ts_Segment_Packets{data = data}
	pmt_ref: Maybe(Pat_Entry)
	packet: Ts_Packet
	for ts_segment_packets_next(&packets_value, &packet) {
		if !packet.pusi {
			continue
		}
		if packet.pid == 0 && pmt_ref == nil {
			section_bytes, section_ok := ts_section(packet.payload)
			if !section_ok {
				continue
			}
			entries, aerr := ts_parse_pat(section_bytes, allocator)
			if aerr != nil {
				return {}, aerr
			}
			if len(entries) > 0 {
				pmt_ref = entries[0]
			}
			delete(entries)
		} else if pmt_ref != nil && packet.pid == pmt_ref.(Pat_Entry).pmt_pid {
			section_bytes, section_ok := ts_section(packet.payload)
			if !section_ok {
				continue
			}
			pcr_pid, streams, pmt_ok, perr := ts_parse_pmt(section_bytes, allocator)
			if perr != nil {
				return {}, perr
			}
			if !pmt_ok {
				continue
			}
			ref := pmt_ref.(Pat_Entry)
			return Ts_Program{number = ref.program, pmt_pid = ref.pmt_pid, pcr_pid = pcr_pid, streams = streams}, nil
		}
	}
	return {}, Mux_Error.No_Program
}

ts_stream_video_pes :: proc(conv: ^Ts_To_Mp4, pes: Ts_Pes, batch: ^Ts_Stream_Batch) -> Error {
	at_value := len(batch.video)
	frame_value, frame_has, ferr := ts_avc_push(&conv.state.avc, pes, &batch.video)
	if ferr != nil {
		return ferr
	}
	if frame_has {
		entry := Ts_Vframe_At{frame = frame_value, at = at_value}
		return safe_append(&batch.vframes, entry)
	}
	return nil
}

ts_stream_drain_audio :: proc(conv: ^Ts_To_Mp4, at_end: bool, batch: ^Ts_Stream_Batch) -> Error {
	for {
		audio_frame, has_frame, ferr := ts_adts_next(&conv.state.adts, &batch.audio, at_end)
		if ferr != nil {
			return ferr
		}
		if !has_frame {
			return nil
		}
		if conv.state.a_header == nil {
			conv.state.a_header = audio_frame.header
		}
		header := conv.state.a_header.(Adts)
		rate := i64(adts_sample_rate(&header))
		frame_time: Maybe(i64)
		if audio_frame.time != nil {
			// Saturating affects only timestamps, never byte sizes.
			frame_time = saturating_mul_i64(audio_frame.time.(i64), rate) / 90_000
		}
		frame_header := audio_frame.header
		entry := Ts_Aframe_At{
			time = frame_time,
			duration = adts_samples(&frame_header),
			size = audio_frame.size,
			at = len(batch.audio) - audio_frame.size,
		}
		if aerr := safe_append(&batch.aframes, entry); aerr != nil {
			return aerr
		}
	}
}

ts_stream_feed :: proc(conv: ^Ts_To_Mp4, data: []byte, batch: ^Ts_Stream_Batch) -> Error {
	if !conv.state.pids_set {
		return nil
	}
	video_pid := conv.state.pids.video
	audio_pid := conv.state.pids.audio
	packets_value := Ts_Segment_Packets{data = data}
	packet: Ts_Packet
	for ts_segment_packets_next(&packets_value, &packet) {
		is_video := video_pid != nil && packet.pid == video_pid.(u16)
		is_audio := audio_pid != nil && packet.pid == audio_pid.(u16)
		if is_video {
			pes_value, pes_has, perr := ts_pes_assembler_push(&conv.state.video_pes, packet.pusi, packet.payload)
			if perr != nil {
				return perr
			}
			if pes_has {
				if verr := ts_stream_video_pes(conv, pes_value, batch); verr != nil {
					return verr
				}
			}
		} else if is_audio {
			pes_value, pes_has, perr := ts_pes_assembler_push(&conv.state.audio_pes, packet.pusi, packet.payload)
			if perr != nil {
				return perr
			}
			if pes_has {
				aerr := ts_adts_frames_push(&conv.state.adts, pes_value.payload, pes_value.pts)
				destroy_pes(&pes_value, conv.allocator)
				if aerr != nil {
					return aerr
				}
				if derr := ts_stream_drain_audio(conv, false, batch); derr != nil {
					return derr
				}
			}
		}
	}
	return nil
}

ts_to_mp4_table :: proc(conv: ^Ts_To_Mp4, rec: ^Ts_Rec) -> Error {
	if rec.is_video {
		frame_value := Ts_Video_Frame{dts = rec.dts, pts = rec.pts, size = int(rec.size), sync = rec.sync}
		if perr := ts_table_push_video(&conv.video_table, &frame_value); perr != nil {
			return perr
		}
		if len(conv.video_table.samples) > 0 {
			conv.video_table.samples[len(conv.video_table.samples) - 1].pos = rec.pos
		}
		return nil
	}
	return ts_table_push_audio(&conv.audio_table, rec.time, rec.duration, int(rec.size), rec.pos)
}

// ts_stream_write_batch writes one batch (video, then audio) at the
// end of the media data, tables its frames, and journals them.
ts_stream_write_batch :: proc(conv: ^Ts_To_Mp4, batch: ^Ts_Stream_Batch) -> Error {
	video_at := conv.state.end
	audio_at, add_ok := checked_add_u64(video_at, u64(len(batch.video)))
	if !add_ok {
		return Mux_Error.Overflow
	}
	if werr := fmp4_write_at_exact(conv.file, batch.video[:], video_at); werr != nil {
		return werr
	}
	if werr := fmp4_write_at_exact(conv.file, batch.audio[:], audio_at); werr != nil {
		return werr
	}
	records, rerr := make([dynamic]byte, 0, 64, conv.allocator)
	if rerr != nil {
		return rerr
	}
	defer destroy_dynamic(&records)
	for vframe_entry in batch.vframes {
		fitted_size, ferr := fit_u32_from_u64(u64(vframe_entry.frame.size))
		if ferr != nil {
			return ferr
		}
		rec_pos, add_ok2 := checked_add_u64(video_at, u64(vframe_entry.at))
		if !add_ok2 {
			return Mux_Error.Overflow
		}
		rec := Ts_Rec{
			is_video = true,
			dts = vframe_entry.frame.dts,
			pts = vframe_entry.frame.pts,
			size = fitted_size,
			sync = vframe_entry.frame.sync,
			pos = rec_pos,
		}
		if werr := ts_rec_write(&rec, &records); werr != nil {
			return werr
		}
		if terr := ts_to_mp4_table(conv, &rec); terr != nil {
			return terr
		}
	}
	for aframe_entry in batch.aframes {
		fitted_size, ferr := fit_u32_from_u64(u64(aframe_entry.size))
		if ferr != nil {
			return ferr
		}
		rec_pos, add_ok2 := checked_add_u64(audio_at, u64(aframe_entry.at))
		if !add_ok2 {
			return Mux_Error.Overflow
		}
		rec := Ts_Rec{
			time = aframe_entry.time,
			duration = aframe_entry.duration,
			size = fitted_size,
			pos = rec_pos,
		}
		if werr := ts_rec_write(&rec, &records); werr != nil {
			return werr
		}
		if terr := ts_to_mp4_table(conv, &rec); terr != nil {
			return terr
		}
		next_bytes, add_ok3 := checked_add_u64(conv.state.a_bytes, u64(aframe_entry.size))
		if !add_ok3 {
			return Mux_Error.Overflow
		}
		conv.state.a_bytes = next_bytes
	}
	if werr := fmp4_write_at_exact(conv.journal, records[:], conv.state.journal); werr != nil {
		return werr
	}
	next_journal, add_ok4 := checked_add_u64(conv.state.journal, u64(len(records)))
	if !add_ok4 {
		return Mux_Error.Overflow
	}
	conv.state.journal = next_journal
	next_end, add_ok5 := checked_add_u64(audio_at, u64(len(batch.audio)))
	if !add_ok5 {
		return Mux_Error.Overflow
	}
	conv.state.end = next_end
	return nil
}

// ts_to_mp4_push converts the next segment. An error on the first
// segment (no program table, unsupported codecs) leaves nothing
// written beyond the fresh header: state.next stays put.
ts_to_mp4_push :: proc(conv: ^Ts_To_Mp4, segment: []byte) -> Error {
	if !conv.state.pids_set {
		program, ferr := ts_stream_find_program(segment, conv.allocator)
		if ferr != nil {
			return ferr
		}
		defer free_ts_program(&program, conv.allocator)
		want_kinds := [2]Kind{Kind.Video, Kind.Audio}
		video_pid, audio_pid, cerr := ts_choose_streams(&program, want_kinds[:])
		if cerr != nil {
			return cerr
		}
		conv.state.pids_set = true
		conv.state.pids.video = video_pid
		conv.state.pids.audio = audio_pid
	}
	batch, berr := ts_stream_batch_new(conv.allocator)
	if berr != nil {
		return berr
	}
	defer ts_stream_batch_free(&batch)
	if ferr := ts_stream_feed(conv, segment, &batch); ferr != nil {
		return ferr
	}
	if werr := ts_stream_write_batch(conv, &batch); werr != nil {
		return werr
	}
	next_value, add_ok := checked_add_u64(conv.state.next, 1)
	if !add_ok {
		return Mux_Error.Overflow
	}
	conv.state.next = next_value
	return ts_to_mp4_checkpoint(conv)
}

// ts_stream_tracks builds the finished tracks, video first. Table
// samples ownership transfers into the tracks on success.
ts_stream_tracks :: proc(conv: ^Ts_To_Mp4, allocator := context.allocator) -> (tracks: [dynamic]Track, err: Error) {
	out_values, aerr := make([dynamic]Track, 0, 2, allocator)
	if aerr != nil {
		return {}, aerr
	}
	video_pid := conv.state.pids.video
	audio_pid := conv.state.pids.audio
	if video_pid != nil && len(conv.video_table.samples) > 0 {
		video_track_value, verr := ts_video_track(0, video_pid.(u16), &conv.state.avc, &conv.video_table, conv.allocator)
		if verr != nil {
			free_tracks(out_values, allocator)
			return {}, verr
		}
		video_track_value.source = Source{kind = Source_Kind.Direct}
		if aerr2 := safe_append(&out_values, video_track_value); aerr2 != nil {
			free_one_track(video_track_value, allocator)
			free_tracks(out_values, allocator)
			return {}, aerr2
		}
	}
	if audio_pid != nil && conv.state.a_header != nil && len(conv.audio_table.samples) > 0 {
		audio_track_value, aerr2 := ts_audio_track(0, Source{kind = Source_Kind.Direct}, conv.state.a_header.(Adts), &conv.audio_table, conv.state.a_bytes, conv.allocator)
		if aerr2 != nil {
			free_tracks(out_values, allocator)
			return {}, aerr2
		}
		if aerr3 := safe_append(&out_values, audio_track_value); aerr3 != nil {
			free_one_track(audio_track_value, allocator)
			free_tracks(out_values, allocator)
			return {}, aerr3
		}
	}
	if len(out_values) == 0 {
		delete(out_values)
		return {}, Mux_Error.No_Stream
	}
	return out_values, nil
}

// ts_stream_chunks: runs of samples that follow each other in the
// output (one per segment and track), offsets relative to data start.
ts_stream_chunks :: proc(tracks: []Track, allocator := context.allocator) -> (chunks: [dynamic]Mp4_Chunk, err: Error) {
	out_values, aerr := make([dynamic]Mp4_Chunk, 0, 16, allocator)
	if aerr != nil {
		return {}, aerr
	}
	for track, track_index in tracks {
		first_index := 0
		for i in 1 ..= len(track.samples) {
			breaks := i == len(track.samples)
			if !breaks {
				previous := track.samples[i - 1]
				previous_end, add_ok := checked_add_u64(previous.pos, u64(previous.size))
				if !add_ok || previous_end != track.samples[i].pos {
					breaks = true
				}
			}
			if breaks {
				first_pos := track.samples[first_index].pos
				if first_pos < TS_STREAM_DATA_START {
					delete(out_values)
					return {}, Mux_Error.Bad_Sample_Table
				}
				new_chunk := Mp4_Chunk{
					track = track_index,
					first = first_index,
					count = i - first_index,
					offset = first_pos - TS_STREAM_DATA_START,
				}
				if aerr2 := safe_append(&out_values, new_chunk); aerr2 != nil {
					delete(out_values)
					return {}, aerr2
				}
				first_index = i
			}
		}
	}
	return out_values, nil
}

