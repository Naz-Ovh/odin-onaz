// Offline decoder/encoder tests, round-trips, fixture cross-checks and fuzz.
#+build !freestanding
#+build !js
package webp

import "base:runtime"
import "core:mem"
import "core:testing"

FIXTURE_VP8L_HEX :: "524946464c000000574542505650384c3f0000002f1fc00700b98ce87f2c0082f01fae2106a1ff217083d1b66d0cf7ffd7a1439582b66d589cbead043101f3f5f17d2c938c2a874a33ce50592619550e95620300"
FIXTURE_PAL4_HEX :: "524946463c000000574542505650384c2f0000002f0fc003001f201048da1f7a8df9171014f93fdafc075f248030dbe835ce533bce018c21a2ff25d82bd6af4add2b2200"
FIXTURE_GRADA_HEX :: "524946465e000000574542505650384c520000002f1fc00710b98ce87f2c0082f01fae2106a1ff2170099b3692244db8fc31efde5b102aaf392090b4c5db7e056ddbb0b1be1d02e3b30918dcfc3e3eff6d971bcbe0ec67066770f633833338fb99c1199c7d0f"
FIXTURE_G16_HEX :: "5249464642000000574542505650382036000000f001009d012a1000100002003425a00274010f0d543d4ce000fefe2788671da2da42a398a58ee2c45fcdee36f7e150c8a6535a000000"
FIXTURE_ALPHA_HEX :: "52494646bc00000057454250565038580a000000100000001f00001f0000414c50481a000000010ff0c0ff888820164c28939c6b7f44ff092669aaed982ad81e565038207c0000003004009d012a200020003e913a98483fa322a1300803f01209683d0318c79fb48315205b2e0dce708f3000feff3f6b4038b53e750c8e58aa50e04ee779fb06f1f61aa56ee21a6f4a1f98fff305b28fa7361be1c9def941bfff4bc73ffef6e5e6c4d5991aa9c905645f42edcaa7023b615bedd5e82cb73da59ed00000"

@(private, require_results)
test_hex_val :: proc(c: u8) -> u8 {
	if c >= '0' && c <= '9' { return c - '0' }
	return (c - 'a') + 10
}

@(private, require_results)
test_hex_bytes :: proc(hex: string, allocator: runtime.Allocator) -> []u8 {
	n := len(hex) / 2
	out := make([]u8, n, allocator)
	for i in 0 ..< n {
		out[i] = (test_hex_val(hex[i*2]) << 4) | test_hex_val(hex[i*2 + 1])
	}
	return out
}

@(private)
test_roundtrip :: proc(t: ^testing.T, w, h: u32, pixels: []u8, opts: Encode_Options, allocator: runtime.Allocator) {
	encoded, err := encode_lossless_rgba(pixels, w, h, opts, allocator)
	testing.expectf(t, err == .None, "encode failed: %v", err)
	if err != .None { return }
	defer delete(encoded, allocator)
	info, perr := probe(encoded)
	testing.expectf(t, perr == .None && info.width == w && info.height == h && info.kind == .Lossless, "probe mismatch")
	img, derr := decode_rgba(encoded, {}, allocator)
	testing.expectf(t, derr == .None, "decode failed: %v", derr)
	if derr != .None { return }
	defer image_destroy(&img)
	testing.expect(t, len(img.pixels) == int(w*h*4), "pixel size")
	mismatch := 0
	n := min(len(img.pixels), len(pixels))
	for i in 0 ..< n {
		if img.pixels[i] != pixels[i] {
			mismatch += 1
			if mismatch < 3 {
				testing.expectf(t, img.pixels[i] == pixels[i], "byte %d got %d want %d", i, img.pixels[i], pixels[i])
			}
		}
	}
	testing.expectf(t, mismatch == 0, "mismatched bytes: %d", mismatch)
}

@(test)
test_vp8l_roundtrip_patterns :: proc(t: ^testing.T) {
	w, h := u32(37), u32(29)
	px := make([]u8, int(w*h*4))
	defer delete(px)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	// Gradient with alpha variation.
	for y in 0 ..< int(h) {
		for x in 0 ..< int(w) {
			o := (y*int(w) + x) * 4
			px[o] = u8((x*7 + y*3) & 255)
			px[o+1] = u8((y*11 + x*5) & 255)
			px[o+2] = u8((x*13 ~ y*17) & 255)
			px[o+3] = u8(((x + y) * 5) & 255)
		}
	}
	test_roundtrip(t, w, h, px, DEFAULT_ENCODE_OPTIONS, alloc)
	test_roundtrip(t, w, h, px, Encode_Options{}, alloc)
	// Flat runs.
	for i in 0 ..< len(px) { px[i] = 200 }
	test_roundtrip(t, w, h, px, DEFAULT_ENCODE_OPTIONS, alloc)
	// Checkerboard with transparency.
	for y in 0 ..< int(h) {
		for x in 0 ..< int(w) {
			o := (y*int(w) + x) * 4
			c := u8(255 if ((x/3 + y/3) & 1) == 0 else 0)
			px[o] = c; px[o+1] = c; px[o+2] = 32
			px[o+3] = u8(255 if ((x + y) & 1) == 0 else 0)
		}
	}
	test_roundtrip(t, w, h, px, DEFAULT_ENCODE_OPTIONS, alloc)
	// Small palettes (2, 4 and 8 colors) exercise runs and predictor modes.
	for ncols in ([3]int{2, 4, 8}) {
		for y in 0 ..< int(h) {
			for x in 0 ..< int(w) {
				o := (y*int(w) + x) * 4
				k := (x + y*3) % ncols
				px[o] = u8(20 + k*25)
				px[o+1] = u8(250 - k*30)
				px[o+2] = u8(k*60)
				px[o+3] = u8(255 if k != 0 else 128)
			}
		}
		test_roundtrip(t, w, h, px, DEFAULT_ENCODE_OPTIONS, alloc)
	}
	// Deterministic pseudo-random noise.
	state: u32 = 0x12345678
	for i in 0 ..< len(px) {
		state = state * 1664525 + 1013904223
		px[i] = u8(state >> 24)
	}
	test_roundtrip(t, w, h, px, DEFAULT_ENCODE_OPTIONS, alloc)
	// Tiny single-pixel and 1xN edge cases.
	small := [4]u8{1, 2, 3, 4}
	test_roundtrip(t, 1, 1, small[:], DEFAULT_ENCODE_OPTIONS, alloc)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
test_vp8l_fixtures :: proc(t: ^testing.T) {
	alloc := context.allocator
	// 32x32 RGB gradient encoded by libwebp.
	fx := test_hex_bytes(FIXTURE_VP8L_HEX, alloc)
	defer delete(fx, alloc)
	info, perr := probe(fx)
	testing.expect(t, perr == .None && info.width == 32 && info.height == 32 && info.kind == .Lossless && !info.has_alpha)
	img, derr := decode_rgba(fx, {}, alloc)
	testing.expect_value(t, derr, Error.None)
	if derr == .None {
		for y in 0 ..< 32 {
			for x in 0 ..< 32 {
				o := (y*32 + x) * 4
				wr := x*7 + y*2
				if wr > 255 { wr = 255 }
				want := [4]u8{u8(wr), u8((y*8) & 255), u8(((x + y)*4) & 255), 255}
				for k in 0 ..< 4 { testing.expect(t, img.pixels[o+k] == want[k], "vp8l gradient byte") }
			}
		}
		image_destroy(&img)
	}
	// 4-color palette (color-indexing transform with 2-bit packing).
	pal := test_hex_bytes(FIXTURE_PAL4_HEX, alloc)
	defer delete(pal, alloc)
	img2, derr2 := decode_rgba(pal, {}, alloc)
	testing.expect_value(t, derr2, Error.None)
	if derr2 == .None {
		cols := [4][4]u8{{255, 0, 0, 255}, {0, 255, 0, 255}, {0, 0, 255, 255}, {255, 255, 0, 255}}
		for y in 0 ..< 16 {
			for x in 0 ..< 16 {
				c := cols[((x/2) + (y/3)) % 4]
				o := (y*16 + x) * 4
				for k in 0 ..< 4 { testing.expect(t, img2.pixels[o+k] == c[k], "palette byte") }
			}
		}
		image_destroy(&img2)
	}
	// 32x32 RGBA gradient with all transforms active.
	ga := test_hex_bytes(FIXTURE_GRADA_HEX, alloc)
	defer delete(ga, alloc)
	img3, derr3 := decode_rgba(ga, {}, alloc)
	testing.expect_value(t, derr3, Error.None)
	if derr3 == .None {
		for y in 0 ..< 32 {
			for x in 0 ..< 32 {
				o := (y*32 + x) * 4
				want := [4]u8{
					u8((x*7 + y*2) & 255), u8((y*8) & 255),
					u8(((x + y)*4) & 255), u8(((x*8 + y*3) % 200) + 20),
				}
				for k in 0 ..< 4 { testing.expect(t, img3.pixels[o+k] == want[k], "gradient alpha byte") }
			}
		}
		image_destroy(&img3)
	}
}

@(private)
test_near_lossy :: proc(t: ^testing.T, got, want: []u8, w, h: u32, alpha_checker: bool, ry: int) {
	testing.expect(t, len(got) == int(w*h*4), "lossy size")
	sum, maxd := u64(0), 0
	for y in 0 ..< int(h) {
		for x in 0 ..< int(w) {
			o := (y*int(w) + x) * 4
			wri := x*7 + y*ry
			if wri > 255 { wri = 255 }
			wr := u8(wri)
			wg := u8(y * 8)
			wb := u8((x + y) * 4)
			for k in 0 ..< 3 {
				wv := k == 0 ? wr : (k == 1 ? wg : wb)
				d := abs(int(got[o+k]) - int(wv))
				sum += u64(d)
				if d > maxd { maxd = d }
			}
			if alpha_checker {
				wa := u8(128 if (x + y) % 2 == 0 else 255)
				testing.expectf(t, got[o+3] == wa, "alpha byte %d,%d got %d want %d", x, y, got[o+3], wa)
			} else {
				testing.expect_value(t, got[o+3], u8(255))
			}
		}
	}
	testing.expectf(t, maxd <= 45, "lossy max diff %d", maxd)
	testing.expectf(t, f64(sum)/f64(int(w*h*3)) <= 10.0, "lossy mean diff too high")
	_ = want
}

@(test)
test_lossy_and_alpha_fixtures :: proc(t: ^testing.T) {
	alloc := context.allocator
	fx := test_hex_bytes(FIXTURE_G16_HEX, alloc)
	defer delete(fx, alloc)
	info, perr := probe(fx)
	testing.expect(t, perr == .None && info.kind == .Lossy && info.width == 16 && info.height == 16 && !info.has_alpha)
	img, derr := decode_rgba(fx, {}, alloc)
	testing.expect_value(t, derr, Error.None)
	if derr == .None {
		test_near_lossy(t, img.pixels, nil, 16, 16, false, 3)
		image_destroy(&img)
	}
	// decode_rgba_into and Buffer_Too_Small.
	dst: [16*16*4]u8
	info2, ierr := decode_rgba_into(dst[:], fx)
	testing.expect(t, ierr == .None && info2.kind == .Lossy)
	test_near_lossy(t, dst[:], nil, 16, 16, false, 3)
	short: [16*16*4 - 1]u8
	_, serr := decode_rgba_into(short[:], fx)
	testing.expect_value(t, serr, Error.Buffer_Too_Small)
	// Extended VP8X+ALPH lossless-compressed alpha fixture.
	af := test_hex_bytes(FIXTURE_ALPHA_HEX, alloc)
	defer delete(af, alloc)
	ainfo, aperr := probe(af)
	testing.expect(t, aperr == .None && ainfo.kind == .Extended && ainfo.has_alpha && !ainfo.has_animation && ainfo.width == 32 && ainfo.height == 32)
	aimg, aderr := decode_rgba(af, {}, alloc)
	testing.expect_value(t, aderr, Error.None)
	if aderr == .None {
		sum, maxd := u64(0), 0
		for y in 0 ..< 32 {
			for x in 0 ..< 32 {
				o := (y*32 + x) * 4
				want_a := u8(128 if (x + y) % 2 == 0 else 255)
				testing.expect(t, aimg.pixels[o+3] == want_a, "extended alpha")
				wr2 := x*7 + y*2
				if wr2 > 255 { wr2 = 255 }
				want := [3]u8{u8(wr2), u8((y*8) & 255), u8(((x + y)*4) & 255)}
				for k in 0 ..< 3 {
					d := abs(int(aimg.pixels[o+k]) - int(want[k]))
					sum += u64(d)
					if d > maxd { maxd = d }
				}
			}
		}
		testing.expectf(t, maxd <= 45, "alpha fixture max diff %d", maxd)
		testing.expectf(t, f64(sum)/f64(32*32*3) <= 10.0, "alpha fixture mean diff")
		image_destroy(&aimg)
	}
}

@(private)
test_put_le :: proc(dst: []u8, off: int, v: u32, n: int) {
	for i in 0 ..< n { dst[off + i] = u8(v >> uint(i*8)) }
}

@(private)
test_write_chunk :: proc(dst: []u8, off: ^int, tag: string, payload: []u8) {
	copy(dst[off^:off^+4], transmute([]u8)tag)
	test_put_le(dst, off^+4, u32(len(payload)), 4)
	if len(payload) > 0 { copy(dst[off^+8:off^+8+len(payload)], payload) }
	off^ += 8 + len(payload)
	if (len(payload) & 1) == 1 {
		dst[off^] = 0
		off^ += 1
	}
}

@(private, require_results)
test_build_alph_webp :: proc(vp8: []u8, w, h: u32, filter: u8, allocator: runtime.Allocator) -> []u8 {
	n := int(w*h)
	filt := make([]u8, n, allocator)
	defer delete(filt, allocator)
	for y in 0 ..< int(h) {
		for x in 0 ..< int(w) {
			pred := 0
			if filter == 1 {
				if y == 0 { pred = x == 0 ? 0 : int((u8((x-1)*13 + y*7))) } else {
					pred = x == 0 ? int(u8(x*13 + (y-1)*7)) : int(u8((x-1)*13 + y*7))
				}
			} else if filter == 2 {
				if y == 0 { pred = x == 0 ? 0 : int(u8((x-1)*13)) } else { pred = int(u8(x*13 + (y-1)*7)) }
			} else if filter == 3 {
				if y == 0 { pred = x == 0 ? 0 : int(u8((x-1)*13)) } else if x == 0 {
					pred = int(u8((y-1)*7))
				} else {
					pred = int(u8((x-1)*13 + y*7)) + int(u8(x*13 + (y-1)*7)) - int(u8((x-1)*13 + (y-1)*7))
					if pred < 0 { pred = 0 } else if pred > 255 { pred = 255 }
				}
			}
			alpha := int(u8(x*13 + y*7))
			filt[y*int(w) + x] = u8((alpha - pred) & 255)
		}
	}
	alph_payload := make([]u8, 1 + n, allocator)
	defer delete(alph_payload, allocator)
	alph_payload[0] = filter << 2
	copy(alph_payload[1:], filt)
	vp8x: [10]u8
	vp8x[0] = 0x10
	test_put_le(vp8x[:], 4, w - 1, 3)
	test_put_le(vp8x[:], 7, h - 1, 3)
	total := 12 + 8 + 10 + 8 + len(alph_payload) + ((len(alph_payload) & 1)) + 8 + len(vp8) + (len(vp8) & 1)
	out := make([]u8, total, allocator)
	copy(out[0:4], transmute([]u8)string("RIFF"))
	test_put_le(out, 4, u32(total - 8), 4)
	copy(out[8:12], transmute([]u8)string("WEBP"))
	off := 12
	test_write_chunk(out, &off, "VP8X", vp8x[:])
	test_write_chunk(out, &off, "ALPH", alph_payload)
	test_write_chunk(out, &off, "VP8 ", vp8)
	return out
}

@(test)
test_alpha_filters_raw :: proc(t: ^testing.T) {
	alloc := context.allocator
	vp8_fixture := test_hex_bytes(FIXTURE_G16_HEX, alloc)
	defer delete(vp8_fixture, alloc)
	vp8 := vp8_fixture[20:20 + 54]
	for fi in 0 ..< 4 {
		filter := u8(fi)
		webp := test_build_alph_webp(vp8, 16, 16, filter, alloc)
		defer delete(webp, alloc)
		img, err := decode_rgba(webp, {}, alloc)
		testing.expectf(t, err == .None, "raw alpha filter %d decode: %v", filter, err)
		if err == .None {
			for y in 0 ..< 16 {
				for x in 0 ..< 16 {
					want := u8(x*13 + y*7)
					got := img.pixels[(y*16 + x)*4 + 3]
					testing.expectf(t, got == want, "filter %d alpha %d,%d got %d want %d", filter, x, y, got, want)
				}
			}
			image_destroy(&img)
		}
	}
}

@(test)
test_probe_zero_alloc_and_bomb_ceiling :: proc(t: ^testing.T) {
	alloc := context.allocator
	fx := test_hex_bytes(FIXTURE_VP8L_HEX, alloc)
	defer delete(fx, alloc)
	old := context.allocator
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, old)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)
	info, perr := probe(fx)
	testing.expect(t, perr == .None && info.width == 32 && info.height == 32 && len(track.allocation_map) == 0)
	// 16384x16384 VP8L header with a tiny payload: probe is O(1), decode rejects
	// under the caller's smaller ceiling without allocating pixel storage.
	bomb := [26]u8{
		'R', 'I', 'F', 'F', 0x12, 0, 0, 0, 'W', 'E', 'B', 'P',
		'V', 'P', '8', 'L', 5, 0, 0, 0, 0x2f, 0xff, 0xff, 0xff, 0x0f, 0,
	}
	binfo, berr := probe(bomb[:])
	testing.expect(t, berr == .None && binfo.width == 16384 && binfo.height == 16384)
	_, derr := decode_rgba(bomb[:], Decode_Options{max_width = 1024, max_height = 1024}, context.allocator)
	testing.expect_value(t, derr, Error.Dimensions_Too_Large)
	context.allocator = old
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
	// Small ceiling on valid lossy fixture.
	g16 := test_hex_bytes(FIXTURE_G16_HEX, alloc)
	defer delete(g16, alloc)
	_, gerr := decode_rgba(g16, Decode_Options{max_width = 15}, alloc)
	testing.expect_value(t, gerr, Error.Dimensions_Too_Large)
	// Encoder input validation.
	_, e1 := encode_lossless_rgba(nil, 0, 1, DEFAULT_ENCODE_OPTIONS, alloc)
	testing.expect_value(t, e1, Error.Invalid_Dimensions)
	shortpx := make([]u8, 3, alloc)
	defer delete(shortpx, alloc)
	_, e2 := encode_lossless_rgba(shortpx, 1, 1, DEFAULT_ENCODE_OPTIONS, alloc)
	testing.expect_value(t, e2, Error.Buffer_Too_Small)
	_, e3 := encode_lossless_rgba(nil, 16385, 1, DEFAULT_ENCODE_OPTIONS, alloc)
	testing.expect_value(t, e3, Error.Dimensions_Too_Large)
}

@(test)
test_corrupt_truncated_fuzz_sweep :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	fix_names := [3]string{FIXTURE_VP8L_HEX, FIXTURE_G16_HEX, FIXTURE_ALPHA_HEX}
	fixtures: [3][]u8
	for h, i in fix_names { fixtures[i] = test_hex_bytes(h, alloc) }
	opts := Decode_Options{max_width = 64, max_height = 64}
	// Deterministic truncation sweep over every prefix length.
	for f in fixtures {
		for n in 0 ..= len(f) {
			_, _ = probe(f[:n])
			img, err := decode_rgba(f[:n], opts, alloc)
			if err == .None { image_destroy(&img) }
		}
	}
	// Mutated fuzz sweep (never panics, never leaks).
	buf: [256]u8
	state: u32 = 0x9e3779b9
	for iter in 0 ..< 300 {
		base := fixtures[iter % 3]
		state = state * 1664525 + 1013904223
		cut := int(state % u32(len(base) + 1))
		copy(buf[:cut], base[:cut])
		mut := iter % 7 == 0 ? 1 + (iter / 7) % 5 : 1 + int(state % 4)
		for _ in 0 ..< mut {
			if cut == 0 { break }
			state = state * 1664525 + 1013904223
			pos := int(state % u32(cut))
			state = state * 1664525 + 1013904223
			buf[pos] = buf[pos] ~ u8(state >> 24)
		}
		_, _ = probe(buf[:cut])
		img, err := decode_rgba(buf[:cut], opts, alloc)
		if err == .None { image_destroy(&img) }
	}
	for f in fixtures { delete(f, alloc) }
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
test_probe_metadata_borrow_and_animation :: proc(t: ^testing.T) {
	alloc := context.allocator
	fx := test_hex_bytes(FIXTURE_VP8L_HEX, alloc)
	defer delete(fx, alloc)
	vp8l_payload := fx[20:20 + 63]
	vp8x: [10]u8
	vp8x[0] = 0x20 // ICC flag
	test_put_le(vp8x[:], 4, 31, 3)
	test_put_le(vp8x[:], 7, 31, 3)
	iccp_payload := [4]u8{'i', 'c', 'c', 'p'}
	exif_payload := [3]u8{1, 2, 3}
	xmp_payload := [2]u8{4, 5}
	buf: [256]u8
	off := 0
	copy(buf[0:4], transmute([]u8)string("RIFF"))
	copy(buf[8:12], transmute([]u8)string("WEBP"))
	off = 12
	test_write_chunk(buf[:], &off, "VP8X", vp8x[:])
	iccp_off := off + 8
	test_write_chunk(buf[:], &off, "ICCP", iccp_payload[:])
	test_write_chunk(buf[:], &off, "VP8L", vp8l_payload)
	exif_off := off + 8
	test_write_chunk(buf[:], &off, "EXIF", exif_payload[:])
	xmp_off := off + 8
	test_write_chunk(buf[:], &off, "XMP ", xmp_payload[:])
	test_put_le(buf[:], 4, u32(off - 8), 4)
	info, err := probe(buf[:off])
	testing.expect(t, err == .None && info.kind == .Extended && info.width == 32 && info.height == 32)
	testing.expect(t, len(info.iccp) == 4 && len(info.exif) == 3 && len(info.xmp) == 2)
	testing.expect(t, &info.iccp[0] == &buf[iccp_off], "iccp borrows input")
	testing.expect(t, &info.exif[0] == &buf[exif_off], "exif borrows input")
	testing.expect(t, &info.xmp[0] == &buf[xmp_off], "xmp borrows input")
	anim := [30]u8{
		'R', 'I', 'F', 'F', 0x16, 0, 0, 0, 'W', 'E', 'B', 'P',
		'V', 'P', '8', 'X', 10, 0, 0, 0, 0x02, 0, 0, 0,
		0, 0, 0, 0, 0, 0,
	}
	ainfo, aerr := probe(anim[:])
	testing.expect(t, aerr == .None && ainfo.kind == .Extended && ainfo.has_animation && ainfo.width == 1 && ainfo.height == 1)
	_, derr := decode_rgba(anim[:], {}, alloc)
	testing.expect_value(t, derr, Error.Unsupported_Feature)
}
