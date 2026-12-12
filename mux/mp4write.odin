// Writing the file: the chunk plan, ftyp, moov first (faststart) or
// last, then mdat with samples copied in chunk order through the
// Paced writer. Default layout is IDM's CMp4Converter: 32-byte ftyp,
// 8-byte free, mdat at 0x28 holding all video samples then all audio
// samples, moov at the end; past 4 GiB the free box becomes the
// 64-bit mdat header in the same 16 bytes.

package mux

import "base:runtime"
import "core:os"

MP4_MOVIE_TIMESCALE :: 1000
MP4_CHUNK_SECONDS :: 1
MP4_CHUNK_BYTES :: 4 << 20
MP4_FTYP_LEN :: 32

// Mp4_Options are output layout choices. The default is IDM's.
Mp4_Options :: struct {
	// moov before mdat (playable while still being copied).
	faststart: bool,
	// Alternate ~1 s chunks of each track in mdat.
	interleave: bool,
}

// Mp4_Chunk is a run of consecutive samples of one track copied
// together. offset is from the start of the media data (set by the
// planner; the progressive converter passes absolute offsets with
// data_start 0). start_seconds only orders interleaved chunks.
Mp4_Chunk :: struct {
	track:         int,
	first:         int,
	count:         int,
	offset:        u64,
	start_seconds: f64,
}

plan_mp4_chunks :: proc(tracks: []Track, interleave: bool, allocator := context.allocator) -> (chunks: [dynamic]Mp4_Chunk, err: Error) {
	per_track, perr := make([][dynamic]Mp4_Chunk, len(tracks), allocator)
	if perr != nil {
		return {}, perr
	}
	defer delete(per_track, allocator)
	defer {
		for track_chunks in per_track {
			if cap(track_chunks) > 0 {
				delete(track_chunks)
			}
		}
	}
	for track, track_index in tracks {
		list, lerr := make([dynamic]Mp4_Chunk, 0, 4, allocator)
		if lerr != nil {
			return {}, lerr
		}
		per_track[track_index] = list
		limit := u64(track.timescale) * MP4_CHUNK_SECONDS
		first := 0
		time_ticks: u64 = 0
		bytes_count: u64 = 0
		dts: u64 = 0
		for sample, i in track.samples {
			if i > first && (time_ticks >= limit || bytes_count + u64(sample.size) > MP4_CHUNK_BYTES) {
				start_ticks := dts - time_ticks
				new_chunk := Mp4_Chunk{
					track = track_index,
					first = first,
					count = i - first,
					start_seconds = ticks_seconds_u64(start_ticks, track.timescale),
				}
				if aerr := safe_append(&per_track[track_index], new_chunk); aerr != nil {
					return {}, aerr
				}
				first = i
				time_ticks = 0
				bytes_count = 0
			}
			next_time, ok1 := checked_add_u64(time_ticks, u64(sample.duration))
			if !ok1 {
				return {}, Mux_Error.Overflow
			}
			time_ticks = next_time
			next_bytes, ok2 := checked_add_u64(bytes_count, u64(sample.size))
			if !ok2 {
				return {}, Mux_Error.Overflow
			}
			bytes_count = next_bytes
			next_dts, ok3 := checked_add_u64(dts, u64(sample.duration))
			if !ok3 {
				return {}, Mux_Error.Overflow
			}
			dts = next_dts
		}
		if first < len(track.samples) {
			new_chunk := Mp4_Chunk{
				track = track_index,
				first = first,
				count = len(track.samples) - first,
				start_seconds = ticks_seconds_u64(dts - time_ticks, track.timescale),
			}
			if aerr := safe_append(&per_track[track_index], new_chunk); aerr != nil {
				return {}, aerr
			}
		}
	}
	out_values, oerr := make([dynamic]Mp4_Chunk, 0, 16, allocator)
	if oerr != nil {
		return {}, oerr
	}
	// Emit in order, assigning media offsets. Interleaving k-way
	// merges the per-track lists (each already in start order) by
	// (start_seconds, track), stable within a track.
	positions, poserr := make([]int, len(tracks), allocator)
	if poserr != nil {
		delete(out_values)
		return {}, poserr
	}
	defer delete(positions, allocator)
	media_offset: u64 = 0
	for {
		next_track := -1
		next_start := 0.0
		for track_index in 0 ..< len(tracks) {
			position := positions[track_index]
			if position >= len(per_track[track_index]) {
				continue
			}
			candidate := per_track[track_index][position]
			if !interleave {
				next_track = track_index
				break
			}
			if next_track < 0 || candidate.start_seconds < next_start {
				next_track = track_index
				next_start = candidate.start_seconds
			}
		}
		if next_track < 0 {
			break
		}
		chunk_value := per_track[next_track][positions[next_track]]
		positions[next_track] += 1
		chunk_value.offset = media_offset
		chunk_bytes: u64 = 0
		track_samples := tracks[next_track].samples
		for sample_index in chunk_value.first ..< chunk_value.first + chunk_value.count {
			next_bytes, ok := checked_add_u64(chunk_bytes, u64(track_samples[sample_index].size))
			if !ok {
				delete(out_values)
				return {}, Mux_Error.Overflow
			}
			chunk_bytes = next_bytes
		}
		next_offset, ok := checked_add_u64(media_offset, chunk_bytes)
		if !ok {
			delete(out_values)
			return {}, Mux_Error.Overflow
		}
		media_offset = next_offset
		if aerr := safe_append(&out_values, chunk_value); aerr != nil {
			delete(out_values)
			return {}, aerr
		}
	}
	return out_values, nil
}

// mp4_ftyp appends the fixed 32-byte ftyp box.
mp4_ftyp :: proc(out: ^[dynamic]byte) -> Error {
	ftyp_start, berr := box_begin(out, make_fourcc('f', 't', 'y', 'p'))
	if berr != nil {
		return berr
	}
	if err := safe_append_slice(out, []byte{'i', 's', 'o', 'm'}); err != nil {
		return err
	}
	if err := put_u32_be(out, 1); err != nil {
		return err
	}
	if err := safe_append_slice(out, []byte{'i', 's', 'o', 'm', 'i', 's', 'o', '2', 'a', 'v', 'c', '1', 'm', 'p', '4', '1'}); err != nil {
		return err
	}
	return box_end(out, ftyp_start)
}

// mp4_mdat_header appends the 16 bytes before the media data: an
// 8-byte free plus a 32-bit mdat header, or one 64-bit mdat header
// past 4 GiB.
mp4_mdat_header :: proc(out: ^[dynamic]byte, data_len: u64) -> Error {
	total_with_header, add_ok := checked_add_u64(data_len, 8)
	if !add_ok {
		return Mux_Error.Overflow
	}
	if total_with_header <= u64(max(u32)) {
		if err := put_u32_be(out, 8); err != nil {
			return err
		}
		if err := safe_append_slice(out, []byte{'f', 'r', 'e', 'e'}); err != nil {
			return err
		}
		if err := put_u32_be(out, u32(total_with_header)); err != nil {
			return err
		}
		return safe_append_slice(out, []byte{'m', 'd', 'a', 't'})
	}
	total_wide, add_ok2 := checked_add_u64(data_len, 16)
	if !add_ok2 {
		return Mux_Error.Overflow
	}
	if err := put_u32_be(out, 1); err != nil {
		return err
	}
	if err := safe_append_slice(out, []byte{'m', 'd', 'a', 't'}); err != nil {
		return err
	}
	return put_u64_be(out, total_wide)
}

// Mp4_Sample_Reader reads sample bytes in the copy pass (also usable
// by later writers). Exactly one backing reader is open when opened.
Mp4_Sample_Reader :: struct {
	kind:       Source_Kind,
	reader:     Concat_Reader,
	direct_pos: u64,
	cursor:     Ts_Frame_Cursor,
	opened:     bool,
	allocator:  runtime.Allocator,
}

mp4_sample_reader_open :: proc(reader: ^Mp4_Sample_Reader, input: Input, source: Source, allocator := context.allocator) -> Error {
	if source.kind == Source_Kind.Direct {
		concat_reader, rerr := concat_reader_open(input, allocator)
		if rerr != nil {
			return rerr
		}
		reader^ = Mp4_Sample_Reader{kind = source.kind, reader = concat_reader, opened = true, allocator = allocator}
		return nil
	}
	cursor_value, cerr := ts_frame_cursor_new(input, source, allocator)
	if cerr != nil {
		return cerr
	}
	reader^ = Mp4_Sample_Reader{kind = source.kind, cursor = cursor_value, opened = true, allocator = allocator}
	return nil
}

mp4_sample_reader_close :: proc(reader: ^Mp4_Sample_Reader) {
	if !reader.opened {
		return
	}
	if reader.kind == Source_Kind.Direct {
		concat_reader_close(&reader.reader)
	} else {
		ts_frame_cursor_free(&reader.cursor)
	}
	reader.opened = false
}

mp4_close_sample_readers :: proc(readers: []Mp4_Sample_Reader, allocator := context.allocator) {
	for i in 0 ..< len(readers) {
		mp4_sample_reader_close(&readers[i])
	}
	if len(readers) > 0 {
		delete(readers, allocator)
	}
}

// mp4_sample_read clears out and fills it with one sample's bytes.
// TS frames must match the indexed size exactly; a mismatch means the
// input changed between the index and copy passes.
mp4_sample_read :: proc(reader: ^Mp4_Sample_Reader, sample: ^Sample, out: ^[dynamic]byte) -> Error {
	if rerr := resize(out, 0); rerr != nil {
		return rerr
	}
	if reader.kind == Source_Kind.Direct {
		if serr := concat_reader_seek_to(&reader.reader, &reader.direct_pos, sample.pos); serr != nil {
			return serr
		}
		size_count, ierr := index_from_u64(u64(sample.size))
		if ierr != nil {
			return ierr
		}
		if rerr2 := resize(out, size_count); rerr2 != nil {
			return rerr2
		}
		if rerr3 := concat_reader_read_exact(&reader.reader, out^[:size_count]); rerr3 != nil {
			return rerr3
		}
		next_pos, add_ok := checked_add_u64(reader.direct_pos, u64(sample.size))
		if !add_ok {
			return Mux_Error.Overflow
		}
		reader.direct_pos = next_pos
		return nil
	}
	frame_size, has_frame, ferr := ts_frame_cursor_next(&reader.cursor, out)
	if ferr != nil {
		return ferr
	}
	if !has_frame || frame_size != int(sample.size) {
		return Mux_Error.Input_Changed
	}
	return nil
}

// mp4_write writes tracks (video first, as indexed) to out_path and
// returns the output file size. inputs are indexed by Track.input.
// progress may be nil; warnings carry track_align's unrelated-clock
// count. On error the partial output file is left for the caller to
// remove (as with the Rust muxers).
mp4_write :: proc(out_path: string, inputs: []Input, tracks: []Track, options: Mp4_Options, progress: ^Progress_Sink, allocator := context.allocator) -> (size: u64, warnings: Mux_Warnings, err: Error) {
	chunks, cerr := plan_mp4_chunks(tracks, options.interleave, allocator)
	if cerr != nil {
		return {}, warnings, cerr
	}
	defer destroy_dynamic(&chunks)
	data_len: u64 = 0
	for i in 0 ..< len(tracks) {
		track_size, serr := track_data_size(&tracks[i])
		if serr != nil {
			return {}, warnings, serr
		}
		next_len, add_ok := checked_add_u64(data_len, track_size)
		if !add_ok {
			return {}, warnings, Mux_Error.Overflow
		}
		data_len = next_len
	}
	edits, align_warnings, aerr := track_align(tracks, allocator)
	warnings = align_warnings
	if aerr != nil {
		return {}, warnings, aerr
	}
	defer destroy_dynamic(&edits)
	header_len: u64 = MP4_FTYP_LEN + 16
	moov_bytes: [dynamic]byte
	data_start: u64 = header_len
	if options.faststart {
		use_co64 := false
		for {
			candidate, berr := build_mp4_moov(tracks, chunks[:], 0, edits[:], use_co64, allocator)
			if berr != nil {
				return {}, warnings, berr
			}
			candidate_start, add_ok := checked_add_u64(header_len, u64(len(candidate)))
			if !add_ok {
				delete(candidate)
				return {}, warnings, Mux_Error.Overflow
			}
			need_co64 := false
			total_end, add_ok2 := checked_add_u64(candidate_start, data_len)
			if !add_ok2 || total_end > u64(max(u32)) {
				need_co64 = true
			}
			if need_co64 == use_co64 {
				// The candidate was built with data_start 0 to measure
				// its length; rebuild at the real start (same co64
				// choice, so the length is unchanged).
				delete(candidate)
				final_moov, final_err := build_mp4_moov(tracks, chunks[:], candidate_start, edits[:], use_co64, allocator)
				if final_err != nil {
					return {}, warnings, final_err
				}
				moov_bytes = final_moov
				data_start = candidate_start
				break
			}
			delete(candidate)
			use_co64 = need_co64
		}
	} else {
		use_co64 := false
		total_end, add_ok := checked_add_u64(header_len, data_len)
		if !add_ok || total_end > u64(max(u32)) {
			use_co64 = true
		}
		built_moov, berr := build_mp4_moov(tracks, chunks[:], header_len, edits[:], use_co64, allocator)
		if berr != nil {
			return {}, warnings, berr
		}
		moov_bytes = built_moov
	}
	defer destroy_dynamic(&moov_bytes)
	if progress != nil {
		progress_total, add_ok := checked_add_u64(progress.done, data_len)
		if !add_ok {
			return {}, warnings, Mux_Error.Overflow
		}
		progress_sink_set_total(progress, progress_total)
	}
	file, ferr := os.create(out_path)
	if ferr != nil {
		return {}, warnings, ferr
	}
	defer {
		close_err := os.close(file)
		if err == nil && close_err != nil {
			err = close_err
		}
	}
	writer: Paced_Writer
	if perr := paced_new(file, &writer, allocator); perr != nil {
		return {}, warnings, perr
	}
	defer paced_abort(&writer)
	head_bytes, herr := make([dynamic]byte, 0, 64, allocator)
	if herr != nil {
		return {}, warnings, herr
	}
	defer destroy_dynamic(&head_bytes)
	if ferr2 := mp4_ftyp(&head_bytes); ferr2 != nil {
		return {}, warnings, ferr2
	}
	if options.faststart {
		if aerr2 := safe_append_slice(&head_bytes, moov_bytes[:]); aerr2 != nil {
			return {}, warnings, aerr2
		}
	}
	if ferr3 := mp4_mdat_header(&head_bytes, data_len); ferr3 != nil {
		return {}, warnings, ferr3
	}
	if perr := paced_write(&writer, head_bytes[:]); perr != nil {
		return {}, warnings, perr
	}
	if u64(len(head_bytes)) != data_start {
		return {}, warnings, Mux_Error.Bad_Box_Size
	}
	readers, rerr2 := make([]Mp4_Sample_Reader, len(tracks), allocator)
	if rerr2 != nil {
		return {}, warnings, rerr2
	}
	defer mp4_close_sample_readers(readers, allocator)
	sample_buf, berr3 := make([dynamic]byte, 0, 65536, allocator)
	if berr3 != nil {
		return {}, warnings, berr3
	}
	defer destroy_dynamic(&sample_buf)
	written_total: u64 = 0
	for chunk in chunks {
		track := &tracks[chunk.track]
		if track.input < 0 || track.input >= len(inputs) {
			return {}, warnings, Mux_Error.Bad_Sample_Table
		}
		reader := &readers[chunk.track]
		if !reader.opened {
			if oerr := mp4_sample_reader_open(reader, inputs[track.input], track.source, allocator); oerr != nil {
				return {}, warnings, oerr
			}
		}
		for sample_index in chunk.first ..< chunk.first + chunk.count {
			sample := &track.samples[sample_index]
			if rerr3 := mp4_sample_read(reader, sample, &sample_buf); rerr3 != nil {
				return {}, warnings, rerr3
			}
			if perr := paced_write(&writer, sample_buf[:]); perr != nil {
				return {}, warnings, perr
			}
			next_written, add_ok := checked_add_u64(written_total, u64(len(sample_buf)))
			if !add_ok {
				return {}, warnings, Mux_Error.Overflow
			}
			written_total = next_written
			if progress != nil {
				if perr := progress_sink_add(progress, u64(len(sample_buf))); perr != nil {
					return {}, warnings, perr
				}
			}
		}
	}
	if written_total != data_len {
		return {}, warnings, Mux_Error.Input_Changed
	}
	if !options.faststart {
		if perr := paced_write(&writer, moov_bytes[:]); perr != nil {
			return {}, warnings, perr
		}
	}
	if ferr4 := paced_finish(&writer); ferr4 != nil {
		return {}, warnings, ferr4
	}
	raw_size, serr2 := os.file_size(file)
	if serr2 != nil {
		return {}, warnings, serr2
	}
	if raw_size < 0 {
		return {}, warnings, Mux_Error.Overflow
	}
	size = u64(raw_size)
	return size, warnings, nil
}