// Placing tracks in time, and the clusters: blocks, cluster rules,
// flushing SimpleBlocks/BlockGroups, cue points.

package mux

import "base:runtime"

import "core:math/bits"

// MKV_TIMESTAMP_SCALE_MS is the output TimestampScale (ns per tick):
// output timestamps are milliseconds, as most muxers write them.
MKV_TIMESTAMP_SCALE :: 1_000_000
// MKV_MAX_SKEW_NS: inputs whose start times differ by more than this
// do not share a clock and each starts at 0.
MKV_MAX_SKEW_NS :: 10_000_000_000
// A cluster ends at a video keyframe once it has this many bytes, or
// anywhere once it reaches the size/time limits.
MKV_CLUSTER_MIN_AT_KEYFRAME :: 4 * 1024
MKV_CLUSTER_MAX_BYTES :: 5 << 20
MKV_CLUSTER_MAX_MS :: 5_000
// MKV_APP is the MuxingApp/WritingApp string.
MKV_APP :: "fdm-mux 0.9.1"

// Mkv_Placed is where one output track starts its timeline.
Mkv_Placed :: struct {
	// Subtracted from every frame time (ns).
	shift:   i64,
	// Start of the track in the output, seconds.
	delay:   f64,
	// Seconds from the first frame to the end of the last.
	seconds: f64,
}

mkv_seconds :: proc(ns_value: i64) -> f64 {
	return f64(ns_value) / 1e9
}

mkv_nanoseconds :: proc(seconds_value: f64) -> i64 {
	scaled := seconds_value * 1e9
	if scaled != scaled {
		return 0
	}
	rounded := scaled
	if rounded >= 0 {
		rounded += 0.5
	} else {
		rounded -= 0.5
	}
	if rounded >= f64(max(i64)) {
		return max(i64)
	}
	if rounded <= f64(min(i64)) {
		return min(i64)
	}
	return i64(rounded)
}

// mkv_place computes where each track starts: tracks on a shared
// clock keep their offsets (the earliest starts at 0), unrelated ones
// all start at 0 with an Unrelated_Clocks warning (Rust logged it).
// Subtitle tracks are timed from the first frame of the video (else
// the first audio track): their time 0 is where that track starts.
mkv_place :: proc(tracks: []Mkv_Track, allocator := context.allocator) -> (placed: [dynamic]Mkv_Placed, warnings: Mux_Warnings, err: Error) {
	earliest_anchored: i64 = 0
	latest_anchored: i64 = 0
	anchored_count := 0
	for track_index in 0 ..< len(tracks) {
		track := &tracks[track_index]
		if !track.anchored {
			continue
		}
		first_time, last_time := mkv_track_time_range(track)
		_ = last_time
		if anchored_count == 0 || first_time < earliest_anchored {
			earliest_anchored = first_time
		}
		if anchored_count == 0 || first_time > latest_anchored {
			latest_anchored = first_time
		}
		anchored_count += 1
	}
	skew_value := saturating_sub_i64(latest_anchored, earliest_anchored)
	shared_clock := skew_value <= MKV_MAX_SKEW_NS
	if anchored_count > 1 && !shared_clock {
		warnings_add(&warnings, Warning_Code.Unrelated_Clocks, 1)
	}
	out_values, aerr := make([dynamic]Mkv_Placed, 0, len(tracks), allocator)
	if aerr != nil {
		return {}, warnings, aerr
	}
	for track_index in 0 ..< len(tracks) {
		track := &tracks[track_index]
		first_time, last_time := mkv_track_time_range(track)
		shift_value := first_time
		if track.anchored && shared_clock {
			shift_value = earliest_anchored
		}
		entry := Mkv_Placed{
			shift = shift_value,
			delay = mkv_seconds(saturating_sub_i64(first_time, shift_value)),
			seconds = mkv_seconds(saturating_sub_i64(last_time, first_time)),
		}
		if aerr2 := safe_append(&out_values, entry); aerr2 != nil {
			delete(out_values)
			return {}, warnings, aerr2
		}
	}
	main_index := -1
	for track, i in tracks {
		if track.kind == Kind.Video {
			main_index = i
			break
		}
	}
	if main_index < 0 {
		for track, i in tracks {
			if track.kind == Kind.Audio {
				main_index = i
				break
			}
		}
	}
	if main_index >= 0 {
		start_ns := mkv_nanoseconds(out_values[main_index].delay)
		for i in 0 ..< len(tracks) {
			track := &tracks[i]
			if track.kind != Kind.Subtitle {
				continue
			}
			first_time, last_time := mkv_track_time_range(track)
			out_values[i] = Mkv_Placed{
				shift = saturating_sub_i64(0, start_ns),
				delay = mkv_seconds(saturating_add_i64(first_time, start_ns)),
				seconds = mkv_seconds(saturating_sub_i64(last_time, first_time)),
			}
		}
	}
	return out_values, warnings, nil
}

mkv_track_time_range :: proc(track: ^Mkv_Track) -> (first: i64, last_end: i64) {
	first_found := false
	earliest: i64 = 0
	latest: i64 = 0
	for frame in track.frames {
		if !first_found || frame.time < earliest {
			earliest = frame.time
		}
		if !first_found || frame.time > latest {
			latest = frame.time
		}
		first_found = true
	}
	if !first_found {
		return 0, 0
	}
	// Saturating affects only timestamps, never byte sizes.
	return earliest, saturating_add_i64(latest, track.last_duration)
}

// mkv_to_ms converts ns to output milliseconds, rounding half up
// (also for negative values, saturating at the far end).
mkv_to_ms :: proc(ns_value: i64) -> i64 {
	adjusted := saturating_add_i64(ns_value, MKV_TIMESTAMP_SCALE / 2)
	quotient := adjusted / MKV_TIMESTAMP_SCALE
	remainder := adjusted % MKV_TIMESTAMP_SCALE
	if remainder != 0 && adjusted < 0 {
		quotient -= 1
	}
	return quotient
}

mkv_uint_len :: proc(value: u64) -> int {
	if value == 0 {
		return 1
	}
	return 8 - int(bits.leading_zeros(value)) / 8
}

mkv_int_len :: proc(value: i64) -> int {
	for n in 1 ..= 8 {
		shift := uint(64 - 8 * n)
		if (value << shift) >> shift == value {
			return n
		}
	}
	return 8
}

// Mkv_Block_Out is one block's placement in the output.
Mkv_Block_Out :: struct {
	track:          int,
	frame:          int,
	ms:             i64,
	// Block payload: 4-byte header + frame data.
	payload:        u64,
	has_group:      bool,
	group_duration: Maybe(u64),
	group_reference: Maybe(i64),
	// Bytes of BlockGroup children copied from the input.
	extra_size:     int,
}

// mkv_block_group_tail_len is the BlockGroup children after the Block
// (excluding copied raw children), computed without building them.
mkv_block_group_tail_len :: proc(block: ^Mkv_Block_Out) -> (tail_len: u64, err: Error) {
	total: u64 = 0
	if block.group_duration != nil {
		element_total, eerr := ebml_element_len(BLOCK_DURATION, u64(mkv_uint_len(block.group_duration.(u64))))
		if eerr != nil {
			return 0, eerr
		}
		next_total, add_ok := checked_add_u64(total, element_total)
		if !add_ok {
			return 0, Mux_Error.Overflow
		}
		total = next_total
	}
	if block.group_reference != nil {
		element_total, eerr := ebml_element_len(REFERENCE_BLOCK, u64(mkv_int_len(block.group_reference.(i64))))
		if eerr != nil {
			return 0, eerr
		}
		next_total, add_ok := checked_add_u64(total, element_total)
		if !add_ok {
			return 0, Mux_Error.Overflow
		}
		total = next_total
	}
	return total, nil
}

mkv_block_group_tail :: proc(block: ^Mkv_Block_Out, out: ^[dynamic]byte) -> Error {
	if block.group_duration != nil {
		if err := ebml_put_uint(out, BLOCK_DURATION, block.group_duration.(u64)); err != nil {
			return err
		}
	}
	if block.group_reference != nil {
		if err := ebml_put_int(out, REFERENCE_BLOCK, block.group_reference.(i64)); err != nil {
			return err
		}
	}
	return nil
}

mkv_block_group_body :: proc(block: ^Mkv_Block_Out) -> (body_len: u64, err: Error) {
	block_element, eerr := ebml_element_len(BLOCK, block.payload)
	if eerr != nil {
		return 0, eerr
	}
	tail_len, terr := mkv_block_group_tail_len(block)
	if terr != nil {
		return 0, terr
	}
	after_block, add_ok := checked_add_u64(block_element, tail_len)
	if !add_ok {
		return 0, Mux_Error.Overflow
	}
	total_value, add_ok2 := checked_add_u64(after_block, u64(block.extra_size))
	if !add_ok2 {
		return 0, Mux_Error.Overflow
	}
	return total_value, nil
}

mkv_block_len :: proc(block: ^Mkv_Block_Out) -> (total: u64, err: Error) {
	if !block.has_group {
		return ebml_element_len(SIMPLE_BLOCK, block.payload)
	}
	body_len, berr := mkv_block_group_body(block)
	if berr != nil {
		return 0, berr
	}
	return ebml_element_len(BLOCK_GROUP, body_len)
}

// Mkv_Cue is one cue point.
Mkv_Cue :: struct {
	ms:       i64,
	track:    u64,
	cluster:  u64,
	relative: u64,
}

// Mkv_Clusters_State is the cluster copy pass state.
Mkv_Clusters_State :: struct {
	tracks:            []Mkv_Track,
	inputs:            []Input,
	segment:           u64,
	cue_track:         int,
	cue_every_cluster: bool,
	readers:           []Mp4_Sample_Reader,
	cues:              [dynamic]Mkv_Cue,
	buf:               [dynamic]byte,
	written:           u64,
	allocator:         runtime.Allocator,
}

mkv_clusters_new :: proc(tracks: []Mkv_Track, inputs: []Input, segment: u64, cue_track: int, cue_every_cluster: bool, allocator := context.allocator) -> (state: Mkv_Clusters_State, err: Error) {
	readers_value, rerr := make([]Mp4_Sample_Reader, len(tracks), allocator)
	if rerr != nil {
		return {}, rerr
	}
	cues_value, cerr := make([dynamic]Mkv_Cue, 0, 16, allocator)
	if cerr != nil {
		delete(readers_value, allocator)
		return {}, cerr
	}
	buf_value, berr := make([dynamic]byte, 0, 65536, allocator)
	if berr != nil {
		delete(readers_value, allocator)
		delete(cues_value)
		return {}, berr
	}
	return Mkv_Clusters_State{
		tracks = tracks,
		inputs = inputs,
		segment = segment,
		cue_track = cue_track,
		cue_every_cluster = cue_every_cluster,
		readers = readers_value,
		cues = cues_value,
		buf = buf_value,
		allocator = allocator,
	}, nil
}

mkv_clusters_free :: proc(state: ^Mkv_Clusters_State) {
	mp4_close_sample_readers(state.readers, state.allocator)
	destroy_dynamic(&state.cues)
	destroy_dynamic(&state.buf)
}

mkv_clusters_flush :: proc(state: ^Mkv_Clusters_State, writer: ^Mkv_Writer, cluster: []Mkv_Block_Out, progress: ^Progress_Sink) -> Error {
	if len(cluster) == 0 {
		return nil
	}
	first_block := cluster[0]
	cluster_time_ms: i64 = 0
	if first_block.ms > 0 {
		cluster_time_ms = first_block.ms
	}
	stamp_value, serr := make([dynamic]byte, 0, 16, state.allocator)
	if serr != nil {
		return serr
	}
	defer destroy_dynamic(&stamp_value)
	if err := ebml_put_uint(&stamp_value, TIMESTAMP, u64(cluster_time_ms)); err != nil {
		return err
	}
	body_len: u64 = u64(len(stamp_value))
	for block_index in 0 ..< len(cluster) {
		block := &cluster[block_index]
		block_len, lerr := mkv_block_len(block)
		if lerr != nil {
			return lerr
		}
		next_body, add_ok := checked_add_u64(body_len, block_len)
		if !add_ok {
			return Mux_Error.Overflow
		}
		body_len = next_body
	}
	cluster_pos := writer.pos - state.segment
	header_value, herr := make([dynamic]byte, 0, 32, state.allocator)
	if herr != nil {
		return herr
	}
	defer destroy_dynamic(&header_value)
	if err := ebml_header(&header_value, CLUSTER, body_len); err != nil {
		return err
	}
	body_start, add_ok := checked_add_u64(writer.pos, u64(len(header_value)))
	if !add_ok {
		return Mux_Error.Overflow
	}
	if err := safe_append_slice(&header_value, stamp_value[:]); err != nil {
		return err
	}
	if werr := mkv_writer_write(writer, header_value[:]); werr != nil {
		return werr
	}
	for block_index in 0 ..< len(cluster) {
		block := &cluster[block_index]
		track := &state.tracks[block.track]
		frame := track.frames[block.frame]
		is_key := frame.flags & FRAME_KEY != 0
		make_cue := false
		if state.cue_every_cluster {
			make_cue = block_index == 0
		} else if block.track == state.cue_track && is_key {
			make_cue = true
		}
		if make_cue {
			cue_ms: i64 = 0
			if block.ms > 0 {
				cue_ms = block.ms
			}
			cue_relative := writer.pos - body_start
			cue_value := Mkv_Cue{ms = cue_ms, track = u64(block.track) + 1, cluster = cluster_pos, relative = cue_relative}
			if aerr := safe_append(&state.cues, cue_value); aerr != nil {
				return aerr
			}
		}
		relative_ms := saturating_sub_i64(block.ms, cluster_time_ms)
		if relative_ms < i64(min(i16)) || relative_ms > i64(max(i16)) {
			return Mux_Error.Does_Not_Fit
		}
		if block.track + 1 > int(max(u8)) {
			return Mux_Error.Does_Not_Fit
		}
		block_head: [4]byte
		block_head[0] = 0x80 | byte(block.track + 1)
		relative_u16 := u16(i16(relative_ms))
		block_head[1] = byte(relative_u16 >> 8)
		block_head[2] = byte(relative_u16)
		if block.has_group {
			block_head[3] = frame.flags & (FRAME_LACING | FRAME_INVISIBLE)
		} else {
			block_head[3] = frame.flags &~ FRAME_GROUP
		}
		block_header, herr2 := make([dynamic]byte, 0, 32, state.allocator)
		if herr2 != nil {
			return herr2
		}
		group_body_len: u64 = 0
		if block.has_group {
			body_value, berr := mkv_block_group_body(block)
			if berr != nil {
				delete(block_header)
				return berr
			}
			group_body_len = body_value
		}
		header_err: Error = nil
		if block.has_group {
			header_err = ebml_header(&block_header, BLOCK_GROUP, group_body_len)
			if header_err == nil {
				header_err = ebml_header(&block_header, BLOCK, block.payload)
			}
		} else {
			header_err = ebml_header(&block_header, SIMPLE_BLOCK, block.payload)
		}
		if header_err == nil {
			header_err = safe_append_slice(&block_header, block_head[:])
		}
		if header_err != nil {
			delete(block_header)
			return header_err
		}
		if werr := mkv_writer_write(writer, block_header[:]); werr != nil {
			delete(block_header)
			return werr
		}
		delete(block_header)
		if cerr := mkv_clusters_copy_frame(state, block); cerr != nil {
			return cerr
		}
		if werr := mkv_writer_write(writer, state.buf[:]); werr != nil {
			return werr
		}
		next_written, add_ok2 := checked_add_u64(state.written, u64(len(state.buf)))
		if !add_ok2 {
			return Mux_Error.Overflow
		}
		state.written = next_written
		if progress != nil {
			if perr := progress_sink_add(progress, u64(len(state.buf))); perr != nil {
				return perr
			}
		}
		if block.has_group {
			tail_value, terr := make([dynamic]byte, 0, 32, state.allocator)
			if terr != nil {
				return terr
			}
			tail_err := mkv_block_group_tail(block, &tail_value)
			if tail_err == nil {
				tail_err = mkv_writer_write(writer, tail_value[:])
			}
			delete(tail_value)
			if tail_err != nil {
				return tail_err
			}
			extra_value, extra_found := mkv_track_extra_at(track, block.frame)
			if !extra_found {
				return Mux_Error.Bad_Sample_Table
			}
			if werr := mkv_writer_write(writer, extra_value.raw[:]); werr != nil {
				return werr
			}
		}
	}
	return nil
}

// mkv_clusters_copy_frame fills state.buf with one frame's bytes
// (from memory for subtitle tracks, else through the sample reader).
mkv_clusters_copy_frame :: proc(state: ^Mkv_Clusters_State, block: ^Mkv_Block_Out) -> Error {
	track := &state.tracks[block.track]
	frame := track.frames[block.frame]
	if track.has_memory {
		start_index, ierr := index_from_u64(frame.pos)
		if ierr != nil {
			return ierr
		}
		size_count, ierr2 := index_from_u64(u64(frame.size))
		if ierr2 != nil {
			return ierr2
		}
		end_index, add_ok := checked_add_u64(u64(start_index), u64(size_count))
		if !add_ok || end_index > u64(len(track.memory)) {
			return Mux_Error.Bad_Sample_Table
		}
		if rerr := resize(&state.buf, 0); rerr != nil {
			return rerr
		}
		return safe_append_slice(&state.buf, track.memory[start_index:int(end_index)])
	}
	reader := &state.readers[block.track]
	if !reader.opened {
		if track.input < 0 || track.input >= len(state.inputs) {
			return Mux_Error.Bad_Sample_Table
		}
		if oerr := mp4_sample_reader_open(reader, state.inputs[track.input], track.source, state.allocator); oerr != nil {
			return oerr
		}
	}
	sample_value := Sample{pos = frame.pos, size = frame.size}
	return mp4_sample_read(reader, &sample_value, &state.buf)
}