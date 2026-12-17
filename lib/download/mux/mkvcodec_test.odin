package mux

import "core:testing"

@(test)
test_opus_head_from_dops :: proc(t: ^testing.T) {
	dops := [11]byte{0, 2, 0x01, 0x38, 0, 0, 0xbb, 0x80, 0, 0, 0}
	head, pre_skip, err := opus_head(dops[:], context.allocator)
	testing.expect(t, err == nil, "opus head failed")
	if err != nil {
		return
	}
	defer delete(head)
	testing.expect_value(t, pre_skip, u16(312))
	expected := []byte{
		'O', 'p', 'u', 's', 'H', 'e', 'a', 'd', 1, 2, 0x38, 0x01, 0x80, 0xbb, 0, 0, 0, 0, 0,
	}
	test_expect_bytes(t, head[:], expected, "opus head mismatch")
}

@(test)
test_esds_gives_the_audio_specific_config :: proc(t: ^testing.T) {
	esds, aerr := make([dynamic]byte, 0, 40, context.allocator)
	testing.expect(t, aerr == nil, "alloc failed")
	if aerr != nil {
		return
	}
	defer delete(esds)
	testing.expect(t, safe_append_slice(&esds, []byte{0, 0, 0, 0}) == nil, "append esds head failed")
	dsi := [4]byte{5, 2, 0x12, 0x10}
	dc, derr := make([dynamic]byte, 0, 24, context.allocator)
	testing.expect(t, derr == nil, "dc alloc failed")
	if derr != nil {
		return
	}
	defer delete(dc)
	dc_head := [4]byte{4, byte(13 + len(dsi)), 0x40, 0x15}
	testing.expect(t, safe_append_slice(&dc, dc_head[:]) == nil, "append dc failed")
	testing.expect(t, append_zeros(&dc, 11) == nil, "append dc zeros failed")
	testing.expect(t, safe_append_slice(&dc, dsi[:]) == nil, "append dsi failed")
	es, eerr := make([dynamic]byte, 0, 32, context.allocator)
	testing.expect(t, eerr == nil, "es alloc failed")
	if eerr != nil {
		return
	}
	defer delete(es)
	es_head := [5]byte{3, byte(3 + len(dc) + 3), 0, 1, 0}
	testing.expect(t, safe_append_slice(&es, es_head[:]) == nil, "append es failed")
	testing.expect(t, safe_append_slice(&es, dc[:]) == nil, "append dc body failed")
	testing.expect(t, safe_append_slice(&es, []byte{6, 1, 2}) == nil, "append sl failed")
	testing.expect(t, safe_append_slice(&esds, es[:]) == nil, "append es body failed")
	object_type, config, perr := parse_esds(esds[:], context.allocator)
	testing.expect(t, perr == nil, "parse esds failed")
	if perr != nil {
		return
	}
	defer delete(config)
	testing.expect_value(t, object_type, u8(0x40))
	test_expect_bytes(t, config[:], []byte{0x12, 0x10}, "asc mismatch")
}

@(test)
test_languages :: proc(t: ^testing.T) {
	cases := [3]struct {
		packed: u16,
		want:   string,
	}{
		{packed = LANGUAGE_UND, want = "und"},
		{packed = 0x15c7, want = "eng"},
		{packed = 0, want = "und"},
	}
	for entry in cases {
		got, err := codec_language(entry.packed, context.allocator)
		testing.expect(t, err == nil, "language failed")
		if err == nil {
			testing.expect_value(t, got, entry.want)
			if len(got) > 0 {
				delete(got, context.allocator)
			}
		}
	}
	invalid, ierr := codec_language(0x0001, context.allocator)
	testing.expect(t, ierr == nil, "invalid language failed")
	if ierr == nil {
		testing.expect_value(t, invalid, "und")
		if len(invalid) > 0 {
			delete(invalid, context.allocator)
		}
	}
}

@(test)
test_mkvcodec_malformed_inputs :: proc(t: ^testing.T) {
	_, _, opus_err := opus_head([]byte{0, 2}, context.allocator)
	testing.expect(t, opus_err != nil, "truncated dops accepted")
	_, _, esds_err := parse_esds([]byte{}, context.allocator)
	testing.expect(t, esds_err != nil, "empty esds accepted")
	_, _, bad_tag_err := parse_esds([]byte{0, 0, 0, 0, 9, 0}, context.allocator)
	testing.expect(t, bad_tag_err == Mux_Error.Bad_Descriptor, "expected bad descriptor")
	empty_track := Track{kind = Kind.Video, language = LANGUAGE_UND}
	_, codec_err := codec_from_track_stsd(&empty_track, context.allocator)
	testing.expect(t, codec_err != nil, "empty stsd accepted")
	subtitle_stsd, serr := make([dynamic]byte, 0, 16, context.allocator)
	testing.expect(t, serr == nil, "stsd alloc failed")
	if serr != nil {
		return
	}
	defer delete(subtitle_stsd)
	testing.expect(t, put_u32_be(&subtitle_stsd, 1) == nil, "count failed")
	sub_start, berr := box_begin(&subtitle_stsd, make_fourcc('t', 'x', '3', 'g'))
	testing.expect(t, berr == nil, "box begin failed")
	testing.expect(t, box_end(&subtitle_stsd, sub_start) == nil, "box end failed")
	subtitle_track := Track{kind = Kind.Subtitle, stsd = subtitle_stsd[:], language = LANGUAGE_UND}
	_, sub_err := codec_from_track_stsd(&subtitle_track, context.allocator)
	testing.expect(t, sub_err == Mux_Error.Unsupported, "subtitle stsd accepted")
}

@(test)
test_codec_video_and_audio_smoke :: proc(t: ^testing.T) {
	// avc1 sample entry: 78-byte visual entry plus an avcC box.
	stsd, aerr := make([dynamic]byte, 0, 128, context.allocator)
	testing.expect(t, aerr == nil, "stsd alloc failed")
	if aerr != nil {
		return
	}
	defer delete(stsd)
	testing.expect(t, put_u32_be(&stsd, 1) == nil, "count failed")
	entry_start, berr := box_begin(&stsd, make_fourcc('a', 'v', 'c', '1'))
	testing.expect(t, berr == nil, "entry begin failed")
	testing.expect(t, append_zeros(&stsd, 24) == nil, "append reserved failed")
	testing.expect(t, put_u16_be(&stsd, 320) == nil, "append width failed")
	testing.expect(t, put_u16_be(&stsd, 240) == nil, "append height failed")
	testing.expect(t, append_zeros(&stsd, 50) == nil, "append rest failed")
	avcc_start, aberr := box_begin(&stsd, make_fourcc('a', 'v', 'c', 'C'))
	testing.expect(t, aberr == nil, "avcc begin failed")
	avcc_payload := []byte{0x64, 0x00, 0x0d, 0xff, 0xe1, 0, 4, 0x67, 0x64, 0x00, 0x0d, 1, 2, 0x68}
	testing.expect(t, safe_append_slice(&stsd, avcc_payload) == nil, "append avcc failed")
	testing.expect(t, box_end(&stsd, avcc_start) == nil, "avcc end failed")
	testing.expect(t, box_end(&stsd, entry_start) == nil, "entry end failed")
	video_track := Track{kind = Kind.Video, stsd = stsd[:], language = LANGUAGE_UND}
	video_codec, verr := codec_from_track_stsd(&video_track, context.allocator)
	testing.expect(t, verr == nil, "video codec failed")
	if verr == nil {
		defer codec_destroy(&video_codec, context.allocator)
		testing.expect_value(t, video_codec.id, "V_MPEG4/ISO/AVC")
		test_expect_bytes(t, video_codec.private_data, avcc_payload, "avcC private mismatch")
		elements, cerr := ebml_children(video_codec.params[:], context.allocator)
		testing.expect(t, cerr == nil, "params parse failed")
		if cerr == nil {
			width_body, found := ebml_find(elements[:], PIXEL_WIDTH)
			testing.expect(t, found, "pixel width missing")
			testing.expect_value(t, ebml_uint(width_body), u64(320))
			delete(elements)
		}
	}
	// mp4a sample entry built by mp4a_entry, behind an stsd count.
	asc := [2]byte{0x12, 0x10}
	mp4a, merr := mp4a_entry(asc[:], 2, 44100, 128_000, context.allocator)
	testing.expect(t, merr == nil, "mp4a entry failed")
	if merr != nil {
		return
	}
	defer delete(mp4a)
	audio_stsd, aerr2 := make([dynamic]byte, 0, 128, context.allocator)
	testing.expect(t, aerr2 == nil, "audio stsd alloc failed")
	if aerr2 != nil {
		return
	}
	defer delete(audio_stsd)
	testing.expect(t, put_u32_be(&audio_stsd, 1) == nil, "audio count failed")
	testing.expect(t, safe_append_slice(&audio_stsd, mp4a[:]) == nil, "append mp4a failed")
	audio_track := Track{kind = Kind.Audio, stsd = audio_stsd[:], language = LANGUAGE_UND}
	audio_codec, aerr3 := codec_from_track_stsd(&audio_track, context.allocator)
	testing.expect(t, aerr3 == nil, "audio codec failed")
	if aerr3 == nil {
		defer codec_destroy(&audio_codec, context.allocator)
		testing.expect_value(t, audio_codec.id, "A_AAC")
		test_expect_bytes(t, audio_codec.private_data, asc[:], "asc private mismatch")
	}
}