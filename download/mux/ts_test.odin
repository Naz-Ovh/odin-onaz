package mux

import "core:os"
import "core:testing"

test_encode_ts_time :: proc(prefix: u8, value: u64) -> [5]byte {
	return [5]byte{
		prefix << 4 | (byte(value >> 29) & 0x0e) | 1,
		byte(value >> 22),
		(byte(value >> 14) & 0xff) | 1,
		byte(value >> 7),
		(byte(value) << 1) | 1,
	}
}

@(test)
test_decodes_pes_timestamps :: proc(t: ^testing.T) {
	// PTS 0x1_2345_6789 & DTS 90000 encoded per ISO 13818-1.
	pes_bytes, aerr := make([dynamic]byte, 0, 32, context.allocator)
	testing.expect(t, aerr == nil, "alloc failed")
	if aerr != nil {
		return
	}
	defer delete(pes_bytes)
	expect_write_ok(t, safe_append_slice(&pes_bytes, []byte{0, 0, 1, 0xe0, 0, 0, 0x80, 0xc0, 10}))
	pts_bytes := test_encode_ts_time(3, 0x1_2345_6789)
	expect_write_ok(t, safe_append_slice(&pes_bytes, pts_bytes[:]))
	dts_bytes := test_encode_ts_time(1, 90000)
	expect_write_ok(t, safe_append_slice(&pes_bytes, dts_bytes[:]))
	expect_write_ok(t, safe_append_slice(&pes_bytes, []byte{0, 0, 0, 1, 9, 0xf0}))
	parsed_pes, ok, err := ts_parse_pes(pes_bytes[:], context.allocator)
	testing.expect(t, err == nil && ok, "pes parse failed")
	if err != nil || !ok {
		return
	}
	defer destroy_pes(&parsed_pes, context.allocator)
	testing.expect(t, parsed_pes.pts != nil && parsed_pes.pts.(u64) == 0x1_2345_6789, "pts mismatch")
	testing.expect(t, parsed_pes.dts != nil && parsed_pes.dts.(u64) == 90000, "dts mismatch")
	test_expect_bytes(t, parsed_pes.payload, []byte{0, 0, 0, 1, 9, 0xf0}, "pes payload mismatch")
}

test_make_ts_pes :: proc(t: ^testing.T, pts_maybe: Maybe(u64), dts_maybe: Maybe(u64), payload: []byte, allocator := context.allocator) -> Ts_Pes {
	copied, cerr := copy_bytes(payload, allocator)
	testing.expect(t, cerr == nil, "pes payload copy failed")
	result := Ts_Pes{pts = pts_maybe, dts = dts_maybe, payload = copied}
	return result
}

@(test)
test_access_unit_tail_in_next_pes_stays_with_its_frame :: proc(t: ^testing.T) {
	frames, ferr := ts_avc_frames_new(false, context.allocator)
	testing.expect(t, ferr == nil, "avc frames failed")
	if ferr != nil {
		return
	}
	defer ts_avc_frames_free(&frames)
	// Frame 1: AUD + IDR whose last 3 bytes travel in the next PES.
	first_pes := test_make_ts_pes(t, u64(0), nil, []byte{0, 0, 0, 1, 9, 0x10, 0, 0, 0, 1, 0x65, 1, 2}, context.allocator)
	_, first_has, first_err := ts_avc_push(&frames, first_pes, nil)
	testing.expect(t, first_err == nil && !first_has, "first push should not complete a frame")
	out_bytes, oerr := make([dynamic]byte, 0, 32, context.allocator)
	testing.expect(t, oerr == nil, "out alloc failed")
	if oerr != nil {
		return
	}
	defer delete(out_bytes)
	second_pes := test_make_ts_pes(t, u64(3000), nil, []byte{3, 4, 5, 0, 0, 0, 1, 9, 0x30, 0, 0, 1, 0x41, 7}, context.allocator)
	frame_one, frame_one_has, ferr2 := ts_avc_push(&frames, second_pes, &out_bytes)
	testing.expect(t, ferr2 == nil && frame_one_has, "second push should complete frame one")
	testing.expect(t, frame_one.sync, "frame one should be sync")
	test_expect_bytes(t, out_bytes[:], []byte{0, 0, 0, 6, 0x65, 1, 2, 3, 4, 5}, "frame one bytes mismatch")
	frame_two, frame_two_has, ferr3 := ts_avc_flush(&frames, nil)
	testing.expect(t, ferr3 == nil && frame_two_has, "flush should yield frame two")
	testing.expect_value(t, frame_two.pts, i64(3000))
	testing.expect_value(t, frame_two.size, 6)
	testing.expect(t, !frame_two.sync, "frame two should not be sync")
}

@(test)
test_unwraps_33_bit_timestamps :: proc(t: ^testing.T) {
	unwrap: Ts_Unwrap
	testing.expect_value(t, ts_unwrap(&unwrap, (1 << 33) - 100), i64((1 << 33) - 100))
	testing.expect_value(t, ts_unwrap(&unwrap, 50), i64((1 << 33) + 50))
	testing.expect_value(t, ts_unwrap(&unwrap, (1 << 33) - 10), i64((1 << 33) - 10))
}

@(test)
test_adts_frames_cross_pes_boundaries :: proc(t: ^testing.T) {
	frame_a, aerr := make_adts_frame(10, context.allocator)
	testing.expect(t, aerr == nil, "frame a failed")
	if aerr != nil {
		return
	}
	defer delete(frame_a)
	frame_b, berr := make_adts_frame(20, context.allocator)
	testing.expect(t, berr == nil, "frame b failed")
	if berr != nil {
		return
	}
	defer delete(frame_b)
	stream_bytes, serr := make([dynamic]byte, 0, len(frame_a) + len(frame_b), context.allocator)
	testing.expect(t, serr == nil, "stream alloc failed")
	if serr != nil {
		return
	}
	defer delete(stream_bytes)
	expect_write_ok(t, safe_append_slice(&stream_bytes, frame_a[:]))
	expect_write_ok(t, safe_append_slice(&stream_bytes, frame_b[:]))
	frames, ferr := ts_adts_frames_new(context.allocator)
	testing.expect(t, ferr == nil, "adts frames failed")
	if ferr != nil {
		return
	}
	defer ts_adts_frames_free(&frames)
	// First PES carries frame a and half of b; second PES the rest.
	expect_write_ok(t, ts_adts_frames_push(&frames, stream_bytes[:len(frame_a) + 5], u64(90_000)))
	out_bytes, oerr := make([dynamic]byte, 0, 64, context.allocator)
	testing.expect(t, oerr == nil, "out alloc failed")
	if oerr != nil {
		return
	}
	defer delete(out_bytes)
	frame_one, has_one, err1 := ts_adts_next(&frames, &out_bytes, false)
	testing.expect(t, err1 == nil && has_one, "first audio frame missing")
	testing.expect_value(t, frame_one.size, 10)
	testing.expect(t, frame_one.time != nil && frame_one.time.(i64) == 90_000, "first frame time mismatch")
	_, has_none, err_none := ts_adts_next(&frames, &out_bytes, false)
	testing.expect(t, err_none == nil && !has_none, "incomplete second frame yielded early")
	expect_write_ok(t, ts_adts_frames_push(&frames, stream_bytes[len(frame_a) + 5:], u64(200_000)))
	frame_two, has_two, err2 := ts_adts_next(&frames, &out_bytes, true)
	testing.expect(t, err2 == nil && has_two, "second audio frame missing")
	// Started in the first PES: previous time + one frame (1024 @ 44.1k).
	expected_time := i64(90_000 + 1024 * 90_000 / 44_100)
	testing.expect(t, frame_two.time != nil && frame_two.time.(i64) == expected_time, "second frame time mismatch")
	testing.expect_value(t, len(out_bytes), 30)
}

@(test)
test_parses_pat_and_pmt :: proc(t: ^testing.T) {
	pat_section := [16]byte{
		0x00, 0xb0, 0x0d, 0x00, 0x01, 0xc1, 0x00, 0x00, 0x00, 0x01, 0xf0, 0x00, 0x10, 0x00, 0, 0,
	}
	entries, err := ts_parse_pat(pat_section[:], context.allocator)
	testing.expect(t, err == nil, "pat parse failed")
	if err == nil {
		defer delete(entries)
		testing.expect_value(t, len(entries), 1)
		if len(entries) == 1 {
			testing.expect_value(t, entries[0].program, u16(1))
			testing.expect_value(t, entries[0].pmt_pid, u16(0x1000))
		}
	}
	pmt_section := [26]byte{
		0x02, 0xb0, 0x17, 0x00, 0x01, 0xc1, 0x00, 0x00, 0xe1, 0x00, 0xf0, 0x00, 0x1b, 0xe1, 0x00,
		0xf0, 0x00, 0x0f, 0xe1, 0x01, 0xf0, 0x00, 0, 0, 0, 0,
	}
	pcr_pid, streams, pmt_ok, perr := ts_parse_pmt(pmt_section[:], context.allocator)
	testing.expect(t, perr == nil && pmt_ok, "pmt parse failed")
	if perr == nil && pmt_ok {
		program_value := Ts_Program{streams = streams}
		defer free_ts_program(&program_value, context.allocator)
		testing.expect_value(t, pcr_pid, u16(0x100))
		testing.expect_value(t, len(streams), 2)
		if len(streams) == 2 {
			testing.expect_value(t, streams[0].stream_type, u8(0x1b))
			testing.expect_value(t, streams[0].pid, u16(0x100))
			testing.expect_value(t, streams[1].stream_type, u8(0x0f))
			testing.expect_value(t, streams[1].pid, u16(0x101))
		}
	}
}

// --- TS file builder for integration and malformed tests ---

test_append_ts_packets :: proc(t: ^testing.T, out: ^[dynamic]byte, pid: u16, payload: []byte) {
	offset := 0
	continuity: u8 = 0
	first_packet := true
	for offset < len(payload) || first_packet {
		chunk_len := min(184, len(payload) - offset)
		packet_bytes: [TS_PACKET]byte
		for i in 4 ..< TS_PACKET {
			packet_bytes[i] = 0xff
		}
		packet_bytes[0] = TS_SYNC
		pusi_bit: u8 = 0
		if first_packet {
			pusi_bit = 0x40
		}
		packet_bytes[1] = pusi_bit | byte((pid >> 8) & 0x1f)
		packet_bytes[2] = byte(pid)
		packet_bytes[3] = 0x10 | continuity
		copy(packet_bytes[4:4 + chunk_len], payload[offset:offset + chunk_len])
		expect_write_ok(t, safe_append_slice(out, packet_bytes[:]))
		offset += chunk_len
		continuity = (continuity + 1) & 0x0f
		first_packet = false
		if chunk_len == 0 {
			break
		}
	}
}

test_make_pes_bytes :: proc(t: ^testing.T, pts_value: u64, dts_maybe: Maybe(u64), payload: []byte, allocator := context.allocator) -> [dynamic]byte {
	out_bytes, aerr := make([dynamic]byte, 0, 20 + len(payload), allocator)
	testing.expect(t, aerr == nil, "pes alloc failed")
	if aerr != nil {
		return {}
	}
	expect_write_ok(t, safe_append_slice(&out_bytes, []byte{0, 0, 1, 0xe0, 0, 0}))
	if dts_maybe != nil {
		expect_write_ok(t, safe_append_slice(&out_bytes, []byte{0x80, 0xc0, 10}))
		pts_bytes := test_encode_ts_time(3, pts_value)
		expect_write_ok(t, safe_append_slice(&out_bytes, pts_bytes[:]))
		dts_bytes := test_encode_ts_time(1, dts_maybe.(u64))
		expect_write_ok(t, safe_append_slice(&out_bytes, dts_bytes[:]))
	} else {
		expect_write_ok(t, safe_append_slice(&out_bytes, []byte{0x80, 0x80, 5}))
		pts_bytes := test_encode_ts_time(2, pts_value)
		expect_write_ok(t, safe_append_slice(&out_bytes, pts_bytes[:]))
	}
	expect_write_ok(t, safe_append_slice(&out_bytes, payload))
	// Declared PES_packet_length (bytes after the length field) so
	// packet stuffing after this PES is not absorbed into it.
	declared := u32(len(out_bytes) - 6)
	testing.expect(t, u64(declared) <= u64(max(u16)), "test pes too large")
	out_bytes[4] = byte(declared >> 8)
	out_bytes[5] = byte(declared)
	return out_bytes
}

test_ts_file :: proc(t: ^testing.T, allocator := context.allocator) -> [dynamic]byte {
	out_bytes, aerr := make([dynamic]byte, 0, 4096, allocator)
	testing.expect(t, aerr == nil, "ts alloc failed")
	if aerr != nil {
		return {}
	}
	pat_section := [16]byte{
		0x00, 0xb0, 0x0d, 0x00, 0x01, 0xc1, 0x00, 0x00, 0x00, 0x01, 0xf0, 0x00, 0x10, 0x00, 0, 0,
	}
	pat_payload, perr := make([dynamic]byte, 0, 32, allocator)
	testing.expect(t, perr == nil, "pat payload alloc failed")
	if perr == nil {
		defer delete(pat_payload)
		expect_write_ok(t, safe_append(&pat_payload, byte(0)))
		expect_write_ok(t, safe_append_slice(&pat_payload, pat_section[:]))
		test_append_ts_packets(t, &out_bytes, 0, pat_payload[:])
	}
	pmt_section := [26]byte{
		0x02, 0xb0, 0x17, 0x00, 0x01, 0xc1, 0x00, 0x00, 0xe1, 0x00, 0xf0, 0x00, 0x1b, 0xe1, 0x00,
		0xf0, 0x00, 0x0f, 0xe1, 0x01, 0xf0, 0x00, 0, 0, 0, 0,
	}
	pmt_payload, merr := make([dynamic]byte, 0, 32, allocator)
	testing.expect(t, merr == nil, "pmt payload alloc failed")
	if merr == nil {
		defer delete(pmt_payload)
		expect_write_ok(t, safe_append(&pmt_payload, byte(0)))
		expect_write_ok(t, safe_append_slice(&pmt_payload, pmt_section[:]))
		test_append_ts_packets(t, &out_bytes, 0x1000, pmt_payload[:])
	}
	// One video access unit: SPS + PPS + IDR, Annex B framed.
	sps_bytes := test_sps_320x240()
	au_bytes, aerr2 := make([dynamic]byte, 0, 64, allocator)
	testing.expect(t, aerr2 == nil, "au alloc failed")
	if aerr2 == nil {
		defer delete(au_bytes)
		expect_write_ok(t, safe_append_slice(&au_bytes, []byte{0, 0, 0, 1}))
		expect_write_ok(t, safe_append_slice(&au_bytes, sps_bytes[:]))
		expect_write_ok(t, safe_append_slice(&au_bytes, []byte{0, 0, 0, 1}))
		expect_write_ok(t, safe_append_slice(&au_bytes, []byte{0x68, 0xeb, 0xe3, 0xcb, 0x22, 0xc0}))
		expect_write_ok(t, safe_append_slice(&au_bytes, []byte{0, 0, 0, 1, 0x65, 1, 2, 3}))
		video_pes := test_make_pes_bytes(t, 0, u64(0), au_bytes[:], allocator)
		if cap(video_pes) > 0 {
			defer delete(video_pes)
			test_append_ts_packets(t, &out_bytes, 0x100, video_pes[:])
		}
	}
	// One audio PES with two small ADTS frames.
	audio_payload, aerr3 := make([dynamic]byte, 0, 64, allocator)
	testing.expect(t, aerr3 == nil, "audio payload alloc failed")
	if aerr3 == nil {
		defer delete(audio_payload)
		for _ in 0 ..< 2 {
			frame_bytes, ferr := make_adts_frame(10, allocator)
			testing.expect(t, ferr == nil, "adts frame failed")
			if ferr == nil {
				expect_write_ok(t, safe_append_slice(&audio_payload, frame_bytes[:]))
				delete(frame_bytes)
			}
		}
		audio_pes := test_make_pes_bytes(t, 0, nil, audio_payload[:], allocator)
		if cap(audio_pes) > 0 {
			defer delete(audio_pes)
			test_append_ts_packets(t, &out_bytes, 0x101, audio_pes[:])
		}
	}
	return out_bytes
}

test_write_ts_file :: proc(t: ^testing.T, data: []byte) -> (input: Input, dir: string, ok: bool) {
	dir_value, dir_ok := test_temp_dir(t, "fdm-mux-ts-")
	if !dir_ok {
		return {}, "", false
	}
	path := test_join_path(t, dir_value, "in.ts")
	if len(path) == 0 {
		delete(dir_value, context.allocator)
		return {}, "", false
	}
	defer delete(path, context.allocator)
	if !test_write_file(t, path, data) {
		delete(dir_value, context.allocator)
		return {}, "", false
	}
	input_value, ierr := input_file(path, context.allocator)
	testing.expect(t, ierr == nil, "ts input failed")
	if ierr != nil {
		delete(dir_value, context.allocator)
		return {}, "", false
	}
	return input_value, dir_value, true
}

@(test)
test_ts_read_index_pass :: proc(t: ^testing.T) {
	data := test_ts_file(t, context.allocator)
	if cap(data) == 0 {
		return
	}
	defer delete(data)
	input, dir, ok := test_write_ts_file(t, data[:])
	if !ok {
		return
	}
	defer delete(dir, context.allocator)
	defer _ = os.remove_all(dir)
	defer input_free(input, context.allocator)
	want := []Kind{Kind.Video, Kind.Audio}
	tracks, read_warnings, rerr := ts_read_with(input, 0, want, nil, context.allocator)
	testing.expect(t, rerr == nil, "ts_read_with failed")
	if rerr != nil {
		return
	}
	defer free_tracks(tracks, context.allocator)
	testing.expect(t, !warnings_any(&read_warnings), "clean ts file warned")
	testing.expect_value(t, len(tracks), 2)
	if len(tracks) != 2 {
		return
	}
	video_track := &tracks[0]
	testing.expect_value(t, video_track.kind, Kind.Video)
	testing.expect_value(t, video_track.timescale, u32(90_000))
	testing.expect_value(t, video_track.codec, "avc1")
	testing.expect_value(t, len(video_track.samples), 1)
	if len(video_track.samples) == 1 {
		testing.expect_value(t, video_track.samples[0].size, u32(47))
		testing.expect_value(t, video_track.samples[0].duration, u32(3000))
		testing.expect(t, video_track.samples[0].sync, "video sample not sync")
	}
	audio_track := &tracks[1]
	testing.expect_value(t, audio_track.kind, Kind.Audio)
	testing.expect_value(t, audio_track.timescale, u32(44100))
	testing.expect_value(t, audio_track.codec, "mp4a")
	testing.expect_value(t, len(audio_track.samples), 2)
	if len(audio_track.samples) == 2 {
		testing.expect_value(t, audio_track.samples[0].size, u32(10))
		testing.expect_value(t, audio_track.samples[0].duration, u32(1024))
		testing.expect_value(t, audio_track.samples[1].size, u32(10))
	}
}

@(test)
test_ts_frame_cursor_yields_frames :: proc(t: ^testing.T) {
	data := test_ts_file(t, context.allocator)
	if cap(data) == 0 {
		return
	}
	defer delete(data)
	input, dir, ok := test_write_ts_file(t, data[:])
	if !ok {
		return
	}
	defer delete(dir, context.allocator)
	defer _ = os.remove_all(dir)
	defer input_free(input, context.allocator)
	video_source := Source{kind = Source_Kind.Ts_Video, pid = 0x100}
	cursor, cerr := ts_frame_cursor_new(input, video_source, context.allocator)
	testing.expect(t, cerr == nil, "video cursor failed")
	if cerr != nil {
		return
	}
	defer ts_frame_cursor_free(&cursor)
	out_bytes, oerr := make([dynamic]byte, 0, 128, context.allocator)
	testing.expect(t, oerr == nil, "out alloc failed")
	if oerr != nil {
		return
	}
	defer delete(out_bytes)
	frame_size, has_frame, nerr := ts_frame_cursor_next(&cursor, &out_bytes)
	testing.expect(t, nerr == nil && has_frame, "video cursor frame missing")
	testing.expect_value(t, frame_size, 47)
	testing.expect_value(t, len(out_bytes), 47)
	if len(out_bytes) >= 5 {
		testing.expect_value(t, out_bytes[4], byte(0x67))
	}
	_, has_end, nerr2 := ts_frame_cursor_next(&cursor, &out_bytes)
	testing.expect(t, nerr2 == nil && !has_end, "video cursor should end")
	audio_source := Source{kind = Source_Kind.Ts_Audio, pid = 0x101}
	audio_cursor, aerr2 := ts_frame_cursor_new(input, audio_source, context.allocator)
	testing.expect(t, aerr2 == nil, "audio cursor failed")
	if aerr2 != nil {
		return
	}
	defer ts_frame_cursor_free(&audio_cursor)
	audio_out, aoerr := make([dynamic]byte, 0, 64, context.allocator)
	testing.expect(t, aoerr == nil, "audio out alloc failed")
	if aoerr != nil {
		return
	}
	defer delete(audio_out)
	audio_size, audio_has, aerr3 := ts_frame_cursor_next(&audio_cursor, &audio_out)
	testing.expect(t, aerr3 == nil && audio_has, "audio cursor frame missing")
	testing.expect_value(t, audio_size, 10)
	testing.expect_value(t, len(audio_out), 10)
	_, audio_has_2, aerr4 := ts_frame_cursor_next(&audio_cursor, &audio_out)
	testing.expect(t, aerr4 == nil && audio_has_2, "second audio frame missing")
	testing.expect_value(t, len(audio_out), 20)
	_, audio_end, aerr5 := ts_frame_cursor_next(&audio_cursor, &audio_out)
	testing.expect(t, aerr5 == nil && !audio_end, "audio cursor should end")
}

@(test)
test_ts_bad_sync_resync :: proc(t: ^testing.T) {
	data := test_ts_file(t, context.allocator)
	if cap(data) == 0 {
		return
	}
	defer delete(data)
	combined, aerr := make([dynamic]byte, 0, len(data) + 3, context.allocator)
	testing.expect(t, aerr == nil, "combined alloc failed")
	if aerr != nil {
		return
	}
	defer delete(combined)
	expect_write_ok(t, safe_append_slice(&combined, []byte{1, 2, 3}))
	expect_write_ok(t, safe_append_slice(&combined, data[:]))
	input, dir, ok := test_write_ts_file(t, combined[:])
	if !ok {
		return
	}
	defer delete(dir, context.allocator)
	defer _ = os.remove_all(dir)
	defer input_free(input, context.allocator)
	program, perr := ts_probe_program(input, context.allocator)
	testing.expect(t, perr == nil, "probe after garbage failed")
	if perr == nil {
		defer free_ts_program(&program, context.allocator)
		testing.expect_value(t, program.number, u16(1))
		testing.expect_value(t, program.pmt_pid, u16(0x1000))
	}
}

@(test)
test_ts_continuity_breaks_ignored :: proc(t: ^testing.T) {
	data := test_ts_file(t, context.allocator)
	if cap(data) == 0 {
		return
	}
	defer delete(data)
	// Rust does not check continuity counters: scribble every video
	// packet's counter to 15 and expect the same index result.
	for offset in 0 ..< len(data) - TS_PACKET + 1 {
		if offset % TS_PACKET != 0 {
			continue
		}
		if data[offset] != TS_SYNC {
			continue
		}
		pid_value := (int(data[offset + 1] & 0x1f) << 8) | int(data[offset + 2])
		if pid_value == 0x100 {
			data[offset + 3] = (data[offset + 3] & 0xf0) | 0x0f
		}
	}
	input, dir, ok := test_write_ts_file(t, data[:])
	if !ok {
		return
	}
	defer delete(dir, context.allocator)
	defer _ = os.remove_all(dir)
	defer input_free(input, context.allocator)
	want := []Kind{Kind.Video}
	tracks, _, rerr := ts_read_with(input, 0, want, nil, context.allocator)
	testing.expect(t, rerr == nil, "ts_read_with continuity failed")
	if rerr == nil {
		defer free_tracks(tracks, context.allocator)
		testing.expect_value(t, len(tracks), 1)
		if len(tracks) == 1 {
			testing.expect_value(t, len(tracks[0].samples), 1)
		}
	}
}

@(test)
test_ts_pes_length_past_payload :: proc(t: ^testing.T) {
	// Declared length 6 (header only) truncates the payload away.
	short_declared := []byte{0, 0, 1, 0xe0, 0, 6, 0x80, 0x00, 3, 0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0xff}
	parsed_pes, ok, err := ts_parse_pes(short_declared, context.allocator)
	testing.expect(t, err == nil && ok, "short declared pes failed")
	if err == nil && ok {
		defer destroy_pes(&parsed_pes, context.allocator)
		testing.expect_value(t, len(parsed_pes.payload), 0)
	}
	// Header length past the declared end is malformed.
	bad_header := []byte{0, 0, 1, 0xe0, 0, 4, 0x80, 0xff, 0xaa, 0xbb}
	_, bad_ok, bad_err := ts_parse_pes(bad_header, context.allocator)
	testing.expect(t, bad_err == nil && !bad_ok, "oversized pes header accepted")
	// Truncated headers and bad prefixes are malformed.
	_, short_ok, _ := ts_parse_pes([]byte{0, 0, 1}, context.allocator)
	testing.expect(t, !short_ok, "short pes accepted")
	_, prefix_ok, _ := ts_parse_pes([]byte{1, 2, 3, 4, 5, 6, 7, 8, 9}, context.allocator)
	testing.expect(t, !prefix_ok, "bad prefix pes accepted")
	// Declared length cuts trailing bytes (Rust behaviour).
	cut_data := []byte{0, 0, 1, 0xe0, 0, 9, 0x80, 0, 2, 9, 9, 9}
	// Declared end (6 + 9 = 15) is past the 12-byte input, so end is
	// the input length; header is 11 bytes, leaving one payload byte.
	cut_pes, cut_ok, cut_err := ts_parse_pes(cut_data, context.allocator)
	testing.expect(t, cut_err == nil && cut_ok, "cut pes failed")
	if cut_err == nil && cut_ok {
		defer destroy_pes(&cut_pes, context.allocator)
		testing.expect_value(t, len(cut_pes.payload), 1)
	}
}

@(test)
test_ts_truncated_frames :: proc(t: ^testing.T) {
	// Raw ADTS: one complete frame, then a truncated second frame.
	frame_bytes, ferr := make_adts_frame(10, context.allocator)
	testing.expect(t, ferr == nil, "adts frame failed")
	if ferr != nil {
		return
	}
	defer delete(frame_bytes)
	truncated, terr := make([dynamic]byte, 0, len(frame_bytes) + 7, context.allocator)
	testing.expect(t, terr == nil, "alloc failed")
	if terr != nil {
		return
	}
	defer delete(truncated)
	expect_write_ok(t, safe_append_slice(&truncated, frame_bytes[:]))
	expect_write_ok(t, safe_append_slice(&truncated, frame_bytes[:7]))
	input, dir, ok := test_write_ts_file(t, truncated[:])
	if !ok {
		return
	}
	defer delete(dir, context.allocator)
	defer _ = os.remove_all(dir)
	defer input_free(input, context.allocator)
	track, _, rerr := ts_read_adts(input, 0, context.allocator)
	testing.expect(t, rerr == nil, "raw adts truncated failed")
	if rerr == nil {
		defer free_one_track(track, context.allocator)
		testing.expect_value(t, len(track.samples), 1)
	}
	// A partial TS packet at the end is dropped by the packet reader.
	data := test_ts_file(t, context.allocator)
	if cap(data) == 0 {
		return
	}
	defer delete(data)
	packets, perr := ts_packets_new(input, context.allocator)
	testing.expect(t, perr == nil, "packets new failed")
	if perr == nil {
		defer ts_packets_close(&packets)
		packet: Ts_Packet
		count := 0
		for {
			has_packet, nerr := ts_packets_next(&packets, &packet)
			testing.expect(t, nerr == nil, "packet read failed")
			if nerr != nil || !has_packet {
				break
			}
			count += 1
		}
		// The raw ADTS file is not TS: resync finds no sync byte, so
		// no packets are yielded from it at all.
		testing.expect_value(t, count, 0)
	}
	// Cutting the last 100 bytes of a TS file drops the partial last
	// (audio) packet; the video track still indexes.
	cut_input, cut_dir, cut_ok := test_write_ts_file(t, data[:len(data) - 100])
	if cut_ok {
		defer delete(cut_dir, context.allocator)
		defer _ = os.remove_all(cut_dir)
		defer input_free(cut_input, context.allocator)
		want := []Kind{Kind.Video, Kind.Audio}
		cut_tracks, _, cut_err := ts_read_with(cut_input, 0, want, nil, context.allocator)
		testing.expect(t, cut_err == nil, "cut ts_read_with failed")
		if cut_err == nil {
			defer free_tracks(cut_tracks, context.allocator)
			testing.expect_value(t, len(cut_tracks), 1)
			if len(cut_tracks) == 1 {
				testing.expect_value(t, cut_tracks[0].kind, Kind.Video)
			}
		}
		// No program in a zeroed file.
		zero_input, zero_dir, zero_ok := test_write_ts_file(t, []byte{0, 0, 0, 0, 0, 0, 0, 0, 0, 0})
		if zero_ok {
			defer delete(zero_dir, context.allocator)
			defer _ = os.remove_all(zero_dir)
			defer input_free(zero_input, context.allocator)
			_, probe_err := ts_probe_program(zero_input, context.allocator)
			testing.expect(t, probe_err == Mux_Error.No_Program, "expected no program")
		}
	}
}