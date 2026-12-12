// MP4 sample entries to Matroska codec data: the CodecID and
// CodecPrivate of each codec (avcC to V_MPEG4/ISO/AVC, the
// AudioSpecificConfig to A_AAC, dOps to OpusHead for A_OPUS, ...), and
// the Video/Audio element bodies. Turning a whole Track into an
// MkvTrack (from_track in Rust) is in mkv_from_track.odin.

package mux


// OPUS_SEEK_PRE_ROLL is 80 ms in nanoseconds (RFC 7845).
OPUS_SEEK_PRE_ROLL :: 80_000_000

// Codec is the Matroska codec data extracted from a track sample entry.
// id is a static literal; private_data (when non-nil) and params are
// owned by the Codec and freed with codec_destroy. delay and
// seek_pre_roll are nanosecond counts.
Codec :: struct {
	id:           string,
	private_data: []byte,
	delay:        Maybe(u64),
	seek_pre_roll: Maybe(u64),
	params:       [dynamic]byte,
}

codec_destroy :: proc(codec: ^Codec, allocator := context.allocator) {
	if len(codec.private_data) > 0 {
		delete(codec.private_data, allocator)
	}
	codec.private_data = nil
	if cap(codec.params) > 0 {
		delete(codec.params)
	}
	codec.params = {}
}

copy_bytes :: proc(data: []byte, allocator := context.allocator) -> (copied: []byte, err: Error) {
	out, aerr := make([]byte, len(data), allocator)
	if aerr != nil {
		return nil, aerr
	}
	copy(out, data)
	return out, nil
}

// codec_language unpacks an ISO-639-2/T packed language (mdhd) into
// three letters, returned as an owned string.
codec_language :: proc(packed: u16, allocator := context.allocator) -> (language: string, err: Error) {
	code := packed
	if code == 0 || code == 0x7fff {
		code = LANGUAGE_UND
	}
	letters: [3]byte
	shifts := [3]u16{10, 5, 0}
	for i in 0 ..< 3 {
		letters[i] = byte(((code >> shifts[i]) & 0x1f) + 0x60)
	}
	valid := true
	for letter in letters {
		if letter < 'a' || letter > 'z' {
			valid = false
		}
	}
	if !valid {
		letters = [3]byte{'u', 'n', 'd'}
	}
	cloned, cerr := strings_clone_view(string(letters[:]), allocator)
	if cerr != nil {
		return "", cerr
	}
	return cloned, nil
}

find_box :: proc(boxes: []Box_View, kind: [4]byte) -> (body: []byte, found: bool) {
	for box_view in boxes {
		if box_view.kind == kind {
			return box_view.body, true
		}
	}
	return nil, false
}

// codec_from_track_stsd extracts the Matroska Codec from a track MP4
// sample entry (the stsd body: entry count plus one entry).
codec_from_track_stsd :: proc(track: ^Track, allocator := context.allocator) -> (codec: Codec, err: Error) {
	reader := buf_new(track.stsd)
	if _, e1 := buf_u32(&reader); e1 != nil {
		return {}, e1
	}
	entry_size, e2 := buf_u32(&reader)
	if e2 != nil {
		return {}, e2
	}
	kind_raw, e3 := buf_take(&reader, 4)
	if e3 != nil {
		return {}, e3
	}
	kind: [4]byte
	copy(kind[:], kind_raw)
	if entry_size < 8 {
		return {}, Mux_Error.Bad_Sample_Entry
	}
	body_len, ierr := index_from_u64(u64(entry_size - 8))
	if ierr != nil {
		return {}, ierr
	}
	body, e4 := buf_take(&reader, body_len)
	if e4 != nil {
		return {}, e4
	}
	switch track.kind {
	case .Video:
		return codec_video(track, kind, body, allocator)
	case .Audio:
		return codec_audio(kind, body, allocator)
	case .Subtitle:
		return {}, Mux_Error.Unsupported
	}
	return {}, Mux_Error.Unsupported
}

codec_video :: proc(track: ^Track, kind: [4]byte, body: []byte, allocator := context.allocator) -> (codec: Codec, err: Error) {
	// VisualSampleEntry: 8 reserved/index, 16 pre-defined, width, height,
	// resolutions, frame count, compressor name, depth: 78 bytes.
	reader := buf_new(body)
	if err = buf_skip(&reader, 24); err != nil {
		return {}, err
	}
	width16, e1 := buf_u16(&reader)
	if e1 != nil {
		return {}, e1
	}
	height16, e2 := buf_u16(&reader)
	if e2 != nil {
		return {}, e2
	}
	if err = buf_skip(&reader, 78 - 28); err != nil {
		return {}, err
	}
	width := u64(width16)
	height := u64(height16)
	boxes, berr := buf_boxes(&reader, allocator)
	if berr != nil {
		return {}, berr
	}
	defer delete(boxes)
	codec_id := ""
	private_src: []byte
	has_private := false
	if equal_fourcc(kind, "avc1") || equal_fourcc(kind, "avc3") {
		child, found := find_box(boxes[:], make_fourcc('a', 'v', 'c', 'C'))
		if !found {
			return {}, Mux_Error.Bad_Sample_Entry
		}
		codec_id = "V_MPEG4/ISO/AVC"
		private_src = child
		has_private = true
	} else if equal_fourcc(kind, "hvc1") || equal_fourcc(kind, "hev1") {
		child, found := find_box(boxes[:], make_fourcc('h', 'v', 'c', 'C'))
		if !found {
			return {}, Mux_Error.Bad_Sample_Entry
		}
		codec_id = "V_MPEGH/ISO/HEVC"
		private_src = child
		has_private = true
	} else if equal_fourcc(kind, "av01") {
		codec_id = "V_AV1"
		if child, found := find_box(boxes[:], make_fourcc('a', 'v', '1', 'C')); found {
			private_src = child
			has_private = true
		}
	} else if equal_fourcc(kind, "vp09") {
		codec_id = "V_VP9"
	} else if equal_fourcc(kind, "vp08") {
		codec_id = "V_VP8"
	} else {
		return {}, Mux_Error.Unsupported
	}
	params, perr := make([dynamic]byte, 0, 32, allocator)
	if perr != nil {
		return {}, perr
	}
	if err = ebml_put_uint(&params, PIXEL_WIDTH, width); err != nil {
		delete(params)
		return {}, err
	}
	if err = ebml_put_uint(&params, PIXEL_HEIGHT, height); err != nil {
		delete(params)
		return {}, err
	}
	// Display size: the pixel aspect ratio (pasp), else the track size
	// (TS inputs carry the SPS aspect ratio there).
	display_w: u64 = 0
	display_h: u64 = 0
	has_display := false
	pasp_body, has_pasp := find_box(boxes[:], make_fourcc('p', 'a', 's', 'p'))
	if has_pasp && len(pasp_body) >= 8 {
		pasp_reader := buf_new(pasp_body)
		ratio_h, e3 := buf_u32(&pasp_reader)
		if e3 != nil {
			delete(params)
			return {}, e3
		}
		ratio_v, e4 := buf_u32(&pasp_reader)
		if e4 != nil {
			delete(params)
			return {}, e4
		}
		if ratio_h > 0 && ratio_v > 0 && ratio_h != ratio_v {
			display_w = width * u64(ratio_h) / u64(ratio_v)
			display_h = height
			has_display = true
		}
	} else {
		track_width := u64(track.width >> 16)
		if track_width > 0 && track_width != width && u64(track.height >> 16) == height {
			display_w = track_width
			display_h = height
			has_display = true
		}
	}
	if has_display {
		if err = ebml_put_uint(&params, DISPLAY_WIDTH, display_w); err != nil {
			delete(params)
			return {}, err
		}
		if err = ebml_put_uint(&params, DISPLAY_HEIGHT, display_h); err != nil {
			delete(params)
			return {}, err
		}
	}
	colr_body, has_colr := find_box(boxes[:], make_fourcc('c', 'o', 'l', 'r'))
	if has_colr && len(colr_body) >= 10 && (equal_fourcc(colr_body_kind(colr_body), "nclx") || equal_fourcc(colr_body_kind(colr_body), "nclc")) {
		is_nclx := equal_fourcc(colr_body_kind(colr_body), "nclx")
		colour_reader := buf_new(colr_body[4:])
		primaries, e5 := buf_u16(&colour_reader)
		if e5 != nil {
			delete(params)
			return {}, e5
		}
		transfer, e6 := buf_u16(&colour_reader)
		if e6 != nil {
			delete(params)
			return {}, e6
		}
		matrix_coeffs, e7 := buf_u16(&colour_reader)
		if e7 != nil {
			delete(params)
			return {}, e7
		}
		full_range := is_nclx && len(colr_body) > 10 && colr_body[10] & 0x80 != 0
		inner, ierr := make([dynamic]byte, 0, 24, allocator)
		if ierr != nil {
			delete(params)
			return {}, ierr
		}
		inner_err: Error = nil
		if inner_err = ebml_put_uint(&inner, MATRIX_COEFFICIENTS, u64(matrix_coeffs)); inner_err == nil && is_nclx {
			range_value: u64 = 1
			if full_range {
				range_value = 2
			}
			inner_err = ebml_put_uint(&inner, RANGE, range_value)
		}
		if inner_err == nil {
			inner_err = ebml_put_uint(&inner, TRANSFER_CHARACTERISTICS, u64(transfer))
		}
		if inner_err == nil {
			inner_err = ebml_put_uint(&inner, PRIMARIES, u64(primaries))
		}
		if inner_err == nil {
			inner_err = ebml_binary(&params, COLOUR, inner[:])
		}
		delete(inner)
		if inner_err != nil {
			delete(params)
			return {}, inner_err
		}
	}
	result := Codec{id = codec_id, params = params}
	if has_private {
		copied, cerr := copy_bytes(private_src, allocator)
		if cerr != nil {
			codec_destroy(&result, allocator)
			return {}, cerr
		}
		result.private_data = copied
	}
	return result, nil
}

colr_body_kind :: proc(colr_body: []byte) -> [4]byte {
	values: [4]byte
	copy(values[:], colr_body[:4])
	return values
}

codec_audio :: proc(kind: [4]byte, body: []byte, allocator := context.allocator) -> (codec: Codec, err: Error) {
	// AudioSampleEntry: 8 reserved/index, version, 6 reserved, channels,
	// sample size, 4 reserved, rate 16.16 = 28 bytes; QuickTime version
	// 1 adds 16 bytes, version 2 adds 36 (with a 64-bit float rate).
	reader := buf_new(body)
	if err = buf_skip(&reader, 8); err != nil {
		return {}, err
	}
	version, e1 := buf_u16(&reader)
	if e1 != nil {
		return {}, e1
	}
	if err = buf_skip(&reader, 6); err != nil {
		return {}, err
	}
	channels16, e2 := buf_u16(&reader)
	if e2 != nil {
		return {}, e2
	}
	channels := u64(channels16)
	bits_depth16, e3 := buf_u16(&reader)
	if e3 != nil {
		return {}, e3
	}
	sample_bits := u64(bits_depth16)
	if err = buf_skip(&reader, 4); err != nil {
		return {}, err
	}
	rate_raw, e4 := buf_u32(&reader)
	if e4 != nil {
		return {}, e4
	}
	rate := f64(rate_raw >> 16)
	if version == 1 {
		if err = buf_skip(&reader, 16); err != nil {
			return {}, err
		}
	} else if version == 2 {
		if err = buf_skip(&reader, 4); err != nil {
			return {}, err
		}
		rate_bits, e5 := buf_u64(&reader)
		if e5 != nil {
			return {}, e5
		}
		rate = transmute(f64)rate_bits
		channels32, e6 := buf_u32(&reader)
		if e6 != nil {
			return {}, e6
		}
		channels = u64(channels32)
		if err = buf_skip(&reader, 20); err != nil {
			return {}, err
		}
	}
	boxes, berr := buf_boxes(&reader, allocator)
	if berr != nil {
		return {}, berr
	}
	defer delete(boxes)
	result := Codec{}
	bit_depth: Maybe(u64)
	if equal_fourcc(kind, "mp4a") {
		esds_body, found := find_box(boxes[:], make_fourcc('e', 's', 'd', 's'))
		if !found {
			return {}, Mux_Error.Bad_Sample_Entry
		}
		object_type, config, perr := parse_esds(esds_body, allocator)
		if perr != nil {
			return {}, perr
		}
		if object_type == 0x40 || (object_type >= 0x66 && object_type <= 0x68) {
			result.id = "A_AAC"
			if len(config) == 0 {
				delete(config)
				return {}, Mux_Error.Bad_Sample_Entry
			}
			result.private_data = config[:]
		} else if object_type == 0x69 || object_type == 0x6b {
			result.id = "A_MPEG/L3"
			delete(config)
		} else {
			delete(config)
			return {}, Mux_Error.Unsupported
		}
	} else if equal_fourcc(kind, "Opus") {
		dops_body, found := find_box(boxes[:], make_fourcc('d', 'O', 'p', 's'))
		if !found {
			return {}, Mux_Error.Bad_Sample_Entry
		}
		head, pre_skip, herr := opus_head(dops_body, allocator)
		if herr != nil {
			return {}, herr
		}
		result.id = "A_OPUS"
		result.private_data = head[:]
		result.delay = u64(pre_skip) * 1_000_000_000 / 48_000
		result.seek_pre_roll = OPUS_SEEK_PRE_ROLL
		rate = 48_000.0
	} else if equal_fourcc(kind, "fLaC") {
		dfla_body, found := find_box(boxes[:], make_fourcc('d', 'f', 'L', 'a'))
		if !found {
			return {}, Mux_Error.Bad_Sample_Entry
		}
		extra_len := 0
		if len(dfla_body) > 4 {
			extra_len = len(dfla_body) - 4
		}
		private_dyn, perr := make([dynamic]byte, 0, 4 + extra_len, allocator)
		if perr != nil {
			codec_destroy(&result, allocator)
			return {}, perr
		}
		if aerr := safe_append_slice(&private_dyn, []byte{'f','L','a','C'}); aerr != nil {
			delete(private_dyn)
			codec_destroy(&result, allocator)
			return {}, aerr
		}
		if extra_len > 0 {
			if aerr := safe_append_slice(&private_dyn, dfla_body[4:]); aerr != nil {
				delete(private_dyn)
				codec_destroy(&result, allocator)
				return {}, aerr
			}
		}
		result.id = "A_FLAC"
		result.private_data = private_dyn[:]
		bit_depth = sample_bits
	} else if equal_fourcc(kind, ".mp3") {
		result.id = "A_MPEG/L3"
	} else if equal_fourcc(kind, "ac-3") {
		result.id = "A_AC3"
	} else if equal_fourcc(kind, "ec-3") {
		result.id = "A_EAC3"
	} else {
		return {}, Mux_Error.Unsupported
	}
	params, perr := make([dynamic]byte, 0, 32, allocator)
	if perr != nil {
		codec_destroy(&result, allocator)
		return {}, perr
	}
	result.params = params
	if err = ebml_put_float(&result.params, SAMPLING_FREQUENCY, rate); err != nil {
		codec_destroy(&result, allocator)
		return {}, err
	}
	channels_out := channels
	if channels_out < 1 {
		channels_out = 1
	}
	if err = ebml_put_uint(&result.params, CHANNELS, channels_out); err != nil {
		codec_destroy(&result, allocator)
		return {}, err
	}
	if bit_depth != nil {
		if err = ebml_put_uint(&result.params, BIT_DEPTH, bit_depth.(u64)); err != nil {
			codec_destroy(&result, allocator)
			return {}, err
		}
	}
	return result, nil
}

// mpeg_descriptor reads one MPEG-4 descriptor (tag plus body),
// advancing the reader.
mpeg_descriptor :: proc(reader: ^Buf) -> (tag: u8, body: []byte, err: Error) {
	tag_raw, e1 := buf_take(reader, 1)
	if e1 != nil {
		return 0, nil, e1
	}
	tag = tag_raw[0]
	length := 0
	for _ in 0 ..< 4 {
		len_raw, e2 := buf_take(reader, 1)
		if e2 != nil {
			return 0, nil, e2
		}
		b := len_raw[0]
		length = (length << 7) | int(b & 0x7f)
		if b & 0x80 == 0 {
			break
		}
	}
	body_value, e3 := buf_take(reader, length)
	if e3 != nil {
		return 0, nil, e3
	}
	return tag, body_value, nil
}

// parse_esds extracts (objectTypeIndication, DecoderSpecificInfo) from
// an esds body. The config is an owned dynamic buffer.
parse_esds :: proc(esds: []byte, allocator := context.allocator) -> (object_type: u8, config: [dynamic]byte, err: Error) {
	reader := buf_new(esds)
	if _, _, e1 := buf_full(&reader); e1 != nil {
		return 0, {}, e1
	}
	tag, es_body, e2 := mpeg_descriptor(&reader)
	if e2 != nil {
		return 0, {}, e2
	}
	if tag != 3 {
		return 0, {}, Mux_Error.Bad_Descriptor
	}
	es_reader := buf_new(es_body)
	if _, e3 := buf_u16(&es_reader); e3 != nil {
		return 0, {}, e3
	}
	flags_raw, e4 := buf_take(&es_reader, 1)
	if e4 != nil {
		return 0, {}, e4
	}
	flags := flags_raw[0]
	if flags & 0x80 != 0 {
		if _, e5 := buf_u16(&es_reader); e5 != nil {
			return 0, {}, e5
		}
	}
	if flags & 0x40 != 0 {
		len_raw, e6 := buf_take(&es_reader, 1)
		if e6 != nil {
			return 0, {}, e6
		}
		if err = buf_skip(&es_reader, int(len_raw[0])); err != nil {
			return 0, {}, err
		}
	}
	if flags & 0x20 != 0 {
		if _, e7 := buf_u16(&es_reader); e7 != nil {
			return 0, {}, e7
		}
	}
	for buf_remaining(&es_reader) > 0 {
		inner_tag, inner_body, e8 := mpeg_descriptor(&es_reader)
		if e8 != nil {
			return 0, {}, e8
		}
		if inner_tag != 4 {
			continue
		}
		dc_reader := buf_new(inner_body)
		object_raw, e9 := buf_take(&dc_reader, 1)
		if e9 != nil {
			return 0, {}, e9
		}
		object_type = object_raw[0]
		if err = buf_skip(&dc_reader, 12); err != nil {
			return 0, {}, err
		}
		for buf_remaining(&dc_reader) > 0 {
			sub_tag, sub_body, e10 := mpeg_descriptor(&dc_reader)
			if e10 != nil {
				return 0, {}, e10
			}
			if sub_tag == 5 {
				copied, aerr := make([dynamic]byte, 0, len(sub_body), allocator)
				if aerr != nil {
					return 0, {}, aerr
				}
				if serr := safe_append_slice(&copied, sub_body); serr != nil {
					delete(copied)
					return 0, {}, serr
				}
				return object_type, copied, nil
			}
		}
		empty, aerr := make([dynamic]byte, 0, 0, allocator)
		if aerr != nil {
			return 0, {}, aerr
		}
		return object_type, empty, nil
	}
	return 0, {}, Mux_Error.Bad_Descriptor
}

// opus_head converts a dOps box body (big-endian, ISO BMFF Opus) to an
// OpusHead (little-endian, RFC 7845) plus the pre-skip in 48 kHz
// samples. head is an owned dynamic buffer.
opus_head :: proc(dops: []byte, allocator := context.allocator) -> (head: [dynamic]byte, pre_skip: u16, err: Error) {
	reader := buf_new(dops)
	if err = buf_skip(&reader, 1); err != nil {
		return {}, 0, err
	}
	channels_raw, e1 := buf_take(&reader, 1)
	if e1 != nil {
		return {}, 0, e1
	}
	channels := channels_raw[0]
	pre_skip_value, e2 := buf_u16(&reader)
	if e2 != nil {
		return {}, 0, e2
	}
	pre_skip = pre_skip_value
	rate, e3 := buf_u32(&reader)
	if e3 != nil {
		return {}, 0, e3
	}
	gain, e4 := buf_u16(&reader)
	if e4 != nil {
		return {}, 0, e4
	}
	family_raw, e5 := buf_take(&reader, 1)
	if e5 != nil {
		return {}, 0, e5
	}
	family := family_raw[0]
	out, aerr := make([dynamic]byte, 0, 32, allocator)
	if aerr != nil {
		return {}, 0, aerr
	}
	fail := false
	fail_err: Error = nil
	if fail_err = safe_append_slice(&out, []byte{'O','p','u','s','H','e','a','d'}); fail_err != nil {
		fail = true
	}
	head_tail := [11]byte{
		1,
		channels,
		byte(pre_skip),
		byte(pre_skip >> 8),
		byte(rate),
		byte(rate >> 8),
		byte(rate >> 16),
		byte(rate >> 24),
		byte(gain),
		byte(gain >> 8),
		family,
	}
	if !fail {
		if fail_err = safe_append_slice(&out, head_tail[:]); fail_err != nil {
			fail = true
		}
	}
	if !fail && family != 0 {
		extra, e6 := buf_take(&reader, 2 + int(channels))
		if e6 != nil {
			fail = true
			fail_err = e6
		} else if fail_err = safe_append_slice(&out, extra); fail_err != nil {
			fail = true
		}
	}
	if fail {
		delete(out)
		return {}, 0, fail_err
	}
	return out, pre_skip, nil
}
