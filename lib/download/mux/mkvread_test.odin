package mux

import "core:os"
import "core:testing"

// Synthetic WebM builders (port of mkvread/sample.rs).

test_mkv_opus_head :: proc() -> [14]byte {
	return [14]byte{'O', 'p', 'u', 's', 'H', 'e', 'a', 'd', 1, 2, 0x38, 0x01, 0x80, 0xbb}
}

test_sample_simple :: proc(t: ^testing.T, track_number: u8, relative: i16, flags: u8, payload: []byte, allocator := context.allocator) -> [dynamic]byte {
	body_value, aerr := make([dynamic]byte, 0, len(payload) + 4, allocator)
	testing.expect(t, aerr == nil, "block alloc failed")
	if aerr != nil {
		return {}
	}
	defer destroy_dynamic(&body_value)
	// NOTE: body is copied into out below before this defer runs.
	out_values, oerr := make([dynamic]byte, 0, len(payload) + 16, allocator)
	testing.expect(t, oerr == nil, "simple alloc failed")
	if oerr != nil {
		return {}
	}
	expect_write_ok(t, safe_append(&body_value, byte(0x80 | track_number)))
	expect_write_ok(t, put_i16_be(&body_value, relative))
	expect_write_ok(t, put_u8(&body_value, flags))
	expect_write_ok(t, safe_append_slice(&body_value, payload))
	expect_write_ok(t, ebml_binary(&out_values, SIMPLE_BLOCK, body_value[:]))
	return out_values
}

test_sample_group :: proc(t: ^testing.T, track_number: u8, relative: i16, payload: []byte, duration: Maybe(u64), reference: Maybe(i64), discard_padding: Maybe(i64), allocator := context.allocator) -> [dynamic]byte {
	inner, ierr := make([dynamic]byte, 0, 64, allocator)
	testing.expect(t, ierr == nil, "group alloc failed")
	if ierr != nil {
		return {}
	}
	defer destroy_dynamic(&inner)
	body_value, berr := make([dynamic]byte, 0, len(payload) + 4, allocator)
	testing.expect(t, berr == nil, "group body alloc failed")
	if berr != nil {
		return {}
	}
	expect_write_ok(t, safe_append(&body_value, byte(0x80 | track_number)))
	expect_write_ok(t, put_i16_be(&body_value, relative))
	expect_write_ok(t, put_u8(&body_value, 0))
	expect_write_ok(t, safe_append_slice(&body_value, payload))
	expect_write_ok(t, ebml_binary(&inner, BLOCK, body_value[:]))
	delete(body_value)
	if duration != nil {
		expect_write_ok(t, ebml_put_uint(&inner, BLOCK_DURATION, duration.(u64)))
	}
	if reference != nil {
		expect_write_ok(t, ebml_put_int(&inner, REFERENCE_BLOCK, reference.(i64)))
	}
	if discard_padding != nil {
		expect_write_ok(t, ebml_put_int(&inner, 0x75a2, discard_padding.(i64)))
	}
	out_values, oerr := make([dynamic]byte, 0, len(inner) + 16, allocator)
	testing.expect(t, oerr == nil, "group out alloc failed")
	if oerr != nil {
		return {}
	}
	expect_write_ok(t, ebml_binary(&out_values, BLOCK_GROUP, inner[:]))
	return out_values
}

test_sample_cluster :: proc(t: ^testing.T, time_value: u64, blocks: [][]byte, allocator := context.allocator) -> [dynamic]byte {
	inner, ierr := make([dynamic]byte, 0, 256, allocator)
	testing.expect(t, ierr == nil, "cluster alloc failed")
	if ierr != nil {
		return {}
	}
	defer destroy_dynamic(&inner)
	expect_write_ok(t, ebml_put_uint(&inner, TIMESTAMP, time_value))
	for block_bytes in blocks {
		expect_write_ok(t, safe_append_slice(&inner, block_bytes))
	}
	out_values, oerr := make([dynamic]byte, 0, len(inner) + 16, allocator)
	testing.expect(t, oerr == nil, "cluster out alloc failed")
	if oerr != nil {
		return {}
	}
	expect_write_ok(t, ebml_binary(&out_values, CLUSTER, inner[:]))
	return out_values
}

test_sample_cluster_zero :: proc(t: ^testing.T, allocator := context.allocator) -> [dynamic]byte {
	video_key := test_sample_simple(t, 1, 0, 0x80, []byte{1, 1, 1, 1, 1, 1, 1, 1, 1, 1}, allocator)
	defer delete(video_key)
	audio_key := test_sample_simple(t, 2, 0, 0x80, []byte{2, 2, 2, 2, 2}, allocator)
	defer delete(audio_key)
	video_p := test_sample_simple(t, 1, 33, 0, []byte{3, 3, 3, 3, 3, 3, 3}, allocator)
	defer delete(video_p)
	// 3 frames: sizes 3, 3, rest (2).
	audio_laced := test_sample_simple(t, 2, 20, 0x82, []byte{2, 3, 3, 4, 4, 4, 5, 5, 5, 6, 6}, allocator)
	defer delete(audio_laced)
	blocks := [][]byte{video_key[:], audio_key[:], video_p[:], audio_laced[:]}
	return test_sample_cluster(t, 0, blocks, allocator)
}

test_sample_cluster_one :: proc(t: ^testing.T, allocator := context.allocator) -> [dynamic]byte {
	audio_group := test_sample_group(t, 2, 0, []byte{6, 6, 6, 6}, u64(20), nil, i64(1_000_000), allocator)
	defer delete(audio_group)
	video_group := test_sample_group(t, 1, 1, []byte{7, 7, 7}, nil, i64(-34), nil, allocator)
	defer delete(video_group)
	blocks := [][]byte{audio_group[:], video_group[:]}
	return test_sample_cluster(t, 66, blocks, allocator)
}

test_sample_init :: proc(t: ^testing.T, scale: u64, allocator := context.allocator) -> [dynamic]byte {
	out_values, aerr := make([dynamic]byte, 0, 512, allocator)
	testing.expect(t, aerr == nil, "init alloc failed")
	if aerr != nil {
		return {}
	}
	ebml_inner, ierr := make([dynamic]byte, 0, 32, allocator)
	testing.expect(t, ierr == nil, "ebml inner alloc failed")
	if ierr != nil {
		delete(out_values)
		return {}
	}
	expect_write_ok(t, ebml_put_uint(&ebml_inner, EBML_VERSION, 1))
	expect_write_ok(t, ebml_put_string(&ebml_inner, DOC_TYPE, "webm"))
	expect_write_ok(t, ebml_binary(&out_values, EBML, ebml_inner[:]))
	delete(ebml_inner)
	expect_write_ok(t, ebml_put_id(&out_values, SEGMENT))
	expect_write_ok(t, safe_append_slice(&out_values, []byte{0x01, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff}))
	info_inner, ierr2 := make([dynamic]byte, 0, 32, allocator)
	testing.expect(t, ierr2 == nil, "info alloc failed")
	if ierr2 != nil {
		delete(out_values)
		return {}
	}
	expect_write_ok(t, ebml_put_uint(&info_inner, TIMESTAMP_SCALE, scale))
	expect_write_ok(t, ebml_put_float(&info_inner, DURATION, 100.0))
	expect_write_ok(t, ebml_binary(&out_values, INFO, info_inner[:]))
	delete(info_inner)
	tracks_inner, ierr3 := make([dynamic]byte, 0, 128, allocator)
	testing.expect(t, ierr3 == nil, "tracks alloc failed")
	if ierr3 != nil {
		delete(out_values)
		return {}
	}
	defer destroy_dynamic(&tracks_inner)
	// Video track entry.
	video_entry, verr := make([dynamic]byte, 0, 64, allocator)
	testing.expect(t, verr == nil, "video entry alloc failed")
	if verr != nil {
		delete(out_values)
		return {}
	}
	expect_write_ok(t, ebml_put_uint(&video_entry, TRACK_NUMBER, 1))
	expect_write_ok(t, ebml_put_uint(&video_entry, TRACK_UID, 77))
	expect_write_ok(t, ebml_put_uint(&video_entry, TRACK_TYPE, TRACK_TYPE_VIDEO))
	expect_write_ok(t, ebml_put_string(&video_entry, CODEC_ID, "V_VP9"))
	video_inner, verr2 := make([dynamic]byte, 0, 16, allocator)
	testing.expect(t, verr2 == nil, "video inner alloc failed")
	if verr2 != nil {
		delete(video_entry)
		delete(out_values)
		return {}
	}
	expect_write_ok(t, ebml_put_uint(&video_inner, PIXEL_WIDTH, 64))
	expect_write_ok(t, ebml_put_uint(&video_inner, PIXEL_HEIGHT, 48))
	expect_write_ok(t, ebml_binary(&video_entry, VIDEO, video_inner[:]))
	delete(video_inner)
	expect_write_ok(t, ebml_binary(&tracks_inner, TRACK_ENTRY, video_entry[:]))
	delete(video_entry)
	// Audio track entry.
	audio_entry, aerr2 := make([dynamic]byte, 0, 96, allocator)
	testing.expect(t, aerr2 == nil, "audio entry alloc failed")
	if aerr2 != nil {
		delete(out_values)
		return {}
	}
	expect_write_ok(t, ebml_put_uint(&audio_entry, TRACK_NUMBER, 2))
	expect_write_ok(t, ebml_put_uint(&audio_entry, TRACK_UID, 78))
	expect_write_ok(t, ebml_put_uint(&audio_entry, TRACK_TYPE, TRACK_TYPE_AUDIO))
	expect_write_ok(t, ebml_put_string(&audio_entry, CODEC_ID, "A_OPUS"))
	opus_head := test_mkv_opus_head()
	expect_write_ok(t, ebml_binary(&audio_entry, CODEC_PRIVATE, opus_head[:]))
	expect_write_ok(t, ebml_put_uint(&audio_entry, CODEC_DELAY, 6_500_000))
	expect_write_ok(t, ebml_put_uint(&audio_entry, SEEK_PRE_ROLL, 80_000_000))
	audio_inner, aerr3 := make([dynamic]byte, 0, 24, allocator)
	testing.expect(t, aerr3 == nil, "audio inner alloc failed")
	if aerr3 != nil {
		delete(audio_entry)
		delete(out_values)
		return {}
	}
	expect_write_ok(t, ebml_put_float(&audio_inner, SAMPLING_FREQUENCY, 48000.0))
	expect_write_ok(t, ebml_put_uint(&audio_inner, CHANNELS, 2))
	expect_write_ok(t, ebml_binary(&audio_entry, AUDIO, audio_inner[:]))
	delete(audio_inner)
	expect_write_ok(t, ebml_binary(&tracks_inner, TRACK_ENTRY, audio_entry[:]))
	delete(audio_entry)
	expect_write_ok(t, ebml_binary(&out_values, TRACKS, tracks_inner[:]))
	return out_values
}

test_sample_file :: proc(t: ^testing.T, allocator := context.allocator) -> [dynamic]byte {
	out_values := test_sample_init(t, 1_000_000, allocator)
	if cap(out_values) == 0 {
		return {}
	}
	cluster_zero := test_sample_cluster_zero(t, allocator)
	if cap(cluster_zero) > 0 {
		expect_write_ok(t, safe_append_slice(&out_values, cluster_zero[:]))
		delete(cluster_zero)
	}
	cluster_one := test_sample_cluster_one(t, allocator)
	if cap(cluster_one) > 0 {
		expect_write_ok(t, safe_append_slice(&out_values, cluster_one[:]))
		delete(cluster_one)
	}
	return out_values
}

@(test)
test_reads_blocks_lacing_and_groups :: proc(t: ^testing.T) {
	data := test_sample_file(t, context.allocator)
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
	want_kinds := [2]Kind{Kind.Video, Kind.Audio}
	tracks, _, rerr := mkv_read(input, 0, want_kinds[:], context.allocator)
	testing.expect(t, rerr == nil, "mkv_read failed")
	if rerr != nil {
		return
	}
	defer free_mkv_tracks(tracks, context.allocator)
	testing.expect_value(t, len(tracks), 2)
	if len(tracks) != 2 {
		return
	}
	video_track := &tracks[0]
	audio_track := &tracks[1]
	testing.expect_value(t, video_track.kind, Kind.Video)
	testing.expect_value(t, video_track.codec, "V_VP9")
	testing.expect_value(t, audio_track.kind, Kind.Audio)
	testing.expect_value(t, audio_track.codec, "A_OPUS")
	ms: i64 = 1_000_000
	video_times := [3]i64{0, 33 * ms, 67 * ms}
	video_keys := [3]bool{true, false, false}
	testing.expect_value(t, len(video_track.frames), 3)
	for i in 0 ..< min(3, len(video_track.frames)) {
		testing.expect_value(t, video_track.frames[i].time, video_times[i])
		testing.expect_value(t, (video_track.frames[i].flags & FRAME_KEY) != 0, video_keys[i])
	}
	testing.expect_value(t, len(video_track.extras), 0)
	audio_times := [3]i64{0, 20 * ms, 66 * ms}
	testing.expect_value(t, len(audio_track.frames), 3)
	for i in 0 ..< min(3, len(audio_track.frames)) {
		testing.expect_value(t, audio_track.frames[i].time, audio_times[i])
	}
	testing.expect(t, audio_track.lacing, "audio lacing flag missing")
	if len(audio_track.frames) >= 3 {
		testing.expect_value(t, audio_track.frames[1].flags & FRAME_LACING, u8(0x02))
		testing.expect_value(t, audio_track.frames[1].size, u32(11))
		testing.expect(t, int(audio_track.frames[1].pos) < len(data), "laced frame pos out of range")
		if int(audio_track.frames[1].pos) < len(data) {
			testing.expect_value(t, data[int(audio_track.frames[1].pos)], byte(2))
		}
		testing.expect_value(t, audio_track.frames[2].flags & (FRAME_KEY | FRAME_GROUP), u8(FRAME_KEY | FRAME_GROUP))
		extra_value, extra_found := mkv_track_extra_at(audio_track, 2)
		testing.expect(t, extra_found, "audio group extra missing")
		if extra_found {
			testing.expect(t, extra_value.duration != nil && extra_value.duration.(u64) == u64(20 * ms), "group duration mismatch")
			testing.expect(t, len(extra_value.raw) >= 2 && bytes_equal(extra_value.raw[:2], []byte{0x75, 0xa2}), "discard padding id mismatch")
		}
		testing.expect_value(t, audio_track.last_duration, 20 * ms)
		last_frame := video_track.frames[2]
		range_ok := int(last_frame.pos + u64(last_frame.size)) <= len(data)
		testing.expect(t, range_ok, "last video frame out of range")
		if range_ok {
			testing.expect(t, bytes_equal(data[int(last_frame.pos):int(last_frame.pos + u64(last_frame.size))], []byte{7, 7, 7}), "last video frame bytes mismatch")
		}
	}
	// Copied entry: CodecPrivate and CodecDelay, not TrackNumber/UID.
	entry_elements, cerr := ebml_children(audio_track.entry[:], context.allocator)
	testing.expect(t, cerr == nil, "entry parse failed")
	if cerr == nil {
		defer delete(entry_elements)
		has_codec_private := false
		has_codec_delay := false
		has_track_number := false
		has_track_uid := false
		for element in entry_elements {
			if element.id == CODEC_PRIVATE {
				has_codec_private = true
			}
			if element.id == CODEC_DELAY {
				has_codec_delay = true
			}
			if element.id == TRACK_NUMBER {
				has_track_number = true
			}
			if element.id == TRACK_UID {
				has_track_uid = true
			}
		}
		testing.expect(t, has_codec_private && has_codec_delay, "copied entry missing codec fields")
		testing.expect(t, !has_track_number && !has_track_uid, "copied entry kept number/uid")
	}
}

@(test)
test_reads_dash_parts_and_other_timestamp_scales :: proc(t: ^testing.T) {
	// init (unknown-size Segment) + one cluster per part, 100 us ticks.
	dir, dir_ok := test_temp_dir(t, "fdm-mux-mkvread-dash-")
	if !dir_ok {
		return
	}
	defer delete(dir, context.allocator)
	defer _ = os.remove_all(dir)
	part_paths, perr := make([dynamic]string, 0, 3, context.allocator)
	testing.expect(t, perr == nil, "parts alloc failed")
	if perr != nil {
		return
	}
	defer {
		for part_path in part_paths {
			if len(part_path) > 0 {
				delete(part_path, context.allocator)
			}
		}
		delete(part_paths)
	}
	init_bytes := test_sample_init(t, 100_000, context.allocator)
	if cap(init_bytes) == 0 {
		return
	}
	init_path := test_join_path(t, dir, "init.webm")
	testing.expect(t, len(init_path) > 0, "init path failed")
	testing.expect(t, test_write_file(t, init_path, init_bytes[:]), "write init failed")
	delete(init_bytes)
	expect_write_ok(t, safe_append(&part_paths, init_path))
	for cluster_index in 0 ..< 2 {
		cluster_bytes: [dynamic]byte
		if cluster_index == 0 {
			cluster_bytes = test_sample_cluster_zero(t, context.allocator)
		} else {
			cluster_bytes = test_sample_cluster_one(t, context.allocator)
		}
		if cap(cluster_bytes) == 0 {
			return
		}
		defer delete(cluster_bytes)
		name_buffer: [8]byte
		name_buffer[0] = 's'
		name_buffer[1] = 'e'
		name_buffer[2] = 'g'
		name_buffer[3] = byte('0' + cluster_index)
		name_buffer[4] = '.'
		name_buffer[5] = 'w'
		name_buffer[6] = 'e'
		name_buffer[7] = 'b'
		seg_path := test_join_path(t, dir, string(name_buffer[:]))
		testing.expect(t, len(seg_path) > 0, "seg path failed")
		testing.expect(t, test_write_file(t, seg_path, cluster_bytes[:]), "write seg failed")
		expect_write_ok(t, safe_append(&part_paths, seg_path))
	}
	input_value, ierr := input_concat(part_paths[:], context.allocator)
	testing.expect(t, ierr == nil, "concat failed")
	if ierr != nil {
		return
	}
	defer input_free(input_value, context.allocator)
	want_kinds := [1]Kind{Kind.Audio}
	tracks, _, rerr := mkv_read(input_value, 0, want_kinds[:], context.allocator)
	testing.expect(t, rerr == nil, "dash read failed")
	if rerr != nil {
		return
	}
	defer free_mkv_tracks(tracks, context.allocator)
	testing.expect_value(t, len(tracks), 1)
	if len(tracks) != 1 {
		return
	}
	expected_times := [3]i64{0, 2_000_000, 6_600_000}
	testing.expect_value(t, len(tracks[0].frames), 3)
	for i in 0 ..< min(3, len(tracks[0].frames)) {
		testing.expect_value(t, tracks[0].frames[i].time, expected_times[i])
	}
	extra_value, extra_found := mkv_track_extra_at(&tracks[0], 2)
	testing.expect(t, extra_found, "dash extra missing")
	if extra_found {
		testing.expect(t, extra_value.duration != nil && extra_value.duration.(u64) == 2_000_000, "dash extra duration mismatch")
	}
}

@(test)
test_truncated_last_block_is_dropped :: proc(t: ^testing.T) {
	data := test_sample_file(t, context.allocator)
	if cap(data) == 0 {
		return
	}
	defer delete(data)
	cut_data, cerr := make([dynamic]byte, 0, len(data) - 2, context.allocator)
	testing.expect(t, cerr == nil, "cut alloc failed")
	if cerr != nil {
		return
	}
	defer delete(cut_data)
	expect_write_ok(t, safe_append_slice(&cut_data, data[:len(data) - 2]))
	input, dir, ok := test_write_ts_file(t, cut_data[:])
	if !ok {
		return
	}
	defer delete(dir, context.allocator)
	defer _ = os.remove_all(dir)
	defer input_free(input, context.allocator)
	want_kinds := [1]Kind{Kind.Video}
	tracks, read_warnings, rerr := mkv_read(input, 0, want_kinds[:], context.allocator)
	testing.expect(t, rerr == nil, "truncated read failed")
	if rerr != nil {
		return
	}
	defer free_mkv_tracks(tracks, context.allocator)
	testing.expect_value(t, len(tracks), 1)
	if len(tracks) == 1 {
		testing.expect_value(t, len(tracks[0].frames), 2)
	}
	testing.expect_value(t, warnings_count(&read_warnings, Warning_Code.Table_Truncated), u64(1))
}

@(test)
test_encrypted_tracks_are_refused :: proc(t: ^testing.T) {
	entry_inner, ierr := make([dynamic]byte, 0, 64, context.allocator)
	testing.expect(t, ierr == nil, "entry alloc failed")
	if ierr != nil {
		return
	}
	defer destroy_dynamic(&entry_inner)
	expect_write_ok(t, ebml_put_uint(&entry_inner, TRACK_NUMBER, 1))
	expect_write_ok(t, ebml_put_uint(&entry_inner, TRACK_TYPE, 1))
	encodings_inner, eerr := make([dynamic]byte, 0, 32, context.allocator)
	testing.expect(t, eerr == nil, "encodings alloc failed")
	if eerr != nil {
		return
	}
	encoding_inner, xerr2 := make([dynamic]byte, 0, 16, context.allocator)
	testing.expect(t, xerr2 == nil, "encoding alloc failed")
	if xerr2 != nil {
		delete(encodings_inner)
		return
	}
	empty_inner, xerr3 := make([dynamic]byte, 0, 4, context.allocator)
	testing.expect(t, xerr3 == nil, "empty inner alloc failed")
	if xerr3 != nil {
		delete(encoding_inner)
		delete(encodings_inner)
		return
	}
	expect_write_ok(t, ebml_binary(&encoding_inner, CONTENT_ENCRYPTION, empty_inner[:]))
	delete(empty_inner)
	expect_write_ok(t, ebml_binary(&encodings_inner, CONTENT_ENCODING, encoding_inner[:]))
	delete(encoding_inner)
	expect_write_ok(t, ebml_binary(&entry_inner, CONTENT_ENCODINGS, encodings_inner[:]))
	delete(encodings_inner)
	outer, oerr := make([dynamic]byte, 0, 96, context.allocator)
	testing.expect(t, oerr == nil, "outer alloc failed")
	if oerr != nil {
		return
	}
	defer destroy_dynamic(&outer)
	expect_write_ok(t, ebml_binary(&outer, TRACK_ENTRY, entry_inner[:]))
	elements, cerr := ebml_children(outer[:], context.allocator)
	testing.expect(t, cerr == nil && len(elements) == 1, "entry wrap failed")
	if cerr != nil || len(elements) != 1 {
		if cerr == nil {
			delete(elements)
		}
		return
	}
	defer delete(elements)
	want_kinds := [1]Kind{Kind.Video}
	_, _, _, entry_err := mkv_parse_entry(elements[0].body, 0, want_kinds[:], context.allocator)
	testing.expect(t, entry_err == Mux_Error.Protected_Content, "expected protected content")
}

@(test)
test_mkv_malformed_inputs :: proc(t: ^testing.T) {
	// Not an EBML file at all.
	not_ebml := []byte{'h', 'e', 'l', 'l', 'o', ' ', 'w', 'o', 'r', 'l', 'd', '!', '!', '!', '!', '!'}
	input, dir, ok := test_write_ts_file(t, not_ebml)
	if ok {
		defer delete(dir, context.allocator)
		defer _ = os.remove_all(dir)
		defer input_free(input, context.allocator)
		want_kinds := [1]Kind{Kind.Video}
		_, _, rerr := mkv_read(input, 0, want_kinds[:], context.allocator)
		testing.expect(t, rerr == Mux_Error.Not_Matroska, "expected not-matroska error")
	}
	// Wrong DocType.
	data := test_sample_file(t, context.allocator)
	if cap(data) == 0 {
		return
	}
	defer delete(data)
	webm_at := test_find_bytes(data[:], []byte{'w', 'e', 'b', 'm'})
	testing.expect(t, webm_at >= 0, "webm doctype not found")
	if webm_at >= 0 {
		copy(data[webm_at:webm_at + 4], []byte{'x', 'x', 'x', 'x'})
	}
	bad_input, bad_dir, bad_ok := test_write_ts_file(t, data[:])
	if bad_ok {
		defer delete(bad_dir, context.allocator)
		defer _ = os.remove_all(bad_dir)
		defer input_free(bad_input, context.allocator)
		want_kinds := [1]Kind{Kind.Video}
		_, _, rerr := mkv_read(bad_input, 0, want_kinds[:], context.allocator)
		testing.expect(t, rerr == Mux_Error.Bad_Descriptor, "expected bad doctype")
	}
	// Truncated in the middle of Tracks: no track list survives.
	init_bytes := test_sample_init(t, 1_000_000, context.allocator)
	if cap(init_bytes) > 10 {
		cut_input, cut_dir, cut_ok := test_write_ts_file(t, init_bytes[:len(init_bytes) - 5])
		if cut_ok {
			defer delete(cut_dir, context.allocator)
			defer _ = os.remove_all(cut_dir)
			defer input_free(cut_input, context.allocator)
			want_kinds := [1]Kind{Kind.Video}
			_, cut_warnings, rerr := mkv_read(cut_input, 0, want_kinds[:], context.allocator)
			testing.expect(t, rerr == Mux_Error.Missing_Box, "expected missing tracks")
			testing.expect_value(t, warnings_count(&cut_warnings, Warning_Code.Table_Truncated), u64(1))
		}
	}
	delete(init_bytes)
}