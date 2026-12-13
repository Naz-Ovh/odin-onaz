package main

import "core:testing"

@(test)
test_encode_ppm_bytes :: proc(t: ^testing.T) {
	pixels := []u32{
		0xffff0000, 0xff00ff00, 0xdeadbeef,
		0xff0000ff, 0x00000000, 0xdeadbeef,
	}
	data, ok := encode_ppm(pixels, 2, 2, 3)
	testing.expect(t, ok)
	defer delete(data)
	want := "P6\n2 2\n255\n"
	testing.expect(t, len(data) == len(want) + 12)
	testing.expect(t, string(data[:len(want)]) == want)
	body := data[len(want):]
	// Row 0: red, green. Row 1: blue, transparent black.
	testing.expect(t, body[0] == 255 && body[1] == 0 && body[2] == 0)
	testing.expect(t, body[3] == 0 && body[4] == 255 && body[5] == 0)
	testing.expect(t, body[6] == 0 && body[7] == 0 && body[8] == 255)
	testing.expect(t, body[9] == 0 && body[10] == 0 && body[11] == 0)
}

@(test)
test_encode_bmp_header_and_rows :: proc(t: ^testing.T) {
	pixels := []u32{0xffff0000, 0xff0000ff}
	data, ok := encode_bmp(pixels, 2, 1, 2)
	testing.expect(t, ok)
	defer delete(data)
	testing.expect(t, len(data) == 54 + 8) // one row padded to 8 bytes
	testing.expect(t, data[0] == 'B' && data[1] == 'M')
	// Only row: BGR of the red pixel, then the blue pixel, then pad.
	testing.expect(t, data[54] == 0 && data[55] == 0 && data[56] == 255)
	testing.expect(t, data[57] == 255 && data[58] == 0 && data[59] == 0)
	testing.expect(t, data[60] == 0 && data[61] == 0)
}

@(test)
test_encode_snapshot_suffix_and_bad_shape :: proc(t: ^testing.T) {
	pixels := []u32{0xffffffff}
	ppm_data, ok1 := encode_snapshot("/tmp/x.ppm", pixels, 1, 1, 1)
	testing.expect(t, ok1)
	defer delete(ppm_data)
	testing.expect(t, ppm_data[0] == 'P' && ppm_data[1] == '6')
	bmp_data, ok2 := encode_snapshot("/tmp/x.bmp", pixels, 1, 1, 1)
	testing.expect(t, ok2)
	defer delete(bmp_data)
	testing.expect(t, bmp_data[0] == 'B' && bmp_data[1] == 'M')
	_, ok3 := encode_ppm(pixels, 0, 1, 1)
	testing.expect(t, !ok3)
	_, ok4 := encode_ppm(pixels, 2, 1, 1)
	testing.expect(t, !ok4)
}
