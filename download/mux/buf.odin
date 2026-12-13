package mux

import "core:encoding/endian"
import "core:strings"

// Buf is a bounds-checked big-endian reader over a byte slice. Views
// returned by buf_take and buf_boxes slice into the input data.
Buf :: struct {
	data: []byte,
	pos:  int,
}

buf_new :: proc(data: []byte) -> Buf {
	return Buf{data = data}
}

buf_remaining :: proc(buf: ^Buf) -> int {
	if buf.pos > len(buf.data) {
		return 0
	}
	return len(buf.data) - buf.pos
}

buf_take :: proc(buf: ^Buf, count: int) -> (taken: []byte, err: Error) {
	if count < 0 || buf_remaining(buf) < count {
		return nil, Mux_Error.Truncated
	}
	taken = buf.data[buf.pos:buf.pos + count]
	buf.pos += count
	return taken, nil
}

buf_skip :: proc(buf: ^Buf, count: int) -> Error {
	_, err := buf_take(buf, count)
	return err
}

buf_u16 :: proc(buf: ^Buf) -> (value: u16, err: Error) {
	raw, terr := buf_take(buf, 2)
	if terr != nil {
		return 0, terr
	}
	decoded, ok := endian.get_u16(raw, .Big)
	if !ok {
		return 0, Mux_Error.Truncated
	}
	return decoded, nil
}

buf_u32 :: proc(buf: ^Buf) -> (value: u32, err: Error) {
	raw, terr := buf_take(buf, 4)
	if terr != nil {
		return 0, terr
	}
	decoded, ok := endian.get_u32(raw, .Big)
	if !ok {
		return 0, Mux_Error.Truncated
	}
	return decoded, nil
}

buf_i32 :: proc(buf: ^Buf) -> (value: i32, err: Error) {
	raw_value, terr := buf_u32(buf)
	if terr != nil {
		return 0, terr
	}
	return i32(raw_value), nil
}

buf_u64 :: proc(buf: ^Buf) -> (value: u64, err: Error) {
	raw, terr := buf_take(buf, 8)
	if terr != nil {
		return 0, terr
	}
	decoded, ok := endian.get_u64(raw, .Big)
	if !ok {
		return 0, Mux_Error.Truncated
	}
	return decoded, nil
}

buf_i64 :: proc(buf: ^Buf) -> (value: i64, err: Error) {
	raw_value, terr := buf_u64(buf)
	if terr != nil {
		return 0, terr
	}
	return i64(raw_value), nil
}

buf_full :: proc(buf: ^Buf) -> (version: u8, flags: u32, err: Error) {
	value, terr := buf_u32(buf)
	if terr != nil {
		return 0, 0, terr
	}
	return u8(value >> 24), value & 0x00ff_ffff, nil
}

// Box_View is one child box (type plus payload view) of a loaded parent.
Box_View :: struct {
	kind: [4]byte,
	body: []byte,
}

buf_boxes :: proc(buf: ^Buf, allocator := context.allocator) -> (boxes: [dynamic]Box_View, err: Error) {
	out, aerr := make([dynamic]Box_View, 0, 4, allocator)
	if aerr != nil {
		return {}, aerr
	}
	for buf_remaining(buf) >= 8 {
		size32, e1 := buf_u32(buf)
		if e1 != nil {
			delete(out)
			return {}, e1
		}
		kind_raw, e2 := buf_take(buf, 4)
		if e2 != nil {
			delete(out)
			return {}, e2
		}
		kind: [4]byte
		copy(kind[:], kind_raw)
		header_size: u64 = 8
		box_size: u64 = u64(size32)
		if size32 == 0 {
			box_size = u64(buf_remaining(buf)) + 8
		} else if size32 == 1 {
			header_size = 16
			wide, e3 := buf_u64(buf)
			if e3 != nil {
				delete(out)
				return {}, e3
			}
			box_size = wide
		}
		if box_size < header_size {
			delete(out)
			return {}, Mux_Error.Bad_Box_Size
		}
		body_size := box_size - header_size
		if body_size > u64(buf_remaining(buf)) {
			delete(out)
			return {}, Mux_Error.Box_Overruns_Parent
		}
		body, e4 := buf_take(buf, int(body_size))
		if e4 != nil {
			delete(out)
			return {}, e4
		}
		aerr2 := safe_append(&out, Box_View{kind = kind, body = body})
		if aerr2 != nil {
			delete(out)
			return {}, aerr2
		}
	}
	return out, nil
}

fourcc_string :: proc(kind: [4]byte, allocator := context.allocator) -> (text: string, err: Error) {
	chars: [4]byte
	for i in 0 ..< 4 {
		b := kind[i]
		if b >= 0x21 && b <= 0x7e {
			chars[i] = b
		} else {
			chars[i] = '?'
		}
	}
	cloned, cerr := strings.clone(string(chars[:]), allocator)
	if cerr != nil {
		return "", cerr
	}
	return cloned, nil
}

// Box writers append to a dynamic buffer made with its allocator. Callers
// own the buffer and delete it; box_begin reserves the size field that
// box_end patches once the body length is known.
box_begin :: proc(out: ^[dynamic]byte, kind: [4]byte) -> (start: int, err: Error) {
	start = len(out^)
	kind_values := kind
	zeros := [4]byte{0, 0, 0, 0}
	if aerr := safe_append_slice(out, zeros[:]); aerr != nil {
		return 0, aerr
	}
	if aerr := safe_append_slice(out, kind_values[:]); aerr != nil {
		return 0, aerr
	}
	return start, nil
}

box_begin_full :: proc(out: ^[dynamic]byte, kind: [4]byte, version: u8, flags: u32) -> (start: int, err: Error) {
	begin_start, berr := box_begin(out, kind)
	if berr != nil {
		return 0, berr
	}
	start = begin_start
	value := (u32(version) << 24) | (flags & 0x00ff_ffff)
	if perr := put_u32_be(out, value); perr != nil {
		return 0, perr
	}
	return start, nil
}

box_end :: proc(out: ^[dynamic]byte, start: int) -> Error {
	if start < 0 || start > len(out^) {
		return Mux_Error.Bad_Box_Size
	}
	total := len(out^) - start
	size, ferr := fit_u32_from_u64(u64(total))
	if ferr != nil {
		return ferr
	}
	encoded: [4]byte
	_ = endian.put_u32(encoded[:], .Big, size)
	copy(out^[start:start + 4], encoded[:])
	return nil
}

put_u8 :: proc(out: ^[dynamic]byte, value: u8) -> Error {
	return safe_append(out, value)
}

put_u16_be :: proc(out: ^[dynamic]byte, value: u16) -> Error {
	return safe_append_slice(out, []byte{byte(value >> 8), byte(value)})
}

put_u24_be :: proc(out: ^[dynamic]byte, value: u32) -> Error {
	return safe_append_slice(out, []byte{byte(value >> 16), byte(value >> 8), byte(value)})
}

put_u32_be :: proc(out: ^[dynamic]byte, value: u32) -> Error {
	data := [4]byte{byte(value >> 24), byte(value >> 16), byte(value >> 8), byte(value)}
	return safe_append_slice(out, data[:])
}

put_u64_be :: proc(out: ^[dynamic]byte, value: u64) -> Error {
	data: [8]byte
	be_put_u64(data[:], value)
	return safe_append_slice(out, data[:])
}

put_i16_be :: proc(out: ^[dynamic]byte, value: i16) -> Error {
	return put_u16_be(out, u16(value))
}

put_i32_be :: proc(out: ^[dynamic]byte, value: i32) -> Error {
	return put_u32_be(out, u32(value))
}

put_i64_be :: proc(out: ^[dynamic]byte, value: i64) -> Error {
	return put_u64_be(out, u64(value))
}

put_count :: proc(out: ^[dynamic]byte, count: int) -> Error {
	if count < 0 {
		return Mux_Error.Does_Not_Fit
	}
	fitted, ferr := fit_u32_from_u64(u64(count))
	if ferr != nil {
		return ferr
	}
	return put_u32_be(out, fitted)
}

// be_u32_at reads a big-endian u32 at data[at:]. The caller has
// checked at + 4 <= len(data) (a fixed-size header read from a file).
be_u32_at :: proc(data: []byte, at: int) -> u32 {
	return (u32(data[at]) << 24) | (u32(data[at + 1]) << 16) | (u32(data[at + 2]) << 8) | u32(data[at + 3])
}

// be_u64_at reads a big-endian u64 at data[at:]. The caller has
// checked at + 8 <= len(data).
be_u64_at :: proc(data: []byte, at: int) -> u64 {
	value: u64 = 0
	for i in 0 ..< 8 {
		value = (value << 8) | u64(data[at + i])
	}
	return value
}

// be_put_u32 writes value big-endian into dst[:4]. The caller has
// checked len(dst) >= 4 (a field inside a checked box body).
be_put_u32 :: proc(dst: []byte, value: u32) {
	dst[0] = byte(value >> 24)
	dst[1] = byte(value >> 16)
	dst[2] = byte(value >> 8)
	dst[3] = byte(value)
}

// be_put_u64 writes value big-endian into dst[:8]. The caller has
// checked len(dst) >= 8.
be_put_u64 :: proc(dst: []byte, value: u64) {
	for i in 0 ..< 8 {
		dst[i] = byte(value >> uint(56 - 8 * i))
	}
}

// Box_Header is one parsed MP4 box header.
Box_Header :: struct {
	kind:        [4]byte,
	header_size: u64,
	// Total box size; 0 when open_ended (the size runs to the
	// enclosing end, which the caller substitutes).
	total:       u64,
	open_ended:  bool,
}

// box_header_parse parses a box header at the start of head (its
// first 8 or 16 bytes). ok is false when fewer than 8 bytes are
// present, a 64-bit size has no 16 bytes, or the size field is
// 2..7 (the kind is still set in that last case). A total smaller
// than header_size is left for the caller to reject.
box_header_parse :: proc(head: []byte) -> (header: Box_Header, ok: bool) {
	if len(head) < 8 {
		return {}, false
	}
	copy(header.kind[:], head[4:8])
	header.header_size = 8
	size32_value := be_u32_at(head, 0)
	if size32_value == 0 {
		header.open_ended = true
		return header, true
	}
	if size32_value == 1 {
		if len(head) < 16 {
			return {}, false
		}
		header.header_size = 16
		header.total = be_u64_at(head, 8)
		return header, true
	}
	header.total = u64(size32_value)
	return header, size32_value >= 8
}
