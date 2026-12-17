// The converter's saved state (ts_stream.odin): the frame builders
// between two segments, and the journal of written frames, in a small
// binary form. Formats are byte-compatible with the Rust checkpoint.

package mux

import "base:runtime"

TS_CKPT_MAGIC :: [8]byte{'F', 'D', 'M', 'T', 'S', 0, 0, 1}
TS_NONE_PID :: 0xffff

// Ts_Stream_Pids is the (video, audio) PID pair from the first PMT.
Ts_Stream_Pids :: struct {
	video: Maybe(u16),
	audio: Maybe(u16),
}

// Ts_Stream_State is everything the conversion carries between
// segments. Owned dynamics live in the sub-assemblers.
Ts_Stream_State :: struct {
	next:      u64,
	end:       u64,
	journal:   u64,
	pids_set:  bool,
	pids:      Ts_Stream_Pids,
	video_pes: Ts_Pes_Assembler,
	audio_pes: Ts_Pes_Assembler,
	avc:       Ts_Avc_Frames,
	adts:      Ts_Adts_Frames,
	a_header:  Maybe(Adts),
	a_bytes:   u64,
	allocator: runtime.Allocator,
}

ts_stream_state_new :: proc(allocator := context.allocator) -> (state: Ts_Stream_State, err: Error) {
	video_pes, e1 := ts_pes_assembler_new(allocator)
	if e1 != nil {
		return {}, e1
	}
	audio_pes, e2 := ts_pes_assembler_new(allocator)
	if e2 != nil {
		ts_pes_assembler_free(&video_pes)
		return {}, e2
	}
	avc_value, e3 := ts_avc_frames_new(true, allocator)
	if e3 != nil {
		ts_pes_assembler_free(&video_pes)
		ts_pes_assembler_free(&audio_pes)
		return {}, e3
	}
	adts_value, e4 := ts_adts_frames_new(allocator)
	if e4 != nil {
		ts_pes_assembler_free(&video_pes)
		ts_pes_assembler_free(&audio_pes)
		ts_avc_frames_free(&avc_value)
		return {}, e4
	}
	return Ts_Stream_State{
		video_pes = video_pes,
		audio_pes = audio_pes,
		avc = avc_value,
		adts = adts_value,
		allocator = allocator,
	}, nil
}

ts_stream_state_free :: proc(state: ^Ts_Stream_State) {
	ts_pes_assembler_free(&state.video_pes)
	ts_pes_assembler_free(&state.audio_pes)
	ts_avc_frames_free(&state.avc)
	ts_adts_frames_free(&state.adts)
}

ts_ckpt_bytes :: proc(out: ^[dynamic]byte, data: []byte) -> Error {
	if err := put_count(out, len(data)); err != nil {
		return err
	}
	return safe_append_slice(out, data)
}

ts_ckpt_time :: proc(out: ^[dynamic]byte, value: Maybe(i64)) -> Error {
	has_value: u8 = 0
	raw_value: i64 = 0
	if value != nil {
		has_value = 1
		raw_value = value.(i64)
	}
	if err := put_u8(out, has_value); err != nil {
		return err
	}
	return put_i64_be(out, raw_value)
}

// ts_stream_state_save serializes the converter state (Rust format).
ts_stream_state_save :: proc(state: ^Ts_Stream_State, allocator := context.allocator) -> (saved: [dynamic]byte, err: Error) {
	out_values, aerr := make([dynamic]byte, 0, 4096, allocator)
	if aerr != nil {
		return {}, aerr
	}
	magic_value := TS_CKPT_MAGIC
	if write_err := safe_append_slice(&out_values, magic_value[:]); write_err != nil {
		delete(out_values)
		return {}, write_err
	}
	if write_err := put_u64_be(&out_values, state.next); write_err != nil {
		delete(out_values)
		return {}, write_err
	}
	if write_err := put_u64_be(&out_values, state.end); write_err != nil {
		delete(out_values)
		return {}, write_err
	}
	if write_err := put_u64_be(&out_values, state.journal); write_err != nil {
		delete(out_values)
		return {}, write_err
	}
	pids_flag: u8 = 0
	if state.pids_set {
		pids_flag = 1
	}
	if write_err := put_u8(&out_values, pids_flag); write_err != nil {
		delete(out_values)
		return {}, write_err
	}
	video_pid_value: u16 = TS_NONE_PID
	if state.pids.video != nil {
		video_pid_value = state.pids.video.(u16)
	}
	audio_pid_value: u16 = TS_NONE_PID
	if state.pids.audio != nil {
		audio_pid_value = state.pids.audio.(u16)
	}
	if write_err := put_u16_be(&out_values, video_pid_value); write_err != nil {
		delete(out_values)
		return {}, write_err
	}
	if write_err := put_u16_be(&out_values, audio_pid_value); write_err != nil {
		delete(out_values)
		return {}, write_err
	}
	pes_list := [2]^Ts_Pes_Assembler{&state.video_pes, &state.audio_pes}
	for pes_assembler in pes_list {
		active_flag: u8 = 0
		if pes_assembler.active {
			active_flag = 1
		}
		if write_err := put_u8(&out_values, active_flag); write_err != nil {
			delete(out_values)
			return {}, write_err
		}
		if write_err := ts_ckpt_bytes(&out_values, pes_assembler.buf[:]); write_err != nil {
			delete(out_values)
			return {}, write_err
		}
	}
	param_lists := [2]^([dynamic][]byte){&state.avc.sps, &state.avc.pps}
	for param_list in param_lists {
		if write_err := put_count(&out_values, len(param_list^)); write_err != nil {
			delete(out_values)
			return {}, write_err
		}
		for param_set in param_list^ {
			if write_err := ts_ckpt_bytes(&out_values, param_set); write_err != nil {
				delete(out_values)
				return {}, write_err
			}
		}
	}
	if write_err := ts_ckpt_bytes(&out_values, state.avc.pending[:]); write_err != nil {
		delete(out_values)
		return {}, write_err
	}
	times_flag: u8 = 0
	times_dts: i64 = 0
	times_pts: i64 = 0
	if state.avc.times != nil {
		times_flag = 1
		times_value := state.avc.times.(Ts_Avc_Times)
		times_dts = times_value.dts
		times_pts = times_value.pts
	}
	if write_err := put_u8(&out_values, times_flag); write_err != nil {
		delete(out_values)
		return {}, write_err
	}
	if write_err := put_i64_be(&out_values, times_dts); write_err != nil {
		delete(out_values)
		return {}, write_err
	}
	if write_err := put_i64_be(&out_values, times_pts); write_err != nil {
		delete(out_values)
		return {}, write_err
	}
	if write_err := ts_ckpt_time(&out_values, state.avc.unwrap_pts.last); write_err != nil {
		delete(out_values)
		return {}, write_err
	}
	if write_err := ts_ckpt_time(&out_values, state.avc.unwrap_dts.last); write_err != nil {
		delete(out_values)
		return {}, write_err
	}
	if write_err := ts_ckpt_bytes(&out_values, state.adts.carry[:]); write_err != nil {
		delete(out_values)
		return {}, write_err
	}
	if write_err := put_count(&out_values, len(state.adts.marks)); write_err != nil {
		delete(out_values)
		return {}, write_err
	}
	for mark in state.adts.marks {
		if write_err := put_u64_be(&out_values, u64(mark.offset)); write_err != nil {
			delete(out_values)
			return {}, write_err
		}
		if write_err := put_i64_be(&out_values, mark.time); write_err != nil {
			delete(out_values)
			return {}, write_err
		}
	}
	if write_err := ts_ckpt_time(&out_values, state.adts.clock); write_err != nil {
		delete(out_values)
		return {}, write_err
	}
	if write_err := ts_ckpt_time(&out_values, state.adts.unwrap.last); write_err != nil {
		delete(out_values)
		return {}, write_err
	}
	header_flag: u8 = 0
	header_value := Adts{}
	if state.a_header != nil {
		header_flag = 1
		header_value = state.a_header.(Adts)
	}
	if write_err := put_u8(&out_values, header_flag); write_err != nil {
		delete(out_values)
		return {}, write_err
	}
	if write_err := put_u8(&out_values, header_value.object_type); write_err != nil {
		delete(out_values)
		return {}, write_err
	}
	if write_err := put_u8(&out_values, header_value.rate_index); write_err != nil {
		delete(out_values)
		return {}, write_err
	}
	if write_err := put_u8(&out_values, header_value.channels); write_err != nil {
		delete(out_values)
		return {}, write_err
	}
	if write_err := put_count(&out_values, header_value.header_len); write_err != nil {
		delete(out_values)
		return {}, write_err
	}
	if write_err := put_count(&out_values, header_value.frame_len); write_err != nil {
		delete(out_values)
		return {}, write_err
	}
	if write_err := put_u8(&out_values, header_value.blocks); write_err != nil {
		delete(out_values)
		return {}, write_err
	}
	if write_err := put_u64_be(&out_values, state.a_bytes); write_err != nil {
		delete(out_values)
		return {}, write_err
	}
	return out_values, nil
}

