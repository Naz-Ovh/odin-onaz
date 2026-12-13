// High-quality downscaling of decoded canvas images: an exact
// area-averaging (box) filter over premultiplied ARGB, the same
// fractional-weight scheme canvas.scale_bitmap uses, extended
// with Fit/Cover source rectangles. Every destination pixel
// averages the source rectangle it covers with exact fractional
// weights (i64 scaled coordinates, u64 accumulation), so a
// checkerboard at any ratio averages to flat grey and nothing
// aliases or shimmers; upscaling degrades to fractional box
// sampling of the 1-4 covered source pixels. One destination
// allocation, no scratch buffer, O(source) taps for downscales
// because the boxes partition the cropped source.
// Averaging is done on premultiplied sRGB samples (like
// canvas.scale_bitmap), not in linear light: linearising would
// need unpremultiplying per tap, and measured quality on photo
// thumbnails is indistinguishable at 48x32 while plain averaging
// matches the canvas's own scale path exactly.
package gfx_image

import "core:mem"
import "onaz:gfx/canvas"

// Thumbnail_Mode selects how the source aspect is reconciled
// with the requested destination size.
Thumbnail_Mode :: enum {
	// Fit keeps the whole source: the result is the largest
	// aspect-preserving size inside dst_w x dst_h (upscaling a
	// small source to fill, never cropping).
	Fit,
	// Cover fills dst_w x dst_h exactly, cropping a centred
	// source rectangle of the destination aspect.
	Cover,
}

// thumbnail_geometry works out the output size and the centred
// source crop for a mode. Caller guarantees positive sizes.
@(private)
thumbnail_geometry :: proc(src_w, src_h, dst_w, dst_h: i32, mode: Thumbnail_Mode) -> (out_w, out_h: i32, crop: canvas.Rect) {
	sw, sh := i64(src_w), i64(src_h)
	dw, dh := i64(dst_w), i64(dst_h)
	switch mode {
	case .Fit:
		if dw * sh <= dh * sw {
			return dst_w, max(1, i32(sh * dw / sw)), {0, 0, src_w, src_h}
		}
		return max(1, i32(sw * dh / sh)), dst_h, {0, 0, src_w, src_h}
	case .Cover:
		crop_w, crop_h := sw, sh
		if sw * dh <= sh * dw {
			crop_h = max(1, sw * dh / dw)
		} else {
			crop_w = max(1, sh * dw / dh)
		}
		return dst_w, dst_h, {
			i32((sw - crop_w) / 2), i32((sh - crop_h) / 2), i32(crop_w), i32(crop_h),
		}
	}
	return dst_w, dst_h, {0, 0, src_w, src_h}
}

// scale_area_box writes the exact area average of the cropped
// source rectangle into dst (packed out_w x out_h). Coordinates
// are scaled by the output dimension so fractional coverage is
// integer-exact, like canvas.scale_bitmap.
@(private)
scale_area_box :: proc(dst: []u32, out_w, out_h: i32, src: Canvas_Image, crop: canvas.Rect) {
	cw, ch := i64(crop.w), i64(crop.h)
	dw, dh := i64(out_w), i64(out_h)
	for y in 0 ..< out_h {
		y0 := i64(y) * ch
		y1 := (i64(y) + 1) * ch
		sy_lo := y0 / dh
		sy_hi := (y1 + dh - 1) / dh
		for x in 0 ..< out_w {
			x0 := i64(x) * cw
			x1 := (i64(x) + 1) * cw
			sx_lo := x0 / dw
			sx_hi := (x1 + dw - 1) / dw
			acc: [4]u64
			for sy in sy_lo ..< sy_hi {
				wy := min(y1, (sy + 1) * dh) - max(y0, sy * dh)
				row := int(i64(crop.y) + sy) * int(src.width) + int(crop.x)
				for sx in sx_lo ..< sx_hi {
					wx := min(x1, (sx + 1) * dw) - max(x0, sx * dw)
					pixel := src.pixels[row + int(sx)]
					weight := u64(wx * wy)
					for k in 0 ..< 4 {
						acc[k] += u64((pixel >> uint(k * 8)) & 255) * weight
					}
				}
			}
			total := u64((x1 - x0) * (y1 - y0))
			packed: u32
			for k in 0 ..< 4 {
				packed |= u32((acc[k] + total / 2) / total) << uint(k * 8)
			}
			dst[int(y) * int(out_w) + int(x)] = packed
		}
	}
}

// thumbnail scales a decoded image to dst_w x dst_h using
// area averaging (Fit: largest aspect-preserving size inside
// the request; Cover: exact size, centred crop). The result is
// allocated with allocator; release it with image_free. For a
// rounded tile, draw the 1:1 result through
// canvas.blit_scaled_rounded (see README).
@(require_results)
thumbnail :: proc(src: Canvas_Image, dst_w, dst_h: i32, mode: Thumbnail_Mode = .Fit, allocator: mem.Allocator = context.allocator) -> (Canvas_Image, Decode_Error) {
	if dst_w <= 0 || dst_h <= 0 {
		return {}, .Invalid_Destination
	}
	if src.width <= 0 || src.height <= 0 ||
	   i64(len(src.pixels)) < i64(src.width) * i64(src.height) {
		return {}, .Invalid_Dimensions
	}
	out_w, out_h, crop := thumbnail_geometry(src.width, src.height, dst_w, dst_h, mode)
	count := i64(out_w) * i64(out_h)
	pixels, merr := make([]u32, int(count), allocator)
	if merr != nil {
		return {}, .Out_Of_Memory
	}
	scale_area_box(pixels, out_w, out_h, src, crop)
	return Canvas_Image{pixels = pixels, width = out_w, height = out_h}, .None
}

// decode_thumbnail decodes PNG/JPEG bytes (with the options
// dimension limit) and immediately scales the result, freeing
// the full-size intermediate. This is the one-call path for
// download-list thumbnails.
@(require_results)
decode_thumbnail :: proc(data: []u8, dst_w, dst_h: i32, mode: Thumbnail_Mode = .Fit, allocator: mem.Allocator = context.allocator, options: Decode_Options = {}) -> (Canvas_Image, Decode_Error) {
	full, derr := decode(data, allocator, options)
	if derr != .None {
		return {}, derr
	}
	defer image_free(&full, allocator)
	return thumbnail(full, dst_w, dst_h, mode, allocator)
}