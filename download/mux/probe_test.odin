package mux

import "core:testing"

make_ebml_doc :: proc(doc_type: string, allocator := context.allocator) -> (doc: [dynamic]byte, err: Error) {
	inner, ierr := make([dynamic]byte, 0, 16, allocator)
	if ierr != nil {
		return {}, ierr
	}
	defer delete(inner)
	if werr := ebml_put_string(&inner, DOC_TYPE, doc_type); werr != nil {
		return {}, werr
	}
	outer, oerr := make([dynamic]byte, 0, 32, allocator)
	if oerr != nil {
		return {}, oerr
	}
	if werr := ebml_binary(&outer, EBML, inner[:]); werr != nil {
		delete(outer)
		return {}, werr
	}
	return outer, nil
}

@(test)
test_sniffs_containers :: proc(t: ^testing.T) {
	mp4_head := []byte{0, 0, 0, 0x20, 'f', 't', 'y', 'p', 'i', 's', 'o', 'm'}
	testing.expect_value(t, sniff_format(mp4_head), Format.Mp4)
	ts_head, aerr := make([]byte, 400, context.allocator)
	testing.expect(t, aerr == nil, "ts alloc failed")
	if aerr != nil {
		return
	}
	defer delete(ts_head, context.allocator)
	ts_head[0] = 0x47
	ts_head[188] = 0x47
	testing.expect_value(t, sniff_format(ts_head), Format.MpegTs)
	webm, werr := make_ebml_doc("webm", context.allocator)
	testing.expect(t, werr == nil, "webm build failed")
	if werr == nil {
		testing.expect_value(t, sniff_format(webm[:]), Format.Matroska)
		delete(webm)
	}
	matroska, merr := make_ebml_doc("matroska", context.allocator)
	testing.expect(t, merr == nil, "matroska build failed")
	if merr == nil {
		testing.expect_value(t, sniff_format(matroska[:]), Format.Matroska)
		delete(matroska)
	}
	other, oerr := make_ebml_doc("other", context.allocator)
	testing.expect(t, oerr == nil, "other build failed")
	if oerr == nil {
		testing.expect_value(t, sniff_format(other[:]), Format.Unknown)
		delete(other)
	}
	testing.expect_value(t, sniff_format([]byte{0x1a, 0x45, 0xdf, 0xa3, 0}), Format.Unknown)
	frame, ferr := make_adts_frame(20, context.allocator)
	testing.expect(t, ferr == nil, "adts frame failed")
	if ferr == nil {
		testing.expect_value(t, sniff_format(frame[:]), Format.Adts)
		delete(frame)
	}
	hello := []byte{'h', 'e', 'l', 'l', 'o', ' ', 'w', 'o', 'r', 'l', 'd'}
	testing.expect_value(t, sniff_format(hello), Format.Unknown)
}

@(test)
test_probe_malformed_heads :: proc(t: ^testing.T) {
	testing.expect_value(t, sniff_format([]byte{}), Format.Unknown)
	testing.expect_value(t, sniff_format([]byte{0, 0, 0}), Format.Unknown)
	testing.expect_value(t, sniff_format([]byte{0xff, 0xf1, 0x50}), Format.Unknown)
	oversized_id3 := []byte{'I', 'D', '3', 4, 0, 0, 0x7f, 0x7f, 0x7f, 0x7f}
	testing.expect_value(t, sniff_format(oversized_id3), Format.Unknown)
	testing.expect_value(t, sniff_format([]byte{0x1a, 0x45, 0xdf, 0xa3}), Format.Unknown)
	testing.expect_value(t, sniff_format([]byte{0x47}), Format.MpegTs)
}