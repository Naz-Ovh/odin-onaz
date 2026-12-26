// Serialized command record format: packed little-endian fields,
// writer/reader helpers, hashing, and atomic command appends.
package display_list

import "base:intrinsics"
import "base:runtime"
import "core:mem"
import "onaz:gfx/canvas"

@(private)
Rec_Writer :: struct {
	buf: []u8,
	pos: int,
}

@(private)
Rec_Reader :: struct {
	buf: []u8,
	pos: int,
}

@(private)
rec_writer_stack :: #force_inline proc(buf: ^[RECORD_MAX]u8) -> Rec_Writer {
	return {buf = buf[:], pos = 0}
}

@(private)
rec_writer_slice :: proc(buf: []u8) -> Rec_Writer {
	return {buf = buf, pos = 0}
}

@(private)
start_in_place_record :: #force_inline proc(
	l: ^List,
	kind: Kind,
	body_len: int,
) -> (w: Rec_Writer, has_offset: bool, ok: bool) {
	has_offset = l.layer_depth > 0
	total := 17 + body_len + (8 if has_offset else 0)
	f := &l.current
	raw := (^runtime.Raw_Dynamic_Array)(&f.commands)
	if raw.len < 0 || total < 0 || raw.len > max(int) - total ||
	   u64(raw.len) + u64(total) > u64(max(u32)) {
		l.record_failed = true
		return {}, has_offset, false
	}
	if raw.cap < raw.len + total {
		if !ensure_capacity(&f.commands, raw.len + total) {
			l.record_failed = true
			return {}, has_offset, false
		}
	}
	// Raw pointer proof: raw is the live header of f.commands and
	// raw.cap >= raw.len+total, so this byte slice stays inside the
	// allocation, needs no alignment, and lives until the next
	// f.commands mutation or destroy; no other live pointer aliases it.
	dest := ([^]u8)(rawptr(uintptr(raw.data) + uintptr(raw.len)))[:total]
	w = Rec_Writer{buf = dest, pos = 0}
	flags := u8(kind)
	if has_offset {
		flags |= FLAG_OFFSET
	}
	clip_to_write := l.clip
	if has_offset && l.has_local_clip {
		flags |= FLAG_LOCAL_CLIP
		clip_to_write = l.local_clip
	}
	w_u8(&w, flags)
	w_rect(&w, clip_to_write)
	return w, has_offset, true
}

@(private)
finish_in_place_record :: #force_inline proc(
	l: ^List,
	w: ^Rec_Writer,
	prefix_len: int,
	has_offset: bool,
) -> bool {
	if has_offset {
		w_i32(w, l.offset[0])
		w_i32(w, l.offset[1])
	}
	f := &l.current
	raw := (^runtime.Raw_Dynamic_Array)(&f.commands)
	start := raw.len
	if start < 0 || u64(start) > u64(max(u32)) ||
	   u64(start) + u64(len(w.buf)) > u64(max(u32)) {
		return false
	}
	h := hash_record_prefix(w.buf[:prefix_len], nil)
	raw.len = start + len(w.buf)
	if !fast_append_value(&f.offsets, u32(start)) {
		return false
	}
	if !fast_append_value(&f.hashes, h) {
		return false
	}
	return true
}

@(private)
rec_reader :: proc(buf: []u8) -> Rec_Reader {
	return {buf = buf, pos = 0}
}

@(private)
w_u8 :: #force_inline proc(w: ^Rec_Writer, v: u8) {
	w.buf[w.pos] = v
	w.pos += 1
}

@(private)
w_i32 :: #force_inline proc(w: ^Rec_Writer, v: i32) {
	val := v
	mem.copy(&w.buf[w.pos], &val, 4)
	w.pos += 4
}

@(private)
w_u32 :: #force_inline proc(w: ^Rec_Writer, v: u32) {
	val := v
	mem.copy(&w.buf[w.pos], &val, 4)
	w.pos += 4
}

@(private)
w_f32 :: #force_inline proc(w: ^Rec_Writer, v: f32) {
	val := v
	mem.copy(&w.buf[w.pos], &val, 4)
	w.pos += 4
}

@(private)
w_u64 :: #force_inline proc(w: ^Rec_Writer, v: u64) {
	val := v
	mem.copy(&w.buf[w.pos], &val, 8)
	w.pos += 8
}

@(private)
w_rect :: #force_inline proc(w: ^Rec_Writer, r: canvas.Rect) {
	w_i32(w, r.x)
	w_i32(w, r.y)
	w_i32(w, r.w)
	w_i32(w, r.h)
}

@(private)
r_u8 :: proc(r: ^Rec_Reader) -> u8 {
	v := r.buf[r.pos]
	r.pos += 1
	return v
}

@(private)
r_i32 :: proc(r: ^Rec_Reader) -> i32 {
	v: i32
	mem.copy(&v, &r.buf[r.pos], 4)
	r.pos += 4
	return v
}

@(private)
r_u32 :: proc(r: ^Rec_Reader) -> u32 {
	v: u32
	mem.copy(&v, &r.buf[r.pos], 4)
	r.pos += 4
	return v
}

@(private)
r_f32 :: proc(r: ^Rec_Reader) -> f32 {
	v: f32
	mem.copy(&v, &r.buf[r.pos], 4)
	r.pos += 4
	return v
}

@(private)
r_u64 :: proc(r: ^Rec_Reader) -> u64 {
	v: u64
	mem.copy(&v, &r.buf[r.pos], 8)
	r.pos += 8
	return v
}

@(private)
r_rect :: proc(r: ^Rec_Reader) -> canvas.Rect {
	return {r_i32(r), r_i32(r), r_i32(r), r_i32(r)}
}

// HASH constants: a 64-bit mixing hash over exact record bytes.
@(private)
HASH_INIT :: u64(0x243f6a8885a308d3)

@(private)
HASH_MUL :: u64(0x9e3779b185ebca87)

@(private)
hash_bytes :: #force_inline proc(h_in: u64, data: []u8) -> u64 {
	h := h_in ~ u64(len(data)) * 0x94d049bb133111eb
	n := len(data)
	if n >= 8 {
		// Raw pointer proof: data is valid for n bytes for this call and
		// n >= 8; every p+i with i+8 <= n and p+n-8 address eight bytes
		// inside data. unaligned_load permits byte alignment, nothing
		// writes data during the call, and the lifetime ends at return.
		p := uintptr(raw_data(data))
		i := 0
		for ; i + 8 <= n; i += 8 {
			v := intrinsics.unaligned_load((^u64)(rawptr(p + uintptr(i))))
			h = (h << 27) | (h >> 37)
			h ~= v
		}
		if i < n {
			v := intrinsics.unaligned_load((^u64)(rawptr(p + uintptr(n - 8))))
			h = (h << 27) | (h >> 37)
			h ~= v
		}
	} else if n > 0 {
		v: u64 = 0
		for j in 0 ..< n {
			v |= u64(data[j]) << (u64(j) * 8)
		}
		h = (h << 27) | (h >> 37)
		h ~= v
	}
	return h
}

@(private)
hash_final :: #force_inline proc(h_in: u64) -> u64 {
	h := h_in
	h ~= h >> 33
	h *= HASH_MUL
	h ~= h >> 29
	return h
}

@(private)
hash_record_prefix :: #force_inline proc(prefix: []u8, payload: []u8) -> u64 {
	h := hash_bytes(HASH_INIT, prefix)
	if len(payload) > 0 {
		h = hash_bytes(h, payload)
	}
	return hash_final(h)
}

@(private)
kind_of :: proc(rec: []u8) -> Kind {
	return Kind(rec[0] & KIND_MASK)
}

@(private)
has_offset_of :: proc(rec: []u8) -> bool {
	return rec[0] & FLAG_OFFSET != 0
}

@(private)
has_local_clip_of :: #force_inline proc(rec: []u8) -> bool {
	return rec[0] & FLAG_LOCAL_CLIP != 0
}

@(private)
tail_len_of :: proc(kind: Kind) -> int {
	switch kind {
	case .Stroke_Polyline, .Line_Icon, .Text:
		return 4
	case .Image:
		return 8
	case .Clear, .Fill_Rect, .Fill_RRect, .Fill_RRect_Corners,
		.Stroke_RRect, .Stroke_RRect_Corners, .Fill_Circle, .Stroke_Circle,
		.Stroke_Line, .Fill_Triangle, .Icon, .Custom, .Shadow:
		return 0
	}
	return 0
}

@(private)
is_data_kind :: proc(kind: Kind) -> bool {
	return kind == .Stroke_Polyline || kind == .Line_Icon || kind == .Text
}

@(private)
prefix_len_of :: proc(rec: []u8) -> int {
	off := 8 if has_offset_of(rec) else 0
	return len(rec) - off - tail_len_of(kind_of(rec))
}

@(private)
record_offset :: proc(rec: []u8) -> [2]i32 {
	if !has_offset_of(rec) {
		return {}
	}
	x, y: i32
	tail := len(rec) - 8
	mem.copy(&x, &rec[tail], 4)
	mem.copy(&y, &rec[tail + 4], 4)
	return {x, y}
}

@(private)
record_data_len :: proc(rec: []u8) -> u32 {
	p := prefix_len_of(rec) - 4
	v: u32
	mem.copy(&v, &rec[p], 4)
	return v
}

@(private)
record_data_off :: proc(rec: []u8) -> u32 {
	tail := len(rec) - (8 if has_offset_of(rec) else 0) - 4
	v: u32
	mem.copy(&v, &rec[tail], 4)
	return v
}

@(private)
record_image_src_len :: proc(rec: []u8) -> u64 {
	tail := len(rec) - (8 if has_offset_of(rec) else 0) - 8
	v: u64
	mem.copy(&v, &rec[tail], 8)
	return v
}

@(private)
record_data_slice :: proc(f: ^Frame, rec: []u8) -> []u8 {
	if !is_data_kind(kind_of(rec)) {
		return nil
	}
	off := u64(record_data_off(rec))
	n := u64(record_data_len(rec))
	total := u64(len(f.data))
	if off > total || n > total - off {
		return nil
	}
	return f.data[int(off):int(off + n)]
}

@(private)
frame_count :: proc(f: ^Frame) -> int {
	return len(f.offsets)
}

@(private)
// #no_bounds_check avoids ThinLTO emitting indirect bounds-check calls when
// inlined into commands_equal; index, start, and end are all validated here.
frame_record :: proc(f: ^Frame, index: int) -> []u8 #no_bounds_check {
	if index < 0 || index >= len(f.offsets) {
		return nil
	}
	start := int(f.offsets[index])
	end := len(f.commands)
	if index + 1 < len(f.offsets) {
		end = int(f.offsets[index + 1])
	}
	if start < 0 || end < start || end > len(f.commands) {
		return nil
	}
	return f.commands[start:end]
}

// fast_append_value appends one value with a direct growth check.
@(private)
fast_append_value :: #force_inline proc(arr: ^[dynamic]$E, value: E) -> bool {
	raw := (^runtime.Raw_Dynamic_Array)(arr)
	if raw.cap <= raw.len {
		if !ensure_capacity(arr, raw.len + 1) {
			return false
		}
	}
	// Raw pointer proof: raw is arr's live header; after the growth
	// check raw.len < raw.cap, so element raw.len is aligned for E
	// (the array was allocated with align_of(E)) and inside the
	// allocation. The pointer lives until arr grows or is freed, and no
	// resize occurs between this check and the store.
	([^]E)(raw.data)[raw.len] = value
	raw.len += 1
	return true
}

// fast_append_bytes appends raw bytes with one growth check and copy.
@(private)
fast_append_bytes :: #force_inline proc(arr: ^[dynamic]u8, bytes: []u8) -> bool {
	if len(bytes) == 0 {
		return true
	}
	raw := (^runtime.Raw_Dynamic_Array)(arr)
	if raw.cap < raw.len + len(bytes) {
		if !ensure_capacity(arr, raw.len + len(bytes)) {
			return false
		}
	}
	// Raw pointer proof: raw is arr's live header; the check proves
	// raw.len + len(bytes) <= raw.cap, so the destination byte range is
	// inside the allocation (align 1). bytes is a valid slice for its
	// length during this call; mem.copy handles overlap; raw.len grows
	// only after the copy, so nothing reallocates it in between.
	mem.copy(rawptr(uintptr(raw.data) + uintptr(raw.len)), raw_data(bytes), len(bytes))
	raw.len += len(bytes)
	return true
}

// commit_generic reserves and commits a record with no data payload.
@(private)
commit_generic :: #force_inline proc(
	l: ^List,
	w: ^Rec_Writer,
	prefix_len: int,
	has_offset: bool,
	offset: [2]i32,
) -> bool {
	if has_offset {
		w_i32(w, offset[0])
		w_i32(w, offset[1])
	}
	rec := w.buf[:w.pos]
	f := &l.current
	prev_len := len(f.commands)
	if prev_len < 0 || u64(prev_len) > u64(max(u32)) ||
	   u64(prev_len) + u64(len(rec)) > u64(max(u32)) {
		return false
	}
	h := hash_record_prefix(w.buf[:prefix_len], nil)
	if !fast_append_bytes(&f.commands, rec) {
		return false
	}
	if !fast_append_value(&f.offsets, u32(prev_len)) {
		return false
	}
	return fast_append_value(&f.hashes, h)
}

// prepare_data reserves a payload slice at the end of frame data and
// completes the record's locator/offset bytes; fill payload, then call
// finalize_data.
@(private)
prepare_data :: proc(
	l: ^List,
	w: ^Rec_Writer,
	prefix_len: int,
	has_offset: bool,
	offset: [2]i32,
	payload_len: int,
) -> (payload: []u8, ok: bool) {
	f := &l.current
	pad := (4 - (len(f.data) & 3)) & 3
	data_off_i := len(f.data) + pad
	if payload_len < 0 || u64(data_off_i) > u64(max(u32)) ||
	   u64(data_off_i) + u64(payload_len) > u64(max(u32)) ||
	   len(f.data) > max(int) - pad - payload_len {
		return nil, false
	}
	rec_len := prefix_len + 4 + (8 if has_offset else 0)
	if rec_len > RECORD_MAX {
		return nil, false
	}
	// Locator tail, then optional layer offset.
	w_u32(w, u32(data_off_i))
	if has_offset {
		w_i32(w, offset[0])
		w_i32(w, offset[1])
	}
	prev_data := len(f.data)
	if !ensure_capacity(&f.commands, len(f.commands) + rec_len) ||
	   !ensure_capacity(&f.offsets, len(f.offsets) + 1) ||
	   !ensure_capacity(&f.hashes, len(f.hashes) + 1) ||
	   !ensure_capacity(&f.data, prev_data + pad + payload_len) {
		return nil, false
	}
	new_data := prev_data + pad + payload_len
	if err := non_zero_resize(&f.data, new_data); err != nil {
		return nil, false
	}
	if pad > 0 {
		mem.zero(raw_data(f.data[prev_data:]), pad)
	}
	return f.data[data_off_i:new_data], true
}

@(private)
finalize_data :: proc(
	l: ^List,
	w: ^Rec_Writer,
	prefix_len: int,
	payload: []u8,
) -> bool {
	f := &l.current
	rec := w.buf[:w.pos]
	prev_len := len(f.commands)
	if prev_len < 0 || u64(prev_len) > u64(max(u32)) ||
	   u64(prev_len) + u64(len(rec)) > u64(max(u32)) {
		return false
	}
	h := hash_record_prefix(w.buf[:prefix_len], payload)
	if !fast_append_bytes(&f.commands, rec) {
		return false
	}
	if !fast_append_value(&f.offsets, u32(prev_len)) {
		return false
	}
	return fast_append_value(&f.hashes, h)
}
