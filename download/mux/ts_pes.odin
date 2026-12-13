// PES packets and the elementary streams in them: H.264 access units
// and ADTS frames, with 33-bit timestamp unwrapping.

package mux

import "base:runtime"

// Ts_Pes is a reassembled PES packet; payload is an owned copy.
Ts_Pes :: struct {
	pts:     Maybe(u64),
	dts:     Maybe(u64),
	payload: []byte,
}

destroy_pes :: proc(pes: ^Ts_Pes, allocator := context.allocator) {
	if len(pes.payload) > 0 {
		delete(pes.payload, allocator)
	}
	pes.payload = nil
}

ts_pes_timestamp :: proc(bytes: []byte) -> u64 {
	// Caller guarantees at least 5 bytes (the PTS/DTS fields).
	return ((u64(bytes[0]) >> 1) & 7) << 30 | u64(bytes[1]) << 22 | (u64(bytes[2]) >> 1) << 15 | u64(bytes[3]) << 7 | u64(bytes[4]) >> 1
}

// ts_parse_pes splits a PES packet into header timestamps and an owned
// payload copy. ok is false for a packet too short or with a header
// past its declared end.
ts_parse_pes :: proc(data: []byte, allocator := context.allocator) -> (pes: Ts_Pes, ok: bool, err: Error) {
	if len(data) < 9 || data[0] != 0 || data[1] != 0 || data[2] != 1 {
		return {}, false, nil
	}
	declared := (int(data[4]) << 8) | int(data[5])
	end := len(data)
	if declared != 0 && 6 + declared < end {
		end = 6 + declared
	}
	flags := data[7]
	header_end := 9 + int(data[8])
	if header_end > end {
		return {}, false, nil
	}
	result := Ts_Pes{}
	if flags & 0x80 != 0 && len(data) >= 14 {
		result.pts = ts_pes_timestamp(data[9:14])
	}
	if flags & 0xc0 == 0xc0 && len(data) >= 19 {
		result.dts = ts_pes_timestamp(data[14:19])
	}
	payload_copy, cerr := copy_bytes(data[header_end:end], allocator)
	if cerr != nil {
		return {}, false, cerr
	}
	result.payload = payload_copy
	return result, true, nil
}

// Ts_Pes_Assembler collects one PID's payloads into PES packets.
Ts_Pes_Assembler :: struct {
	buf:       [dynamic]byte,
	active:    bool,
	allocator: runtime.Allocator,
}

ts_pes_assembler_new :: proc(allocator := context.allocator) -> (assembler: Ts_Pes_Assembler, err: Error) {
	buf, aerr := make([dynamic]byte, 0, 8192, allocator)
	if aerr != nil {
		return {}, aerr
	}
	return Ts_Pes_Assembler{buf = buf, allocator = allocator}, nil
}

ts_pes_assembler_free :: proc(assembler: ^Ts_Pes_Assembler) {
	destroy_dynamic(&assembler.buf)
}

// ts_pes_assembler_push feeds one packet payload; on a PUSI packet it
// first finishes the previous PES and returns it (has), then starts
// the new one. Returned pes payloads are owned by the caller.
ts_pes_assembler_push :: proc(assembler: ^Ts_Pes_Assembler, pusi: bool, payload: []byte) -> (pes: Ts_Pes, has: bool, err: Error) {
	if pusi {
		done_pes, done_has, ferr := ts_pes_assembler_finish(assembler)
		if ferr != nil {
			return {}, false, ferr
		}
		assembler.active = true
		if aerr := safe_append_slice(&assembler.buf, payload); aerr != nil {
			if done_has {
				destroy_pes(&done_pes, assembler.allocator)
			}
			return {}, false, aerr
		}
		return done_pes, done_has, nil
	}
	if assembler.active {
		if aerr := safe_append_slice(&assembler.buf, payload); aerr != nil {
			return {}, false, aerr
		}
	}
	return {}, false, nil
}

// ts_pes_assembler_finish parses out the accumulated PES, if any.
ts_pes_assembler_finish :: proc(assembler: ^Ts_Pes_Assembler) -> (pes: Ts_Pes, has: bool, err: Error) {
	if !assembler.active {
		return {}, false, nil
	}
	assembler.active = false
	old_buf := assembler.buf
	parsed_pes, parsed_ok, perr := ts_parse_pes(old_buf[:], assembler.allocator)
	if cap(old_buf) > 0 {
		delete(old_buf)
	}
	new_buf, berr := make([dynamic]byte, 0, 8192, assembler.allocator)
	if berr != nil {
		assembler.buf = {}
		if parsed_ok {
			destroy_pes(&parsed_pes, assembler.allocator)
		}
		return {}, false, berr
	}
	assembler.buf = new_buf
	if perr != nil {
		return {}, false, perr
	}
	return parsed_pes, parsed_ok, nil
}

// Ts_Unwrap makes 33-bit timestamps monotonic across wrap-arounds.
Ts_Unwrap :: struct {
	last: Maybe(i64),
}

ts_unwrap :: proc(unwrap: ^Ts_Unwrap, raw: u64) -> i64 {
	// i128 mirrors the Rust arithmetic exactly, so a damaged last
	// value can never overflow the delta computation.
	wrap: i128 = 1 << 33
	half: i128 = wrap / 2
	raw33 := i128(raw & 0x1_ffff_ffff)
	value: i128 = raw33
	last_maybe := unwrap.last
	if last_maybe != nil {
		last_value := i128(last_maybe.(i64))
		delta := raw33 - last_value
		if delta > half {
			value = raw33 - ((delta - half + wrap - 1) / wrap) * wrap
		} else if delta < -half {
			value = raw33 + ((-half - delta + wrap - 1) / wrap) * wrap
		}
		if value > i128(max(i64)) || value < i128(min(i64)) {
			value = last_value
		}
	}
	result := i64(value)
	unwrap.last = result
	return result
}

// Ts_Video_Frame is one H.264 access unit in MP4 form.
Ts_Video_Frame :: struct {
	dts:  i64,
	pts:  i64,
	size: int,
	sync: bool,
}

Ts_Avc_Times :: struct {
	dts: i64,
	pts: i64,
}

// Ts_Avc_Frames turns PES packets into access units. A PES without a
// PTS continues the previous access unit, and so do the bytes before
// the first start code of a PES that has one (some segmenters, Apple's
// among them, do not align PES packets to access units).
Ts_Avc_Frames :: struct {
	pending:        [dynamic]byte,
	times:          Maybe(Ts_Avc_Times),
	unwrap_pts:     Ts_Unwrap,
	unwrap_dts:     Ts_Unwrap,
	// Parameter sets seen when collect_params is set (owned copies).
	sps:            [dynamic][]byte,
	pps:            [dynamic][]byte,
	collect_params: bool,
	allocator:      runtime.Allocator,
}

ts_avc_frames_new :: proc(collect_params: bool, allocator := context.allocator) -> (frames: Ts_Avc_Frames, err: Error) {
	pending, aerr := make([dynamic]byte, 0, 8192, allocator)
	if aerr != nil {
		return {}, aerr
	}
	sps_list, serr := make([dynamic][]byte, 0, 4, allocator)
	if serr != nil {
		delete(pending)
		return {}, serr
	}
	pps_list, perr := make([dynamic][]byte, 0, 4, allocator)
	if perr != nil {
		delete(pending)
		delete(sps_list)
		return {}, perr
	}
	return Ts_Avc_Frames{
		pending = pending,
		sps = sps_list,
		pps = pps_list,
		collect_params = collect_params,
		allocator = allocator,
	}, nil
}

ts_avc_frames_free :: proc(frames: ^Ts_Avc_Frames) {
	destroy_dynamic(&frames.pending)
	for param_set in frames.sps {
		if len(param_set) > 0 {
			delete(param_set, frames.allocator)
		}
	}
	destroy_dynamic(&frames.sps)
	for param_set in frames.pps {
		if len(param_set) > 0 {
			delete(param_set, frames.allocator)
		}
	}
	destroy_dynamic(&frames.pps)
}

ts_param_seen :: proc(list: [dynamic][]byte, nal: []byte) -> bool {
	for existing in list {
		if bytes_equal(existing, nal) {
			return true
		}
	}
	return false
}

ts_collect_param :: proc(list: ^[dynamic][]byte, nal: []byte, allocator := context.allocator) -> Error {
	copied, cerr := copy_bytes(nal, allocator)
	if cerr != nil {
		return cerr
	}
	if aerr := safe_append(list, copied); aerr != nil {
		if len(copied) > 0 {
			delete(copied, allocator)
		}
		return aerr
	}
	return nil
}

// ts_avc_push feeds one PES (ownership taken; its payload is freed)
// and returns the completed frame, if any. out receives MP4 bytes
// when non-nil; nil measures only, as in the index pass.
ts_avc_push :: proc(frames: ^Ts_Avc_Frames, pes: Ts_Pes, out: ^[dynamic]byte) -> (frame: Ts_Video_Frame, has: bool, err: Error) {
	owned_pes := pes
	defer destroy_pes(&owned_pes, frames.allocator)
	pts_maybe := owned_pes.pts
	if pts_maybe == nil {
		if aerr := safe_append_slice(&frames.pending, owned_pes.payload); aerr != nil {
			return {}, false, aerr
		}
		return {}, false, nil
	}
	lead, lead_found := first_start_code(owned_pes.payload)
	if !lead_found {
		lead = len(owned_pes.payload)
	}
	if aerr := safe_append_slice(&frames.pending, owned_pes.payload[:lead]); aerr != nil {
		return {}, false, aerr
	}
	done_frame, done_has, ferr := ts_avc_flush(frames, out)
	if ferr != nil {
		return {}, false, ferr
	}
	pts_value := ts_unwrap(&frames.unwrap_pts, pts_maybe.(u64))
	dts_value := pts_value
	dts_maybe := owned_pes.dts
	if dts_maybe != nil {
		dts_value = ts_unwrap(&frames.unwrap_dts, dts_maybe.(u64))
	}
	frames.times = Ts_Avc_Times{dts = dts_value, pts = pts_value}
	if aerr := safe_append_slice(&frames.pending, owned_pes.payload[lead:]); aerr != nil {
		return {}, false, aerr
	}
	return done_frame, done_has, nil
}

// ts_avc_flush returns the pending access unit as a frame, appending
// its MP4 bytes to out when non-nil.
ts_avc_flush :: proc(frames: ^Ts_Avc_Frames, out: ^[dynamic]byte) -> (frame: Ts_Video_Frame, has: bool, err: Error) {
	times_maybe := frames.times
	if times_maybe == nil {
		return {}, false, nil
	}
	frames.times = nil
	times := times_maybe.(Ts_Avc_Times)
	au := frames.pending
	new_pending, aerr := make([dynamic]byte, 0, 8192, frames.allocator)
	if aerr != nil {
		if cap(au) > 0 {
			delete(au)
		}
		return {}, false, aerr
	}
	frames.pending = new_pending
	sync_found := false
	cursor := nal_cursor_new(au[:])
	for {
		nal, nal_ok := nal_next(&cursor)
		if !nal_ok {
			break
		}
		nal_kind := nal_type(nal)
		if nal_kind == NAL_IDR {
			sync_found = true
		} else if nal_kind == NAL_SPS && frames.collect_params && !ts_param_seen(frames.sps, nal) {
			if cerr := ts_collect_param(&frames.sps, nal, frames.allocator); cerr != nil {
				if cap(au) > 0 {
					delete(au)
				}
				return {}, false, cerr
			}
		} else if nal_kind == NAL_PPS && frames.collect_params && !ts_param_seen(frames.pps, nal) {
			if cerr := ts_collect_param(&frames.pps, nal, frames.allocator); cerr != nil {
				if cap(au) > 0 {
					delete(au)
				}
				return {}, false, cerr
			}
		}
	}
	frame_size := 0
	if out != nil {
		before := len(out^)
		if terr := to_avcc(au[:], out); terr != nil {
			if cap(au) > 0 {
				delete(au)
			}
			return {}, false, terr
		}
		frame_size = len(out^) - before
	} else {
		measured, merr := avcc_size(au[:])
		if merr != nil {
			if cap(au) > 0 {
				delete(au)
			}
			return {}, false, merr
		}
		frame_size = measured
	}
	if cap(au) > 0 {
		delete(au)
	}
	if frame_size == 0 {
		return {}, false, nil
	}
	return Ts_Video_Frame{dts = times.dts, pts = times.pts, size = frame_size, sync = sync_found}, true, nil
}

// Ts_Audio_Frame is one AAC frame without its ADTS header.
Ts_Audio_Frame :: struct {
	header: Adts,
	// 90 kHz time of the frame, when the stream carries timestamps.
	time: Maybe(i64),
	size: int,
}

Ts_Mark :: struct {
	offset: int,
	time:   i64,
}

// Ts_Adts_Frames turns PES packets (or a raw ADTS byte stream) into AAC
// frames. Frames may cross PES boundaries; each frame takes the PTS of
// the PES it starts in, plus one frame duration per earlier frame.
Ts_Adts_Frames :: struct {
	carry:     [dynamic]byte,
	marks:     [dynamic]Ts_Mark,
	clock:     Maybe(i64),
	unwrap:    Ts_Unwrap,
	allocator: runtime.Allocator,
}

ts_adts_frames_new :: proc(allocator := context.allocator) -> (frames: Ts_Adts_Frames, err: Error) {
	carry, aerr := make([dynamic]byte, 0, 8192, allocator)
	if aerr != nil {
		return {}, aerr
	}
	marks, merr := make([dynamic]Ts_Mark, 0, 8, allocator)
	if merr != nil {
		delete(carry)
		return {}, merr
	}
	return Ts_Adts_Frames{carry = carry, marks = marks, allocator = allocator}, nil
}

ts_adts_frames_free :: proc(frames: ^Ts_Adts_Frames) {
	destroy_dynamic(&frames.carry)
	destroy_dynamic(&frames.marks)
}

// ts_adts_share_epoch unwraps timestamps near raw (another stream's
// first timestamp).
ts_adts_share_epoch :: proc(frames: ^Ts_Adts_Frames, raw: u64) {
	_ = ts_unwrap(&frames.unwrap, raw)
}

ts_adts_frames_push :: proc(frames: ^Ts_Adts_Frames, payload: []byte, pts: Maybe(u64)) -> Error {
	if pts != nil {
		mark_time := ts_unwrap(&frames.unwrap, pts.(u64))
		mark := Ts_Mark{offset = len(frames.carry), time = mark_time}
		if aerr := safe_append(&frames.marks, mark); aerr != nil {
			return aerr
		}
	}
	return safe_append_slice(&frames.carry, payload)
}

ts_adts_consume :: proc(frames: ^Ts_Adts_Frames, count: int) -> Error {
	if count <= 0 {
		return nil
	}
	if count >= len(frames.carry) {
		if rerr := resize(&frames.carry, 0); rerr != nil {
			return rerr
		}
	} else {
		copy(frames.carry[:], frames.carry[count:])
		if rerr := resize(&frames.carry, len(frames.carry) - count); rerr != nil {
			return rerr
		}
	}
	// Marks that pointed inside skipped bytes collapse onto offset 0.
	for i in 0 ..< len(frames.marks) {
		if frames.marks[i].offset > count {
			frames.marks[i].offset -= count
		} else {
			frames.marks[i].offset = 0
		}
	}
	return nil
}

// ts_adts_next returns the next complete frame; out receives its raw
// AAC bytes when non-nil. Garbage and ID3 tags are skipped inside the
// stream, as in Rust.
ts_adts_next :: proc(frames: ^Ts_Adts_Frames, out: ^[dynamic]byte, at_end: bool) -> (frame: Ts_Audio_Frame, has: bool, err: Error) {
	for {
		if len(frames.carry) < 9 && !(at_end && len(frames.carry) >= 7) {
			return {}, false, nil
		}
		header, parsed_ok := adts_parse(frames.carry[:])
		if !parsed_ok {
			tag_len, tag_ok := id3_len(frames.carry[:])
			skip_count := 0
			id3_stamp: Maybe(u64)
			if tag_ok && tag_len <= len(frames.carry) {
				skip_count = tag_len
				stamp_value, stamp_ok := id3_timestamp(frames.carry[:tag_len])
				if stamp_ok {
					id3_stamp = stamp_value
				}
			} else if tag_ok && !at_end {
				return {}, false, nil
			} else {
				resync_at, resync_found := aac_resync(frames.carry[1:])
				if resync_found {
					skip_count = resync_at + 1
				} else {
					skip_count = len(frames.carry)
				}
			}
			if cerr := ts_adts_consume(frames, skip_count); cerr != nil {
				return {}, false, cerr
			}
			// HLS packed audio: the tag timestamp is the next frame's.
			if id3_stamp != nil {
				mark_time := ts_unwrap(&frames.unwrap, id3_stamp.(u64))
				injected := inject_at(&frames.marks, 0, Ts_Mark{offset = 0, time = mark_time})
				if !injected {
					return {}, false, runtime.Allocator_Error.Out_Of_Memory
				}
			}
			continue
		}
		if header.frame_len > len(frames.carry) {
			if at_end {
				if rerr := resize(&frames.carry, 0); rerr != nil {
					return {}, false, rerr
				}
			}
			return {}, false, nil
		}
		// Sample rate is nonzero for a parsed header (rate index < 13).
		frame_ticks := i64(adts_samples(&header)) * 90_000 / i64(adts_sample_rate(&header))
		time_maybe: Maybe(i64)
		clock_maybe := frames.clock
		if clock_maybe != nil {
			// Saturating affects only timestamps, never byte sizes.
			time_maybe = saturating_add_i64(clock_maybe.(i64), frame_ticks)
		}
		for len(frames.marks) > 0 && frames.marks[0].offset == 0 {
			time_maybe = frames.marks[0].time
			ordered_remove(&frames.marks, 0)
		}
		frames.clock = time_maybe
		frame_size := header.frame_len - header.header_len
		if out != nil {
			if aerr := safe_append_slice(out, frames.carry[header.header_len:header.frame_len]); aerr != nil {
				return {}, false, aerr
			}
		}
		if cerr := ts_adts_consume(frames, header.frame_len); cerr != nil {
			return {}, false, cerr
		}
		return Ts_Audio_Frame{header = header, time = time_maybe, size = frame_size}, true, nil
	}
}