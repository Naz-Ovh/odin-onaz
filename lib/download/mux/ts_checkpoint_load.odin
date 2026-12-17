// Loading a saved streaming-converter checkpoint (Rust format).

package mux

ts_ckpt_read_bytes :: proc(reader: ^Buf, allocator := context.allocator) -> (data: [dynamic]byte, err: Error) {
	length_value, lerr := buf_u32(reader)
	if lerr != nil {
		return {}, lerr
	}
	length_int, ierr := index_from_u64(u64(length_value))
	if ierr != nil {
		return {}, ierr
	}
	raw, terr := buf_take(reader, length_int)
	if terr != nil {
		return {}, terr
	}
	out_values, aerr := make([dynamic]byte, 0, length_int, allocator)
	if aerr != nil {
		return {}, aerr
	}
	if aerr2 := safe_append_slice(&out_values, raw); aerr2 != nil {
		delete(out_values)
		return {}, aerr2
	}
	return out_values, nil
}

ts_ckpt_read_time :: proc(reader: ^Buf) -> (value: Maybe(i64), err: Error) {
	flag_raw, ferr := buf_take(reader, 1)
	if ferr != nil {
		return nil, ferr
	}
	raw_value, verr := buf_i64(reader)
	if verr != nil {
		return nil, verr
	}
	if flag_raw[0] == 1 {
		return raw_value, nil
	}
	return nil, nil
}

// ts_stream_state_load parses a saved checkpoint. On error the
// partially built state is freed internally.
ts_stream_state_load :: proc(data: []byte, allocator := context.allocator) -> (state: Ts_Stream_State, err: Error) {
	reader := buf_new(data)
	magic_copy := TS_CKPT_MAGIC
	magic_raw, merr := buf_take(&reader, 8)
	if merr != nil {
		return {}, merr
	}
	if !bytes_equal(magic_raw, magic_copy[:]) {
		return {}, Mux_Error.Bad_Descriptor
	}
	next_value, e1 := buf_u64(&reader)
	if e1 != nil {
		return {}, e1
	}
	end_value, e2 := buf_u64(&reader)
	if e2 != nil {
		return {}, e2
	}
	journal_value, e3 := buf_u64(&reader)
	if e3 != nil {
		return {}, e3
	}
	has_pids_raw, e4 := buf_take(&reader, 1)
	if e4 != nil {
		return {}, e4
	}
	video_pid_raw, e5 := buf_u16(&reader)
	if e5 != nil {
		return {}, e5
	}
	audio_pid_raw, e6 := buf_u16(&reader)
	if e6 != nil {
		return {}, e6
	}
	// Build the state progressively; freed by the defer on error.
	built, berr := ts_stream_state_new(allocator)
	if berr != nil {
		return {}, berr
	}
	defer {
		if err != nil {
			ts_stream_state_free(&built)
		}
	}
	built.next = next_value
	built.end = end_value
	built.journal = journal_value
	built.pids_set = has_pids_raw[0] == 1
	if video_pid_raw != TS_NONE_PID {
		built.pids.video = video_pid_raw
	}
	if audio_pid_raw != TS_NONE_PID {
		built.pids.audio = audio_pid_raw
	}
	pes_targets := [2]^Ts_Pes_Assembler{&built.video_pes, &built.audio_pes}
	for pes_assembler in pes_targets {
		active_raw, e7 := buf_take(&reader, 1)
		if e7 != nil {
			err = e7
			return {}, err
		}
		pes_assembler.active = active_raw[0] == 1
		buf_value, e8 := ts_ckpt_read_bytes(&reader, allocator)
		if e8 != nil {
			err = e8
			return {}, err
		}
		destroy_dynamic(&pes_assembler.buf)
		pes_assembler.buf = buf_value
	}
	param_targets := [2]^([dynamic][]byte){&built.avc.sps, &built.avc.pps}
	for param_list in param_targets {
		count_value, e9 := buf_u32(&reader)
		if e9 != nil {
			err = e9
			return {}, err
		}
		count_int, ierr := index_from_u64(u64(count_value))
		if ierr != nil {
			err = ierr
			return {}, err
		}
		for _ in 0 ..< count_int {
			entry_bytes, e10 := ts_ckpt_read_bytes(&reader, allocator)
			if e10 != nil {
				err = e10
				return {}, err
			}
			entry_slice, cerr := copy_bytes(entry_bytes[:], allocator)
			delete(entry_bytes)
			if cerr != nil {
				err = cerr
				return {}, err
			}
			if aerr := safe_append(param_list, entry_slice); aerr != nil {
				if len(entry_slice) > 0 {
					delete(entry_slice, allocator)
				}
				err = aerr
				return {}, err
			}
		}
	}
	pending_value, e11 := ts_ckpt_read_bytes(&reader, allocator)
	if e11 != nil {
		err = e11
		return {}, err
	}
	destroy_dynamic(&built.avc.pending)
	built.avc.pending = pending_value
	has_times_raw, e12 := buf_take(&reader, 1)
	if e12 != nil {
		err = e12
		return {}, err
	}
	times_dts, e13 := buf_i64(&reader)
	if e13 != nil {
		err = e13
		return {}, err
	}
	times_pts, e14 := buf_i64(&reader)
	if e14 != nil {
		err = e14
		return {}, err
	}
	if has_times_raw[0] == 1 {
		built.avc.times = Ts_Avc_Times{dts = times_dts, pts = times_pts}
	}
	unwrap_pts_last, e15 := ts_ckpt_read_time(&reader)
	if e15 != nil {
		err = e15
		return {}, err
	}
	built.avc.unwrap_pts.last = unwrap_pts_last
	unwrap_dts_last, e16 := ts_ckpt_read_time(&reader)
	if e16 != nil {
		err = e16
		return {}, err
	}
	built.avc.unwrap_dts.last = unwrap_dts_last
	carry_value, e17 := ts_ckpt_read_bytes(&reader, allocator)
	if e17 != nil {
		err = e17
		return {}, err
	}
	destroy_dynamic(&built.adts.carry)
	built.adts.carry = carry_value
	mark_count, e18 := buf_u32(&reader)
	if e18 != nil {
		err = e18
		return {}, err
	}
	mark_total, ierr2 := index_from_u64(u64(mark_count))
	if ierr2 != nil {
		err = ierr2
		return {}, err
	}
	for _ in 0 ..< mark_total {
		mark_offset_raw, e19 := buf_u64(&reader)
		if e19 != nil {
			err = e19
			return {}, err
		}
		mark_offset, ierr3 := index_from_u64(mark_offset_raw)
		if ierr3 != nil {
			err = ierr3
			return {}, err
		}
		mark_time_value, e20 := buf_i64(&reader)
		if e20 != nil {
			err = e20
			return {}, err
		}
		if aerr := safe_append(&built.adts.marks, Ts_Mark{offset = mark_offset, time = mark_time_value}); aerr != nil {
			err = aerr
			return {}, err
		}
	}
	clock_value, e21 := ts_ckpt_read_time(&reader)
	if e21 != nil {
		err = e21
		return {}, err
	}
	built.adts.clock = clock_value
	adts_unwrap_last, e22 := ts_ckpt_read_time(&reader)
	if e22 != nil {
		err = e22
		return {}, err
	}
	built.adts.unwrap.last = adts_unwrap_last
	has_header_raw, e23 := buf_take(&reader, 1)
	if e23 != nil {
		err = e23
		return {}, err
	}
	object_raw, e24 := buf_take(&reader, 1)
	if e24 != nil {
		err = e24
		return {}, err
	}
	rate_raw, e25 := buf_take(&reader, 1)
	if e25 != nil {
		err = e25
		return {}, err
	}
	channels_raw, e26 := buf_take(&reader, 1)
	if e26 != nil {
		err = e26
		return {}, err
	}
	header_len_raw, e27 := buf_u32(&reader)
	if e27 != nil {
		err = e27
		return {}, err
	}
	frame_len_raw, e28 := buf_u32(&reader)
	if e28 != nil {
		err = e28
		return {}, err
	}
	blocks_raw, e29 := buf_take(&reader, 1)
	if e29 != nil {
		err = e29
		return {}, err
	}
	header_len_value, ierr4 := index_from_u64(u64(header_len_raw))
	if ierr4 != nil {
		err = ierr4
		return {}, err
	}
	frame_len_value, ierr5 := index_from_u64(u64(frame_len_raw))
	if ierr5 != nil {
		err = ierr5
		return {}, err
	}
	header_value := Adts{
		object_type = object_raw[0],
		rate_index = rate_raw[0],
		channels = channels_raw[0],
		header_len = header_len_value,
		frame_len = frame_len_value,
		blocks = blocks_raw[0],
	}
	if has_header_raw[0] == 1 {
		built.a_header = header_value
	}
	a_bytes_value, e30 := buf_u64(&reader)
	if e30 != nil {
		err = e30
		return {}, err
	}
	built.a_bytes = a_bytes_value
	return built, nil
}
