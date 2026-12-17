// Copy-pass cursor: yields one track's frames from a TS input, in
// order, appending each frame's bytes to the caller's buffer.

package mux

// Ts_Frame_Cursor demuxes one TS track (video or audio PID) frame by
// frame. Freed with ts_frame_cursor_free.
Ts_Frame_Cursor :: struct {
	packets: Ts_Packets,
	pid:     u16,
	pes:     Ts_Pes_Assembler,
	kind:    Kind,
	avc:     Ts_Avc_Frames,
	adts:    Ts_Adts_Frames,
	ended:   bool,
}

ts_frame_cursor_new :: proc(input: Input, source: Source, allocator := context.allocator) -> (cursor: Ts_Frame_Cursor, err: Error) {
	cursor_kind := Kind.Audio
	cursor_pid: u16 = 0
	if source.kind == Source_Kind.Ts_Video {
		cursor_kind = Kind.Video
		cursor_pid = source.pid
	} else if source.kind == Source_Kind.Ts_Audio {
		cursor_kind = Kind.Audio
		cursor_pid = source.pid
	} else {
		return {}, Mux_Error.Not_A_Ts_Track
	}
	packets_value, perr := ts_packets_new(input, allocator)
	if perr != nil {
		return {}, perr
	}
	pes_value, e1 := ts_pes_assembler_new(allocator)
	if e1 != nil {
		ts_packets_close(&packets_value)
		return {}, e1
	}
	avc_value, e2 := ts_avc_frames_new(false, allocator)
	if e2 != nil {
		ts_packets_close(&packets_value)
		ts_pes_assembler_free(&pes_value)
		return {}, e2
	}
	adts_value, e3 := ts_adts_frames_new(allocator)
	if e3 != nil {
		ts_packets_close(&packets_value)
		ts_pes_assembler_free(&pes_value)
		ts_avc_frames_free(&avc_value)
		return {}, e3
	}
	return Ts_Frame_Cursor{
		packets = packets_value,
		pid = cursor_pid,
		pes = pes_value,
		kind = cursor_kind,
		avc = avc_value,
		adts = adts_value,
	}, nil
}

ts_frame_cursor_free :: proc(cursor: ^Ts_Frame_Cursor) {
	ts_packets_close(&cursor.packets)
	ts_pes_assembler_free(&cursor.pes)
	ts_avc_frames_free(&cursor.avc)
	ts_adts_frames_free(&cursor.adts)
}

// ts_frame_cursor_next appends the next frame's bytes to out and
// returns its size. has is false at the end of the track.
ts_frame_cursor_next :: proc(cursor: ^Ts_Frame_Cursor, out: ^[dynamic]byte) -> (frame_size: int, has: bool, err: Error) {
	for {
		if cursor.kind == Kind.Audio {
			audio_frame, audio_has, aerr := ts_adts_next(&cursor.adts, out, cursor.ended)
			if aerr != nil {
				return 0, false, aerr
			}
			if audio_has {
				return audio_frame.size, true, nil
			}
		}
		if cursor.ended {
			if cursor.kind == Kind.Video {
				video_frame, video_has, verr := ts_avc_flush(&cursor.avc, out)
				if verr != nil {
					return 0, false, verr
				}
				if video_has {
					return video_frame.size, true, nil
				}
			}
			return 0, false, nil
		}
		packet: Ts_Packet
		has_packet, nerr := ts_packets_next(&cursor.packets, &packet)
		if nerr != nil {
			return 0, false, nerr
		}
		pes_value: Ts_Pes
		pes_has := false
		if has_packet {
			if packet.pid != cursor.pid {
				continue
			}
			pes_candidate, pes_candidate_has, perr := ts_pes_assembler_push(&cursor.pes, packet.pusi, packet.payload)
			if perr != nil {
				return 0, false, perr
			}
			pes_value = pes_candidate
			pes_has = pes_candidate_has
		} else {
			cursor.ended = true
			pes_candidate, pes_candidate_has, perr := ts_pes_assembler_finish(&cursor.pes)
			if perr != nil {
				return 0, false, perr
			}
			pes_value = pes_candidate
			pes_has = pes_candidate_has
		}
		if !pes_has {
			continue
		}
		if cursor.kind == Kind.Video {
			video_frame, video_has, verr := ts_avc_push(&cursor.avc, pes_value, out)
			if verr != nil {
				return 0, false, verr
			}
			if video_has {
				return video_frame.size, true, nil
			}
		} else if cursor.kind == Kind.Audio {
			aerr := ts_adts_frames_push(&cursor.adts, pes_value.payload, pes_value.pts)
			destroy_pes(&pes_value, cursor.pes.allocator)
			if aerr != nil {
				return 0, false, aerr
			}
		} else {
			// A TS cursor is only made for audio and video PIDs.
			destroy_pes(&pes_value, cursor.pes.allocator)
			return 0, false, nil
		}
	}
}