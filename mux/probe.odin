// Which container an input is, from its first bytes.

package mux

// Format is the container of an input, from its first bytes.
Format :: enum {
	// ISO BMFF: MP4, M4A, fMP4 / CMAF segments.
	Mp4,
	MpegTs,
	// Raw AAC in ADTS frames (HLS packed audio, optionally with ID3).
	Adts,
	// Matroska / WebM (EBML header; the MKV muxer only).
	Matroska,
	Unknown,
}

probe_input :: proc(input: Input, allocator := context.allocator) -> (format: Format, err: Error) {
	head, herr := make([]byte, 4096, allocator)
	if herr != nil {
		return .Unknown, herr
	}
	defer delete(head, allocator)
	reader, rerr := concat_reader_open(input, allocator)
	if rerr != nil {
		return .Unknown, rerr
	}
	defer concat_reader_close(&reader)
	read_count := 0
	for read_count < len(head) {
		n, read_err := concat_reader_read(&reader, head[read_count:])
		if read_err != nil {
			return .Unknown, read_err
		}
		if n == 0 {
			break
		}
		read_count += n
	}
	return sniff_format(head[:read_count]), nil
}

sniff_format :: proc(head: []byte) -> Format {
	if len(head) >= 8 {
		box_kind := head[4:8]
		is_mp4 := bytes_equal_string(box_kind, "ftyp") || bytes_equal_string(box_kind, "styp") || bytes_equal_string(box_kind, "moov") || bytes_equal_string(box_kind, "moof") || bytes_equal_string(box_kind, "sidx") || bytes_equal_string(box_kind, "free") || bytes_equal_string(box_kind, "mdat") || bytes_equal_string(box_kind, "skip") || bytes_equal_string(box_kind, "wide")
		if is_mp4 {
			return .Mp4
		}
	}
	if len(head) > 0 && head[0] == 0x47 && (len(head) <= TS_PACKET || head[TS_PACKET] == 0x47) {
		return .MpegTs
	}
	if len(head) >= 4 && head[0] == 0x1a && head[1] == 0x45 && head[2] == 0xdf && head[3] == 0xa3 && is_matroska(head) {
		return .Matroska
	}
	after_id3 := 0
	if tag_len, has_tag := id3_len(head); has_tag {
		after_id3 = tag_len
	}
	if after_id3 <= len(head) {
		_, is_adts := adts_parse(head[after_id3:])
		if is_adts {
			return .Adts
		}
	}
	return .Unknown
}

// is_matroska reports whether head is an EBML header whose DocType is
// webm or matroska. A header cut off by a short read counts too.
is_matroska :: proc(head: []byte) -> bool {
	if len(head) < 4 {
		return false
	}
	declared, value_len, _, value_ok := ebml_vint(head[4:])
	if !value_ok {
		return false
	}
	body_start := 4 + value_len
	body := head[body_start:]
	body_len := len(body)
	if declared < u64(body_len) {
		body_len = int(declared)
	}
	// Scratch elements on the temp allocator: valid for this call only,
	// reclaimed when the caller resets its temp arena (no heap ownership).
	elements, err := ebml_children(body[:body_len], context.temp_allocator)
	if err != nil {
		return true
	}
	doc_body, found := ebml_find(elements[:], DOC_TYPE)
	if !found {
		return true
	}
	doc_type := ebml_string_view(doc_body)
	return doc_type == "webm" || doc_type == "matroska"
}