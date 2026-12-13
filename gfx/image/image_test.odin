// Decode, limits, thumbnail and corrupt-input tests. Fixtures are
// generated in-test with the core:image PNG/JPEG encoders, so no
// binary files are committed.
#+build !js
package gfx_image

import core_image "core:image"
import "core:hash"
import jpeg "core:image/jpeg"
import png "core:image/png"
import "onaz:gfx/canvas"
import "core:testing"

// test_source_image builds a decoder-input Image over temp storage.
test_source_image :: proc(w, h, channels: int, data: []u8) -> core_image.Image {
	pixels := make([dynamic]u8, 0, context.temp_allocator)
	append(&pixels, ..data)
	return core_image.Image{width = w, height = h, channels = channels, depth = 8, pixels = pixels}
}

// test_png_bytes encodes straight RGBA (channels==4) or gray
// (channels==1) samples as PNG bytes on the temp allocator.
test_png_bytes :: proc(t: ^testing.T, w, h, channels: int, samples: []u8) -> []u8 {
	img := test_source_image(w, h, channels, samples)
	out := make([dynamic]u8, 0, context.temp_allocator)
	err := png.save_to_buffer(&out, &img, {}, .Level_5, .Adaptive, context.temp_allocator)
	testing.expect(t, err == nil, "PNG fixture encodes")
	return out[:]
}

// test_jpeg_bytes encodes RGB samples as a baseline or
// progressive JPEG on the temp allocator.
test_jpeg_bytes :: proc(t: ^testing.T, w, h: int, samples: []u8, progressive: bool) -> []u8 {
	img := test_source_image(w, h, 3, samples)
	out := make([dynamic]u8, 0, context.temp_allocator)
	profile := jpeg.Profile.Baseline
	if progressive {
		profile = .Progressive
	}
	err := jpeg.save_to_buffer(&out, &img, {}, 95, jpeg.Subsampling.S444, profile, {}, context.temp_allocator)
	testing.expect(t, err == nil, "JPEG fixture encodes")
	return out[:]
}

// test_gradient_rgb fills w*h RGB samples with a smooth gradient.
test_gradient_rgb :: proc(w, h: int) -> []u8 {
	px := make([]u8, w * h * 3, context.temp_allocator)
	for y in 0 ..< h {
		for x in 0 ..< w {
			i := (y * w + x) * 3
			px[i] = u8(x * 255 / max(1, w - 1))
			px[i + 1] = u8(y * 255 / max(1, h - 1))
			px[i + 2] = 128 + u8((x + y) * 40 / max(1, w + h - 2))
		}
	}
	return px
}

// test_solid_rgb fills w*h RGB samples with one colour.
test_solid_rgb :: proc(w, h: int, r, g, b: u8) -> []u8 {
	px := make([]u8, w * h * 3, context.temp_allocator)
	for i in 0 ..< w * h {
		px[i * 3] = r
		px[i * 3 + 1] = g
		px[i * 3 + 2] = b
	}
	return px
}

// test_expect_close checks one channel within +/-tol of want.
test_expect_close :: proc(t: ^testing.T, got, want: u32, tol: u32) {
	diff := got
	if got > want {
		diff = got - want
	} else {
		diff = want - got
	}
	testing.expect(t, diff <= tol, "channel within tolerance")
}

// test_sniff_and_header verifies magic sniffing and pre-decode
// dimension extraction for both formats and both JPEG profiles.
@(test)
test_sniff_and_header :: proc(t: ^testing.T) {
	rgba := test_gradient_rgb(13, 7)
	png_bytes := test_png_bytes(t, 13, 7, 3, rgba)
	testing.expect_value(t, sniff_format(png_bytes), Format.PNG)
	w, h, ok := header_dimensions(png_bytes, .PNG)
	testing.expect(t, ok && w == 13 && h == 7, "PNG IHDR dims")

	for progressive in ([2]bool{false, true}) {
		jpg := test_jpeg_bytes(t, 9, 5, test_gradient_rgb(9, 5), progressive)
		testing.expect_value(t, sniff_format(jpg), Format.JPEG)
		jw, jh, jok := header_dimensions(jpg, .JPEG)
		testing.expect(t, jok && jw == 9 && jh == 5, "JPEG SOF dims")
	}

	testing.expect_value(t, sniff_format(nil), Format.Unknown)
	testing.expect_value(t, sniff_format([]u8{0xff, 0xd8}), Format.Unknown)
	testing.expect_value(t, sniff_format([]u8{1, 2, 3, 4, 5, 6, 7, 8, 9}), Format.Unknown)
	_, _, short_ok := header_dimensions(png_bytes[:20], .PNG)
	testing.expect(t, !short_ok, "truncated IHDR rejected")
	_, _, jshort_ok := header_dimensions(test_jpeg_bytes(t, 9, 5, test_gradient_rgb(9, 5), false)[:6], .JPEG)
	testing.expect(t, !jshort_ok, "truncated JPEG header rejected")
}

// test_decode_png_rgba verifies exact premultiplication against
// canvas.rgba for opaque, half-alpha and transparent pixels.
@(test)
test_decode_png_rgba :: proc(t: ^testing.T) {
	samples := []u8{255, 0, 0, 255, 0, 255, 0, 128, 0, 0, 255, 255, 10, 20, 30, 0}
	img, derr := decode(test_png_bytes(t, 2, 2, 4, samples))
	testing.expect_value(t, derr, Decode_Error.None)
	testing.expect_value(t, img.width, i32(2))
	testing.expect_value(t, img.height, i32(2))
	defer image_free(&img)
	testing.expect_value(t, img.pixels[0], u32(canvas.rgba(255, 0, 0, 255)))
	testing.expect_value(t, img.pixels[1], u32(canvas.rgba(0, 255, 0, 128)))
	testing.expect_value(t, img.pixels[2], u32(canvas.rgba(0, 0, 255, 255)))
	testing.expect_value(t, img.pixels[3], u32(canvas.rgba(10, 20, 30, 0)))
}

// test_decode_png_gray verifies grayscale PNGs expand to grey RGBA.
@(test)
test_decode_png_gray :: proc(t: ^testing.T) {
	img, derr := decode(test_png_bytes(t, 2, 1, 1, []u8{200, 40}))
	testing.expect_value(t, derr, Decode_Error.None)
	defer image_free(&img)
	testing.expect_value(t, img.pixels[0], u32(canvas.rgba(200, 200, 200, 255)))
	testing.expect_value(t, img.pixels[1], u32(canvas.rgba(40, 40, 40, 255)))
}

// test_decode_jpeg verifies baseline and progressive decoding of a
// solid colour (centre pixel within JPEG tolerance).
@(test)
test_decode_jpeg :: proc(t: ^testing.T) {
	for progressive in ([2]bool{false, true}) {
		jpg := test_jpeg_bytes(t, 16, 16, test_solid_rgb(16, 16, 200, 100, 50), progressive)
		img, derr := decode(jpg)
		testing.expect_value(t, derr, Decode_Error.None)
		testing.expect_value(t, img.width, i32(16))
		defer image_free(&img)
		centre := img.pixels[8 * 16 + 8]
		testing.expect_value(t, centre >> 24, u32(255))
		test_expect_close(t, (centre >> 16) & 255, 200, 4)
		test_expect_close(t, (centre >> 8) & 255, 100, 4)
		test_expect_close(t, centre & 255, 50, 4)
	}
}

// test_decode_errors covers empty, unknown-format and truncated
// inputs: all named errors, no crash.
@(test)
test_decode_errors :: proc(t: ^testing.T) {
	_, empty_err := decode(nil)
	testing.expect_value(t, empty_err, Decode_Error.Empty_Input)
	_, junk_err := decode([]u8{1, 2, 3, 4})
	testing.expect_value(t, junk_err, Decode_Error.Unsupported_Format)
	png_bytes := test_png_bytes(t, 8, 8, 3, test_gradient_rgb(8, 8))
	_, trunc_err := decode(png_bytes[:len(png_bytes) / 2])
	testing.expect_value(t, trunc_err, Decode_Error.Decode_Failed)
	_, sig_err := decode(png_bytes[:16])
	testing.expect_value(t, sig_err, Decode_Error.Decode_Failed)
}

// test_patch_png_width rewrites IHDR width/height and its CRC.
test_patch_png_dims :: proc(data: []u8, w, h: u32) {
	for i in 0 ..< 4 {
		data[16 + i] = u8(w >> uint(24 - 8 * i))
		data[20 + i] = u8(h >> uint(24 - 8 * i))
	}
	crc := hash.crc32(data[12:16])
	crc = hash.crc32(data[16:29], crc)
	for i in 0 ..< 4 {
		data[29 + i] = u8(crc >> uint(24 - 8 * i))
	}
}

// test_dimension_limits verifies the default 4096 ceiling from
// headers alone, zero dimensions, and caller-supplied limits.
@(test)
test_dimension_limits :: proc(t: ^testing.T) {
	testing.expect_value(t, DEFAULT_MAX_WIDTH, i32(4096))
	testing.expect_value(t, DEFAULT_MAX_HEIGHT, i32(4096))

	png_bytes := test_png_bytes(t, 4, 4, 3, test_gradient_rgb(4, 4))
	test_patch_png_dims(png_bytes, 4097, 4)
	_, wide_err := decode(png_bytes)
	testing.expect_value(t, wide_err, Decode_Error.Dimensions_Too_Large)

	test_patch_png_dims(png_bytes, 4, 0)
	_, zero_err := decode(png_bytes)
	testing.expect_value(t, zero_err, Decode_Error.Invalid_Dimensions)

	jpg := test_jpeg_bytes(t, 16, 16, test_gradient_rgb(16, 16), false)
	for i in 0 ..< len(jpg) - 1 {
		if jpg[i] == 0xff && jpg[i + 1] == 0xc0 {
			jpg[i + 5] = 0x13
			jpg[i + 6] = 0x88
			break
		}
	}
	_, tall_err := decode(jpg)
	testing.expect_value(t, tall_err, Decode_Error.Dimensions_Too_Large)

	png8 := test_png_bytes(t, 8, 8, 3, test_gradient_rgb(8, 8))
	_, small_err := decode(png8, context.allocator, {4, 4})
	testing.expect_value(t, small_err, Decode_Error.Dimensions_Too_Large)
	ok_img, ok_err := decode(png8, context.allocator, {8, 8})
	testing.expect_value(t, ok_err, Decode_Error.None)
	defer image_free(&ok_img)
}

// test_checkerboard_image builds an opaque 1px checkerboard.
test_checkerboard_image :: proc(size: int) -> Canvas_Image {
	pixels := make([]u32, size * size, context.allocator)
	for y in 0 ..< size {
		for x in 0 ..< size {
			v: u32 = 0xff000000
			if (x + y) % 2 == 0 {
				v = 0xffffffff
			}
			pixels[y * size + x] = v
		}
	}
	return Canvas_Image{pixels = pixels, width = i32(size), height = i32(size)}
}

// test_thumbnail_checkerboard: integer-ratio downscales of a 1px
// checkerboard must be perfectly flat mid-grey (no moire).
@(test)
test_thumbnail_checkerboard :: proc(t: ^testing.T) {
	src := test_checkerboard_image(16)
	defer image_free(&src)
	for dst_size in ([2]i32{4, 2}) {
		thumb, derr := thumbnail(src, dst_size, dst_size, .Fit)
		testing.expect_value(t, derr, Decode_Error.None)
		defer image_free(&thumb)
		for pixel in thumb.pixels {
			testing.expect_value(t, pixel >> 24, u32(255))
			testing.expect(t, pixel == 0xff808080, "flat mid-grey average")
		}
	}
}

// test_thumbnail_geometry covers Fit/Cover crop math white-box
// plus pixel proof of the centred Cover crop.
@(test)
test_thumbnail_geometry :: proc(t: ^testing.T) {
	ow, oh, crop := thumbnail_geometry(8, 4, 4, 4, .Fit)
	testing.expect(t, ow == 4 && oh == 2 && crop == canvas.Rect{0, 0, 8, 4}, "Fit letterboxes size")
	ow, oh, crop = thumbnail_geometry(8, 4, 4, 4, .Cover)
	testing.expect(t, ow == 4 && oh == 4 && crop == canvas.Rect{2, 0, 4, 4}, "Cover centred crop")
	ow, oh, crop = thumbnail_geometry(4, 8, 4, 4, .Cover)
	testing.expect(t, ow == 4 && oh == 4 && crop == canvas.Rect{0, 2, 4, 4}, "Cover tall crop")

	pixels := make([]u32, 8 * 4, context.allocator)
	defer delete(pixels, context.allocator)
	for y in 0 ..< 4 {
		for x in 0 ..< 8 {
			if x < 4 {
				pixels[y * 8 + x] = u32(canvas.rgba(255, 0, 0, 255))
			} else {
				pixels[y * 8 + x] = u32(canvas.rgba(0, 0, 255, 255))
			}
		}
	}
	src := Canvas_Image{pixels = pixels, width = 8, height = 4}
	cover, derr := thumbnail(src, 4, 4, .Cover)
	testing.expect_value(t, derr, Decode_Error.None)
	defer image_free(&cover)
	testing.expect_value(t, cover.pixels[0], u32(canvas.rgba(255, 0, 0, 255)))
	testing.expect_value(t, cover.pixels[1], u32(canvas.rgba(255, 0, 0, 255)))
	testing.expect_value(t, cover.pixels[2], u32(canvas.rgba(0, 0, 255, 255)))
	testing.expect_value(t, cover.pixels[3], u32(canvas.rgba(0, 0, 255, 255)))

	fit, ferr := thumbnail(src, 4, 4, .Fit)
	testing.expect_value(t, ferr, Decode_Error.None)
	defer image_free(&fit)
	testing.expect(t, fit.width == 4 && fit.height == 2, "Fit output size")
}

// test_thumbnail_errors: bad destinations and bad sources.
@(test)
test_thumbnail_errors :: proc(t: ^testing.T) {
	src := test_checkerboard_image(4)
	defer image_free(&src)
	_, derr := thumbnail(src, 0, 4, .Fit)
	testing.expect_value(t, derr, Decode_Error.Invalid_Destination)
	_, derr2 := thumbnail(src, 4, -1, .Cover)
	testing.expect_value(t, derr2, Decode_Error.Invalid_Destination)
	_, serr := thumbnail(Canvas_Image{width = 4, height = 4}, 2, 2, .Fit)
	testing.expect_value(t, serr, Decode_Error.Invalid_Dimensions)
	_, zerr := thumbnail(Canvas_Image{}, 2, 2, .Fit)
	testing.expect_value(t, zerr, Decode_Error.Invalid_Dimensions)
}

// test_decode_thumbnail exercises the one-call bytes path.
@(test)
test_decode_thumbnail :: proc(t: ^testing.T) {
	jpg := test_jpeg_bytes(t, 32, 24, test_solid_rgb(32, 24, 90, 160, 210), false)
	thumb, derr := decode_thumbnail(jpg, 16, 16, .Cover)
	testing.expect_value(t, derr, Decode_Error.None)
	defer image_free(&thumb)
	testing.expect(t, thumb.width == 16 && thumb.height == 16, "Cover exact size")
	centre := thumb.pixels[8 * 16 + 8]
	testing.expect_value(t, centre >> 24, u32(255))
	test_expect_close(t, (centre >> 16) & 255, 90, 5)
	test_expect_close(t, (centre >> 8) & 255, 160, 5)
	test_expect_close(t, centre & 255, 210, 5)

	png_bytes := test_png_bytes(t, 8, 8, 3, test_gradient_rgb(8, 8))
	fit, ferr := decode_thumbnail(png_bytes, 4, 4, .Fit)
	testing.expect_value(t, ferr, Decode_Error.None)
	defer image_free(&fit)
	testing.expect(t, fit.width == 4 && fit.height == 4, "Fit size")
}

// test_fuzz_corrupt sweeps truncations and bit flips over valid
// PNG/JPEG fixtures: decode must return (image|error) with valid
// invariants and never crash or leak. Limits are capped at 64px
// so a flipped dimension cannot force a huge allocation attempt.
@(test)
test_fuzz_corrupt :: proc(t: ^testing.T) {
	bases := [2][]u8{
		test_png_bytes(t, 8, 8, 3, test_gradient_rgb(8, 8)),
		test_jpeg_bytes(t, 16, 16, test_gradient_rgb(16, 16), false),
	}
	state: u32 = 0x9e3779b9
	next_rand :: proc(s: ^u32) -> u32 {
		s^ = s^ * 1664525 + 1013904223
		return s^ >> 8
	}
	for base in bases {
		for iter in 0 ..< 160 {
			buf := make([]u8, len(base), context.temp_allocator)
			copy(buf, base)
			mode := iter % 3
			input := buf
			if mode == 0 {
				input = buf[:int(next_rand(&state)) % len(buf)]
			} else if mode == 1 {
				pos := int(next_rand(&state)) % len(buf)
				buf[pos] ~= u8(1 << (next_rand(&state) % 8))
			} else {
				for _ in 0 ..< 4 {
					pos := int(next_rand(&state)) % len(buf)
					buf[pos] ~= u8(next_rand(&state))
				}
			}
			img, derr := decode(input, context.allocator, {64, 64})
			if derr != .None {
				continue
			}
			testing.expect(t, img.width > 0 && img.height <= 64, "fuzz dims sane")
			testing.expect_value(t, len(img.pixels), int(img.width) * int(img.height))
			for pixel in img.pixels {
				a := pixel >> 24
				r := (pixel >> 16) & 255
				g := (pixel >> 8) & 255
				b := pixel & 255
				testing.expect(t, r <= a && g <= a && b <= a, "premultiplied invariant")
			}
			image_free(&img)
		}
	}
}

// test_image_free resets a decoded image to the zero value.
@(test)
test_image_free :: proc(t: ^testing.T) {
	img, derr := decode(test_png_bytes(t, 2, 2, 3, test_gradient_rgb(2, 2)))
	testing.expect_value(t, derr, Decode_Error.None)
	image_free(&img)
	testing.expect(t, img.pixels == nil && img.width == 0 && img.height == 0, "zeroed")
	image_free(nil)
	empty := Canvas_Image{}
	image_free(&empty)
}