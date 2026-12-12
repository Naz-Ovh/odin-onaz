// AAC in ADTS framing: header parsing, the MP4 mp4a/esds sample entry
// built from it, and the ID3 transportStreamTimestamp that HLS packed
// audio (.aac segments) carries at the start of every segment.

package mux

SAMPLE_RATES :: [13]u32{
	96000,
	88200,
	64000,
	48000,
	44100,
	32000,
	24000,
	22050,
	16000,
	12000,
	11025,
	8000,
	7350,
}

// Adts is one ADTS frame header.
Adts :: struct {
	// Audio object type (profile + 1): 2 = AAC LC.
	object_type: u8,
	rate_index:  u8,
	channels:    u8,
	// Header bytes (7, or 9 with CRC).
	header_len: int,
	// Whole frame including the header.
	frame_len: int,
	// Raw data blocks in the frame (1 normally).
	blocks: u8,
}

adts_parse :: proc(data: []byte) -> (header: Adts, ok: bool) {
	if len(data) < 7 || data[0] != 0xff || data[1] & 0xf6 != 0xf0 {
		return {}, false
	}
	header_len := 7
	if data[1] & 1 == 0 {
		header_len = 9
	}
	rate_index := (data[2] >> 2) & 0x0f
	frame_len := (int(data[3] & 3) << 11) | (int(data[4]) << 3) | (int(data[5]) >> 5)
	if int(rate_index) >= len(SAMPLE_RATES) || frame_len <= header_len {
		return {}, false
	}
	return Adts{
		object_type = (data[2] >> 6) + 1,
		rate_index = rate_index,
		channels = ((data[2] & 1) << 2) | (data[3] >> 6),
		header_len = header_len,
		frame_len = frame_len,
		blocks = (data[6] & 3) + 1,
	}, true
}

// adts_sample_rate returns 0 for a hand-built out-of-range rate index
// instead of indexing past the table.
adts_sample_rate :: proc(header: ^Adts) -> u32 {
	if int(header.rate_index) >= len(SAMPLE_RATES) {
		return 0
	}
	rates := SAMPLE_RATES
	return rates[header.rate_index]
}

// adts_samples is PCM samples per frame.
adts_samples :: proc(header: ^Adts) -> u32 {
	return 1024 * u32(header.blocks)
}

// adts_audio_specific_config is the two-byte AudioSpecificConfig
// (ISO 14496-3 section 1.6.2.1).
adts_audio_specific_config :: proc(header: ^Adts) -> [2]byte {
	value := (u16(header.object_type) << 11) | (u16(header.rate_index) << 7) | (u16(header.channels) << 3)
	return [2]byte{byte(value >> 8), byte(value)}
}

aac_descriptor_write :: proc(out: ^[dynamic]byte, tag: u8, body: []byte) -> Error {
	if err := put_u8(out, tag); err != nil {
		return err
	}
	size, ferr := fit_u32_from_u64(u64(len(body)))
	if ferr != nil {
		return ferr
	}
	if size >= 1 << 28 {
		return Mux_Error.Bad_Descriptor
	}
	// Four-byte size form, as most muxers write it: 28 bits.
	size_bytes := [4]byte{
		0x80 | byte((size >> 21) & 0x7f),
		0x80 | byte((size >> 14) & 0x7f),
		0x80 | byte((size >> 7) & 0x7f),
		byte(size & 0x7f),
	}
	if err := safe_append_slice(out, size_bytes[:]); err != nil {
		return err
	}
	return safe_append_slice(out, body)
}

aac_esds_body :: proc(out: ^[dynamic]byte, asc: []byte, avg_bitrate: u32, allocator := context.allocator) -> Error {
	dsi, derr := make([dynamic]byte, 0, len(asc) + 8, allocator)
	if derr != nil {
		return derr
	}
	defer delete(dsi)
	if err := aac_descriptor_write(&dsi, 0x05, asc); err != nil {
		return err
	}
	dcd, cerr := make([dynamic]byte, 0, 13 + len(dsi), allocator)
	if cerr != nil {
		return cerr
	}
	defer delete(dcd)
	// MPEG-4 audio, AudioStream.
	if err := safe_append_slice(&dcd, []byte{0x40, 0x15}); err != nil {
		return err
	}
	// bufferSizeDB, then max and avg bitrate.
	if err := put_u24_be(&dcd, 0); err != nil {
		return err
	}
	if err := put_u32_be(&dcd, avg_bitrate); err != nil {
		return err
	}
	if err := put_u32_be(&dcd, avg_bitrate); err != nil {
		return err
	}
	if err := safe_append_slice(&dcd, dsi[:]); err != nil {
		return err
	}
	es, eerr := make([dynamic]byte, 0, 16 + len(dcd), allocator)
	if eerr != nil {
		return eerr
	}
	defer delete(es)
	// ES_ID, then flags.
	if err := put_u16_be(&es, 0); err != nil {
		return err
	}
	if err := put_u8(&es, 0); err != nil {
		return err
	}
	if err := aac_descriptor_write(&es, 0x04, dcd[:]); err != nil {
		return err
	}
	if err := aac_descriptor_write(&es, 0x06, []byte{0x02}); err != nil {
		return err
	}
	return aac_descriptor_write(out, 0x03, es[:])
}

// mp4a_entry builds the mp4a sample entry with an esds carrying asc
// (object type 0x40). Returns an owned dynamic buffer.
mp4a_entry :: proc(asc: []byte, channels: u16, sample_rate: u32, avg_bitrate: u32, allocator := context.allocator) -> (entry: [dynamic]byte, err: Error) {
	out, oerr := make([dynamic]byte, 0, 96, allocator)
	if oerr != nil {
		return {}, oerr
	}
	_, berr := box_begin(&out, make_fourcc('m', 'p', '4', 'a'))
	if berr != nil {
		delete(out)
		return {}, berr
	}
	channels_out := channels
	if channels_out < 1 {
		channels_out = 1
	}
	rate_field: u32 = 0
	if sample_rate <= 0xffff {
		rate_field = sample_rate << 16
	}
	steps_ok := true
	steps_err: Error = nil
	if steps_err = append_zeros(&out, 6); steps_err != nil {
		steps_ok = false
	}
	if steps_ok {
		if steps_err = put_u16_be(&out, 1); steps_err != nil {
			steps_ok = false
		}
	}
	if steps_ok {
		if steps_err = append_zeros(&out, 8); steps_err != nil {
			steps_ok = false
		}
	}
	if steps_ok {
		if steps_err = put_u16_be(&out, channels_out); steps_err != nil {
			steps_ok = false
		}
	}
	if steps_ok {
		if steps_err = put_u16_be(&out, 16); steps_err != nil {
			steps_ok = false
		}
	}
	if steps_ok {
		if steps_err = put_u32_be(&out, 0); steps_err != nil {
			steps_ok = false
		}
	}
	if steps_ok {
		if steps_err = put_u32_be(&out, rate_field); steps_err != nil {
			steps_ok = false
		}
	}
	if !steps_ok {
		delete(out)
		return {}, steps_err
	}
	esds_start, eberr := box_begin_full(&out, make_fourcc('e', 's', 'd', 's'), 0, 0)
	if eberr != nil {
		delete(out)
		return {}, eberr
	}
	if berr2 := aac_esds_body(&out, asc, avg_bitrate, allocator); berr2 != nil {
		delete(out)
		return {}, berr2
	}
	if err2 := box_end(&out, esds_start); err2 != nil {
		delete(out)
		return {}, err2
	}
	if err3 := box_end(&out, 0); err3 != nil {
		delete(out)
		return {}, err3
	}
	return out, nil
}

// id3_len is the length of an ID3v2 tag at the start of data (header
// plus body plus footer), even when the tag runs past the data given.
id3_len :: proc(data: []byte) -> (tag_len: int, ok: bool) {
	if len(data) < 10 || !bytes_equal_string(data[:3], "ID3") || data[3] == 0xff || data[4] == 0xff {
		return 0, false
	}
	size := 0
	for i in 6 ..< 10 {
		b := data[i]
		if b >= 0x80 {
			return 0, false
		}
		size = (size << 7) | int(b)
	}
	footer := 0
	if data[5] & 0x10 != 0 {
		footer = 10
	}
	return 10 + size + footer, true
}

ID3_TIMESTAMP_OWNER :: "com.apple.streaming.transportStreamTimestamp"

// id3_timestamp reads the 33-bit 90 kHz timestamp of an Apple
// transportStreamTimestamp PRIV frame (HLS packed audio).
id3_timestamp :: proc(tag: []byte) -> (timestamp: u64, ok: bool) {
	owner := ID3_TIMESTAMP_OWNER
	if len(tag) < len(owner) + 1 + 8 {
		return 0, false
	}
	found_at := -1
	for i in 0 ..= len(tag) - len(owner) {
		if bytes_equal_string(tag[i:i + len(owner)], owner) {
			found_at = i
			break
		}
	}
	if found_at < 0 {
		return 0, false
	}
	at := found_at + len(owner)
	if at >= len(tag) || tag[at] != 0 {
		return 0, false
	}
	at += 1
	if at + 8 > len(tag) {
		return 0, false
	}
	ts_bytes := tag[at:at + 8]
	return be_u64_at(ts_bytes, 0) & ((u64(1) << 33) - 1), true
}

// aac_resync scans for the next ADTS frame or ID3 tag, skipping garbage.
aac_resync :: proc(data: []byte) -> (offset: int, ok: bool) {
	if len(data) < 2 {
		return 0, false
	}
	for i in 0 ..< len(data) - 1 {
		if data[i] == 0xff && data[i + 1] & 0xf6 == 0xf0 {
			_, parsed := adts_parse(data[i:])
			if parsed {
				return i, true
			}
		}
		if i + 3 <= len(data) && bytes_equal_string(data[i:i + 3], "ID3") {
			return i, true
		}
	}
	return 0, false
}

aac_check_supported :: proc(header: ^Adts) -> Error {
	if header.channels == 0 {
		return Mux_Error.Unsupported_Channel_Config
	}
	return nil
}

make_adts_frame :: proc(payload: int, allocator := context.allocator) -> (frame: [dynamic]byte, err: Error) {
	if payload < 0 {
		return {}, Mux_Error.Does_Not_Fit
	}
	total_len, ok := checked_add_u64(u64(payload), 7)
	if !ok {
		return {}, Mux_Error.Overflow
	}
	out, oerr := make([dynamic]byte, 0, int(total_len), allocator)
	if oerr != nil {
		return {}, oerr
	}
	header := [7]byte{0xff, 0xf1, 0x50, 0x80, 0, 0x1f, 0xfc}
	n := total_len
	header[3] = 0x80 | byte((n >> 11) & 3)
	header[4] = byte(n >> 3)
	header[5] = byte((n & 7) << 5) | 0x1f
	if aerr := safe_append_slice(&out, header[:]); aerr != nil {
		delete(out)
		return {}, aerr
	}
	for i in 0 ..< payload {
		if aerr := safe_append(&out, byte(i)); aerr != nil {
			delete(out)
			return {}, aerr
		}
	}
	return out, nil
}