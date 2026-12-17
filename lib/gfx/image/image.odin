// PNG/JPEG decoding into onaz:gfx/canvas pixels, plus the
// dimension limit check that runs before any pixel decoding.
//
// decode sniffs the format from magic bytes, reads the declared
// dimensions straight out of the PNG IHDR chunk or the first JPEG
// frame header (no allocation, fully bounds-checked), and rejects
// anything over the caller's limit before core:image touches the
// entropy data. The surviving bytes go to core:image/png or
// core:image/jpeg with alpha added where missing, and the result
// is converted to packed premultiplied ARGB (the canvas layout:
// alpha<<24 | red<<16 | green<<8 | blue, channels premultiplied
// by alpha) through canvas.rgba, so pixels match canvas drawing
// bit for bit. Corrupt input always comes back as a Decode_Error,
// never a crash; every decoder allocation is released on every
// path ( leaks are covered by the tracking allocator in tests).
package gfx_image

import "base:runtime"
import core_image "core:image"
import jpeg "core:image/jpeg"
import "core:mem"
import png "core:image/png"
import "onaz:gfx/canvas"

// Format is the sniffed container format.
Format :: enum {
	Unknown,
	PNG,
	JPEG,
}

// Decode_Error reports every decode/thumbnail failure. It is the
// only error channel of this package: core:image errors are mapped
// onto Decode_Failed (or Out_Of_Memory for allocator failures).
Decode_Error :: enum {
	None,
	Empty_Input,
	Unsupported_Format,
	Dimensions_Too_Large,
	Invalid_Dimensions,
	Decode_Failed,
	Unsupported_Image,
	Invalid_Destination,
	Out_Of_Memory,
}

// Decode_Options carries the pre-decode dimension limit. The zero
// value (or any non-positive field) means the DEFAULT_MAX_* limit
// for that axis.
Decode_Options :: struct {
	max_width, max_height: i32,
}

// Default dimension ceilings, applied when Decode_Options leaves
// an axis at zero.
DEFAULT_MAX_WIDTH :: 4096
DEFAULT_MAX_HEIGHT :: 4096

// Canvas_Image is a packed row-major premultiplied ARGB image in
// the canvas pixel format, stride equal to width. The zero value
// is valid (no pixels); release with image_free.
Canvas_Image :: struct {
	pixels: []u32,
	width, height: i32,
}

// sniff_format identifies PNG/JPEG data from its magic bytes.
// Anything else (including short slices) is Unknown.
sniff_format :: proc(data: []u8) -> Format {
	if len(data) >= 8 &&
	   data[0] == 0x89 && data[1] == 0x50 && data[2] == 0x4e && data[3] == 0x47 &&
	   data[4] == 0x0d && data[5] == 0x0a && data[6] == 0x1a && data[7] == 0x0a {
		return .PNG
	}
	if len(data) >= 3 && data[0] == 0xff && data[1] == 0xd8 && data[2] == 0xff {
		return .JPEG
	}
	return .Unknown
}

// decode_limits resolves the effective per-axis ceilings.
@(private)
decode_limits :: proc(options: Decode_Options) -> (max_w, max_h: i64) {
	max_w = i64(options.max_width)
	if max_w <= 0 {
		max_w = DEFAULT_MAX_WIDTH
	}
	max_h = i64(options.max_height)
	if max_h <= 0 {
		max_h = DEFAULT_MAX_HEIGHT
	}
	return max_w, max_h
}

// check_dimensions applies the limit to declared dimensions.
// Non-positive dimensions are Invalid_Dimensions.
@(private)
check_dimensions :: proc(w, h: i64, options: Decode_Options) -> Decode_Error {
	if w <= 0 || h <= 0 {
		return .Invalid_Dimensions
	}
	max_w, max_h := decode_limits(options)
	if w > max_w || h > max_h {
		return .Dimensions_Too_Large
	}
	return .None
}

// read_be32 reads a big-endian u32 at offset (caller checked bounds).
@(private)
read_be32 :: proc(data: []u8, offset: int) -> i64 {
	return i64(u32(data[offset]) << 24 | u32(data[offset + 1]) << 16 |
			   u32(data[offset + 2]) << 8 | u32(data[offset + 3]))
}

// read_be16 reads a big-endian u16 at offset (caller checked bounds).
@(private)
read_be16 :: proc(data: []u8, offset: int) -> i64 {
	return i64(u32(data[offset]) << 8 | u32(data[offset + 1]))
}

// header_dimensions extracts declared pixel dimensions without
// decoding: PNG from the IHDR chunk (fixed offsets after the
// 8-byte signature), JPEG by walking marker segments to the first
// start-of-frame. ok is false when the header itself is truncated
// or malformed; the caller maps that to Decode_Failed and never
// guesses at a size. Every step is bounds-checked against len.
@(private)
header_dimensions :: proc(data: []u8, format: Format) -> (w, h: i64, ok: bool) {
	switch format {
	case .PNG:
		if len(data) < 29 {
			return 0, 0, false
		}
		// Chunk type at 12..16 must be IHDR.
		if data[12] != 0x49 || data[13] != 0x48 || data[14] != 0x44 || data[15] != 0x52 {
			return 0, 0, false
		}
		return read_be32(data, 16), read_be32(data, 20), true
	case .JPEG:
		return jpeg_dimensions(data)
	case .Unknown:
		return 0, 0, false
	}
	return 0, 0, false
}

// jpeg_dimensions walks JPEG marker segments from the SOI seen by
// sniff_format until the first SOFn segment. Standalone markers
// carry no length; every other segment is skipped by its declared
// length after bounds checks. SOS/EOI before any frame is corrupt.
@(private)
jpeg_dimensions :: proc(data: []u8) -> (w, h: i64, ok: bool) {
	i := 2
	for i < len(data) {
		if data[i] != 0xff {
			return 0, 0, false
		}
		// Skip 0xff fill bytes; the marker byte follows.
		j := i + 1
		for j < len(data) && data[j] == 0xff {
			j += 1
		}
		if j >= len(data) {
			return 0, 0, false
		}
		marker := data[j]
		i = j + 1
		if marker == 0x00 || marker == 0xd8 {
			continue
		}
		if marker == 0xd9 || marker == 0xda {
			return 0, 0, false
		}
		if marker == 0x01 || (marker >= 0xd0 && marker <= 0xd7) {
			continue
		}
		if i + 2 > len(data) {
			return 0, 0, false
		}
		seg_len := read_be16(data, i)
		if seg_len < 2 {
			return 0, 0, false
		}
		is_sof := marker >= 0xc0 && marker <= 0xcf &&
				  marker != 0xc4 && marker != 0xc8 && marker != 0xcc
		if is_sof {
			// precision(1) height(2) width(2) components(1) follow.
			if seg_len < 8 || i + 7 > len(data) {
				return 0, 0, false
			}
			return read_be16(data, i + 5), read_be16(data, i + 3), true
		}
		i += int(seg_len)
	}
	return 0, 0, false
}

// map_core_error folds a core:image error onto Decode_Error.
@(private)
map_core_error :: proc(err: core_image.Error) -> Decode_Error {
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
	return .Decode_Failed
}

// destroy_core releases a decoder-owned image the way its own
// package requires.
@(private)
destroy_core :: proc(format: Format, img: ^core_image.Image) {
	switch format {
	case .PNG:
		png.destroy(img)
	case .JPEG:
		jpeg.destroy(img)
	case .Unknown:
	}
}

// decode_core runs the format's core:image decoder with a forced
// alpha channel so the converter sees RGBA (PNG) or RGBA/gray
// layouts only. JPEG metadata is requested so CMYK/YCCK frames,
// whose samples are not RGBA, can be rejected instead of being
// silently misread as RGBA.
@(private)
decode_core :: proc(format: Format, data: []u8, allocator: mem.Allocator) -> (^core_image.Image, core_image.Error) {
	switch format {
	case .PNG:
		return png.load_from_bytes(data, {.alpha_add_if_missing}, allocator)
	case .JPEG:
		return jpeg.load_from_bytes(data, {.alpha_add_if_missing, .return_metadata}, allocator)
	case .Unknown:
		return nil, .Unsupported_Format
	}
	return nil, .Unsupported_Format
}

// sample_at reads one 8-bit sample. 16-bit decoder output is
// native-endian u16 (both decoders store it that way), narrowed
// by keeping the high byte, which matches a plain >>8 rescale.
@(private)
sample_at :: proc(img: ^core_image.Image, wide: []u16, index: int) -> u8 {
	if img.depth == 16 {
		return u8(wide[index] >> 8)
	}
	return img.pixels[index]
}

// convert_pixels rewrites decoder samples (1-4 channels, gray or
// colour, straight alpha) into premultiplied canvas ARGB through
// canvas.rgba. dst length is exactly width*height.
@(private)
convert_pixels :: proc(img: ^core_image.Image, dst: []u32) {
	wide: []u16
	if img.depth == 16 {
		wide = mem.slice_data_cast([]u16, img.pixels[:])
	}
	channels := img.channels
	for i in 0 ..< len(dst) {
		base := i * channels
		r, g, b, a: u8 = 0, 0, 0, 255
		switch channels {
		case 1:
			r, g, b = sample_at(img, wide, base), sample_at(img, wide, base), sample_at(img, wide, base)
		case 2:
			a = sample_at(img, wide, base + 1)
			r, g, b = sample_at(img, wide, base), sample_at(img, wide, base), sample_at(img, wide, base)
		case 3:
			r = sample_at(img, wide, base)
			g = sample_at(img, wide, base + 1)
			b = sample_at(img, wide, base + 2)
		case 4:
			r = sample_at(img, wide, base)
			g = sample_at(img, wide, base + 1)
			b = sample_at(img, wide, base + 2)
			a = sample_at(img, wide, base + 3)
		case:
		}
		dst[i] = u32(canvas.rgba(r, g, b, a))
	}
}

// decode turns PNG/JPEG bytes into a premultiplied ARGB
// Canvas_Image allocated with allocator. Dimensions over the
// options limit (default 4096x4096) are rejected from the header
// before decoding. Release the result with image_free.
@(require_results)
decode :: proc(data: []u8, allocator: mem.Allocator = context.allocator, options: Decode_Options = {}) -> (Canvas_Image, Decode_Error) {
	if len(data) == 0 {
		return {}, .Empty_Input
	}
	format := sniff_format(data)
	if format == .Unknown {
		return {}, .Unsupported_Format
	}
	declared_w, declared_h, header_ok := header_dimensions(data, format)
	if !header_ok {
		return {}, .Decode_Failed
	}
	if derr := check_dimensions(declared_w, declared_h, options); derr != .None {
		return {}, derr
	}
	img, core_err := decode_core(format, data, allocator)
	if core_err != nil {
		if img != nil {
			destroy_core(format, img)
		}
		return {}, map_core_error(core_err)
	}
	defer destroy_core(format, img)
	if img == nil {
		return {}, .Decode_Failed
	}
	if derr := check_dimensions(i64(img.width), i64(img.height), options); derr != .None {
		return {}, derr
	}
	if format == .JPEG {
		if info, info_ok := img.metadata.(^core_image.JPEG_Info); info_ok {
			if info.color_space == .CMYK || info.color_space == .YCCK {
				return {}, .Unsupported_Image
			}
		}
	}
	if img.channels < 1 || img.channels > 4 || (img.depth != 8 && img.depth != 16) {
		return {}, .Unsupported_Image
	}
	count := i64(img.width) * i64(img.height)
	expected := count * i64(img.channels) * i64(img.depth / 8)
	if i64(len(img.pixels)) != expected {
		return {}, .Decode_Failed
	}
	pixels, merr := make([]u32, int(count), allocator)
	if merr != nil {
		return {}, .Out_Of_Memory
	}
	convert_pixels(img, pixels)
	return Canvas_Image{pixels = pixels, width = i32(img.width), height = i32(img.height)}, .None
}

// image_free releases img's pixels with allocator and resets
// img to the valid zero value.
image_free :: proc(img: ^Canvas_Image, allocator: mem.Allocator = context.allocator) {
	if img == nil {
		return
	}
	if img.pixels != nil {
		delete(img.pixels, allocator)
	}
	img^ = {}
}