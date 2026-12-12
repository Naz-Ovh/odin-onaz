// The frame journal: records of frames written by the streaming
// converter, read back one by one on resume.

package mux

import "core:os"

ts_read_int_at :: proc(file: ^os.File, offset: ^u64, limit: u64, size_bytes: int) -> (raw_value: u64, err: Error) {
	if offset^ > limit || size_bytes < 0 || u64(size_bytes) > limit - offset^ {
		return 0, Mux_Error.Truncated
	}
	buf: [8]byte
	if rerr := fmp4_read_at_exact(file, buf[:size_bytes], offset^); rerr != nil {
		return 0, rerr
	}
	offset^ += u64(size_bytes)
	value: u64 = 0
	for i in 0 ..< size_bytes {
		value = (value << 8) | u64(buf[i])
	}
	return value, nil
}

ts_rec_read_one :: proc(file: ^os.File, offset: ^u64, limit: u64) -> (rec: Ts_Rec, has: bool, err: Error) {
	if offset^ >= limit {
		return {}, false, nil
	}
	tag_value, terr := ts_read_int_at(file, offset, limit, 1)
	if terr != nil {
		return {}, false, terr
	}
	result := Ts_Rec{}
	if tag_value == 'V' {
		result.is_video = true
		dts_raw, e1 := ts_read_int_at(file, offset, limit, 8)
		if e1 != nil {
			return {}, false, e1
		}
		result.dts = i64(dts_raw)
		pts_raw, e2 := ts_read_int_at(file, offset, limit, 8)
		if e2 != nil {
			return {}, false, e2
		}
		result.pts = i64(pts_raw)
		size_raw, e3 := ts_read_int_at(file, offset, limit, 4)
		if e3 != nil {
			return {}, false, e3
		}
		result.size = u32(size_raw)
		sync_raw, e4 := ts_read_int_at(file, offset, limit, 1)
		if e4 != nil {
			return {}, false, e4
		}
		result.sync = sync_raw == 1
		pos_value, e5 := ts_read_int_at(file, offset, limit, 8)
		if e5 != nil {
			return {}, false, e5
		}
		result.pos = pos_value
		return result, true, nil
	}
	if tag_value == 'A' {
		flag_raw, e1 := ts_read_int_at(file, offset, limit, 1)
		if e1 != nil {
			return {}, false, e1
		}
		time_raw, e2 := ts_read_int_at(file, offset, limit, 8)
		if e2 != nil {
			return {}, false, e2
		}
		if flag_raw == 1 {
			result.time = i64(time_raw)
		}
		duration_raw, e3 := ts_read_int_at(file, offset, limit, 4)
		if e3 != nil {
			return {}, false, e3
		}
		result.duration = u32(duration_raw)
		size_raw, e4 := ts_read_int_at(file, offset, limit, 4)
		if e4 != nil {
			return {}, false, e4
		}
		result.size = u32(size_raw)
		pos_value, e5 := ts_read_int_at(file, offset, limit, 8)
		if e5 != nil {
			return {}, false, e5
		}
		result.pos = pos_value
		return result, true, nil
	}
	return {}, false, Mux_Error.Bad_Descriptor
}

// Ts_Rec is one journaled frame (the sample-table builders' input).
Ts_Rec :: struct {
	is_video: bool,
	dts:      i64,
	pts:      i64,
	time:     Maybe(i64),
	duration: u32,
	size:     u32,
	sync:     bool,
	pos:      u64,
}

ts_rec_write :: proc(rec: ^Ts_Rec, out: ^[dynamic]byte) -> Error {
	if rec.is_video {
		if err := put_u8(out, 'V'); err != nil {
			return err
		}
		if err := put_i64_be(out, rec.dts); err != nil {
			return err
		}
		if err := put_i64_be(out, rec.pts); err != nil {
			return err
		}
		if err := put_u32_be(out, rec.size); err != nil {
			return err
		}
		sync_flag: u8 = 0
		if rec.sync {
			sync_flag = 1
		}
		if err := put_u8(out, sync_flag); err != nil {
			return err
		}
		return put_u64_be(out, rec.pos)
	}
	if err := put_u8(out, 'A'); err != nil {
		return err
	}
	if err := ts_ckpt_time(out, rec.time); err != nil {
		return err
	}
	if err := put_u32_be(out, rec.duration); err != nil {
		return err
	}
	if err := put_u32_be(out, rec.size); err != nil {
		return err
	}
	return put_u64_be(out, rec.pos)
}

ts_rec_read_all :: proc(data: []byte, allocator := context.allocator) -> (records: [dynamic]Ts_Rec, err: Error) {
	out_values, aerr := make([dynamic]Ts_Rec, 0, 16, allocator)
	if aerr != nil {
		return {}, aerr
	}
	reader := buf_new(data)
	for buf_remaining(&reader) > 0 {
		tag_raw, terr := buf_take(&reader, 1)
		if terr != nil {
			delete(out_values)
			return {}, terr
		}
		rec := Ts_Rec{}
		if tag_raw[0] == 'V' {
			rec.is_video = true
			dts_value, e1 := buf_i64(&reader)
			if e1 != nil {
				delete(out_values)
				return {}, e1
			}
			rec.dts = dts_value
			pts_value, e2 := buf_i64(&reader)
			if e2 != nil {
				delete(out_values)
				return {}, e2
			}
			rec.pts = pts_value
			size_value, e3 := buf_u32(&reader)
			if e3 != nil {
				delete(out_values)
				return {}, e3
			}
			rec.size = size_value
			sync_raw, e4 := buf_take(&reader, 1)
			if e4 != nil {
				delete(out_values)
				return {}, e4
			}
			rec.sync = sync_raw[0] == 1
			pos_value, e5 := buf_u64(&reader)
			if e5 != nil {
				delete(out_values)
				return {}, e5
			}
			rec.pos = pos_value
		} else if tag_raw[0] == 'A' {
			time_value, e1 := ts_ckpt_read_time(&reader)
			if e1 != nil {
				delete(out_values)
				return {}, e1
			}
			rec.time = time_value
			duration_value, e2 := buf_u32(&reader)
			if e2 != nil {
				delete(out_values)
				return {}, e2
			}
			rec.duration = duration_value
			size_value, e3 := buf_u32(&reader)
			if e3 != nil {
				delete(out_values)
				return {}, e3
			}
			rec.size = size_value
			pos_value, e4 := buf_u64(&reader)
			if e4 != nil {
				delete(out_values)
				return {}, e4
			}
			rec.pos = pos_value
		} else {
			delete(out_values)
			return {}, Mux_Error.Bad_Descriptor
		}
		if aerr2 := safe_append(&out_values, rec); aerr2 != nil {
			delete(out_values)
			return {}, aerr2
		}
	}
	return out_values, nil
}