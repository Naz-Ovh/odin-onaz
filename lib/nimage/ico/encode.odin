// ICO/CUR encoding with per-entry uncompressed DIB or embedded PNG payloads.
package ico

import "base:intrinsics"
import "base:runtime"
import png "core:image/png"
import "core:mem"

// Encode_Plan stores resolved format and payload layout for one entry.
@(private)
Encode_Plan :: struct {
	format:       Encode_Format,
	offset:       u32,
	payload_size: u32,
	png_data:     [dynamic]u8,
}

// validate_entry checks dimensions, format selector and pixel buffer length.
@(private)
validate_entry :: proc(entry: Encode_Entry) -> Error {
	if entry.width == 0 || entry.height == 0 {
		return .Invalid_Dimensions
	}
	if entry.width > MAX_ICON_DIM || entry.height > MAX_ICON_DIM {
		return .Dimensions_Too_Large
	}
	switch entry.format {
	case .Auto, .Bmp, .Png:
	case:
		return .Unsupported_Format
	}
	count64 := u64(entry.width) * u64(entry.height)
	if count64 > u64(max(int) / 4) {
		return .Dimensions_Too_Large
	}
	if u64(len(entry.pixels)) != count64 * 4 {
		return .Corrupt_Payload
	}
	return .None
}

// resolve_format maps Auto to BMP at 48 or below and PNG from 64 up.
@(private)
resolve_format :: proc(entry: Encode_Entry) -> Encode_Format {
	switch entry.format {
	case .Auto:
		size := entry.width > entry.height ? entry.width : entry.height
		if size >= 64 {
			return .Png
		}
		return .Bmp
	case .Bmp:
		return .Bmp
	case .Png:
		return .Png
	}
	return .Bmp
}

// bmp_payload_size computes BITMAPINFOHEADER + XOR + AND byte size.
@(private)
bmp_payload_size :: proc(width, height: u32) -> int {
	w := int(width)
	h := int(height)
	and_stride := ((w + 31) / 32) * 4
	return 40 + w * 4 * h + and_stride * h
}

// encode_png_payload resizes out into a compressed RGBA8 PNG payload.
@(private)
encode_png_payload :: proc(entry: Encode_Entry, out: ^[dynamic]u8, allocator: runtime.Allocator) -> Error {
	img: png.Image
	img.width = int(entry.width)
	img.height = int(entry.height)
	img.channels = 4
	img.depth = 8
	pixels, alloc_err := make([dynamic]u8, len(entry.pixels), allocator)
	if aerr := map_alloc_error(alloc_err); aerr != .None {
		return aerr
	}
	copy(pixels[:], entry.pixels)
	img.pixels = pixels
	defer delete(pixels)
	perr := png.save_to_buffer(out, &img, {}, png.DEFAULT_LEVEL, png.Filter_Strategy.Adaptive, allocator)
	return map_png_error(perr)
}

// write_directory_entry serializes one ICONDIRENTRY into dst.
@(private)
write_directory_entry :: proc(dst: []u8, index: int, kind: Kind, entry: Encode_Entry, plan: Encode_Plan) {
	off := ICONDIR_SIZE + index * ICONDIRENTRY_SIZE
	dst[off] = entry.width >= 256 ? 0 : u8(entry.width)
	dst[off + 1] = entry.height >= 256 ? 0 : u8(entry.height)
	dst[off + 2] = 0
	dst[off + 3] = 0
	if kind == .Cursor {
		wr_u16_le(dst, off + 4, entry.hotspot_x)
		wr_u16_le(dst, off + 6, entry.hotspot_y)
	} else {
		wr_u16_le(dst, off + 4, 1)
		wr_u16_le(dst, off + 6, 32)
	}
	wr_u32_le(dst, off + 8, plan.payload_size)
	wr_u32_le(dst, off + 12, plan.offset)
}

// write_bmp_payload serializes a 32-bit BGRA DIB plus derived AND mask.
// #no_bounds_check proof: encode allocates bmp_payload_size bytes and the
// loops stay within width*height*4 and the 4-byte-aligned mask row stride.
@(private)
write_bmp_payload :: #force_no_inline proc(dst: []u8, entry: Encode_Entry) #no_bounds_check {
	w := int(entry.width)
	h := int(entry.height)
	xor_size := w * 4 * h
	and_stride := ((w + 31) / 32) * 4
	and_size := and_stride * h
	wr_u32_le(dst, 0, 40)
	wr_u32_le(dst, 4, u32(w))
	wr_u32_le(dst, 8, u32(2 * h))
	wr_u16_le(dst, 12, 1)
	wr_u16_le(dst, 14, 32)
	wr_u32_le(dst, 16, 0)
	wr_u32_le(dst, 20, u32(xor_size + and_size))
	wr_u32_le(dst, 24, 0)
	wr_u32_le(dst, 28, 0)
	wr_u32_le(dst, 32, 0)
	wr_u32_le(dst, 36, 0)
	xor_off := 40
	and_off := xor_off + xor_size
	for row in 0 ..< h {
		src_y := h - 1 - row
		src := entry.pixels[src_y * w * 4:][:w * 4]
		dst_row := dst[xor_off + row * w * 4:][:w * 4]
		for x in 0 ..< w {
			si := x * 4
			di := x * 4
			when ODIN_ENDIAN == .Little {
				// RGBA bytes read as little-endian u32 are A<<24|B<<16|G<<8|R;
				// swap the R and B lanes into BGRA and store back.
				v := intrinsics.unaligned_load((^u32)(&src[si]))
				swapped := ((v & 0x00ff0000) >> 16) |
					(v & 0x0000ff00) |
					((v & 0x000000ff) << 16) |
					(v & 0xff000000)
				intrinsics.unaligned_store((^u32)(&dst_row[di]), swapped)
			} else {
				dst_row[di] = src[si + 2]
				dst_row[di + 1] = src[si + 1]
				dst_row[di + 2] = src[si]
				dst_row[di + 3] = src[si + 3]
			}
		}
	}
	full_bytes := w / 8
	rem_bits := w % 8
	for row in 0 ..< h {
		src_y := h - 1 - row
		src := entry.pixels[src_y * w * 4:][:w * 4]
		dst_row := dst[and_off + row * and_stride:][:and_stride]
		for b in 0 ..< full_bytes {
			base := b * 32
			value: u8 =
				(src[base + 3] == 0 ? 0x80 : 0) |
				(src[base + 7] == 0 ? 0x40 : 0) |
				(src[base + 11] == 0 ? 0x20 : 0) |
				(src[base + 15] == 0 ? 0x10 : 0) |
				(src[base + 19] == 0 ? 0x08 : 0) |
				(src[base + 23] == 0 ? 0x04 : 0) |
				(src[base + 27] == 0 ? 0x02 : 0) |
				(src[base + 31] == 0 ? 0x01 : 0)
			dst_row[b] = value
		}
		next_byte := full_bytes
		if rem_bits > 0 {
			base := full_bytes * 32
			value: u8 = 0
			for k in 0 ..< rem_bits {
				value |= (src[base + k * 4 + 3] == 0 ? 0x80 : 0) >> uint(k)
			}
			dst_row[next_byte] = value
			next_byte += 1
		}
		for b in next_byte ..< and_stride {
			dst_row[b] = 0
		}
	}
}

// plans_cleanup releases any temporary PNG payload buffers.
@(private)
plans_cleanup :: proc(plans: []Encode_Plan) {
	for &plan in plans {
		delete(plan.png_data)
	}
}

// encode serializes entries as an ICO or CUR container using allocator.
encode :: proc(kind: Kind, entries: []Encode_Entry, allocator := context.allocator) -> ([]u8, Error) {
	switch kind {
	case .Icon, .Cursor:
	case:
		return nil, .Unsupported_Format
	}
	if len(entries) == 0 {
		return nil, .Empty_Input
	}
	if len(entries) > MAX_ENTRIES {
		return nil, .Too_Many_Entries
	}
	plans, alloc_err := make([]Encode_Plan, len(entries), allocator)
	if aerr := map_alloc_error(alloc_err); aerr != .None {
		return nil, aerr
	}
	defer delete(plans, allocator)
	defer plans_cleanup(plans)

	header_size := u64(ICONDIR_SIZE) + u64(len(entries)) * u64(ICONDIRENTRY_SIZE)
	total := header_size
	for entry, i in entries {
		if verr := validate_entry(entry); verr != .None {
			return nil, verr
		}
		plan := &plans[i]
		plan.format = resolve_format(entry)
		if plan.format == .Bmp {
			size := bmp_payload_size(entry.width, entry.height)
			plan.payload_size = u32(size)
		} else {
			perr := encode_png_payload(entry, &plan.png_data, allocator)
			if perr != .None {
				return nil, perr
			}
			if len(plan.png_data) == 0 || u64(len(plan.png_data)) > u64(max(u32)) {
				return nil, .Out_Of_Bounds
			}
			plan.payload_size = u32(len(plan.png_data))
		}
		if total > u64(max(u32)) {
			return nil, .Out_Of_Bounds
		}
		plan.offset = u32(total)
		total += u64(plan.payload_size)
		if total > u64(max(u32)) {
			return nil, .Out_Of_Bounds
		}
	}
	if total > u64(max(int)) {
		return nil, .Out_Of_Bounds
	}
	out, out_err := mem.alloc_bytes_non_zeroed(int(total), align_of(u8), allocator)
	if oerr := map_alloc_error(out_err); oerr != .None {
		return nil, oerr
	}
	wr_u16_le(out, 0, 0)
	wr_u16_le(out, 2, u16(kind))
	wr_u16_le(out, 4, u16(len(entries)))
	for entry, i in entries {
		plan := plans[i]
		write_directory_entry(out, i, kind, entry, plan)
		offset := int(plan.offset)
		size := int(plan.payload_size)
		if plan.format == .Bmp {
			write_bmp_payload(out[offset:][:size], entry)
		} else {
			copy(out[offset:][:size], plan.png_data[:])
		}
	}
	return out, .None
}
