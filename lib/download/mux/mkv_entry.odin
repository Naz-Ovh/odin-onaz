// TrackEntry parsing for Matroska/WebM inputs: the wanted tracks by
// track number, their copied entry bytes, and content-encoding
// refusal.

package mux

mkv_fit_i64 :: proc(value: u64) -> (fitted: i64, err: Error) {
	if value > u64(max(i64)) {
		return 0, Mux_Error.Does_Not_Fit
	}
	return i64(value), nil
}

// mkv_load loads a whole sized element body bounded by MKV_MAX_META.
// The result is an owned slice; unknown size or an oversized element
// is an error.
mkv_load :: proc(stream: ^Ebml_Stream, header: ^Ebml_Header, allocator := context.allocator) -> (body: []byte, err: Error) {
	size_maybe := header.size
	if size_maybe == nil {
		return nil, Mux_Error.Bad_Ebml_Size
	}
	size_value := size_maybe.(u64)
	if size_value > MKV_MAX_META {
		return nil, Mux_Error.Box_Too_Large
	}
	return ebml_stream_read_vec(stream, size_value, allocator)
}

// mkv_check_doc_type loads the EBML header and requires a webm or
// matroska DocType.
mkv_check_doc_type :: proc(stream: ^Ebml_Stream, header: ^Ebml_Header, allocator := context.allocator) -> Error {
	body_value, lerr := mkv_load(stream, header, allocator)
	if lerr != nil {
		return lerr
	}
	defer delete(body_value, allocator)
	elements, cerr := ebml_children(body_value, allocator)
	if cerr != nil {
		return cerr
	}
	defer delete(elements)
	doc_body, found := ebml_find(elements[:], DOC_TYPE)
	doc_type := ""
	if found {
		doc_type = ebml_string_view(doc_body)
	}
	if doc_type != "webm" && doc_type != "matroska" {
		return Mux_Error.Bad_Descriptor
	}
	return nil
}

// mkv_parse_entry parses one TrackEntry body. has is false for a track
// of another kind or a kind not wanted. Encrypted tracks are refused.
mkv_parse_entry :: proc(body: []byte, input_index: int, want: []Kind, allocator := context.allocator) -> (number: u64, parsed: Mkv_Parsed, has: bool, err: Error) {
	elements, cerr := ebml_children(body, allocator)
	if cerr != nil {
		return 0, {}, false, cerr
	}
	defer delete(elements)
	track_kind: Kind
	kind_found := false
	type_body, type_found := ebml_find(elements[:], TRACK_TYPE)
	if type_found {
		type_value := ebml_uint(type_body)
		if type_value == TRACK_TYPE_VIDEO {
			track_kind = Kind.Video
			kind_found = true
		} else if type_value == TRACK_TYPE_AUDIO {
			track_kind = Kind.Audio
			kind_found = true
		}
	}
	if !kind_found {
		return 0, {}, false, nil
	}
	if !ts_want_contains(want, track_kind) {
		return 0, {}, false, nil
	}
	number_body, number_found := ebml_find(elements[:], TRACK_NUMBER)
	if !number_found {
		return 0, {}, false, Mux_Error.Bad_Sample_Table
	}
	number = ebml_uint(number_body)
	encodings_body, encodings_found := ebml_find(elements[:], CONTENT_ENCODINGS)
	if encodings_found {
		encoding_elements, eerr := ebml_children(encodings_body, allocator)
		if eerr != nil {
			return 0, {}, false, eerr
		}
		defer delete(encoding_elements)
		for encoding_element in encoding_elements {
			if encoding_element.id != CONTENT_ENCODING {
				continue
			}
			inner_elements, ierr := ebml_children(encoding_element.body, allocator)
			if ierr != nil {
				return 0, {}, false, ierr
			}
			_, encryption_found := ebml_find(inner_elements[:], CONTENT_ENCRYPTION)
			delete(inner_elements)
			if encryption_found {
				return 0, {}, false, Mux_Error.Protected_Content
			}
		}
	}
	codec_text := ""
	codec_body, codec_found := ebml_find(elements[:], CODEC_ID)
	if codec_found {
		cloned_codec, codec_err := ebml_string(codec_body, allocator)
		if codec_err != nil {
			return 0, {}, false, codec_err
		}
		codec_text = cloned_codec
	}
	entry_value, entry_err := make([dynamic]byte, 0, 64, allocator)
	if entry_err != nil {
		if len(codec_text) > 0 {
			delete(codec_text, allocator)
		}
		return 0, {}, false, entry_err
	}
	for element in elements {
		if mkv_id_is_copied(element.id) {
			if aerr := safe_append_slice(&entry_value, element.raw); aerr != nil {
				delete(entry_value)
				if len(codec_text) > 0 {
					delete(codec_text, allocator)
				}
				return 0, {}, false, aerr
			}
		}
	}
	default_duration_value: Maybe(u64)
	duration_body, duration_found := ebml_find(elements[:], DEFAULT_DURATION)
	if duration_found {
		duration_uint := ebml_uint(duration_body)
		if duration_uint > 0 {
			default_duration_value = duration_uint
		}
	}
	frames_value, ferr := make([dynamic]Mkv_Frame, 0, 16, allocator)
	if ferr != nil {
		delete(entry_value)
		if len(codec_text) > 0 {
			delete(codec_text, allocator)
		}
		return 0, {}, false, ferr
	}
	extras_value, xerr := make([dynamic]Mkv_Extra_At, 0, 4, allocator)
	if xerr != nil {
		delete(entry_value)
		delete(frames_value)
		if len(codec_text) > 0 {
			delete(codec_text, allocator)
		}
		return 0, {}, false, xerr
	}
	parsed_value := Mkv_Parsed{
		track = Mkv_Track{
			kind = track_kind,
			input = input_index,
			source = Source{kind = Source_Kind.Direct},
			codec = codec_text,
			entry = entry_value,
			frames = frames_value,
			extras = extras_value,
			anchored = true,
		},
		default_duration = default_duration_value,
		last_lace = 1,
	}
	return number, parsed_value, true, nil
}

// mkv_read_tracks reads the wanted tracks of a Tracks element body
// into parsed list and the number map.
mkv_read_tracks :: proc(body: []byte, input_index: int, want: []Kind, parsed_tracks: ^[dynamic]Mkv_Parsed, by_number: ^[dynamic]Mkv_Number_At, allocator := context.allocator) -> Error {
	elements, cerr := ebml_children(body, allocator)
	if cerr != nil {
		return cerr
	}
	defer delete(elements)
	for element in elements {
		if element.id != TRACK_ENTRY {
			continue
		}
		number_value, parsed_value, has_value, perr := mkv_parse_entry(element.body, input_index, want, allocator)
		if perr != nil {
			return perr
		}
		if !has_value {
			continue
		}
		number_entry := Mkv_Number_At{number = number_value, index = len(parsed_tracks^)}
		if aerr := safe_append(parsed_tracks, parsed_value); aerr != nil {
			free_mkv_parsed(&parsed_value, allocator)
			return aerr
		}
		if aerr := safe_append(by_number, number_entry); aerr != nil {
			return aerr
		}
	}
	return nil
}

// Mkv_Number_At maps a track number to its parsed-track index.
Mkv_Number_At :: struct {
	number: u64,
	index:  int,
}

mkv_number_lookup :: proc(by_number: []Mkv_Number_At, number: u64) -> (index: int, found: bool) {
	for entry in by_number {
		if entry.number == number {
			return entry.index, true
		}
	}
	return 0, false
}

free_mkv_parsed :: proc(parsed: ^Mkv_Parsed, allocator := context.allocator) {
	free_mkv_track(&parsed.track, allocator)
}

// mkv_track_of returns the first track of kind in a Tracks body: its
// track number and the track as the writer takes it (no frames).
mkv_track_of :: proc(tracks_body: []byte, kind: Kind, allocator := context.allocator) -> (number: u64, track: Mkv_Track, found: bool, err: Error) {
	elements, cerr := ebml_children(tracks_body, allocator)
	if cerr != nil {
		return 0, {}, false, cerr
	}
	defer delete(elements)
	want := [1]Kind{kind}
	for element in elements {
		if element.id != TRACK_ENTRY {
			continue
		}
		number_value, parsed_value, has_value, perr := mkv_parse_entry(element.body, 0, want[:], allocator)
		if perr != nil {
			return 0, {}, false, perr
		}
		if has_value {
			return number_value, parsed_value.track, true, nil
		}
	}
	return 0, {}, false, nil
}