package zstd

import "core:hash/xxhash"

Stream_Phase :: enum {
	Need_Magic,
	Need_Skippable_Size,
	Need_Skippable_Data,
	Need_Frame_Header,
	Need_Block_Header,
	Need_Block_Data,
	Need_Checksum,
}

@(require_results)
stream_ensure :: proc(
	d: ^Decoder,
	src: []u8,
	src_pos: ^int,
	need: int,
) -> (ok: bool, err: Error) {
	if need < 0 {
		return false, .Corrupt_Frame
	}
	if need > len(d.in_buf) {
		new_len := max(256, len(d.in_buf))
		for new_len < need {
			if new_len > max(int) / 2 {
				new_len = need
				break
			}
			new_len *= 2
		}
		if new_len < need {
			new_len = need
		}
		alloc := decoder_allocator(d)
		new_buf, aerr := make([]u8, new_len, alloc)
		if aerr != nil {
			return false, .Out_Of_Memory
		}
		if d.in_len > 0 {
			copy(new_buf[:d.in_len], d.in_buf[:d.in_len])
		}
		if len(d.in_buf) > 0 {
			delete(d.in_buf, alloc)
		}
		d.in_buf = new_buf
	}
	for d.in_len < need && src_pos^ < len(src) {
		n := min(need - d.in_len, len(src) - src_pos^)
		copy(d.in_buf[d.in_len:d.in_len + n], src[src_pos^:src_pos^ + n])
		d.in_len += n
		src_pos^ += n
	}
	return d.in_len >= need, .None
}

@(require_results)
ensure_stage :: proc(d: ^Decoder, n: int) -> Error {
	if n <= len(d.stage) {
		return .None
	}
	if n <= 0 || n > MAX_BLOCK_SIZE {
		return .Corrupt_Block
	}
	new_len := n
	if len(d.stage) > 0 {
		new_len = min(MAX_BLOCK_SIZE, max(n, len(d.stage) * 2))
	}
	alloc := decoder_allocator(d)
	new_buf, aerr := make([]u8, new_len, alloc)
	if aerr != nil {
		return .Out_Of_Memory
	}
	if len(d.stage) > 0 {
		delete(d.stage, alloc)
	}
	d.stage = new_buf
	return .None
}

@(require_results)
ensure_window :: proc(d: ^Decoder, window_size: u64) -> Error {
	if window_size > u64(max(int)) {
		return .Window_Too_Large
	}
	n := int(window_size)
	if n > len(d.window_data) {
		alloc := decoder_allocator(d)
		new_buf, aerr := make([]u8, n, alloc)
		if aerr != nil {
			return .Out_Of_Memory
		}
		if len(d.window_data) > 0 {
			delete(d.window_data, alloc)
		}
		d.window_data = new_buf
	}
	d.ring = Window_Ring{data = d.window_data, start = 0, len = 0, end_pos = 0}
	return .None
}

ring_append :: proc(ring: ^Window_Ring, data: []u8) {
	cap := len(ring.data)
	if cap == 0 {
		return
	}
	if len(data) >= cap {
		copy(ring.data, data[len(data) - cap:])
		ring.start = 0
		ring.len = cap
	} else {
		write_pos := ring.start + ring.len
		if write_pos >= cap {
			write_pos -= cap
		}
		first := min(len(data), cap - write_pos)
		if first > 0 {
			copy(ring.data[write_pos:write_pos + first], data[:first])
		}
		if first < len(data) {
			copy(ring.data[:len(data) - first], data[first:])
		}
		new_len := ring.len + len(data)
		if new_len > cap {
			drop := new_len - cap
			ring.start += drop
			if ring.start >= cap {
				ring.start -= cap
			}
			ring.len = cap
		} else {
			ring.len = new_len
		}
	}
	ring.end_pos += u64(len(data))
}

@(require_results)
stream_finish_frame :: proc(d: ^Decoder) -> Error {
	if d.frame_has_fcs && d.frame_output_pos != d.frame_fcs {
		return .Corrupt_Frame
	}
	d.stream_frames_done += 1
	d.stream_phase = .Need_Magic
	return .None
}

@(require_results)
stream_finish_block :: proc(d: ^Decoder, block_out: int, last: bool) -> Error {
	if block_out < 0 || block_out > len(d.stage) {
		return .Corrupt_Block
	}
	if d.frame_checksum {
		if xxhash.XXH64_update(&d.xxh, d.stage[:block_out]) != .None {
			return .Invalid_Argument
		}
	}
	ring_append(&d.ring, d.stage[:block_out])
	d.frame_output_pos += u64(block_out)
	d.stage_len = block_out
	d.stage_flush = 0
	d.stream_last_block = last
	if last {
		d.stream_phase = .Need_Checksum
	} else {
		d.stream_phase = .Need_Block_Header
	}
	return .None
}

// decompress_stream consumes chunked input and produces chunked output.
@(require_results)
decompress_stream :: proc(
	d: ^Decoder,
	dst, src: []u8,
) -> (read, written: int, done: bool, err: Error) {
	if d == nil {
		return 0, 0, false, .Invalid_Argument
	}
	src_pos := 0
	main_loop: for {
		if d.stage_flush < d.stage_len {
			avail := d.stage_len - d.stage_flush
			space := len(dst) - written
			n := min(avail, space)
			if n > 0 {
				copy(dst[written:written + n], d.stage[d.stage_flush:d.stage_flush + n])
				written += n
				d.stage_flush += n
			}
			if d.stage_flush < d.stage_len {
				return src_pos, written, false, .None
			}
			d.stage_len = 0
			d.stage_flush = 0
		}

		switch d.stream_phase {
		case .Need_Magic:
			if d.stream_done {
				if src_pos >= len(src) && d.in_len == 0 {
					return src_pos, written, true, .None
				}
				d.stream_done = false
			}
			ok, serr := stream_ensure(d, src, &src_pos, 4)
			if serr != .None {
				return src_pos, written, false, serr
			}
			if !ok {
				break main_loop
			}
			magic := load_u32le(d.in_buf, 0)
			d.in_len = 0
			if magic == ZSTD_MAGIC {
				d.stream_phase = .Need_Frame_Header
			} else if is_skippable_magic(magic) {
				d.stream_phase = .Need_Skippable_Size
			} else {
				return src_pos, written, false, .Bad_Magic
			}
		case .Need_Skippable_Size:
			ok, serr := stream_ensure(d, src, &src_pos, 4)
			if serr != .None {
				return src_pos, written, false, serr
			}
			if !ok {
				break main_loop
			}
			d.stream_skip_remain = u64(load_u32le(d.in_buf, 0))
			d.in_len = 0
			d.stream_phase = .Need_Skippable_Data
		case .Need_Skippable_Data:
			if d.stream_skip_remain > 0 {
				avail := len(src) - src_pos
				if avail <= 0 {
					break main_loop
				}
				n64 := min(u64(avail), d.stream_skip_remain)
				n := int(n64)
				src_pos += n
				d.stream_skip_remain -= n64
				if d.stream_skip_remain > 0 {
					break main_loop
				}
			}
			d.stream_frames_done += 1
			d.stream_phase = .Need_Magic
		case .Need_Frame_Header:
			ok, serr := stream_ensure(d, src, &src_pos, 1)
			if serr != .None {
				return src_pos, written, false, serr
			}
			if !ok {
				break main_loop
			}
			extra := frame_header_extra_size(d.in_buf[0])
			ok, serr = stream_ensure(d, src, &src_pos, extra)
			if serr != .None {
				return src_pos, written, false, serr
			}
			if !ok {
				break main_loop
			}
			hdr, herr := parse_frame_header(d.in_buf[:extra])
			d.in_len = 0
			if herr != .None {
				return src_pos, written, false, herr
			}
			if hdr.window_size > u64(decoder_max_window(d)) {
				return src_pos, written, false, .Window_Too_Large
			}
			if derr := apply_dictionary_frame(d, hdr.dict_id); derr != .None {
				return src_pos, written, false, derr
			}
			d.frame_window = hdr.window_size
			d.frame_fcs = hdr.fcs
			d.frame_has_fcs = hdr.has_fcs
			d.frame_checksum = hdr.checksum
			d.frame_output_pos = 0
			d.frame_block_max = min(hdr.window_size, u64(MAX_BLOCK_SIZE))
			d.frame_dict_id = hdr.dict_id
			if hdr.checksum {
				if xxhash.XXH64_reset_state(&d.xxh) != .None {
					return src_pos, written, false, .Invalid_Argument
				}
			}
			if sterr := ensure_stage(d, int(d.frame_block_max)); sterr != .None {
				return src_pos, written, false, sterr
			}
			if werr := ensure_window(d, hdr.window_size); werr != .None {
				return src_pos, written, false, werr
			}
			d.stream_phase = .Need_Block_Header
		case .Need_Block_Header:
			ok, serr := stream_ensure(d, src, &src_pos, 3)
			if serr != .None {
				return src_pos, written, false, serr
			}
			if !ok {
				break main_loop
			}
			bh := u32(d.in_buf[0]) | u32(d.in_buf[1]) << 8 | u32(d.in_buf[2]) << 16
			d.in_len = 0
			last := (bh & 1) != 0
			btype := (bh >> 1) & 3
			bsize := u64(bh >> 3)
			if btype == 3 {
				return src_pos, written, false, .Corrupt_Block
			}
			if bsize > d.frame_block_max {
				return src_pos, written, false, .Corrupt_Block
			}
			d.stream_last_block = last
			d.stream_block_type = u8(btype)
			d.stream_block_size = bsize
			d.stream_phase = .Need_Block_Data
		case .Need_Block_Data:
			need := 1
			if d.stream_block_type != 1 {
				need = int(d.stream_block_size)
			}
			ok, serr := stream_ensure(d, src, &src_pos, need)
			if serr != .None {
				return src_pos, written, false, serr
			}
			if !ok {
				break main_loop
			}
			block_out := 0
			switch d.stream_block_type {
			case 0:
				n := int(d.stream_block_size)
				if d.frame_has_fcs {
					if d.frame_output_pos > d.frame_fcs || u64(n) > d.frame_fcs - d.frame_output_pos {
						return src_pos, written, false, .Corrupt_Frame
					}
				}
				if werr := ensure_stage(d, n); werr != .None {
					return src_pos, written, false, werr
				}
				copy(d.stage[:n], d.in_buf[:n])
				block_out = n
			case 1:
				n := int(d.stream_block_size)
				if d.frame_has_fcs {
					if d.frame_output_pos > d.frame_fcs || u64(n) > d.frame_fcs - d.frame_output_pos {
						return src_pos, written, false, .Corrupt_Frame
					}
				}
				if werr := ensure_stage(d, n); werr != .None {
					return src_pos, written, false, werr
				}
				value := d.in_buf[0]
				for i in 0..<n {
					d.stage[i] = value
				}
				block_out = n
			case 2:
				n := int(d.stream_block_size)
				if werr := ensure_stage(d, int(d.frame_block_max)); werr != .None {
					return src_pos, written, false, werr
				}
				out := Output_Target{
					mode            = .Stream,
					data            = d.stage[:int(d.frame_block_max)],
					base_pos        = d.frame_output_pos,
					frame_pos       = d.frame_output_pos,
					block_start_pos = d.frame_output_pos,
					block_max       = d.frame_block_max,
					window_size     = d.frame_window,
					has_fcs         = d.frame_has_fcs,
					fcs             = d.frame_fcs,
					dict_content    = d.dict_content,
					window          = &d.ring,
				}
				if derr := decode_compressed_block(d, d.in_buf[:n], &out, &d.rep); derr != .None {
					d.in_len = 0
					return src_pos, written, false, derr
				}
				block_out = int(out.frame_pos - out.block_start_pos)
			}
			d.in_len = 0
			if ferr := stream_finish_block(d, block_out, d.stream_last_block); ferr != .None {
				return src_pos, written, false, ferr
			}
		case .Need_Checksum:
			if !d.frame_checksum {
				if ferr := stream_finish_frame(d); ferr != .None {
					return src_pos, written, false, ferr
				}
				continue main_loop
			}
			ok, serr := stream_ensure(d, src, &src_pos, 4)
			if serr != .None {
				return src_pos, written, false, serr
			}
			if !ok {
				break main_loop
			}
			expected := load_u32le(d.in_buf, 0)
			d.in_len = 0
			digest := xxhash.XXH64_digest(&d.xxh)
			if u32(digest & 0xffffffff) != expected {
				return src_pos, written, false, .Checksum_Mismatch
			}
			if ferr := stream_finish_frame(d); ferr != .None {
				return src_pos, written, false, ferr
			}
		}
	}

	if d.stream_phase == .Need_Magic &&
		d.in_len == 0 &&
		d.stage_len == d.stage_flush &&
		d.stream_frames_done > 0 &&
		src_pos >= len(src) {
		d.stream_done = true
		return src_pos, written, true, .None
	}
	return src_pos, written, false, .None
}
