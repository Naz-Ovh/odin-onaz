// DIB/BMP and embedded PNG decoding into packed RGBA8 images.
package ico

import "base:runtime"
import core_image "core:image"
import png "core:image/png"
import "core:mem"

// Dib_Info holds validated DIB dimensions, strides and decoded palette.
@(private)
Dib_Info :: struct {
	header_size:   int,
	palette_bytes: int,
	palette_count: int,
	width:         u32,
	height:        u32,
	bpp:           u16,
	xor_offset:    int,
	xor_stride:    int,
	and_offset:    int,
	and_stride:    int,
	has_and:       bool,
	palette:       [256][4]u8,
}

// rd_u32_be reads a big-endian u32 from pre-bounds-checked PNG header bytes.
@(private)
rd_u32_be :: proc(data: []u8, off: int) -> u32 {
	return (u32(data[off]) << 24) |
		(u32(data[off + 1]) << 16) |
		(u32(data[off + 2]) << 8) |
		u32(data[off + 3])
}

// map_png_error converts a core:image error into the package error.
@(private)
map_png_error :: proc(err: core_image.Error) -> Error {
	if err == nil {
		return .None
	}
	#partial switch e in err {
	case runtime.Allocator_Error:
		if e != .None {
			return .Out_Of_Memory
		}
	case:
	}
	return .Corrupt_Payload
}

// parse_palette loads palette entries from payload into info.palette.
@(private)
parse_palette :: proc(payload: []u8, info: ^Dib_Info, entry_bytes: int) -> Error {
	needed := info.palette_count * entry_bytes
	total := u64(info.header_size) + u64(needed)
	if total > u64(len(payload)) {
		return .Corrupt_Payload
	}
	base := info.header_size
	for i in 0 ..< info.palette_count {
		off := base + i * entry_bytes
		info.palette[i] = {payload[off + 2], payload[off + 1], payload[off], 255}
	}
	return .None
}

// parse_dib_header validates a BITMAPINFOHEADER/BITMAPCOREHEADER payload.
@(private)
parse_dib_header :: proc(payload: []u8, height_hint: u32, max_dim: u32) -> (info: Dib_Info, err: Error) {
	if len(payload) < 4 {
		return info, .Corrupt_Payload
	}
	hs32, _ := rd_u32_le(payload, 0)
	if u64(hs32) > u64(len(payload)) {
		return info, .Corrupt_Payload
	}
	info.header_size = int(hs32)
	if info.header_size < 12 {
		return info, .Corrupt_Payload
	}

	header_height: i64
	clr_used: u32
	hint := i64(height_hint)
	if info.header_size == 12 {
		if len(payload) < 12 {
			return info, .Corrupt_Payload
		}
		w16, _ := rd_u16_le(payload, 4)
		h16, _ := rd_u16_le(payload, 6)
		info.bpp, _ = rd_u16_le(payload, 10)
		info.width = u32(w16)
		header_height = i64(h16)
		hint = 0
	} else {
		if info.header_size < 40 {
			return info, .Unsupported_Format
		}
		w32, _ := rd_u32_le(payload, 4)
		h32, _ := rd_u32_le(payload, 8)
		info.bpp, _ = rd_u16_le(payload, 14)
		compression, _ := rd_u32_le(payload, 16)
		clr_used, _ = rd_u32_le(payload, 32)
		if compression != 0 {
			return info, .Unsupported_Format
		}
		if i32(w32) <= 0 || i32(h32) <= 0 {
			return info, .Invalid_Dimensions
		}
		info.width = w32
		header_height = i64(i32(h32))
	}

	if info.width == 0 {
		return info, .Invalid_Dimensions
	}
	if hint > 0 && header_height == 2 * hint {
		info.height = height_hint
		info.has_and = true
	} else if hint > 0 && header_height == hint {
		info.height = height_hint
		info.has_and = false
	} else if header_height % 2 == 0 {
		info.height = u32(header_height / 2)
		info.has_and = true
	} else {
		return info, .Invalid_Dimensions
	}
	if info.height == 0 {
		return info, .Invalid_Dimensions
	}
	if info.width > max_dim || info.height > max_dim {
		return info, .Dimensions_Too_Large
	}

	switch info.bpp {
	case 1, 4, 8:
		pal_max := 1 << info.bpp
		info.palette_count = pal_max
		if clr_used != 0 && clr_used < u32(pal_max) {
			info.palette_count = int(clr_used)
		}
		if info.palette_count <= 0 {
			return info, .Corrupt_Payload
		}
		entry_bytes := 4
		if info.header_size == 12 {
			entry_bytes = 3
		}
		if perr := parse_palette(payload, &info, entry_bytes); perr != .None {
			return info, perr
		}
		info.palette_bytes = info.palette_count * entry_bytes
	case 24, 32:
	case:
		return info, .Unsupported_Format
	}

	xor_off := u64(info.header_size) + u64(info.palette_bytes)
	xor_stride64 := ((u64(info.width) * u64(info.bpp) + 31) / 32) * 4
	xor_size64 := xor_stride64 * u64(info.height)
	if xor_off + xor_size64 > u64(len(payload)) {
		return info, .Corrupt_Payload
	}
	info.xor_offset = int(xor_off)
	info.xor_stride = int(xor_stride64)

	if info.has_and {
		and_off := xor_off + xor_size64
		and_stride64 := ((u64(info.width) + 31) / 32) * 4
		and_size64 := and_stride64 * u64(info.height)
		if and_off + and_size64 > u64(len(payload)) {
			return info, .Corrupt_Payload
		}
		info.and_offset = int(and_off)
		info.and_stride = int(and_stride64)
	}
	return info, .None
}

// mask_alpha returns 255 for opaque and 0 for AND-masked transparent pixels.
@(private)
mask_alpha :: proc(mask_row: []u8, x: int, has_and: bool) -> u8 {
	if !has_and {
		return 255
	}
	bit := (mask_row[x >> 3] >> uint(7 - (x & 7))) & 1
	return bit != 0 ? 0 : 255
}

// decode_rows_32 converts bottom-up BGRA rows and applies all-zero fallback.
// #no_bounds_check proof: parse_dib_header validated xor_offset + stride*height
// and the mask extent inside payload; dst was allocated width*height*4 bytes.
@(private)
decode_rows_32 :: proc(payload: []u8, info: Dib_Info, dst: []u8) #no_bounds_check {
	w := int(info.width)
	h := int(info.height)
	any_alpha := false
	for row in 0 ..< h {
		src := payload[info.xor_offset + row * info.xor_stride:][:info.xor_stride]
		dst_row := dst[(h - 1 - row) * w * 4:][:w * 4]
		for x in 0 ..< w {
			si := x * 4
			di := x * 4
			b, g, r, a := src[si], src[si + 1], src[si + 2], src[si + 3]
			dst_row[di] = r
			dst_row[di + 1] = g
			dst_row[di + 2] = b
			dst_row[di + 3] = a
			if a != 0 {
				any_alpha = true
			}
		}
	}
	if any_alpha {
		return
	}
	for row in 0 ..< h {
		dst_row := dst[(h - 1 - row) * w * 4:][:w * 4]
		mask_row: []u8
		if info.has_and {
			mask_row = payload[info.and_offset + row * info.and_stride:][:info.and_stride]
		}
		for x in 0 ..< w {
			dst_row[x * 4 + 3] = mask_alpha(mask_row, x, info.has_and)
		}
	}
}

// decode_rows_24 converts bottom-up BGR rows and applies the AND mask.
// #no_bounds_check proof: parse_dib_header validated xor_offset + stride*height
// and the mask extent inside payload; dst was allocated width*height*4 bytes.
@(private)
decode_rows_24 :: proc(payload: []u8, info: Dib_Info, dst: []u8) #no_bounds_check {
	w := int(info.width)
	h := int(info.height)
	for row in 0 ..< h {
		src := payload[info.xor_offset + row * info.xor_stride:][:info.xor_stride]
		dst_row := dst[(h - 1 - row) * w * 4:][:w * 4]
		mask_row: []u8
		if info.has_and {
			mask_row = payload[info.and_offset + row * info.and_stride:][:info.and_stride]
		}
		for x in 0 ..< w {
			si := x * 3
			di := x * 4
			dst_row[di] = src[si + 2]
			dst_row[di + 1] = src[si + 1]
			dst_row[di + 2] = src[si]
			dst_row[di + 3] = mask_alpha(mask_row, x, info.has_and)
		}
	}
}

// decode_row_indexed writes one indexed row using palette and AND mask.
// #no_bounds_check proof: row slices come from strides validated in
// parse_dib_header and dst_row holds w*4 bytes; idx < palette size <= 256.
@(private)
decode_row_indexed :: proc(src: []u8, mask_row: []u8, dst_row: []u8, pal: ^[256][4]u8, bpp: u16, w: int, has_and: bool) #no_bounds_check {
	switch bpp {
	case 1:
		for x in 0 ..< w {
			idx := (src[x >> 3] >> uint(7 - (x & 7))) & 1
			c := pal[idx]
			di := x * 4
			dst_row[di], dst_row[di + 1], dst_row[di + 2] = c[0], c[1], c[2]
			dst_row[di + 3] = mask_alpha(mask_row, x, has_and)
		}
	case 4:
		for x in 0 ..< w {
			byte := src[x >> 1]
			idx := (x & 1) == 0 ? (byte >> 4) & 0x0f : byte & 0x0f
			c := pal[idx]
			di := x * 4
			dst_row[di], dst_row[di + 1], dst_row[di + 2] = c[0], c[1], c[2]
			dst_row[di + 3] = mask_alpha(mask_row, x, has_and)
		}
	case 8:
		for x in 0 ..< w {
			c := pal[src[x]]
			di := x * 4
			dst_row[di], dst_row[di + 1], dst_row[di + 2] = c[0], c[1], c[2]
			dst_row[di + 3] = mask_alpha(mask_row, x, has_and)
		}
	case:
	}
}

// decode_rows_indexed converts 1/4/8-bit palette rows in one bottom-up pass.
// #no_bounds_check proof: parse_dib_header validated xor/mask extents inside
// payload and dst was allocated width*height*4 bytes.
@(private)
decode_rows_indexed :: proc(payload: []u8, info: ^Dib_Info, dst: []u8) #no_bounds_check {
	w := int(info.width)
	h := int(info.height)
	for row in 0 ..< h {
		src := payload[info.xor_offset + row * info.xor_stride:][:info.xor_stride]
		dst_row := dst[(h - 1 - row) * w * 4:][:w * 4]
		mask_row: []u8
		if info.has_and {
			mask_row = payload[info.and_offset + row * info.and_stride:][:info.and_stride]
		}
		decode_row_indexed(src, mask_row, dst_row, &info.palette, info.bpp, w, info.has_and)
	}
}

// decode_dib_pixels dispatches validated DIB layouts into dst RGBA8.
@(private)
decode_dib_pixels :: proc(payload: []u8, info: ^Dib_Info, dst: []u8) {
	switch info.bpp {
	case 32:
		decode_rows_32(payload, info^, dst)
	case 24:
		decode_rows_24(payload, info^, dst)
	case 1, 4, 8:
		decode_rows_indexed(payload, info, dst)
	case:
	}
}

// decode_dib decodes one uncompressed DIB entry into packed RGBA8.
@(private)
decode_dib :: proc(entry: Entry_Info, limit: u32, allocator: runtime.Allocator) -> (Image, Error) {
	info, perr := parse_dib_header(entry.payload, entry.height, limit)
	if perr != .None {
		return {}, perr
	}
	count64 := u64(info.width) * u64(info.height)
	if count64 > u64(max(int) / 4) {
		return {}, .Dimensions_Too_Large
	}
	count := int(count64)
	pixels, alloc_err := mem.alloc_bytes_non_zeroed(count * 4, align_of(u8), allocator)
	if aerr := map_alloc_error(alloc_err); aerr != .None {
		return {}, aerr
	}
	decode_dib_pixels(entry.payload, &info, pixels)
	return Image{pixels = pixels, width = info.width, height = info.height, allocator = allocator}, .None
}

// sample_png reads one decoded PNG sample, narrowing 16-bit to 8-bit.
@(private)
sample_png :: proc(wide: []u16, bytes: []u8, depth, idx: int) -> u8 {
	if depth == 16 {
		return u8(wide[idx] >> 8)
	}
	return bytes[idx]
}

// convert_png_image expands decoded PNG samples into packed RGBA8.
@(private)
convert_png_image :: proc(img: ^png.Image, limit: u32, allocator: runtime.Allocator) -> (Image, Error) {
	if img == nil || img.width <= 0 || img.height <= 0 {
		return {}, .Invalid_Dimensions
	}
	w := u32(img.width)
	h := u32(img.height)
	if w > limit || h > limit {
		return {}, .Dimensions_Too_Large
	}
	channels := img.channels
	if channels < 1 || channels > 4 || (img.depth != 8 && img.depth != 16) {
		return {}, .Unsupported_Format
	}
	count64 := u64(w) * u64(h)
	if count64 > u64(max(int) / 4) {
		return {}, .Dimensions_Too_Large
	}
	bpc := img.depth / 8
	expected := i64(count64) * i64(channels) * i64(bpc)
	if i64(len(img.pixels)) != expected {
		return {}, .Corrupt_Payload
	}
	count := int(count64)
	pixels, alloc_err := mem.alloc_bytes_non_zeroed(count * 4, align_of(u8), allocator)
	if aerr := map_alloc_error(alloc_err); aerr != .None {
		return {}, aerr
	}
	wide: []u16
	if img.depth == 16 {
		wide = mem.slice_data_cast([]u16, img.pixels[:])
	}
	bytes := img.pixels[:]
	for i in 0 ..< count {
		base := i * channels
		r, g, b, a: u8 = 0, 0, 0, 255
		switch channels {
		case 1:
			v := sample_png(wide, bytes, img.depth, base)
			r, g, b = v, v, v
		case 2:
			v := sample_png(wide, bytes, img.depth, base)
			r, g, b = v, v, v
			a = sample_png(wide, bytes, img.depth, base + 1)
		case 3:
			r = sample_png(wide, bytes, img.depth, base)
			g = sample_png(wide, bytes, img.depth, base + 1)
			b = sample_png(wide, bytes, img.depth, base + 2)
		case 4:
			r = sample_png(wide, bytes, img.depth, base)
			g = sample_png(wide, bytes, img.depth, base + 1)
			b = sample_png(wide, bytes, img.depth, base + 2)
			a = sample_png(wide, bytes, img.depth, base + 3)
		case:
		}
		di := i * 4
		pixels[di], pixels[di + 1], pixels[di + 2], pixels[di + 3] = r, g, b, a
	}
	return Image{pixels = pixels, width = w, height = h, allocator = allocator}, .None
}

// decode_png decodes an embedded PNG using core:image/png with a header
// dimension check before allocation.
@(private)
decode_png :: proc(payload: []u8, limit: u32, allocator: runtime.Allocator) -> (Image, Error) {
	if !is_png_payload(payload) || len(payload) < 24 {
		return {}, .Corrupt_Payload
	}
	if payload[12] != 'I' || payload[13] != 'H' || payload[14] != 'D' || payload[15] != 'R' {
		return {}, .Corrupt_Payload
	}
	w := rd_u32_be(payload, 16)
	h := rd_u32_be(payload, 20)
	if w == 0 || h == 0 {
		return {}, .Invalid_Dimensions
	}
	if w > limit || h > limit {
		return {}, .Dimensions_Too_Large
	}
	img, perr := png.load_from_bytes(payload, {.alpha_add_if_missing}, allocator)
	if perr != nil {
		if img != nil {
			png.destroy(img)
		}
		return {}, map_png_error(perr)
	}
	defer png.destroy(img)
	return convert_png_image(img, limit, allocator)
}

// decode_entry decodes one probed entry into packed RGBA8.
decode_entry :: proc(entry: Entry_Info, max_dim: u32 = 1024, allocator := context.allocator) -> (Image, Error) {
	if len(entry.payload) == 0 {
		return {}, .Empty_Input
	}
	limit := max_dim
	if limit == 0 {
		limit = 1024
	}
	img: Image
	err: Error
	switch entry.payload_kind {
	case .Bmp:
		img, err = decode_dib(entry, limit, allocator)
	case .Png:
		img, err = decode_png(entry.payload, limit, allocator)
	}
	if err != .None {
		return {}, err
	}
	img.hotspot_x = entry.planes_or_hotspot_x
	img.hotspot_y = entry.bpp_or_hotspot_y
	return img, .None
}

// decode_best picks the closest resolution to target_size and decodes it.
decode_best :: proc(data: []u8, target_size: u32 = 256, max_dim: u32 = 1024, allocator := context.allocator) -> (Image, Error) {
	kind, entries, lerr := list_entries(data, allocator)
	if lerr != .None {
		return {}, lerr
	}
	defer delete(entries, allocator)
	idx := select_best_index(entries, target_size)
	if idx < 0 {
		return {}, .Invalid_Directory
	}
	img, derr := decode_entry(entries[idx], max_dim, allocator)
	if derr != .None {
		return {}, derr
	}
	if kind == .Cursor {
		img.hotspot_x = entries[idx].planes_or_hotspot_x
		img.hotspot_y = entries[idx].bpp_or_hotspot_y
	} else {
		img.hotspot_x = 0
		img.hotspot_y = 0
	}
	return img, .None
}
