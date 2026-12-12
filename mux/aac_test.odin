package mux

import "core:testing"

@(test)
test_parses_adts_and_builds_asc :: proc(t: ^testing.T) {
	frame, ferr := make_adts_frame(100, context.allocator)
	testing.expect(t, ferr == nil, "adts frame failed")
	if ferr != nil {
		return
	}
	defer delete(frame)
	header, ok := adts_parse(frame[:])
	testing.expect(t, ok, "adts parse failed")
	testing.expect_value(t, header.object_type, u8(2))
	testing.expect_value(t, adts_sample_rate(&header), u32(44100))
	testing.expect_value(t, header.channels, u8(2))
	testing.expect_value(t, header.header_len, 7)
	testing.expect_value(t, header.frame_len, 107)
	testing.expect_value(t, adts_samples(&header), u32(1024))
	asc := adts_audio_specific_config(&header)
	testing.expect_value(t, asc[0], byte(0x12))
	testing.expect_value(t, asc[1], byte(0x10))
	entry, eerr := mp4a_entry(asc[:], 2, 44100, 128_000, context.allocator)
	testing.expect(t, eerr == nil, "mp4a entry failed")
	if eerr != nil {
		return
	}
	defer delete(entry)
	testing.expect(t, len(entry) >= 8, "entry too short")
	if len(entry) >= 8 {
		testing.expect(t, bytes_equal_string(entry[4:8], "mp4a"), "mp4a kind mismatch")
	}
	testing.expect(t, test_contains_bytes(entry[:], asc[:]), "asc missing from entry")
}

@(test)
test_reads_id3_transport_stream_timestamp :: proc(t: ^testing.T) {
	priv_frame, aerr := make([dynamic]byte, 0, 64, context.allocator)
	testing.expect(t, aerr == nil, "alloc failed")
	if aerr != nil {
		return
	}
	defer delete(priv_frame)
	owner := ID3_TIMESTAMP_OWNER
	testing.expect(t, safe_append_slice(&priv_frame, transmute([]byte)owner) == nil, "append owner failed")
	testing.expect(t, safe_append(&priv_frame, byte(0)) == nil, "append NUL failed")
	timestamp_bytes := [8]byte{0, 0, 0, 0, 0, 0x0d, 0xbb, 0xa0}
	testing.expect(t, safe_append_slice(&priv_frame, timestamp_bytes[:]) == nil, "append ts failed")
	tag, terr := make([dynamic]byte, 0, 96, context.allocator)
	testing.expect(t, terr == nil, "tag alloc failed")
	if terr != nil {
		return
	}
	defer delete(tag)
	testing.expect(t, safe_append_slice(&tag, []byte{'I', 'D', '3', 4, 0, 0}) == nil, "append id3 head failed")
	body_len := 10 + len(priv_frame)
	syncsafe := [4]byte{
		byte((body_len >> 21) & 0x7f),
		byte((body_len >> 14) & 0x7f),
		byte((body_len >> 7) & 0x7f),
		byte(body_len & 0x7f),
	}
	testing.expect(t, safe_append_slice(&tag, syncsafe[:]) == nil, "append syncsafe failed")
	testing.expect(t, safe_append_slice(&tag, []byte{'P', 'R', 'I', 'V'}) == nil, "append priv failed")
	testing.expect(t, put_u32_be(&tag, u32(len(priv_frame))) == nil, "append priv len failed")
	testing.expect(t, safe_append_slice(&tag, []byte{0, 0}) == nil, "append priv flags failed")
	testing.expect(t, safe_append_slice(&tag, priv_frame[:]) == nil, "append priv frame failed")
	tag_len, len_ok := id3_len(tag[:])
	testing.expect(t, len_ok, "id3 len failed")
	testing.expect_value(t, tag_len, len(tag))
	timestamp, ts_ok := id3_timestamp(tag[:])
	testing.expect(t, ts_ok, "id3 timestamp failed")
	testing.expect_value(t, timestamp, u64(900_000))
	data, derr := make([dynamic]byte, 0, 128, context.allocator)
	testing.expect(t, derr == nil, "data alloc failed")
	if derr != nil {
		return
	}
	defer delete(data)
	testing.expect(t, safe_append_slice(&data, []byte{1, 2, 3}) == nil, "append prefix failed")
	testing.expect(t, safe_append_slice(&data, tag[:]) == nil, "append tag failed")
	offset, resync_ok := aac_resync(data[:])
	testing.expect(t, resync_ok, "resync failed")
	testing.expect_value(t, offset, 3)
}

@(test)
test_aac_malformed_inputs :: proc(t: ^testing.T) {
	_, empty_ok := adts_parse([]byte{})
	testing.expect(t, !empty_ok, "empty adts accepted")
	_, short_ok := adts_parse([]byte{0xff, 0xf1, 0x50})
	testing.expect(t, !short_ok, "short adts accepted")
	_, bad_sync_ok := adts_parse([]byte{0x00, 0xf1, 0x50, 0x80, 0, 0x1f, 0xfc})
	testing.expect(t, !bad_sync_ok, "bad sync adts accepted")
	frame, ferr := make_adts_frame(20, context.allocator)
	testing.expect(t, ferr == nil, "frame failed")
	if ferr != nil {
		return
	}
	defer delete(frame)
	bad_rate := make([dynamic]byte, 0, len(frame), context.temp_allocator)
	testing.expect(t, safe_append_slice(&bad_rate, frame[:]) == nil, "copy failed")
	defer delete(bad_rate)
	bad_rate[2] = (bad_rate[2] & 0xc3) | (15 << 2)
	_, bad_rate_ok := adts_parse(bad_rate[:])
	testing.expect(t, !bad_rate_ok, "bad rate index accepted")
	bad_len := make([dynamic]byte, 0, len(frame), context.temp_allocator)
	testing.expect(t, safe_append_slice(&bad_len, frame[:]) == nil, "copy failed")
	defer delete(bad_len)
	bad_len[3] = bad_len[3] & 0xfc
	bad_len[4] = 0
	bad_len[5] = 0xe0
	_, bad_len_ok := adts_parse(bad_len[:])
	testing.expect(t, !bad_len_ok, "frame length at header accepted")
	_, bad_syncsafe_ok := id3_len([]byte{'I', 'D', '3', 4, 0, 0, 0x80, 0, 0, 0})
	testing.expect(t, !bad_syncsafe_ok, "bad syncsafe accepted")
	_, ts_ok := id3_timestamp([]byte{'I', 'D', '3'})
	testing.expect(t, !ts_ok, "truncated id3 timestamp accepted")
	_, resync_ok := aac_resync([]byte{1, 2, 3})
	testing.expect(t, !resync_ok, "resync on garbage accepted")
	_, empty_resync_ok := aac_resync([]byte{})
	testing.expect(t, !empty_resync_ok, "resync on empty accepted")
	unsupported := Adts{channels = 0}
	testing.expect(t, aac_check_supported(&unsupported) == Mux_Error.Unsupported_Channel_Config, "expected channel config error")
	supported := Adts{channels = 2}
	testing.expect(t, aac_check_supported(&supported) == nil, "stereo rejected")
	bad_header := Adts{rate_index = 15}
	testing.expect_value(t, adts_sample_rate(&bad_header), u32(0))
}