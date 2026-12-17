package mux

import "core:os"
import "core:testing"

expect_write_ok :: proc(t: ^testing.T, err: Error) {
	testing.expect(t, err == nil, "ebml write failed")
}

@(test)
test_vints_round_trip :: proc(t: ^testing.T) {
	values := [9]u64{0, 1, 126, 127, 128, 16382, 16383, 1 << 20, (1 << 56) - 2}
	for n in values {
		out, aerr := make([dynamic]byte, 0, 8, context.allocator)
		testing.expect(t, aerr == nil, "alloc failed")
		if aerr != nil {
			return
		}
		expect_write_ok(t, ebml_put_size(&out, n))
		field_len, size_err := ebml_size_len(n)
		testing.expect(t, size_err == nil, "size_len failed")
		testing.expect_value(t, len(out), field_len)
		value, value_len, unknown, ok := ebml_vint(out[:])
		testing.expect(t, ok, "vint failed")
		testing.expect_value(t, value, n)
		testing.expect_value(t, value_len, len(out))
		testing.expect(t, !unknown, "expected known size")
		delete(out)
	}
	single, single_len, single_unknown, single_ok := ebml_vint([]byte{0xff})
	testing.expect(t, single_ok && single == 127 && single_len == 1 && single_unknown, "unknown vint mismatch")
	wide_bytes := []byte{0x01, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff}
	_, _, wide_unknown, wide_ok := ebml_vint(wide_bytes)
	testing.expect(t, wide_ok && wide_unknown, "wide unknown vint mismatch")
	out, aerr := make([dynamic]byte, 0, 8, context.allocator)
	testing.expect(t, aerr == nil, "alloc failed")
	if aerr != nil {
		return
	}
	defer delete(out)
	expect_write_ok(t, ebml_put_size_len(&out, 5, 8))
	test_expect_bytes(t, out[:], []byte{1, 0, 0, 0, 0, 0, 0, 5}, "fixed size mismatch")
}

@(test)
test_ids_and_values :: proc(t: ^testing.T) {
	out, aerr := make([dynamic]byte, 0, 64, context.allocator)
	testing.expect(t, aerr == nil, "alloc failed")
	if aerr != nil {
		return
	}
	defer delete(out)
	expect_write_ok(t, ebml_put_uint(&out, TIMESTAMP_SCALE, 1_000_000))
	expect_write_ok(t, ebml_put_int(&out, REFERENCE_BLOCK, -33))
	expect_write_ok(t, ebml_put_float(&out, DURATION, 1234.5))
	expect_write_ok(t, ebml_put_string(&out, CODEC_ID, "V_VP9"))
	inner, ierr := make([dynamic]byte, 0, 16, context.allocator)
	testing.expect(t, ierr == nil, "inner alloc failed")
	if ierr != nil {
		return
	}
	expect_write_ok(t, ebml_put_uint(&inner, PIXEL_WIDTH, 640))
	expect_write_ok(t, ebml_binary(&out, VIDEO, inner[:]))
	delete(inner)
	expect_write_ok(t, ebml_put_uint(&out, TRACK_TYPE, 0))
	elements, cerr := ebml_children(out[:], context.allocator)
	testing.expect(t, cerr == nil, "children failed")
	if cerr != nil {
		return
	}
	defer delete(elements)
	testing.expect_value(t, len(elements), 6)
	if len(elements) != 6 {
		return
	}
	testing.expect_value(t, elements[0].id, u32(TIMESTAMP_SCALE))
	testing.expect_value(t, len(elements[0].raw), 7)
	testing.expect_value(t, ebml_uint(elements[0].body), u64(1_000_000))
	testing.expect_value(t, ebml_int(elements[1].body), i64(-33))
	testing.expect_value(t, len(elements[1].body), 1)
	float_value, float_ok := ebml_float(elements[2].body)
	testing.expect(t, float_ok, "float failed")
	testing.expect_value(t, float_value, 1234.5)
	testing.expect_value(t, ebml_string_view(elements[3].body), "V_VP9")
	video_elements, verr := ebml_children(elements[4].body, context.allocator)
	testing.expect(t, verr == nil, "video children failed")
	if verr == nil {
		defer delete(video_elements)
		width_body, found := ebml_find(video_elements[:], PIXEL_WIDTH)
		testing.expect(t, found, "pixel width missing")
		testing.expect_value(t, ebml_uint(width_body), u64(640))
	}
	test_expect_bytes(t, elements[5].body, []byte{0}, "zero uint mismatch")
	element_total, element_err := ebml_element_len(CLUSTER, 200)
	testing.expect(t, element_err == nil, "element_len failed")
	testing.expect_value(t, element_total, u64(206))
}

@(test)
test_ebml_malformed_inputs :: proc(t: ^testing.T) {
	_, _, _, empty_ok := ebml_vint([]byte{})
	testing.expect(t, !empty_ok, "empty vint accepted")
	_, _, _, zero_ok := ebml_vint([]byte{0x00, 0x80})
	testing.expect(t, !zero_ok, "zero vint accepted")
	_, _, _, short_ok := ebml_vint([]byte{0x01, 0xff})
	testing.expect(t, !short_ok, "truncated vint accepted")
	_, _, long_id_ok := ebml_element_id([]byte{0x01, 0, 0, 0, 0})
	testing.expect(t, !long_id_ok, "overlong element id accepted")
	_, _, empty_id_ok := ebml_element_id([]byte{})
	testing.expect(t, !empty_id_ok, "empty element id accepted")
	bad_id_elements, bad_id_err := ebml_children([]byte{0x00, 0x80}, context.allocator)
	testing.expect(t, bad_id_err == Mux_Error.Bad_Ebml_Id, "expected bad element id")
	testing.expect_value(t, len(bad_id_elements), 0)
	overrun, oerr := make([dynamic]byte, 0, 8, context.allocator)
	testing.expect(t, oerr == nil, "alloc failed")
	if oerr != nil {
		return
	}
	defer delete(overrun)
	expect_write_ok(t, safe_append(&overrun, byte(0xe7)))
	expect_write_ok(t, ebml_put_size_len(&overrun, 1000, 2))
	expect_write_ok(t, safe_append(&overrun, byte(1)))
	_, overrun_err := ebml_children(overrun[:], context.allocator)
	testing.expect(t, overrun_err == Mux_Error.Element_Overruns_Parent, "expected element overrun")
	_, float_ok := ebml_float([]byte{1, 2})
	testing.expect(t, !float_ok, "bad float length accepted")
	float_zero, float_zero_ok := ebml_float([]byte{})
	testing.expect(t, float_zero_ok && float_zero == 0, "empty float mismatch")
	testing.expect_value(t, ebml_int([]byte{}), i64(0))
	testing.expect_value(t, ebml_int([]byte{1, 2, 3, 4, 5, 6, 7, 8, 9}), i64(0))
	_, huge_err := ebml_element_len(CLUSTER, max(u64))
	testing.expect(t, huge_err != nil, "overflowing element length accepted")
}

@(test)
test_ebml_oversized_size_for_field :: proc(t: ^testing.T) {
	out, aerr := make([dynamic]byte, 0, 16, context.allocator)
	testing.expect(t, aerr == nil, "alloc failed")
	if aerr != nil {
		return
	}
	defer delete(out)
	// 127 is the all-ones (unknown size) value for a 1-byte field.
	testing.expect(t, ebml_put_size_len(&out, 127, 1) == Mux_Error.Does_Not_Fit, "oversized 1-byte size accepted")
	testing.expect_value(t, len(out), 0)
	testing.expect(t, ebml_put_size_len(&out, 16383, 2) == Mux_Error.Does_Not_Fit, "oversized 2-byte size accepted")
	testing.expect_value(t, len(out), 0)
	testing.expect(t, ebml_put_size_len(&out, 100, 0) == Mux_Error.Does_Not_Fit, "zero field length accepted")
	testing.expect(t, ebml_put_size_len(&out, 100, 9) == Mux_Error.Does_Not_Fit, "9-byte field length accepted")
	testing.expect(t, ebml_put_size_len(&out, 100, -1) == Mux_Error.Does_Not_Fit, "negative field length accepted")
	testing.expect_value(t, len(out), 0)
	// The largest encodable sizes still work.
	testing.expect(t, ebml_put_size_len(&out, 126, 1) == nil, "max 1-byte size rejected")
	testing.expect_value(t, len(out), 1)
	_, size_err := ebml_size_len((u64(1) << 56) - 1)
	testing.expect(t, size_err == Mux_Error.Does_Not_Fit, "unencodable size accepted by size_len")
	field_len, field_err := ebml_size_len((u64(1) << 56) - 2)
	testing.expect(t, field_err == nil && field_len == 8, "max encodable size rejected by size_len")
	testing.expect(t, ebml_put_size(&out, (u64(1) << 56) - 1) == Mux_Error.Does_Not_Fit, "unencodable put_size accepted")
	testing.expect_value(t, len(out), 1)
	testing.expect(t, ebml_put_size(&out, (u64(1) << 56) - 2) == nil, "max encodable put_size rejected")
	testing.expect_value(t, len(out), 9)
}

@(test)
test_ebml_overflowing_size_sum :: proc(t: ^testing.T) {
	zero_result, max_err := ebml_element_len(CLUSTER, max(u64))
	testing.expect(t, max_err != nil, "overflowing element total accepted")
	testing.expect_value(t, zero_result, u64(0))
	_, unencodable_err := ebml_element_len(CLUSTER, (u64(1) << 56) - 1)
	testing.expect(t, unencodable_err != nil, "unencodable element body accepted")
	valid_total, valid_err := ebml_element_len(CLUSTER, 200)
	testing.expect(t, valid_err == nil, "valid element total rejected")
	testing.expect_value(t, valid_total, u64(206))
}

@(test)
test_ebml_stream_header_and_malformed_stream :: proc(t: ^testing.T) {
	dir, dir_ok := test_temp_dir(t, "fdm-mux-ebml-")
	if !dir_ok {
		return
	}
	defer delete(dir, context.allocator)
	defer _ = os.remove_all(dir)
	data, aerr := make([dynamic]byte, 0, 32, context.allocator)
	testing.expect(t, aerr == nil, "alloc failed")
	if aerr != nil {
		return
	}
	defer delete(data)
	expect_write_ok(t, ebml_put_uint(&data, TIMESTAMP_SCALE, 1_000_000))
	path := test_join_path(t, dir, "stream.bin")
	if len(path) == 0 {
		return
	}
	defer delete(path, context.allocator)
	testing.expect(t, test_write_file(t, path, data[:]), "write stream file failed")
	input, ierr := input_file(path, context.allocator)
	testing.expect(t, ierr == nil, "input file failed")
	if ierr != nil {
		return
	}
	defer input_free(input, context.allocator)
	reader, rerr := concat_reader_open(input, context.allocator)
	testing.expect(t, rerr == nil, "reader failed")
	if rerr != nil {
		return
	}
	stream := ebml_stream_new(reader, u64(len(data)))
	defer ebml_stream_close(&stream)
	header, has_header, herr := ebml_stream_header(&stream)
	testing.expect(t, herr == nil && has_header, "stream header failed")
	testing.expect_value(t, header.id, u32(TIMESTAMP_SCALE))
	testing.expect_value(t, header.start, u64(0))
	testing.expect_value(t, header.body_pos, u64(4))
	size_value := header.size
	testing.expect(t, size_value != nil, "known size expected")
	if size_value != nil {
		testing.expect_value(t, size_value.(u64), u64(3))
	}
	body, berr := ebml_stream_read_vec(&stream, 3, context.allocator)
	testing.expect(t, berr == nil, "stream body failed")
	if berr == nil {
		testing.expect_value(t, ebml_uint(body), u64(1_000_000))
		delete(body, context.allocator)
	}
	_, has_next, nerr := ebml_stream_header(&stream)
	testing.expect(t, nerr == nil && !has_next, "expected end of stream")
	_, too_big_err := ebml_stream_read_vec(&stream, 100, context.allocator)
	testing.expect(t, too_big_err == Mux_Error.Element_Overruns_Input, "expected read_vec overrun")
	// A malformed stream: a zero first byte is a bad element ID.
	testing.expect(t, test_write_file(t, path, []byte{0x00, 0x80}), "rewrite stream failed")
	bad_reader, brerr := concat_reader_open(input, context.allocator)
	testing.expect(t, brerr == nil, "bad reader failed")
	if brerr != nil {
		return
	}
	bad_stream := ebml_stream_new(bad_reader, 2)
	defer ebml_stream_close(&bad_stream)
	_, _, bad_herr := ebml_stream_header(&bad_stream)
	testing.expect(t, bad_herr == Mux_Error.Bad_Ebml_Id, "expected bad stream element id")
}