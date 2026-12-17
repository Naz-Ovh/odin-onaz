package mux

import "core:os"
import "core:testing"

@(test)
test_crc_matches_known_pat :: proc(t: ^testing.T) {
	// PAT from an ffmpeg-made TS: program 1 -> PMT 0x1000, CRC 2AB104B2.
	pat_bytes := [12]byte{
		0x00, 0xb0, 0x0d, 0x00, 0x01, 0xc1, 0x00, 0x00, 0x00, 0x01, 0xf0, 0x00,
	}
	testing.expect_value(t, ts_crc32_mpeg(pat_bytes[:]), u32(0x2ab1_04b2))
}

@(test)
test_adts_header_round_trips :: proc(t: ^testing.T) {
	frame_bytes, ferr := make_adts_frame(33, context.allocator)
	testing.expect(t, ferr == nil, "frame failed")
	if ferr != nil {
		return
	}
	defer delete(frame_bytes)
	header_value, parsed_ok := adts_parse(frame_bytes[:])
	testing.expect(t, parsed_ok, "adts parse failed")
	rebuilt, herr := ts_adts_header(&header_value, 33)
	testing.expect(t, herr == nil, "adts header failed")
	testing.expect(t, bytes_equal(rebuilt[:], frame_bytes[:7]), "adts header mismatch")
	// A payload past the 13-bit frame length field is an error.
	_, big_err := ts_adts_header(&header_value, 8185)
	testing.expect(t, big_err == Mux_Error.Does_Not_Fit, "oversized adts header accepted")
	max_ok, max_err := ts_adts_header(&header_value, 8184)
	testing.expect(t, max_err == nil, "max adts header rejected")
	_ = max_ok
}

@(test)
test_packetises_with_stuffing :: proc(t: ^testing.T) {
	dir, dir_ok := test_temp_dir(t, "fdm-mux-pkt-")
	if !dir_ok {
		return
	}
	defer delete(dir, context.allocator)
	defer _ = os.remove_all(dir)
	path := test_join_path(t, dir, "a.aac")
	if len(path) == 0 {
		return
	}
	defer delete(path, context.allocator)
	frame_bytes, ferr := make_adts_frame(10, context.allocator)
	testing.expect(t, ferr == nil, "frame failed")
	if ferr != nil {
		return
	}
	defer delete(frame_bytes)
	testing.expect(t, test_write_file(t, path, frame_bytes[:]), "write aac failed")
	input_value, ierr := input_file(path, context.allocator)
	testing.expect(t, ierr == nil, "input failed")
	if ierr != nil {
		return
	}
	defer input_free(input_value, context.allocator)
	feed_value, aerr := ts_adts_audio_new(input_value, 0x101, 0, context.allocator)
	testing.expect(t, aerr == nil, "adts audio new failed")
	if aerr != nil {
		return
	}
	defer ts_adts_audio_free(&feed_value)
	lengths := [6]int{1, 170, 175, 176, 177, 400}
	for payload_len in lengths {
		payload_bytes, perr := make([dynamic]byte, payload_len, context.allocator)
		testing.expect(t, perr == nil, "payload alloc failed")
		if perr != nil {
			return
		}
		for i in 0 ..< payload_len {
			payload_bytes[i] = byte(i)
		}
		out_packets, oerr := make([dynamic]byte, 0, 1024, context.allocator)
		testing.expect(t, oerr == nil, "out alloc failed")
		if oerr != nil {
			delete(payload_bytes)
			return
		}
		testing.expect(t, ts_adts_packetise(&feed_value, 1234, payload_bytes[:], &out_packets) == nil, "packetise failed")
		testing.expect_value(t, len(out_packets) % TS_PACKET, 0)
		// Reassemble and compare.
		reassembled, rerr := make([dynamic]byte, 0, payload_len + 32, context.allocator)
		testing.expect(t, rerr == nil, "reassembled alloc failed")
		if rerr == nil {
			for packet_at in 0 ..< len(out_packets) - TS_PACKET + 1 {
				if packet_at % TS_PACKET != 0 {
					continue
				}
				packet_bytes := out_packets[packet_at:packet_at + TS_PACKET]
				testing.expect_value(t, packet_bytes[0], byte(TS_SYNC))
				afc := (packet_bytes[3] >> 4) & 3
				start_at := 4
				if afc & 2 != 0 {
					start_at = 5 + int(packet_bytes[4])
				}
				expect_write_ok(t, safe_append_slice(&reassembled, packet_bytes[start_at:]))
			}
			parsed_pes, parsed_ok, perr2 := ts_parse_pes(reassembled[:], context.allocator)
			testing.expect(t, perr2 == nil && parsed_ok, "reassembled pes failed")
			if perr2 == nil && parsed_ok {
				testing.expect(t, parsed_pes.pts != nil && parsed_pes.pts.(u64) == 1234, "packetised pts mismatch")
				test_expect_bytes(t, parsed_pes.payload, payload_bytes[:], "packetised payload mismatch")
				destroy_pes(&parsed_pes, context.allocator)
			}
			delete(reassembled)
		}
		delete(out_packets)
		delete(payload_bytes)
	}
}

@(test)
test_ts_mux_adts_audio_integration :: proc(t: ^testing.T) {
	// Video from the synthetic TS builder (its own audio is dropped),
	// raw ADTS audio from two made frames.
	data := test_ts_file(t, context.allocator)
	if cap(data) == 0 {
		return
	}
	defer delete(data)
	video_input, dir, ok := test_write_ts_file(t, data[:])
	if !ok {
		return
	}
	defer delete(dir, context.allocator)
	defer _ = os.remove_all(dir)
	defer input_free(video_input, context.allocator)
	audio_bytes, aerr := make([dynamic]byte, 0, 64, context.allocator)
	testing.expect(t, aerr == nil, "audio alloc failed")
	if aerr != nil {
		return
	}
	defer delete(audio_bytes)
	for _ in 0 ..< 2 {
		frame_bytes, ferr := make_adts_frame(10, context.allocator)
		if ferr != nil {
			testing.expect(t, false, "adts frame failed")
			return
		}
		expect_write_ok(t, safe_append_slice(&audio_bytes, frame_bytes[:]))
		delete(frame_bytes)
	}
	audio_path := test_join_path(t, dir, "audio.aac")
	if len(audio_path) == 0 {
		return
	}
	defer delete(audio_path, context.allocator)
	testing.expect(t, test_write_file(t, audio_path, audio_bytes[:]), "write audio failed")
	audio_input, ierr := input_file(audio_path, context.allocator)
	testing.expect(t, ierr == nil, "audio input failed")
	if ierr != nil {
		return
	}
	defer input_free(audio_input, context.allocator)
	out_path := test_join_path(t, dir, "muxed.ts")
	if len(out_path) == 0 {
		return
	}
	defer delete(out_path, context.allocator)
	report_value, _, merr := ts_mux(video_input, audio_input, out_path, nil, context.allocator)
	testing.expect(t, merr == nil, "ts_mux failed")
	if merr != nil {
		return
	}
	defer free_report(report_value, context.allocator)
	testing.expect_value(t, len(report_value.tracks), 2)
	testing.expect_value(t, report_value.tracks[0].codec, "ts:0x1b")
	testing.expect_value(t, report_value.tracks[1].codec, "ts:0x0f")
	testing.expect_value(t, report_value.tracks[1].samples, 1)
	out_input, oierr := input_file(out_path, context.allocator)
	testing.expect(t, oierr == nil, "output input failed")
	if oierr != nil {
		return
	}
	defer input_free(out_input, context.allocator)
	program, perr := ts_probe_program(out_input, context.allocator)
	testing.expect(t, perr == nil, "output probe failed")
	if perr == nil {
		defer free_ts_program(&program, context.allocator)
		testing.expect_value(t, len(program.streams), 2)
		for stream_row in program.streams {
			if stream_row.stream_type == TS_STREAM_AAC {
				// 0x101 was the dropped audio PID, so the picker
				// moves the new audio to the first free PID.
				testing.expect_value(t, stream_row.pid, u16(0x102))
			}
		}
	}
	want_kinds := [2]Kind{Kind.Video, Kind.Audio}
	out_tracks, _, rerr := ts_read_with(out_input, 0, want_kinds[:], nil, context.allocator)
	testing.expect(t, rerr == nil, "output ts_read_with failed")
	if rerr == nil {
		defer free_tracks(out_tracks, context.allocator)
		testing.expect_value(t, len(out_tracks), 2)
		if len(out_tracks) == 2 {
			testing.expect_value(t, len(out_tracks[0].samples), 1)
			testing.expect_value(t, len(out_tracks[1].samples), 2)
		}
	}
}