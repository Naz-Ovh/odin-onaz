// Decode, encode, probe, hotspot, bounds-fuzz and leak tests for ICO/CUR.
#+build !freestanding
#+build !js
package ico

import "core:mem"
import png "core:image/png"
import "core:testing"

@(private)
Dib_Layout :: struct {
	data:        []u8,
	pal_off:     int,
	xor_off:     int,
	xor_stride:  int,
	mask_off:    int,
	mask_stride: int,
	pal_count:   int,
	bpp:         int,
}

@(private)
make_dib_layout :: proc(w, h, bpp, pal_count: int) -> Dib_Layout {
	pal_bytes := pal_count * 4
	xor_stride := ((w * bpp + 31) / 32) * 4
	mask_stride := ((w + 31) / 32) * 4
	xor_size := xor_stride * h
	mask_size := mask_stride * h
	total := 40 + pal_bytes + xor_size + mask_size
	data := make([]u8, total, context.temp_allocator)
	wr_u32_le(data, 0, 40)
	wr_u32_le(data, 4, u32(w))
	wr_u32_le(data, 8, u32(2 * h))
	wr_u16_le(data, 12, 1)
	wr_u16_le(data, 14, u16(bpp))
	wr_u32_le(data, 16, 0)
	wr_u32_le(data, 20, u32(xor_size + mask_size))
	return {
		data        = data,
		pal_off     = 40,
		xor_off     = 40 + pal_bytes,
		xor_stride  = xor_stride,
		mask_off    = 40 + pal_bytes + xor_size,
		mask_stride = mask_stride,
		pal_count   = pal_count,
		bpp         = bpp,
	}
}

@(private)
set_pal :: proc(layout: Dib_Layout, idx: int, r, g, b: u8) {
	off := layout.pal_off + idx * 4
	layout.data[off] = b
	layout.data[off + 1] = g
	layout.data[off + 2] = r
	layout.data[off + 3] = 0
}

@(private)
wrap_ico :: proc(kind: Kind, width, height: int, field2, field3: u16, payload: []u8) -> []u8 {
	dir_off := ICONDIR_SIZE + ICONDIRENTRY_SIZE
	out := make([]u8, dir_off + len(payload), context.temp_allocator)
	wr_u16_le(out, 0, 0)
	wr_u16_le(out, 2, u16(kind))
	wr_u16_le(out, 4, 1)
	out[6] = width >= 256 ? 0 : u8(width)
	out[7] = height >= 256 ? 0 : u8(height)
	wr_u16_le(out, 10, field2)
	wr_u16_le(out, 12, field3)
	wr_u32_le(out, 14, u32(len(payload)))
	wr_u32_le(out, 18, u32(dir_off))
	copy(out[dir_off:], payload)
	return out
}

@(private)
make_png_bytes :: proc(t: ^testing.T, w, h: int, pixels: []u8) -> []u8 {
	pix := make([dynamic]u8, len(pixels), context.temp_allocator)
	copy(pix[:], pixels)
	img: png.Image
	img.width = w
	img.height = h
	img.channels = 4
	img.depth = 8
	img.pixels = pix
	out := make([dynamic]u8, 0, context.temp_allocator)
	err := png.save_to_buffer(&out, &img, {}, .Level_5, .Adaptive, context.temp_allocator)
	testing.expect(t, err == nil, "PNG fixture encodes")
	return out[:]
}

@(private)
make_pattern :: proc(w, h: int, seed: u8, zero_alpha: bool) -> []u8 {
	px := make([]u8, w * h * 4, context.temp_allocator)
	for y in 0 ..< h {
		for x in 0 ..< w {
			i := (y * w + x) * 4
			px[i] = u8((x * 37 + y * 11 + int(seed)) & 0xff)
			px[i + 1] = u8((x * 13 + y * 29 + int(seed) * 3) & 0xff)
			px[i + 2] = u8((x * 7 + y * 53 + int(seed) * 5) & 0xff)
			if zero_alpha {
				px[i + 3] = 0
			} else if (x + y + int(seed)) % 5 == 0 {
				px[i + 3] = 0
			} else {
				px[i + 3] = u8(40 + (x * 17 + y * 23 + int(seed)) % 216)
			}
		}
	}
	return px
}

@(private)
expect_pixel :: proc(t: ^testing.T, pixels: []u8, idx: int, r, g, b, a: u8, label: string) {
	i := idx * 4
	ok := pixels[i] == r && pixels[i + 1] == g && pixels[i + 2] == b && pixels[i + 3] == a
	testing.expectf(t, ok, "%s pixel %d = (%d,%d,%d,%d), want (%d,%d,%d,%d)",
		label, idx, pixels[i], pixels[i + 1], pixels[i + 2], pixels[i + 3], r, g, b, a)
}

@(private)
decode_one :: proc(t: ^testing.T, data: []u8, max_dim := u32(1024), allocator := context.allocator) -> (Image, Entry_Info, Error) {
	kind, entries, perr := probe(data, nil)
	_ = kind
	if perr != .None {
		return {}, {}, perr
	}
	entries_buf := make([]Entry_Info, entries>0 ? entries : 0, context.temp_allocator)
	_, _, ferr := probe(data, entries_buf)
	if ferr != .None {
		return {}, {}, ferr
	}
	img, derr := decode_entry(entries_buf[0], max_dim, allocator)
	return img, entries_buf[0], derr
}

@(private)
test_decode_32 :: proc(t: ^testing.T) {
	layout := make_dib_layout(2, 2, 32, 0)
	// Bottom-up XOR rows: bottom row (blue, white a0), top row (red, green a128).
	x := layout.xor_off
	copy(layout.data[x:], []u8{255, 0, 0, 255, 255, 255, 255, 0})
	copy(layout.data[x + 8:], []u8{0, 0, 255, 255, 0, 255, 0, 128})
	data := wrap_ico(.Icon, 2, 2, 1, 32, layout.data)
	img, entry, err := decode_one(t, data)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, entry.payload_kind, Payload_Kind.Bmp)
	testing.expect_value(t, img.width, u32(2))
	testing.expect_value(t, img.height, u32(2))
	defer image_destroy(&img)
	buf := img.pixels
	expect_pixel(t, buf, 0, 255, 0, 0, 255, "top-left")
	expect_pixel(t, buf, 1, 0, 255, 0, 128, "top-right")
	expect_pixel(t, buf, 2, 0, 0, 255, 255, "bottom-left")
	expect_pixel(t, buf, 3, 255, 255, 255, 0, "bottom-right")
}

@(private)
test_decode_32_mask_fallback :: proc(t: ^testing.T) {
	layout := make_dib_layout(2, 1, 32, 0)
	x := layout.xor_off
	copy(layout.data[x:], []u8{30, 20, 10, 0, 60, 50, 40, 0})
	layout.data[layout.mask_off] = 0x80 // first pixel transparent
	data := wrap_ico(.Icon, 2, 1, 1, 32, layout.data)
	img, _, err := decode_one(t, data)
	testing.expect_value(t, err, Error.None)
	defer image_destroy(&img)
	expect_pixel(t, img.pixels, 0, 10, 20, 30, 0, "masked")
	expect_pixel(t, img.pixels, 1, 40, 50, 60, 255, "opaque")
}

@(private)
test_decode_24 :: proc(t: ^testing.T) {
	layout := make_dib_layout(3, 1, 24, 0)
	x := layout.xor_off
	copy(layout.data[x:], []u8{10, 20, 30, 40, 50, 60, 70, 80, 90})
	layout.data[layout.mask_off] = 0xa0 // x0 and x2 transparent
	data := wrap_ico(.Icon, 3, 1, 1, 24, layout.data)
	img, _, err := decode_one(t, data)
	testing.expect_value(t, err, Error.None)
	defer image_destroy(&img)
	expect_pixel(t, img.pixels, 0, 30, 20, 10, 0, "x0")
	expect_pixel(t, img.pixels, 1, 60, 50, 40, 255, "x1")
	expect_pixel(t, img.pixels, 2, 90, 80, 70, 0, "x2")
}

@(private)
test_decode_1bit :: proc(t: ^testing.T) {
	layout := make_dib_layout(8, 1, 1, 2)
	set_pal(layout, 0, 255, 0, 0)
	set_pal(layout, 1, 0, 0, 255)
	layout.data[layout.xor_off] = 0xa3
	layout.data[layout.mask_off] = 0x04 // x5 transparent
	data := wrap_ico(.Icon, 8, 1, 1, 1, layout.data)
	img, _, err := decode_one(t, data)
	testing.expect_value(t, err, Error.None)
	defer image_destroy(&img)
	for x in 0 ..< 8 {
		idx := (0xa3 >> uint(7 - x)) & 1
		alpha: u8 = x == 5 ? 0 : 255
		if idx == 1 {
			expect_pixel(t, img.pixels, x, 0, 0, 255, alpha, "1bpp blue")
		} else {
			expect_pixel(t, img.pixels, x, 255, 0, 0, alpha, "1bpp red")
		}
	}
}

@(private)
test_decode_4bit :: proc(t: ^testing.T) {
	layout := make_dib_layout(4, 1, 4, 16)
	for i in 0 ..< 16 {
		set_pal(layout, i, u8(i * 10), u8(i * 20), u8(i * 5))
	}
	layout.data[layout.xor_off] = 0x05 // indices 0, 5
	layout.data[layout.xor_off + 1] = 0xf2 // indices 15, 2
	layout.data[layout.mask_off] = 0x40 // x1 transparent
	data := wrap_ico(.Icon, 4, 1, 1, 4, layout.data)
	img, _, err := decode_one(t, data)
	testing.expect_value(t, err, Error.None)
	defer image_destroy(&img)
	expect_pixel(t, img.pixels, 0, 0, 0, 0, 255, "4bpp idx0")
	expect_pixel(t, img.pixels, 1, 50, 100, 25, 0, "4bpp idx5")
	expect_pixel(t, img.pixels, 2, 150, 44, 75, 255, "4bpp idx15")
	expect_pixel(t, img.pixels, 3, 20, 40, 10, 255, "4bpp idx2")
}

@(private)
test_decode_8bit :: proc(t: ^testing.T) {
	layout := make_dib_layout(3, 2, 8, 256)
	for i in 0 ..< 256 {
		set_pal(layout, i, u8(i), u8(255 - i), u8(i / 2))
	}
	// Bottom-up rows: bottom [10,20,30], top [40,50,60].
	copy(layout.data[layout.xor_off:], []u8{10, 20, 30, 0, 40, 50, 60, 0})
	layout.data[layout.mask_off + layout.mask_stride] = 0x40 // top x1 transparent
	data := wrap_ico(.Icon, 3, 2, 1, 8, layout.data)
	img, _, err := decode_one(t, data)
	testing.expect_value(t, err, Error.None)
	defer image_destroy(&img)
	expect_pixel(t, img.pixels, 0, 40, 215, 20, 255, "8bpp top0")
	expect_pixel(t, img.pixels, 1, 50, 205, 25, 0, "8bpp top1")
	expect_pixel(t, img.pixels, 2, 60, 195, 30, 255, "8bpp top2")
	expect_pixel(t, img.pixels, 3, 10, 245, 5, 255, "8bpp bottom0")
	expect_pixel(t, img.pixels, 4, 20, 235, 10, 255, "8bpp bottom1")
	expect_pixel(t, img.pixels, 5, 30, 225, 15, 255, "8bpp bottom2")
}

@(private)
test_decode_png_entry :: proc(t: ^testing.T) {
	px := make_pattern(4, 4, 3, false)
	png_bytes := make_png_bytes(t, 4, 4, px)
	data := wrap_ico(.Icon, 4, 4, 1, 32, png_bytes)
	img, entry, err := decode_one(t, data)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, entry.payload_kind, Payload_Kind.Png)
	testing.expect_value(t, img.width, u32(4))
	testing.expect_value(t, img.height, u32(4))
	defer image_destroy(&img)
	testing.expect(t, mem.compare(img.pixels, px) == 0, "PNG-in-ICO pixels match")
	_, small_err := decode_entry(entry, 2, context.allocator)
	testing.expect_value(t, small_err, Error.Dimensions_Too_Large)
}

@(private)
test_cursor_hotspots :: proc(t: ^testing.T) {
	layout := make_dib_layout(4, 4, 32, 0)
	xor := layout.xor_off
	for i in 0 ..< 16 {
		layout.data[xor + i * 4 + 3] = 255
	}
	data := wrap_ico(.Cursor, 4, 4, 7, 9, layout.data)
	kind, entries, lerr := list_entries(data, context.allocator)
	testing.expect_value(t, lerr, Error.None)
	defer delete(entries, context.allocator)
	testing.expect_value(t, kind, Kind.Cursor)
	testing.expect_value(t, entries[0].planes_or_hotspot_x, u16(7))
	testing.expect_value(t, entries[0].bpp_or_hotspot_y, u16(9))
	img, derr := decode_best(data, 4, 1024, context.allocator)
	testing.expect_value(t, derr, Error.None)
	defer image_destroy(&img)
	testing.expect_value(t, img.hotspot_x, u16(7))
	testing.expect_value(t, img.hotspot_y, u16(9))
	icon_data := wrap_ico(.Icon, 4, 4, 1, 32, layout.data)
	icon_img, ierr := decode_best(icon_data, 4, 1024, context.allocator)
	testing.expect_value(t, ierr, Error.None)
	defer image_destroy(&icon_img)
	testing.expect_value(t, icon_img.hotspot_x, u16(0))
	testing.expect_value(t, icon_img.hotspot_y, u16(0))
}

@(private)
test_select_best_index :: proc(t: ^testing.T) {
	entries := [?]Entry_Info{
		{width = 16, height = 16, bpp_or_hotspot_y = 32},
		{width = 32, height = 32, bpp_or_hotspot_y = 8},
		{width = 32, height = 32, bpp_or_hotspot_y = 32},
		{width = 64, height = 64, bpp_or_hotspot_y = 32},
	}
	testing.expect_value(t, select_best_index(entries[:], 1), 0)
	testing.expect_value(t, select_best_index(entries[:], 16), 0)
	testing.expect_value(t, select_best_index(entries[:], 17), 2)
	testing.expect_value(t, select_best_index(entries[:], 32), 2)
	testing.expect_value(t, select_best_index(entries[:], 33), 3)
	testing.expect_value(t, select_best_index(entries[:], 128), 3)
	testing.expect_value(t, select_best_index(entries[:0], 32), -1)
}

@(private)
solid_pixels :: proc(w, h: int, r, g, b, a: u8) -> []u8 {
	px := make([]u8, w * h * 4, context.temp_allocator)
	for i in 0 ..< w * h {
		px[i * 4], px[i * 4 + 1], px[i * 4 + 2], px[i * 4 + 3] = r, g, b, a
	}
	return px
}

@(private)
test_encode_round_trip :: proc(t: ^testing.T) {
	px16 := make_pattern(16, 16, 1, false)
	px32 := make_pattern(32, 32, 2, false)
	px256 := make_pattern(256, 256, 6, false)
	entries := [?]Encode_Entry{
		{pixels = px16, width = 16, height = 16, format = .Bmp},
		{pixels = px32, width = 32, height = 32, format = .Png},
		{pixels = px256, width = 256, height = 256, format = .Auto},
	}
	encoded, eerr := encode(.Icon, entries[:], context.allocator)
	testing.expect_value(t, eerr, Error.None)
	defer delete(encoded, context.allocator)
	kind, infos, lerr := list_entries(encoded, context.allocator)
	testing.expect_value(t, lerr, Error.None)
	defer delete(infos, context.allocator)
	testing.expect_value(t, kind, Kind.Icon)
	testing.expect_value(t, len(infos), 3)
	testing.expect_value(t, infos[0].payload_kind, Payload_Kind.Bmp)
	testing.expect_value(t, infos[1].payload_kind, Payload_Kind.Png)
	testing.expect_value(t, infos[2].payload_kind, Payload_Kind.Png)
	testing.expect_value(t, infos[2].width, u32(256))
	testing.expect_value(t, infos[2].height, u32(256))
	for i in 0 ..< 3 {
		img, derr := decode_entry(infos[i], 1024, context.allocator)
		testing.expect_value(t, derr, Error.None)
		want := i == 0 ? px16 : (i == 1 ? px32 : px256)
		testing.expect(t, mem.compare(img.pixels, want) == 0, "round-trip pixels match")
		image_destroy(&img)
	}
	best, berr := decode_best(encoded, 64, 1024, context.allocator)
	testing.expect_value(t, berr, Error.None)
	defer image_destroy(&best)
	testing.expect(t, mem.compare(best.pixels, px256) == 0, "decode_best picks 256")
}

@(private)
test_encode_auto_and_cursor :: proc(t: ^testing.T) {
	px32 := make_pattern(32, 32, 7, false)
	px64 := make_pattern(64, 64, 8, false)
	entries := [?]Encode_Entry{
		{pixels = px32, width = 32, height = 32, format = .Auto},
		{pixels = px64, width = 64, height = 64, format = .Auto},
	}
	encoded, eerr := encode(.Icon, entries[:], context.allocator)
	testing.expect_value(t, eerr, Error.None)
	defer delete(encoded, context.allocator)
	_, infos, lerr := list_entries(encoded, context.allocator)
	testing.expect_value(t, lerr, Error.None)
	defer delete(infos, context.allocator)
	testing.expect_value(t, infos[0].payload_kind, Payload_Kind.Bmp)
	testing.expect_value(t, infos[1].payload_kind, Payload_Kind.Png)

	px4 := make_pattern(4, 4, 9, true)
	cur_entries := [?]Encode_Entry{
		{pixels = px4, width = 4, height = 4, hotspot_x = 3, hotspot_y = 2, format = .Bmp},
	}
	cur, cerr := encode(.Cursor, cur_entries[:], context.allocator)
	testing.expect_value(t, cerr, Error.None)
	defer delete(cur, context.allocator)
	kind, cur_infos, lerr2 := list_entries(cur, context.allocator)
	testing.expect_value(t, lerr2, Error.None)
	defer delete(cur_infos, context.allocator)
	testing.expect_value(t, kind, Kind.Cursor)
	testing.expect_value(t, cur_infos[0].planes_or_hotspot_x, u16(3))
	testing.expect_value(t, cur_infos[0].bpp_or_hotspot_y, u16(2))
	img, derr := decode_best(cur, 4, 1024, context.allocator)
	testing.expect_value(t, derr, Error.None)
	defer image_destroy(&img)
	testing.expect_value(t, img.hotspot_x, u16(3))
	testing.expect_value(t, img.hotspot_y, u16(2))
	testing.expect(t, mem.compare(img.pixels, px4) == 0, "all-zero alpha BMP round-trip")
}

@(private)
test_encode_errors :: proc(t: ^testing.T) {
	px := solid_pixels(4, 4, 1, 2, 3, 255)
	empty := []Encode_Entry{}
	_, err0 := encode(.Icon, empty, context.allocator)
	testing.expect_value(t, err0, Error.Empty_Input)
	bad_dim := [?]Encode_Entry{{pixels = px, width = 0, height = 4, format = .Bmp}}
	_, err1 := encode(.Icon, bad_dim[:], context.allocator)
	testing.expect_value(t, err1, Error.Invalid_Dimensions)
	too_big := [?]Encode_Entry{{pixels = px, width = 300, height = 300, format = .Bmp}}
	_, err2 := encode(.Icon, too_big[:], context.allocator)
	testing.expect_value(t, err2, Error.Dimensions_Too_Large)
	bad_pixels := [?]Encode_Entry{{pixels = px[:4], width = 4, height = 4, format = .Bmp}}
	_, err3 := encode(.Icon, bad_pixels[:], context.allocator)
	testing.expect_value(t, err3, Error.Corrupt_Payload)
}

@(private)
test_corrupt_and_truncated :: proc(t: ^testing.T) {
	layout := make_dib_layout(4, 4, 32, 0)
	valid := wrap_ico(.Icon, 4, 4, 1, 32, layout.data)

	_, _, e0 := probe(nil, nil)
	testing.expect_value(t, e0, Error.Empty_Input)
	_, _, e1 := probe(valid[:4], nil)
	testing.expect_value(t, e1, Error.Invalid_Header)

	work := make([]u8, len(valid), context.temp_allocator)
	copy(work, valid)
	work[0] = 1 // reserved
	_, _, e2 := probe(work[:], nil)
	testing.expect_value(t, e2, Error.Invalid_Header)
	copy(work, valid)
	work[2] = 3 // type
	_, _, e3 := probe(work[:], nil)
	testing.expect_value(t, e3, Error.Unsupported_Format)
	copy(work, valid)
	wr_u16_le(work, 4, 0)
	_, _, e4 := probe(work[:], nil)
	testing.expect_value(t, e4, Error.Invalid_Directory)

	hdr: [6]u8
	wr_u16_le(hdr[:], 0, 0)
	wr_u16_le(hdr[:], 2, 1)
	wr_u16_le(hdr[:], 4, 5)
	_, _, e5 := probe(hdr[:], nil)
	testing.expect_value(t, e5, Error.Invalid_Directory)

	copy(work, valid)
	wr_u32_le(work, 18, u32(len(valid) + 10))
	_, _, e6 := probe(work[:], nil)
	testing.expect_value(t, e6, Error.Out_Of_Bounds)
	copy(work, valid)
	wr_u32_le(work, 14, 0)
	_, _, e7 := probe(work[:], nil)
	testing.expect_value(t, e7, Error.Corrupt_Payload)

	for i in 0 ..< len(valid) {
		_, _, terr := probe(valid[:i], nil)
		testing.expectf(t, terr != .None, "truncated prefix %d rejected", i)
	}
	_, _, efull := probe(valid, nil)
	testing.expect_value(t, efull, Error.None)

	// Malformed DIB parameters must fail decode without crashing.
	bad_bpp := make([]u8, len(layout.data), context.temp_allocator)
	copy(bad_bpp, layout.data)
	wr_u16_le(bad_bpp, 14, 7)
	d1 := wrap_ico(.Icon, 4, 4, 1, 7, bad_bpp)
	_, _, eb := decode_one(t, d1)
	testing.expect_value(t, eb, Error.Unsupported_Format)

	bad_comp := make([]u8, len(layout.data), context.temp_allocator)
	copy(bad_comp, layout.data)
	wr_u32_le(bad_comp, 16, 1)
	d2 := wrap_ico(.Icon, 4, 4, 1, 32, bad_comp)
	_, _, ec := decode_one(t, d2)
	testing.expect_value(t, ec, Error.Unsupported_Format)

	bad_h := make([]u8, len(layout.data), context.temp_allocator)
	copy(bad_h, layout.data)
	wr_u32_le(bad_h, 8, 3)
	d3 := wrap_ico(.Icon, 4, 4, 1, 32, bad_h)
	_, _, eh := decode_one(t, d3)
	testing.expect_value(t, eh, Error.Invalid_Dimensions)

	short_payload := layout.data[:20]
	d4 := wrap_ico(.Icon, 4, 4, 1, 32, short_payload)
	_, _, es := decode_one(t, d4)
	testing.expect_value(t, es, Error.Corrupt_Payload)

	bad_png := make([]u8, 12, context.temp_allocator)
	copy(bad_png[:8], PNG_SIGNATURE[:])
	d5 := wrap_ico(.Icon, 4, 4, 1, 32, bad_png)
	_, _, ep := decode_one(t, d5)
	testing.expect_value(t, ep, Error.Corrupt_Payload)

	trunc_png := make_pattern(8, 8, 4, false)
	png_bytes := make_png_bytes(t, 8, 8, trunc_png)
	d6 := wrap_ico(.Icon, 8, 8, 1, 32, png_bytes[:len(png_bytes) / 2])
	_, _, et := decode_one(t, d6)
	testing.expect(t, et != .None, "truncated PNG rejected")
}

@(private)
test_fuzz_mutations :: proc(t: ^testing.T) {
	layout := make_dib_layout(4, 4, 32, 0)
	valid := wrap_ico(.Icon, 4, 4, 1, 32, layout.data)
	work := make([]u8, len(valid), context.temp_allocator)
	state: u32 = 0x12345678
	for round in 0 ..< 120 {
		copy(work, valid)
		state = state * 1664525 + 1013904223
		pos := int(state % u32(len(work)))
		work[pos] = work[pos] ~ u8(0x5a + round)
		state = state * 1664525 + 1013904223
		pos2 := int(state % u32(len(work)))
		work[pos2] = u8(state >> 24)
		if round % 7 == 0 {
			_, _, perr := probe(work[:round % len(work)], nil)
			_ = perr
			continue
		}
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		alloc := mem.tracking_allocator(&track)
		kind, entries, lerr := list_entries(work[:], alloc)
		_ = kind
		if lerr == .None {
			for entry in entries {
				img, derr := decode_entry(entry, 64, alloc)
				if derr == .None {
					image_destroy(&img)
				}
			}
			delete(entries, alloc)
		}
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
}

@(private)
test_probe_zero_alloc :: proc(t: ^testing.T) {
	px16 := solid_pixels(16, 16, 10, 20, 30, 255)
	px32 := solid_pixels(32, 32, 40, 50, 60, 255)
	entries := [?]Encode_Entry{
		{pixels = px16, width = 16, height = 16, format = .Bmp},
		{pixels = px32, width = 32, height = 32, format = .Auto},
	}
	data, eerr := encode(.Icon, entries[:], context.temp_allocator)
	testing.expect_value(t, eerr, Error.None)

	old := context.allocator
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, old)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)
	buf: [2]Entry_Info
	kind, total, perr := probe(data, buf[:])
	kind2, total2, perr2 := probe(data, nil)
	small: [1]Entry_Info
	_, total3, perr3 := probe(data, small[:])
	context.allocator = old
	testing.expect_value(t, perr, Error.None)
	testing.expect_value(t, kind, Kind.Icon)
	testing.expect_value(t, total, 2)
	testing.expect_value(t, perr2, Error.None)
	testing.expect_value(t, kind2, Kind.Icon)
	testing.expect_value(t, total2, 2)
	testing.expect_value(t, perr3, Error.None)
	testing.expect_value(t, total3, 2)
	testing.expect_value(t, buf[0].width, u32(16))
	testing.expect_value(t, buf[1].width, u32(32))
	testing.expect_value(t, small[0].height, u32(16))
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(private)
test_no_leaks :: proc(t: ^testing.T) {
	px16 := make_pattern(16, 16, 2, false)
	px64 := make_pattern(64, 64, 3, false)
	entries := [?]Encode_Entry{
		{pixels = px16, width = 16, height = 16, format = .Bmp},
		{pixels = px64, width = 64, height = 64, format = .Png},
	}
	encoded, eerr := encode(.Icon, entries[:], context.allocator)
	testing.expect_value(t, eerr, Error.None)
	defer delete(encoded, context.allocator)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)

	kind, infos, lerr := list_entries(encoded, alloc)
	_ = kind
	testing.expect_value(t, lerr, Error.None)
	testing.expect_value(t, len(infos), 2)
	for info in infos {
		img, derr := decode_entry(info, 1024, alloc)
		testing.expect_value(t, derr, Error.None)
		image_destroy(&img)
	}
	delete(infos, alloc)

	best, berr := decode_best(encoded, 16, 1024, alloc)
	testing.expect_value(t, berr, Error.None)
	image_destroy(&best)

	// Error paths release everything too.
	_, _, bad_list := list_entries(encoded[:10], alloc)
	testing.expect_value(t, bad_list, Error.Invalid_Directory)
	bad_entry := Entry_Info{
		width = 4, height = 4, payload_kind = .Bmp,
		payload = encoded[:8],
	}
	_, bad_dec := decode_entry(bad_entry, 1024, alloc)
	testing.expect(t, bad_dec != .None)
	bad_enc, enc_err := encode(.Icon, entries[:1], alloc)
	testing.expect_value(t, enc_err, Error.None)
	delete(bad_enc, alloc)
	_, too_big := encode(.Icon, ([]Encode_Entry{{pixels = px16[:4], width = 16, height = 16, format = .Bmp}})[:], alloc)
	testing.expect_value(t, too_big, Error.Corrupt_Payload)

	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
run_all_ico_tests :: proc(t: ^testing.T) {
	test_decode_32(t)
	test_decode_32_mask_fallback(t)
	test_decode_24(t)
	test_decode_1bit(t)
	test_decode_4bit(t)
	test_decode_8bit(t)
	test_decode_png_entry(t)
	test_cursor_hotspots(t)
	test_select_best_index(t)
	test_encode_round_trip(t)
	test_encode_auto_and_cursor(t)
	test_encode_errors(t)
	test_corrupt_and_truncated(t)
	test_fuzz_mutations(t)
	test_probe_zero_alloc(t)
	test_no_leaks(t)
}
