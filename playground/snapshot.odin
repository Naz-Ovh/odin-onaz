// Headless snapshot encoding: premultiplied canvas pixels to PPM
// (P6) or, when the destination path ends in .bmp, to a 24-bit BMP.
// No dependencies and no shell: the caller supplies the exact path.
package main

import "core:os"
import "core:strings"

// snapshot_is_bmp reports whether path names a BMP snapshot.
snapshot_is_bmp :: proc(path: string) -> bool {
	return strings.has_suffix(path, ".bmp") || strings.has_suffix(path, ".BMP")
}

// snapshot_bounds validates the pixel buffer shape without overflow.
snapshot_bounds :: proc(pixels: []u32, width, height, stride: i32) -> bool {
	if width <= 0 || height <= 0 || stride < width {
		return false
	}
	need := i64(stride) * i64(height)
	return need <= i64(len(pixels))
}

// unpremult_channel expands one premultiplied channel to 0..255.
unpremult_channel :: proc(pixel: u32, shift: uint) -> u8 {
	a := u32(pixel >> 24)
	if a == 0 {
		return 0
	}
	v := ((pixel >> shift) & 0xff) * 255 / a
	if v > 255 {
		v = 255
	}
	return u8(v)
}

// put_u16le writes a little-endian u16 into out at off.
put_u16le :: proc(out: []u8, off: int, v: u16) {
	out[off] = u8(v)
	out[off + 1] = u8(v >> 8)
}

// put_u32le writes a little-endian u32 into out at off.
put_u32le :: proc(out: []u8, off: int, v: u32) {
	out[off] = u8(v)
	out[off + 1] = u8(v >> 8)
	out[off + 2] = u8(v >> 16)
	out[off + 3] = u8(v >> 24)
}

// encode_ppm encodes pixels as binary PPM (P6), top row first.
// Returns nil, false on a bad shape or allocation failure; the
// caller owns the result and must delete it.
@(require_results)
encode_ppm :: proc(pixels: []u32, width, height, stride: i32) -> (data: []u8, ok: bool) {
	if !snapshot_bounds(pixels, width, height, stride) {
		return nil, false
	}
	out := make([dynamic]u8, context.allocator)
	defer if !ok {
		delete(out)
	}
	header_buf, header_len := ppm_header_buf(width, height)
	append(&out, ..header_buf[:header_len])
	for y in 0 ..< height {
		row := pixels[int(y) * int(stride):][:int(width)]
		for p in row {
			append(&out, unpremult_channel(p, 16))
			append(&out, unpremult_channel(p, 8))
			append(&out, unpremult_channel(p, 0))
		}
	}
	data = out[:]
	ok = true
	return
}

// ppm_header_buf formats the fixed P6 header for width x height
// into a caller stack buffer (i32 digit counts are bounded).
ppm_header_buf :: proc(width, height: i32) -> (buf: [32]u8, n: int) {
	put_str(&buf, &n, "P6\n")
	put_num(&buf, &n, width)
	put_str(&buf, &n, " ")
	put_num(&buf, &n, height)
	put_str(&buf, &n, "\n255\n")
	return
}

// put_str appends s to buf at n.
put_str :: proc(buf: ^[32]u8, n: ^int, s: string) {
	for i in 0 ..< len(s) {
		buf[n^] = s[i]
		n^ += 1
	}
}

// put_num appends the decimal form of a positive v to buf at n.
put_num :: proc(buf: ^[32]u8, n: ^int, v: i32) {
	digits: [16]u8
	d := 0
	x := v
	if x == 0 {
		buf[n^] = '0'
		n^ += 1
		return
	}
	for x > 0 {
		digits[d] = u8('0' + x % 10)
		d += 1
		x /= 10
	}
	for d > 0 {
		d -= 1
		buf[n^] = digits[d]
		n^ += 1
	}
}

// encode_bmp encodes pixels as a 24-bit BMP, bottom row first with
// 4-byte row padding. Returns nil, false on a bad shape or
// allocation failure; the caller owns the result.
@(require_results)
encode_bmp :: proc(pixels: []u32, width, height, stride: i32) -> (data: []u8, ok: bool) {
	if !snapshot_bounds(pixels, width, height, stride) {
		return nil, false
	}
	row_size := ((int(width) * 3 + 3) / 4) * 4
	image_size := row_size * int(height)
	total := 54 + image_size
	out := make([]u8, total, context.allocator)
	defer if !ok {
		delete(out)
	}
	out[0] = 'B'
	out[1] = 'M'
	put_u32le(out, 2, u32(total))
	put_u32le(out, 10, 54)
	put_u32le(out, 14, 40)
	put_u32le(out, 18, u32(width))
	put_u32le(out, 22, u32(height))
	put_u16le(out, 26, 1)
	put_u16le(out, 28, 24)
	put_u32le(out, 34, u32(image_size))
	off := 54
	for yy := height - 1; yy >= 0; yy -= 1 {
		row := pixels[int(yy) * int(stride):][:int(width)]
		for p in row {
			out[off] = unpremult_channel(p, 0)
			out[off + 1] = unpremult_channel(p, 8)
			out[off + 2] = unpremult_channel(p, 16)
			off += 3
		}
		off += row_size - int(width) * 3
	}
	data = out
	ok = true
	return
}

// encode_snapshot picks PPM or BMP from the destination suffix.
@(require_results)
encode_snapshot :: proc(path: string, pixels: []u32, width, height, stride: i32) -> ([]u8, bool) {
	if snapshot_is_bmp(path) {
		return encode_bmp(pixels, width, height, stride)
	}
	return encode_ppm(pixels, width, height, stride)
}

// write_snapshot encodes and writes the snapshot file at path.
// The path is used literally; no parent directories are created.
@(require_results)
write_snapshot :: proc(path: string, pixels: []u32, width, height, stride: i32) -> os.Error {
	data, ok := encode_snapshot(path, pixels, width, height, stride)
	if !ok {
		return os.General_Error.Invalid_Path
	}
	defer delete(data)
	return os.write_entire_file(path, data)
}
