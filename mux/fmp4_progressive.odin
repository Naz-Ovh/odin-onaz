// The filled planned file turned into a regular MP4 in place: the
// fragments stay where they are, the head becomes a free box plus the
// 64-bit header of one mdat holding every fragment, the mfra is cut,
// and a moov with full sample tables pointing at the samples in place
// is written at the end. Only the index is written, not the media.

package mux

import "core:os"
import "core:slice"

// fmp4_to_progressive rewrites the planned file at path as a regular
// MP4 and returns its new size plus warnings (from reading the
// planned file and aligning its tracks). A file that is not a planned
// fragmented MP4, samples outside the fragments, or a value that does
// not fit its field is an error.
fmp4_to_progressive :: proc(path: string, allocator := context.allocator) -> (new_size: u64, warnings: Mux_Warnings, err: Error) {
	input_value, ierr := input_file(path, allocator)
	if ierr != nil {
		return 0, warnings, ierr
	}
	read_tracks, read_warnings, rerr := mp4_read(input_value, 0, allocator)
	input_free(input_value, allocator)
	warnings = read_warnings
	if rerr != nil {
		return 0, warnings, rerr
	}
	tracks, terr := fmp4_progressive_tracks(read_tracks, allocator)
	if terr != nil {
		return 0, warnings, terr
	}
	defer free_tracks(tracks, allocator)
	if len(tracks) == 0 {
		return 0, warnings, Mux_Error.No_Stream
	}
	file, ferr := os.open(path, {.Read, .Write})
	if ferr != nil {
		return 0, warnings, ferr
	}
	defer {
		close_err := os.close(file)
		if err == nil && close_err != nil {
			err = close_err
		}
	}
	ftyp_end, first_fragment, herr := fmp4_head_bounds(file)
	if herr != nil {
		return 0, warnings, herr
	}
	data_end, derr := fmp4_fragments_end(file, first_fragment)
	if derr != nil {
		return 0, warnings, derr
	}
	mdat_at: u64 = 0
	has_room := false
	if first_fragment >= 16 {
		candidate := first_fragment - 16
		if candidate >= ftyp_end + 8 {
			mdat_at = candidate
			has_room = true
		}
	}
	if !has_room {
		return 0, warnings, Mux_Error.Missing_Box
	}
	chunks_value, cerr := fmp4_progressive_chunks(tracks, allocator)
	if cerr != nil {
		return 0, warnings, cerr
	}
	defer destroy_dynamic(&chunks_value)
	for chunk in chunks_value {
		if chunk.offset < first_fragment || chunk.offset >= data_end {
			return 0, warnings, Mux_Error.Bad_Sample_Table
		}
	}
	edits, align_warnings, aerr := track_align(tracks[:], allocator)
	if aerr != nil {
		return 0, warnings, aerr
	}
	defer destroy_dynamic(&edits)
	for code_int in 0 ..< 5 {
		code_value := Warning_Code(code_int)
		warnings_add(&warnings, code_value, warnings_count(&align_warnings, code_value))
	}
	use_co64 := data_end > u64(max(u32))
	moov_value, merr := build_mp4_moov(tracks[:], chunks_value[:], 0, edits[:], use_co64, allocator)
	if merr != nil {
		return 0, warnings, merr
	}
	defer destroy_dynamic(&moov_value)
	free_len := mdat_at - ftyp_end
	free_len32, ferr2 := fit_u32_from_u64(free_len)
	if ferr2 != nil {
		return 0, warnings, ferr2
	}
	head_value, herr2 := make([dynamic]byte, 0, int(first_fragment - ftyp_end), allocator)
	if herr2 != nil {
		return 0, warnings, herr2
	}
	defer destroy_dynamic(&head_value)
	if err2 := fmp4_write_progressive_head(&head_value, free_len32, free_len, data_end - mdat_at); err2 != nil {
		return 0, warnings, err2
	}
	if werr := fmp4_write_at_exact(file, head_value[:], ftyp_end); werr != nil {
		return 0, warnings, werr
	}
	if data_end > u64(max(i64)) {
		return 0, warnings, Mux_Error.Overflow
	}
	if terr2 := os.truncate(file, i64(data_end)); terr2 != nil {
		return 0, warnings, terr2
	}
	if werr := fmp4_write_at_exact(file, moov_value[:], data_end); werr != nil {
		return 0, warnings, werr
	}
	if serr := os.sync(file); serr != nil {
		return 0, warnings, serr
	}
	total_size, add_ok := checked_add_u64(data_end, u64(len(moov_value)))
	if !add_ok {
		return 0, warnings, Mux_Error.Overflow
	}
	new_size = total_size
	return new_size, warnings, nil
}

fmp4_write_progressive_head :: proc(head: ^[dynamic]byte, free_len32: u32, free_len: u64, mdat_total: u64) -> Error {
	if err := put_u32_be(head, free_len32); err != nil {
		return err
	}
	if err := safe_append_slice(head, []byte{'f', 'r', 'e', 'e'}); err != nil {
		return err
	}
	// The free box totals free_len bytes (8 header + padding); the
	// 16-byte mdat header follows it.
	if free_len < 8 {
		return Mux_Error.Bad_Box_Size
	}
	if err := append_zeros(head, int(free_len - 8)); err != nil {
		return err
	}
	if err := put_u32_be(head, 1); err != nil {
		return err
	}
	if err := safe_append_slice(head, []byte{'m', 'd', 'a', 't'}); err != nil {
		return err
	}
	return put_u64_be(head, mdat_total)
}

// fmp4_progressive_tracks drops sample-less tracks and stable-sorts
// video first, as Rust's retain + sort_by_key did.
fmp4_progressive_tracks :: proc(read_tracks: [dynamic]Track, allocator := context.allocator) -> (tracks: [dynamic]Track, err: Error) {
	out_values, aerr := make([dynamic]Track, 0, len(read_tracks), allocator)
	if aerr != nil {
		free_tracks(read_tracks, allocator)
		return {}, aerr
	}
	pass_kinds := [2]bool{true, false}
	for pass_is_video in pass_kinds {
		for track in read_tracks {
			if len(track.samples) == 0 {
				free_one_track(track, allocator)
				continue
			}
			keep := (track.kind == Kind.Video) == pass_is_video
			if !keep {
				continue
			}
			if aerr2 := safe_append(&out_values, track); aerr2 != nil {
				// Ownership of every track is still in read_tracks;
				// freeing the output array only frees the array.
				if cap(out_values) > 0 {
					delete(out_values)
				}
				free_tracks(read_tracks, allocator)
				return {}, aerr2
			}
		}
	}
	// Tracks were copied (headers) into out_values; the source array
	// shell is freed without touching the transferred tracks.
	if cap(read_tracks) > 0 {
		delete(read_tracks)
	}
	return out_values, nil
}

fmp4_chunk_less :: proc(a: Mp4_Chunk, b: Mp4_Chunk) -> bool {
	return a.offset < b.offset
}

// fmp4_head_bounds returns the end of the ftyp box and the start of
// the first moof in the planned file.
fmp4_head_bounds :: proc(file: ^os.File) -> (ftyp_end: u64, first_fragment: u64, err: Error) {
	at: u64 = 0
	ftyp_end_value: u64 = 0
	has_ftyp := false
	for _ in 0 ..< 16 {
		head: [16]byte
		if rerr := fmp4_read_at_exact(file, head[:], at); rerr != nil {
			return 0, 0, rerr
		}
		parsed_header, header_ok := box_header_parse(head[:])
		if !header_ok {
			return 0, 0, Mux_Error.Bad_Box_Size
		}
		kind := parsed_header.kind
		header_size := parsed_header.header_size
		box_size := parsed_header.total
		end_pos, end_ok := checked_add_u64(at, box_size)
		if !end_ok || box_size < header_size {
			return 0, 0, Mux_Error.Bad_Box_Size
		}
		if equal_fourcc(kind, "ftyp") {
			ftyp_end_value = end_pos
			has_ftyp = true
		} else if equal_fourcc(kind, "moof") {
			if !has_ftyp {
				return 0, 0, Mux_Error.Missing_Box
			}
			return ftyp_end_value, at, nil
		}
		at = end_pos
	}
	return 0, 0, Mux_Error.Missing_Box
}

// fmp4_fragments_end returns where the top-level fragment boxes
// (moof/mdat/free/styp) from first stop: the mfra or end of file.
fmp4_fragments_end :: proc(file: ^os.File, first: u64) -> (end: u64, err: Error) {
	raw_len, lerr := os.file_size(file)
	if lerr != nil {
		return 0, lerr
	}
	if raw_len < 0 {
		return 0, Mux_Error.Overflow
	}
	file_len := u64(raw_len)
	at := first
	for at <= file_len && file_len - at >= 8 {
		head: [16]byte
		if at > u64(max(i64)) {
			return 0, Mux_Error.Overflow
		}
		n_read, rerr := os.read_at(file, head[:], i64(at))
		if n_read < 8 {
			break
		}
		_ = rerr
		size32_value := be_u32_at(head[:], 0)
		kind: [4]byte
		copy(kind[:], head[4:8])
		header_size: u64 = 8
		box_size: u64 = u64(size32_value)
		if size32_value == 1 && n_read == 16 {
			header_size = 16
			box_size = be_u64_at(head[:], 8)
		} else if size32_value == 0 {
			box_size = file_len - at
		}
		is_fragment := equal_fourcc(kind, "moof") || equal_fourcc(kind, "mdat") || equal_fourcc(kind, "free") || equal_fourcc(kind, "styp")
		if !is_fragment {
			return at, nil
		}
		end_pos, end_ok := checked_add_u64(at, box_size)
		if !end_ok || box_size < header_size {
			return 0, Mux_Error.Bad_Box_Size
		}
		at = end_pos
	}
	if at < file_len {
		return at, nil
	}
	return file_len, nil
}

// fmp4_progressive_chunks returns each track's samples in runs that
// sit back to back in the file (one per trun), at their file offsets,
// sorted by offset. A checked end-of-sample that overflows breaks the
// run, as an offset mismatch would.
fmp4_progressive_chunks :: proc(tracks: [dynamic]Track, allocator := context.allocator) -> (chunks: [dynamic]Mp4_Chunk, err: Error) {
	out_values, aerr := make([dynamic]Mp4_Chunk, 0, 16, allocator)
	if aerr != nil {
		return {}, aerr
	}
	for track, track_index in tracks {
		first_index := 0
		for i in 1 ..= len(track.samples) {
			breaks := i == len(track.samples)
			if !breaks {
				previous := track.samples[i - 1]
				previous_end, add_ok := checked_add_u64(previous.pos, u64(previous.size))
				if !add_ok || previous_end != track.samples[i].pos {
					breaks = true
				}
			}
			if breaks {
				new_chunk := Mp4_Chunk{
					track = track_index,
					first = first_index,
					count = i - first_index,
					offset = track.samples[first_index].pos,
				}
				if aerr2 := safe_append(&out_values, new_chunk); aerr2 != nil {
					delete(out_values)
					return {}, aerr2
				}
				first_index = i
			}
		}
	}
	slice.stable_sort_by(out_values[:], fmp4_chunk_less)
	return out_values, nil
}