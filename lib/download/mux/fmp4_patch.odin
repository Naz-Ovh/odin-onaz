// A copied fragment made part of the planned output: every moof in it
// gets the output's track id and sequence number, in place.

package mux

import "core:os"

// FMP4_MAX_MOOF: moof boxes larger than this are refused (they hold
// no samples).
FMP4_MAX_MOOF :: 64 << 20
// FMP4_TFHD_BASE_DATA_OFFSET: base_data_offset present (absolute).
FMP4_TFHD_BASE_DATA_OFFSET :: 0x1

fmp4_read_at_exact :: proc(file: ^os.File, buf: []byte, offset: u64) -> Error {
	if offset > u64(max(i64)) {
		return Mux_Error.Overflow
	}
	done := 0
	for done < len(buf) {
		n, rerr := os.read_at(file, buf[done:], i64(offset) + i64(done))
		if n > 0 {
			done += n
		}
		if rerr != nil {
			if done > 0 {
				// Short read: keep trying only while progress is made
				// by the loop condition; a zero-progress error is fatal.
				if n == 0 {
					return Mux_Error.Truncated
				}
				continue
			}
			return Mux_Error.Truncated
		}
		if n == 0 {
			return Mux_Error.Truncated
		}
	}
	return nil
}

fmp4_write_at_exact :: proc(file: ^os.File, buf: []byte, offset: u64) -> Error {
	if offset > u64(max(i64)) {
		return Mux_Error.Overflow
	}
	done := 0
	for done < len(buf) {
		n, werr := os.write_at(file, buf[done:], i64(offset) + i64(done))
		if n > 0 {
			done += n
		}
		if werr != nil {
			return werr
		}
		if n == 0 {
			return Mux_Error.Changed_Size
		}
	}
	return nil
}

// fmp4_patch_fragment patches the boxes of the fragment at place in
// file: tfhd track id track_id, an absolute base data offset moved
// with the fragment, and mfhd sequence numbers rising through the
// file. A box running past the fragment, or a moof over 64 MiB, is an
// error.
fmp4_patch_fragment :: proc(file: ^os.File, place: ^Fmp4_Place, track_id: u32, allocator := context.allocator) -> Error {
	end_pos, add_ok := checked_add_u64(place.dst, place.len)
	if !add_ok {
		return Mux_Error.Overflow
	}
	pos := place.dst
	moofs_seen: u32 = 0
	for end_pos - pos >= 8 {
		head: [8]byte
		if rerr := fmp4_read_at_exact(file, head[:], pos); rerr != nil {
			return rerr
		}
		size32_value := be_u32_at(head[:], 0)
		kind: [4]byte
		copy(kind[:], head[4:8])
		header_size: u64 = 8
		box_size: u64 = u64(size32_value)
		if size32_value == 1 {
			wide_bytes: [8]byte
			wide_at, add_ok2 := checked_add_u64(pos, 8)
			if !add_ok2 {
				return Mux_Error.Overflow
			}
			if rerr := fmp4_read_at_exact(file, wide_bytes[:], wide_at); rerr != nil {
				return rerr
			}
			header_size = 16
			box_size = be_u64_at(wide_bytes[:], 0)
		} else if size32_value == 0 {
			box_size = end_pos - pos
		}
		box_end_pos, end_ok := checked_add_u64(pos, box_size)
		if box_size < header_size || !end_ok || box_end_pos > end_pos {
			return Mux_Error.Bad_Box_Size
		}
		if equal_fourcc(kind, "moof") {
			if box_size > FMP4_MAX_MOOF {
				return Mux_Error.Box_Too_Large
			}
			moof_len, ierr := index_from_u64(box_size)
			if ierr != nil {
				return ierr
			}
			moof_buf, berr := make([]byte, moof_len, allocator)
			if berr != nil {
				return berr
			}
			if rerr := fmp4_read_at_exact(file, moof_buf, pos); rerr != nil {
				delete(moof_buf, allocator)
				return rerr
			}
			// Wrapping: sequence numbers only have to rise within a file.
			sequence_extra := moofs_seen
			if sequence_extra > 255 {
				sequence_extra = 255
			}
			sequence_value := place.order * 256 + sequence_extra + 1
			moved_delta := pos - place.dst
			moved_from, add_ok3 := checked_add_u64(place.src, moved_delta)
			if !add_ok3 {
				delete(moof_buf, allocator)
				return Mux_Error.Overflow
			}
			header_len_int, ierr2 := index_from_u64(header_size)
			if ierr2 != nil {
				delete(moof_buf, allocator)
				return ierr2
			}
			perr := fmp4_patch_moof(moof_buf, header_len_int, sequence_value, track_id, moved_from, pos)
			if perr != nil {
				delete(moof_buf, allocator)
				return perr
			}
			if werr := fmp4_write_at_exact(file, moof_buf, pos); werr != nil {
				delete(moof_buf, allocator)
				return werr
			}
			delete(moof_buf, allocator)
			moofs_seen += 1
		}
		pos = box_end_pos
	}
	return nil
}

// fmp4_box_at parses one box header at data[at..limit): kind, payload
// range, and next offset. ok is false on a bad or overrunning size.
fmp4_box_at :: proc(data: []byte, at: int, limit: int) -> (kind: [4]byte, payload_start: int, payload_end: int, next_at: int, ok: bool) {
	if at < 0 || limit > len(data) || limit - at < 8 {
		return kind, 0, 0, 0, false
	}
	parsed_header, header_ok := box_header_parse(data[at:limit])
	if !header_ok {
		return parsed_header.kind, 0, 0, 0, false
	}
	kind = parsed_header.kind
	box_size := parsed_header.total
	if parsed_header.open_ended {
		box_size = u64(limit - at)
	}
	if box_size < parsed_header.header_size || box_size > u64(limit - at) {
		return kind, 0, 0, 0, false
	}
	payload_start = at + int(parsed_header.header_size)
	payload_end = at + int(box_size)
	return kind, payload_start, payload_end, payload_end, true
}

fmp4_patch_moof :: proc(moof: []byte, header_len: int, sequence_value: u32, track_id: u32, moved_from: u64, moved_to: u64) -> Error {
	at := header_len
	for at < len(moof) {
		kind, payload_start, payload_end, next_at, box_ok := fmp4_box_at(moof, at, len(moof))
		if !box_ok {
			return Mux_Error.Bad_Box_Size
		}
		if equal_fourcc(kind, "mfhd") {
			if payload_end - payload_start >= 8 {
				// Full header (4 bytes) then the sequence number.
				field_at := payload_start + 4
				be_put_u32(moof[field_at:field_at + 4], sequence_value)
			}
		} else if equal_fourcc(kind, "traf") {
			inner_at := payload_start
			for inner_at < payload_end {
				inner_kind, inner_start, inner_end, inner_next, inner_ok := fmp4_box_at(moof, inner_at, payload_end)
				if !inner_ok {
					return Mux_Error.Bad_Box_Size
				}
				if equal_fourcc(inner_kind, "tfhd") {
					if perr := fmp4_patch_tfhd(moof[inner_start:inner_end], track_id, moved_from, moved_to); perr != nil {
						return perr
					}
				}
				inner_at = inner_next
			}
		}
		at = next_at
	}
	return nil
}

fmp4_patch_tfhd :: proc(tfhd: []byte, track_id: u32, moved_from: u64, moved_to: u64) -> Error {
	if len(tfhd) < 8 {
		return Mux_Error.Truncated
	}
	flags_value := be_u32_at(tfhd, 0) & 0x00ff_ffff
	be_put_u32(tfhd[4:8], track_id)
	if flags_value & FMP4_TFHD_BASE_DATA_OFFSET != 0 {
		if len(tfhd) < 16 {
			return Mux_Error.Truncated
		}
		base_value := be_u64_at(tfhd, 8)
		// Wrapping: a base before the fragment (a broken file) stays
		// broken the same way instead of panicking, as in Rust.
		moved_base := base_value - moved_from + moved_to
		be_put_u64(tfhd[8:16], moved_base)
	}
	return nil
}