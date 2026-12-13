// The Matroska file header: EBML header, Segment size field placeholder,
// SeekHead, Info, and Tracks, with random UIDs.

package mux

import "core:time"

// Mkv_Header_Info is what header wrote and where the patched parts are.
Mkv_Header_Info :: struct {
	bytes:            [dynamic]byte,
	segment_size_at:  u64,
	segment:          u64,
	info_pos:         u64,
	tracks_pos:       u64,
	seek_head_len:    u64,
}

free_mkv_header_info :: proc(info: ^Mkv_Header_Info) {
	destroy_dynamic(&info.bytes)
}

// mkv_random_bytes makes unique-enough bytes for SegmentUID and
// TrackUIDs (time-seeded splitmix64 stream, no RNG dependency).
mkv_random_bytes :: proc(count: int) -> (bytes_out: [dynamic]byte, err: Error) {
	out_values, aerr := make([dynamic]byte, 0, count, context.allocator)
	if aerr != nil {
		return {}, aerr
	}
	state_value := u64(time.time_to_unix_nano(time.now()))
	state_value = state_value ~ (u64(count) * 0x9e37_79b9_7f4a_7c15)
	for len(out_values) < count {
		state_value += 0x9e37_79b9_7f4a_7c15
		z := state_value
		z = (z ~ (z >> 30)) * 0xbf58_476d_1ce4_e5b9
		z = (z ~ (z >> 27)) * 0x94d0_49bb_1331_11eb
		z = z ~ (z >> 31)
		shift_values := [8]uint{56, 48, 40, 32, 24, 16, 8, 0}
		for shift in shift_values {
			if len(out_values) >= count {
				break
			}
			if aerr2 := safe_append(&out_values, byte(z >> shift)); aerr2 != nil {
				delete(out_values)
				return {}, aerr2
			}
		}
	}
	return out_values, nil
}

// mkv_seek_head appends a SeekHead with 8-byte positions (so its size
// never changes when patched). Without Cues a Void of the matching
// size follows the entries instead.
mkv_seek_head :: proc(out: ^[dynamic]byte, info_pos: u64, tracks_pos: u64, cues_at: Maybe(u64), allocator := context.allocator) -> Error {
	inner, ierr := make([dynamic]byte, 0, 64, allocator)
	if ierr != nil {
		return ierr
	}
	defer destroy_dynamic(&inner)
	cues_pos_value: u64 = 0
	if cues_at != nil {
		cues_pos_value = cues_at.(u64)
	}
	seek_entries := [3]struct {
		id:  u32,
		pos: u64,
	}{
		{id = INFO, pos = info_pos},
		{id = TRACKS, pos = tracks_pos},
		{id = CUES, pos = cues_pos_value},
	}
	entry_total := 2
	if cues_at != nil {
		entry_total = 3
	}
	for entry_index in 0 ..< entry_total {
		seek_entry := seek_entries[entry_index]
		if err := mkv_write_seek_entry(&inner, seek_entry.id, seek_entry.pos); err != nil {
			return err
		}
	}
	if err := ebml_binary(out, SEEK_HEAD, inner[:]); err != nil {
		return err
	}
	if cues_at == nil {
		void_entry, verr := make([dynamic]byte, 0, 32, allocator)
		if verr != nil {
			return verr
		}
		defer destroy_dynamic(&void_entry)
		if err := mkv_write_seek_entry(&void_entry, CUES, 0); err != nil {
			return err
		}
		if len(void_entry) < 2 {
			return Mux_Error.Bad_Box_Size
		}
		void_body_len := len(void_entry) - 2
		void_body, berr := make([]byte, void_body_len, allocator)
		if berr != nil {
			return berr
		}
		write_err := ebml_binary(out, VOID, void_body)
		delete(void_body, allocator)
		return write_err
	}
	return nil
}

mkv_write_seek_entry :: proc(out: ^[dynamic]byte, entry_id: u32, entry_pos: u64) -> Error {
	inner, ierr := make([dynamic]byte, 0, 24, context.allocator)
	if ierr != nil {
		return ierr
	}
	defer destroy_dynamic(&inner)
	id_bytes := [4]byte{byte(entry_id >> 24), byte(entry_id >> 16), byte(entry_id >> 8), byte(entry_id)}
	if err := ebml_binary(&inner, SEEK_ID, id_bytes[:]); err != nil {
		return err
	}
	if err := ebml_put_uint8(&inner, SEEK_POSITION, entry_pos); err != nil {
		return err
	}
	return ebml_binary(out, SEEK, inner[:])
}

// mkv_write_header builds the file start: EBML header, a Segment of
// (for now) unknown size, the SeekHead, Info, and Tracks.
mkv_write_header :: proc(tracks: []Mkv_Track, duration_ms: f64, allocator := context.allocator) -> (info: Mkv_Header_Info, err: Error) {
	head_value, herr := make([dynamic]byte, 0, 1024, allocator)
	if herr != nil {
		return {}, herr
	}
	ebml_inner, ierr := make([dynamic]byte, 0, 64, allocator)
	if ierr != nil {
		delete(head_value)
		return {}, ierr
	}
	header_write_err: Error = nil
	if header_write_err = ebml_put_uint(&ebml_inner, EBML_VERSION, 1); header_write_err == nil {
		header_write_err = ebml_put_uint(&ebml_inner, EBML_READ_VERSION, 1)
	}
	if header_write_err == nil {
		header_write_err = ebml_put_uint(&ebml_inner, EBML_MAX_ID_LENGTH, 4)
	}
	if header_write_err == nil {
		header_write_err = ebml_put_uint(&ebml_inner, EBML_MAX_SIZE_LENGTH, 8)
	}
	if header_write_err == nil {
		header_write_err = ebml_put_string(&ebml_inner, DOC_TYPE, "matroska")
	}
	if header_write_err == nil {
		header_write_err = ebml_put_uint(&ebml_inner, DOC_TYPE_VERSION, 4)
	}
	if header_write_err == nil {
		header_write_err = ebml_put_uint(&ebml_inner, DOC_TYPE_READ_VERSION, 2)
	}
	if header_write_err == nil {
		header_write_err = ebml_binary(&head_value, EBML, ebml_inner[:])
	}
	delete(ebml_inner)
	if header_write_err != nil {
		delete(head_value)
		return {}, header_write_err
	}
	if write_err := ebml_put_id(&head_value, SEGMENT); write_err != nil {
		delete(head_value)
		return {}, write_err
	}
	segment_size_at := u64(len(head_value))
	if write_err := safe_append_slice(&head_value, []byte{0x01, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff}); write_err != nil {
		delete(head_value)
		return {}, write_err
	}
	segment_at := u64(len(head_value))
	uid_bytes, uerr := mkv_random_bytes(16 + 8 * len(tracks))
	if uerr != nil {
		delete(head_value)
		return {}, uerr
	}
	defer destroy_dynamic(&uid_bytes)
	info_inner, ierr2 := make([dynamic]byte, 0, 128, allocator)
	if ierr2 != nil {
		delete(head_value)
		return {}, ierr2
	}
	info_write_err: Error = nil
	if info_write_err = ebml_put_uint(&info_inner, TIMESTAMP_SCALE, u64(MKV_TIMESTAMP_SCALE)); info_write_err == nil {
		info_write_err = ebml_put_string(&info_inner, MUXING_APP, MKV_APP)
	}
	if info_write_err == nil {
		info_write_err = ebml_put_string(&info_inner, WRITING_APP, MKV_APP)
	}
	if info_write_err == nil {
		info_write_err = ebml_binary(&info_inner, SEGMENT_UID, uid_bytes[:16])
	}
	if info_write_err == nil {
		info_write_err = ebml_put_float(&info_inner, DURATION, duration_ms)
	}
	if info_write_err != nil {
		delete(info_inner)
		delete(head_value)
		return {}, info_write_err
	}
	tracks_inner, terr := make([dynamic]byte, 0, 256, allocator)
	if terr != nil {
		delete(info_inner)
		delete(head_value)
		return {}, terr
	}
	defer destroy_dynamic(&tracks_inner)
	for track, i in tracks {
		track_uid: u64 = 0
		for byte_index in 0 ..< 8 {
			track_uid = (track_uid << 8) | u64(uid_bytes[16 + i * 8 + byte_index])
		}
		track_uid |= 1
		entry_inner, eerr := make([dynamic]byte, 0, 128, allocator)
		if eerr != nil {
			delete(info_inner)
			delete(head_value)
			return {}, eerr
		}
		entry_write_err: Error = nil
		if entry_write_err = ebml_put_uint(&entry_inner, TRACK_NUMBER, u64(i) + 1); entry_write_err == nil {
			entry_write_err = ebml_put_uint(&entry_inner, TRACK_UID, track_uid)
		}
		track_type_value: u64 = TRACK_TYPE_SUBTITLE
		if track.kind == Kind.Video {
			track_type_value = TRACK_TYPE_VIDEO
		} else if track.kind == Kind.Audio {
			track_type_value = TRACK_TYPE_AUDIO
		}
		if entry_write_err == nil {
			entry_write_err = ebml_put_uint(&entry_inner, TRACK_TYPE, track_type_value)
		}
		lacing_value: u64 = 0
		if track.lacing {
			lacing_value = 1
		}
		if entry_write_err == nil {
			entry_write_err = ebml_put_uint(&entry_inner, FLAG_LACING, lacing_value)
		}
		if entry_write_err == nil {
			entry_write_err = safe_append_slice(&entry_inner, track.entry[:])
		}
		if entry_write_err != nil {
			delete(entry_inner)
			delete(info_inner)
			delete(head_value)
			return {}, entry_write_err
		}
		if write_err := ebml_binary(&tracks_inner, TRACK_ENTRY, entry_inner[:]); write_err != nil {
			delete(entry_inner)
			delete(info_inner)
			delete(head_value)
			return {}, write_err
		}
		delete(entry_inner)
	}
	seek_probe, serr := make([dynamic]byte, 0, 64, allocator)
	if serr != nil {
		delete(info_inner)
		delete(head_value)
		return {}, serr
	}
	seek_len_err := mkv_seek_head(&seek_probe, 0, 0, u64(0), allocator)
	seek_head_len := u64(len(seek_probe))
	delete(seek_probe)
	if seek_len_err != nil {
		delete(info_inner)
		delete(head_value)
		return {}, seek_len_err
	}
	info_pos := seek_head_len
	info_element_len, ilerr := ebml_element_len(INFO, u64(len(info_inner)))
	if ilerr != nil {
		delete(info_inner)
		delete(head_value)
		return {}, ilerr
	}
	tracks_pos, add_ok := checked_add_u64(info_pos, info_element_len)
	if !add_ok {
		delete(info_inner)
		delete(head_value)
		return {}, Mux_Error.Overflow
	}
	if write_err := mkv_seek_head(&head_value, info_pos, tracks_pos, u64(0), allocator); write_err != nil {
		delete(info_inner)
		delete(head_value)
		return {}, write_err
	}
	if write_err := ebml_binary(&head_value, INFO, info_inner[:]); write_err != nil {
		delete(info_inner)
		delete(head_value)
		return {}, write_err
	}
	delete(info_inner)
	if write_err := ebml_binary(&head_value, TRACKS, tracks_inner[:]); write_err != nil {
		delete(head_value)
		return {}, write_err
	}
	return Mkv_Header_Info{
		bytes = head_value,
		segment_size_at = segment_size_at,
		segment = segment_at,
		info_pos = info_pos,
		tracks_pos = tracks_pos,
		seek_head_len = seek_head_len,
	}, nil
}

