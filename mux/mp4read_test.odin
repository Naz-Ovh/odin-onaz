package mux

import "core:os"
import "core:testing"

test_box_begin :: proc(t: ^testing.T, out: ^[dynamic]byte, kind: [4]byte) -> int {
	start, err := box_begin(out, kind)
	expect_write_ok(t, err)
	return start
}

test_box_begin_full :: proc(t: ^testing.T, out: ^[dynamic]byte, kind: [4]byte, version: u8, flags: u32) -> int {
	start, err := box_begin_full(out, kind, version, flags)
	expect_write_ok(t, err)
	return start
}

test_box_end :: proc(t: ^testing.T, out: ^[dynamic]byte, start: int) {
	expect_write_ok(t, box_end(out, start))
}

test_find_bytes :: proc(haystack: []byte, needle: []byte) -> int {
	if len(needle) == 0 || len(haystack) < len(needle) {
		return -1
	}
	for i in 0 ..= len(haystack) - len(needle) {
		matched := true
		for j in 0 ..< len(needle) {
			if haystack[i + j] != needle[j] {
				matched = false
				break
			}
		}
		if matched {
			return i
		}
	}
	return -1
}

patch_u32_be :: proc(data: []byte, at: int, value: u32) {
	data[at] = byte(value >> 24)
	data[at + 1] = byte(value >> 16)
	data[at + 2] = byte(value >> 8)
	data[at + 3] = byte(value)
}

// A minimal fragmented file: init (moov with one video trak + trex)
// and two fragments, the second with a tfdt gap.
test_fragmented_mp4 :: proc(t: ^testing.T, allocator := context.allocator) -> [dynamic]byte {
	out, aerr := make([dynamic]byte, 0, 1024, allocator)
	testing.expect(t, aerr == nil, "alloc failed")
	if aerr != nil {
		return {}
	}
	ftyp_start := test_box_begin(t, &out, make_fourcc('f', 't', 'y', 'p'))
	expect_write_ok(t, safe_append_slice(&out, []byte{'i', 's', 'o', '5', 0, 0, 0, 0, 'i', 's', 'o', '5'}))
	test_box_end(t, &out, ftyp_start)
	moov_start := test_box_begin(t, &out, make_fourcc('m', 'o', 'o', 'v'))
	mvhd_start := test_box_begin_full(t, &out, make_fourcc('m', 'v', 'h', 'd'), 0, 0)
	expect_write_ok(t, put_u32_be(&out, 0))
	expect_write_ok(t, put_u32_be(&out, 0))
	expect_write_ok(t, put_u32_be(&out, 1000))
	expect_write_ok(t, put_u32_be(&out, 0))
	expect_write_ok(t, append_zeros(&out, 80))
	test_box_end(t, &out, mvhd_start)
	trak_start := test_box_begin(t, &out, make_fourcc('t', 'r', 'a', 'k'))
	tkhd_start := test_box_begin_full(t, &out, make_fourcc('t', 'k', 'h', 'd'), 0, 3)
	expect_write_ok(t, put_u32_be(&out, 0))
	expect_write_ok(t, put_u32_be(&out, 0))
	expect_write_ok(t, put_u32_be(&out, 1))
	expect_write_ok(t, put_u32_be(&out, 0))
	expect_write_ok(t, put_u32_be(&out, 0))
	expect_write_ok(t, append_zeros(&out, 52))
	expect_write_ok(t, put_u32_be(&out, 320 << 16))
	expect_write_ok(t, put_u32_be(&out, 240 << 16))
	test_box_end(t, &out, tkhd_start)
	mdia_start := test_box_begin(t, &out, make_fourcc('m', 'd', 'i', 'a'))
	mdhd_start := test_box_begin_full(t, &out, make_fourcc('m', 'd', 'h', 'd'), 0, 0)
	expect_write_ok(t, put_u32_be(&out, 0))
	expect_write_ok(t, put_u32_be(&out, 0))
	expect_write_ok(t, put_u32_be(&out, 90000))
	expect_write_ok(t, put_u32_be(&out, 0))
	expect_write_ok(t, put_u16_be(&out, LANGUAGE_UND))
	expect_write_ok(t, put_u16_be(&out, 0))
	test_box_end(t, &out, mdhd_start)
	hdlr_start := test_box_begin_full(t, &out, make_fourcc('h', 'd', 'l', 'r'), 0, 0)
	expect_write_ok(t, put_u32_be(&out, 0))
	expect_write_ok(t, safe_append_slice(&out, []byte{'v', 'i', 'd', 'e'}))
	expect_write_ok(t, append_zeros(&out, 13))
	test_box_end(t, &out, hdlr_start)
	minf_start := test_box_begin(t, &out, make_fourcc('m', 'i', 'n', 'f'))
	stbl_start := test_box_begin(t, &out, make_fourcc('s', 't', 'b', 'l'))
	stsd_start := test_box_begin_full(t, &out, make_fourcc('s', 't', 's', 'd'), 0, 0)
	expect_write_ok(t, put_u32_be(&out, 1))
	avc1_start := test_box_begin(t, &out, make_fourcc('a', 'v', 'c', '1'))
	expect_write_ok(t, append_zeros(&out, 78))
	test_box_end(t, &out, avc1_start)
	test_box_end(t, &out, stsd_start)
	empty_table_kinds := [3][4]byte{
		make_fourcc('s', 't', 't', 's'),
		make_fourcc('s', 't', 's', 'c'),
		make_fourcc('s', 't', 'c', 'o'),
	}
	for table_kind in empty_table_kinds {
		table_start := test_box_begin_full(t, &out, table_kind, 0, 0)
		expect_write_ok(t, put_u32_be(&out, 0))
		test_box_end(t, &out, table_start)
	}
	stsz_start := test_box_begin_full(t, &out, make_fourcc('s', 't', 's', 'z'), 0, 0)
	expect_write_ok(t, put_u32_be(&out, 0))
	expect_write_ok(t, put_u32_be(&out, 0))
	test_box_end(t, &out, stsz_start)
	test_box_end(t, &out, stbl_start)
	test_box_end(t, &out, minf_start)
	test_box_end(t, &out, mdia_start)
	test_box_end(t, &out, trak_start)
	mvex_start := test_box_begin(t, &out, make_fourcc('m', 'v', 'e', 'x'))
	trex_start := test_box_begin_full(t, &out, make_fourcc('t', 'r', 'e', 'x'), 0, 0)
	expect_write_ok(t, put_u32_be(&out, 1))
	expect_write_ok(t, put_u32_be(&out, 1))
	expect_write_ok(t, put_u32_be(&out, 3000))
	expect_write_ok(t, put_u32_be(&out, 0))
	expect_write_ok(t, put_u32_be(&out, NON_SYNC))
	test_box_end(t, &out, trex_start)
	test_box_end(t, &out, mvex_start)
	test_box_end(t, &out, moov_start)
	tfdt_values := [2]u32{1000, 1000 + 9000 + 4500}
	fragment_sizes := [2][3]u32{{10, 20, 30}, {5, 6, 7}}
	for frag_index in 0 ..< 2 {
		moof_pos := len(out)
		moof, merr := make([dynamic]byte, 0, 256, allocator)
		testing.expect(t, merr == nil, "moof alloc failed")
		if merr != nil {
			delete(out)
			return {}
		}
		moof_start := test_box_begin(t, &moof, make_fourcc('m', 'o', 'o', 'f'))
		mfhd_start := test_box_begin_full(t, &moof, make_fourcc('m', 'f', 'h', 'd'), 0, 0)
		expect_write_ok(t, put_u32_be(&moof, 1))
		test_box_end(t, &moof, mfhd_start)
		traf_start := test_box_begin(t, &moof, make_fourcc('t', 'r', 'a', 'f'))
		tfhd_start := test_box_begin_full(t, &moof, make_fourcc('t', 'f', 'h', 'd'), 0, TFHD_BASE_IS_MOOF)
		expect_write_ok(t, put_u32_be(&moof, 1))
		test_box_end(t, &moof, tfhd_start)
		tfdt_start := test_box_begin_full(t, &moof, make_fourcc('t', 'f', 'd', 't'), 1, 0)
		expect_write_ok(t, put_u64_be(&moof, u64(tfdt_values[frag_index])))
		test_box_end(t, &moof, tfdt_start)
		trun_start := test_box_begin_full(t, &moof, make_fourcc('t', 'r', 'u', 'n'), 0, TRUN_DATA_OFFSET | TRUN_FIRST_FLAGS | TRUN_SIZE)
		expect_write_ok(t, put_u32_be(&moof, 3))
		expect_write_ok(t, put_u32_be(&moof, 0))
		expect_write_ok(t, put_u32_be(&moof, 0))
		for sample_size in fragment_sizes[frag_index] {
			expect_write_ok(t, put_u32_be(&moof, sample_size))
		}
		test_box_end(t, &moof, trun_start)
		test_box_end(t, &moof, traf_start)
		test_box_end(t, &moof, moof_start)
		data_offset := u32(len(moof) + 8)
		trun_at := test_find_bytes(moof[:], []byte{'t', 'r', 'u', 'n'})
		testing.expect(t, trun_at >= 0, "trun not found")
		if trun_at >= 0 {
			patch_u32_be(moof[:], trun_at + 4 + 8, data_offset)
		}
		expect_write_ok(t, safe_append_slice(&out, moof[:]))
		delete(moof)
		total_bytes: u32 = 0
		for sample_size in fragment_sizes[frag_index] {
			total_bytes += sample_size
		}
		mdat_start := test_box_begin(t, &out, make_fourcc('m', 'd', 'a', 't'))
		for i in 0 ..< int(total_bytes) {
			expect_write_ok(t, safe_append(&out, byte(i)))
		}
		test_box_end(t, &out, mdat_start)
		testing.expect_value(t, moof_pos + int(data_offset), len(out) - int(total_bytes))
	}
	return out
}

@(test)
test_reads_fragmented_file_with_gap :: proc(t: ^testing.T) {
	dir, dir_ok := test_temp_dir(t, "fdm-mux-frag-")
	if !dir_ok {
		return
	}
	defer delete(dir, context.allocator)
	defer _ = os.remove_all(dir)
	path := test_join_path(t, dir, "frag.mp4")
	if len(path) == 0 {
		return
	}
	defer delete(path, context.allocator)
	data := test_fragmented_mp4(t, context.allocator)
	if cap(data) == 0 {
		return
	}
	defer delete(data)
	testing.expect(t, test_write_file(t, path, data[:]), "write fragmented failed")
	input, ierr := input_file(path, context.allocator)
	testing.expect(t, ierr == nil, "input failed")
	if ierr != nil {
		return
	}
	defer input_free(input, context.allocator)
	tracks, read_warnings, rerr := mp4_read(input, 0, context.allocator)
	testing.expect(t, rerr == nil, "mp4_read fragmented failed")
	testing.expect(t, !warnings_any(&read_warnings), "clean fragmented file warned")
	if rerr != nil {
		return
	}
	defer free_tracks(tracks, context.allocator)
	testing.expect_value(t, len(tracks), 1)
	if len(tracks) != 1 {
		return
	}
	track := &tracks[0]
	testing.expect_value(t, track.kind, Kind.Video)
	testing.expect_value(t, track.timescale, u32(90000))
	testing.expect_value(t, track.first_dts, i64(1000))
	testing.expect_value(t, track.codec, "avc1")
	sizes := [6]u32{10, 20, 30, 5, 6, 7}
	sync_expected := [6]bool{true, false, false, true, false, false}
	testing.expect_value(t, len(track.samples), 6)
	if len(track.samples) != 6 {
		return
	}
	for i in 0 ..< 6 {
		testing.expect_value(t, track.samples[i].size, sizes[i])
		testing.expect_value(t, track.samples[i].sync, sync_expected[i])
	}
	// 4500 ticks of gap before the second fragment go to sample 2.
	testing.expect_value(t, track.samples[2].duration, u32(7500))
	// Offsets point at the mdat payloads.
	fifth := track.samples[4]
	testing.expect(t, int(fifth.pos) < len(data), "sample pos out of data")
	if int(fifth.pos) < len(data) {
		testing.expect_value(t, data[int(fifth.pos)], byte(5))
	}
	testing.expect_value(t, track.timing.start, i64(1000))
	at_value := track.timing.at
	testing.expect(t, at_value != nil, "timing at missing")
	if at_value != nil {
		testing.expect_value(t, at_value.(f64), 1000.0 / 90000.0)
	}
}

test_fixed_stsz :: proc(t: ^testing.T, size: u32, count: u32, allocator := context.allocator) -> [dynamic]byte {
	body, aerr := make([dynamic]byte, 0, 12, allocator)
	testing.expect(t, aerr == nil, "stsz body alloc failed")
	if aerr != nil {
		return {}
	}
	expect_write_ok(t, append_zeros(&body, 4))
	expect_write_ok(t, put_u32_be(&body, size))
	expect_write_ok(t, put_u32_be(&body, count))
	return body
}

@(test)
test_a_fixed_size_count_must_fit_in_the_file :: proc(t: ^testing.T) {
	huge_body := test_fixed_stsz(t, 1000, max(u32), context.allocator)
	if cap(huge_body) == 0 {
		return
	}
	defer delete(huge_body)
	huge_boxes := []Box_View{{kind = make_fourcc('s', 't', 's', 'z'), body = huge_body[:]}}
	_, huge_err := mp4_sample_sizes(huge_boxes, 1 << 20, context.allocator)
	testing.expect(t, huge_err != nil, "oversized fixed stsz accepted")
	body := test_fixed_stsz(t, 1000, 3, context.allocator)
	if cap(body) == 0 {
		return
	}
	defer delete(body)
	boxes := []Box_View{{kind = make_fourcc('s', 't', 's', 'z'), body = body[:]}}
	sizes, serr := mp4_sample_sizes(boxes, 1 << 20, context.allocator)
	testing.expect(t, serr == nil, "fixed stsz failed")
	if serr == nil {
		defer delete(sizes)
		testing.expect_value(t, len(sizes), 3)
		for value in sizes {
			testing.expect_value(t, value, u32(1000))
		}
	}
	// A variable-size table claiming more entries than its bytes hold.
	truncated_body, terr := make([dynamic]byte, 0, 20, context.allocator)
	testing.expect(t, terr == nil, "truncated body alloc failed")
	if terr != nil {
		return
	}
	defer delete(truncated_body)
	expect_write_ok(t, append_zeros(&truncated_body, 4))
	expect_write_ok(t, put_u32_be(&truncated_body, 0))
	expect_write_ok(t, put_u32_be(&truncated_body, 5))
	expect_write_ok(t, put_u32_be(&truncated_body, 7))
	expect_write_ok(t, put_u32_be(&truncated_body, 8))
	truncated_boxes := []Box_View{{kind = make_fourcc('s', 't', 's', 'z'), body = truncated_body[:]}}
	_, trunc_err := mp4_sample_sizes(truncated_boxes, 1 << 20, context.allocator)
	testing.expect(t, trunc_err == Mux_Error.Truncated, "expected truncated stsz")
}

// A progressive file whose tables disagree: stsz says 3 samples, stts
// and ctts claim 5 (capped), stss lists sample 99 (ignored), and
// stsc/stco cover only the first sample.
test_progressive_mp4 :: proc(t: ^testing.T, entry_kind: [4]byte, allocator := context.allocator) -> [dynamic]byte {
	out, aerr := make([dynamic]byte, 0, 1024, allocator)
	testing.expect(t, aerr == nil, "alloc failed")
	if aerr != nil {
		return {}
	}
	ftyp_start := test_box_begin(t, &out, make_fourcc('f', 't', 'y', 'p'))
	expect_write_ok(t, safe_append_slice(&out, []byte{'i', 's', 'o', 'm', 0, 0, 0, 0}))
	test_box_end(t, &out, ftyp_start)
	moov_start := test_box_begin(t, &out, make_fourcc('m', 'o', 'o', 'v'))
	mvhd_start := test_box_begin_full(t, &out, make_fourcc('m', 'v', 'h', 'd'), 0, 0)
	expect_write_ok(t, put_u32_be(&out, 0))
	expect_write_ok(t, put_u32_be(&out, 0))
	expect_write_ok(t, put_u32_be(&out, 1000))
	expect_write_ok(t, put_u32_be(&out, 0))
	expect_write_ok(t, append_zeros(&out, 80))
	test_box_end(t, &out, mvhd_start)
	trak_start := test_box_begin(t, &out, make_fourcc('t', 'r', 'a', 'k'))
	tkhd_start := test_box_begin_full(t, &out, make_fourcc('t', 'k', 'h', 'd'), 0, 3)
	expect_write_ok(t, put_u32_be(&out, 0))
	expect_write_ok(t, put_u32_be(&out, 0))
	expect_write_ok(t, put_u32_be(&out, 1))
	expect_write_ok(t, put_u32_be(&out, 0))
	expect_write_ok(t, put_u32_be(&out, 0))
	expect_write_ok(t, append_zeros(&out, 52))
	expect_write_ok(t, put_u32_be(&out, 320 << 16))
	expect_write_ok(t, put_u32_be(&out, 240 << 16))
	test_box_end(t, &out, tkhd_start)
	mdia_start := test_box_begin(t, &out, make_fourcc('m', 'd', 'i', 'a'))
	mdhd_start := test_box_begin_full(t, &out, make_fourcc('m', 'd', 'h', 'd'), 0, 0)
	expect_write_ok(t, put_u32_be(&out, 0))
	expect_write_ok(t, put_u32_be(&out, 0))
	expect_write_ok(t, put_u32_be(&out, 90000))
	expect_write_ok(t, put_u32_be(&out, 0))
	expect_write_ok(t, put_u16_be(&out, LANGUAGE_UND))
	expect_write_ok(t, put_u16_be(&out, 0))
	test_box_end(t, &out, mdhd_start)
	hdlr_start := test_box_begin_full(t, &out, make_fourcc('h', 'd', 'l', 'r'), 0, 0)
	expect_write_ok(t, put_u32_be(&out, 0))
	expect_write_ok(t, safe_append_slice(&out, []byte{'v', 'i', 'd', 'e'}))
	expect_write_ok(t, append_zeros(&out, 13))
	test_box_end(t, &out, hdlr_start)
	minf_start := test_box_begin(t, &out, make_fourcc('m', 'i', 'n', 'f'))
	stbl_start := test_box_begin(t, &out, make_fourcc('s', 't', 'b', 'l'))
	stsd_start := test_box_begin_full(t, &out, make_fourcc('s', 't', 's', 'd'), 0, 0)
	expect_write_ok(t, put_u32_be(&out, 1))
	entry_start := test_box_begin(t, &out, entry_kind)
	expect_write_ok(t, append_zeros(&out, 78))
	test_box_end(t, &out, entry_start)
	test_box_end(t, &out, stsd_start)
	stts_start := test_box_begin_full(t, &out, make_fourcc('s', 't', 't', 's'), 0, 0)
	expect_write_ok(t, put_u32_be(&out, 1))
	expect_write_ok(t, put_u32_be(&out, 5))
	expect_write_ok(t, put_u32_be(&out, 1111))
	test_box_end(t, &out, stts_start)
	ctts_start := test_box_begin_full(t, &out, make_fourcc('c', 't', 't', 's'), 0, 0)
	expect_write_ok(t, put_u32_be(&out, 1))
	expect_write_ok(t, put_u32_be(&out, 5))
	expect_write_ok(t, put_i32_be(&out, 77))
	test_box_end(t, &out, ctts_start)
	stss_start := test_box_begin_full(t, &out, make_fourcc('s', 't', 's', 's'), 0, 0)
	expect_write_ok(t, put_u32_be(&out, 1))
	expect_write_ok(t, put_u32_be(&out, 99))
	test_box_end(t, &out, stss_start)
	stsc_start := test_box_begin_full(t, &out, make_fourcc('s', 't', 's', 'c'), 0, 0)
	expect_write_ok(t, put_u32_be(&out, 1))
	expect_write_ok(t, put_u32_be(&out, 1))
	expect_write_ok(t, put_u32_be(&out, 1))
	expect_write_ok(t, put_u32_be(&out, 1))
	test_box_end(t, &out, stsc_start)
	stco_start := test_box_begin_full(t, &out, make_fourcc('s', 't', 'c', 'o'), 0, 0)
	expect_write_ok(t, put_u32_be(&out, 1))
	expect_write_ok(t, put_u32_be(&out, 0))
	test_box_end(t, &out, stco_start)
	stsz_start := test_box_begin_full(t, &out, make_fourcc('s', 't', 's', 'z'), 0, 0)
	expect_write_ok(t, put_u32_be(&out, 0))
	expect_write_ok(t, put_u32_be(&out, 3))
	expect_write_ok(t, put_u32_be(&out, 10))
	expect_write_ok(t, put_u32_be(&out, 20))
	expect_write_ok(t, put_u32_be(&out, 30))
	test_box_end(t, &out, stsz_start)
	test_box_end(t, &out, stbl_start)
	test_box_end(t, &out, minf_start)
	test_box_end(t, &out, mdia_start)
	test_box_end(t, &out, trak_start)
	test_box_end(t, &out, moov_start)
	stco_at := test_find_bytes(out[:], []byte{'s', 't', 'c', 'o'})
	testing.expect(t, stco_at >= 0, "stco not found")
	if stco_at >= 0 {
		patch_u32_be(out[:], stco_at + 12, u32(len(out) + 8))
	}
	mdat_start := test_box_begin(t, &out, make_fourcc('m', 'd', 'a', 't'))
	for i in 0 ..< 60 {
		expect_write_ok(t, safe_append(&out, byte(i)))
	}
	test_box_end(t, &out, mdat_start)
	return out
}

test_write_mp4_case :: proc(t: ^testing.T, path: string, data: []byte) -> bool {
	return test_write_file(t, path, data)
}

@(test)
test_sample_tables_counts_disagree :: proc(t: ^testing.T) {
	dir, dir_ok := test_temp_dir(t, "fdm-mux-counts-")
	if !dir_ok {
		return
	}
	defer delete(dir, context.allocator)
	defer _ = os.remove_all(dir)
	path := test_join_path(t, dir, "counts.mp4")
	if len(path) == 0 {
		return
	}
	defer delete(path, context.allocator)
	data := test_progressive_mp4(t, make_fourcc('a', 'v', 'c', '1'), context.allocator)
	if cap(data) == 0 {
		return
	}
	defer delete(data)
	testing.expect(t, test_write_mp4_case(t, path, data[:]), "write counts failed")
	input, ierr := input_file(path, context.allocator)
	testing.expect(t, ierr == nil, "input failed")
	if ierr != nil {
		return
	}
	defer input_free(input, context.allocator)
	tracks, read_warnings, rerr := mp4_read(input, 0, context.allocator)
	testing.expect(t, rerr == nil, "mp4_read counts failed")
	testing.expect_value(t, warnings_count(&read_warnings, Warning_Code.Table_Truncated), u64(2))
	if rerr != nil {
		return
	}
	defer free_tracks(tracks, context.allocator)
	testing.expect_value(t, len(tracks), 1)
	if len(tracks) != 1 {
		return
	}
	track := &tracks[0]
	// stsc/stco cover only one of the three stsz samples.
	testing.expect_value(t, len(track.samples), 1)
	if len(track.samples) != 1 {
		return
	}
	sample := track.samples[0]
	testing.expect_value(t, sample.size, u32(10))
	// stts claimed 5 samples: capped at the stsz count, value kept.
	testing.expect_value(t, sample.duration, u32(1111))
	testing.expect_value(t, sample.cts, i32(77))
	// stss listed sample 99 only: out of range, so nothing is sync.
	testing.expect(t, !sample.sync, "out-of-range sync marked")
	testing.expect_value(t, sample.pos, u64(len(data) - 60))
	testing.expect_value(t, track.codec, "avc1")
}

@(test)
test_mp4_malformed_boxes :: proc(t: ^testing.T) {
	dir, dir_ok := test_temp_dir(t, "fdm-mux-badmp4-")
	if !dir_ok {
		return
	}
	defer delete(dir, context.allocator)
	defer _ = os.remove_all(dir)
	path := test_join_path(t, dir, "bad.mp4")
	if len(path) == 0 {
		return
	}
	defer delete(path, context.allocator)
	input, ierr := input_file(path, context.allocator)
	testing.expect(t, ierr == nil, "input failed")
	if ierr != nil {
		return
	}
	defer input_free(input, context.allocator)
	// Truncated moov as the only box: no moov survives.
	truncated_moov, aerr := make([dynamic]byte, 0, 32, context.allocator)
	testing.expect(t, aerr == nil, "alloc failed")
	if aerr != nil {
		return
	}
	expect_write_ok(t, put_u32_be(&truncated_moov, 1000))
	expect_write_ok(t, safe_append_slice(&truncated_moov, []byte{'m', 'o', 'o', 'v'}))
	expect_write_ok(t, put_u16_be(&truncated_moov, 0))
	testing.expect(t, test_write_file(t, path, truncated_moov[:]), "write truncated failed")
	_, trunc_warnings, trunc_err := mp4_read(input, 0, context.allocator)
	testing.expect(t, trunc_err == Mux_Error.No_Moov, "expected no moov for truncated file")
	testing.expect_value(t, warnings_count(&trunc_warnings, Warning_Code.Truncated_Box), u64(1))
	delete(truncated_moov)
	// A child box claiming bytes past its moov parent.
	bad_child, berr := make([dynamic]byte, 0, 32, context.allocator)
	testing.expect(t, berr == nil, "alloc failed")
	if berr != nil {
		return
	}
	moov_start := test_box_begin(t, &bad_child, make_fourcc('m', 'o', 'o', 'v'))
	expect_write_ok(t, put_u32_be(&bad_child, 100))
	expect_write_ok(t, safe_append_slice(&bad_child, []byte{'m', 'v', 'h', 'd'}))
	expect_write_ok(t, put_u16_be(&bad_child, 0))
	test_box_end(t, &bad_child, moov_start)
	testing.expect(t, test_write_file(t, path, bad_child[:]), "write bad child failed")
	_, _, child_err := mp4_read(input, 0, context.allocator)
	testing.expect(t, child_err == Mux_Error.Box_Overruns_Parent, "expected box overrun")
	delete(bad_child)
	// A 64-bit box size smaller than its own header.
	bad_wide, werr := make([dynamic]byte, 0, 32, context.allocator)
	testing.expect(t, werr == nil, "alloc failed")
	if werr != nil {
		return
	}
	expect_write_ok(t, put_u32_be(&bad_wide, 1))
	expect_write_ok(t, safe_append_slice(&bad_wide, []byte{'f', 'r', 'e', 'e'}))
	expect_write_ok(t, put_u64_be(&bad_wide, 8))
	testing.expect(t, test_write_file(t, path, bad_wide[:]), "write wide failed")
	_, _, wide_err := mp4_read(input, 0, context.allocator)
	testing.expect(t, wide_err == Mux_Error.Bad_Box_Size, "expected bad wide box size")
	delete(bad_wide)
	// A truncated 64-bit moov: still no moov.
	wide_moov, wmerr := make([dynamic]byte, 0, 32, context.allocator)
	testing.expect(t, wmerr == nil, "alloc failed")
	if wmerr != nil {
		return
	}
	expect_write_ok(t, put_u32_be(&wide_moov, 1))
	expect_write_ok(t, safe_append_slice(&wide_moov, []byte{'m', 'o', 'o', 'v'}))
	expect_write_ok(t, put_u64_be(&wide_moov, 1000))
	testing.expect(t, test_write_file(t, path, wide_moov[:]), "write wide moov failed")
	_, _, wm_err := mp4_read(input, 0, context.allocator)
	testing.expect(t, wm_err == Mux_Error.No_Moov, "expected no moov for wide truncated")
	delete(wide_moov)
	// A moof before any moov.
	early_moof, emerr := make([dynamic]byte, 0, 32, context.allocator)
	testing.expect(t, emerr == nil, "alloc failed")
	if emerr != nil {
		return
	}
	moof_start := test_box_begin(t, &early_moof, make_fourcc('m', 'o', 'o', 'f'))
	test_box_end(t, &early_moof, moof_start)
	testing.expect(t, test_write_file(t, path, early_moof[:]), "write early moof failed")
	_, _, moof_err := mp4_read(input, 0, context.allocator)
	testing.expect(t, moof_err == Mux_Error.Moof_Before_Moov, "expected moof before moov")
	delete(early_moof)
	// A valid wide free box before a good file, and a truncated box
	// after it, both keep the tracks.
	fragmented := test_fragmented_mp4(t, context.allocator)
	if cap(fragmented) == 0 {
		return
	}
	defer delete(fragmented)
	combined, cerr := make([dynamic]byte, 0, len(fragmented) + 32, context.allocator)
	testing.expect(t, cerr == nil, "combined alloc failed")
	if cerr != nil {
		return
	}
	defer delete(combined)
	expect_write_ok(t, put_u32_be(&combined, 1))
	expect_write_ok(t, safe_append_slice(&combined, []byte{'f', 'r', 'e', 'e'}))
	expect_write_ok(t, put_u64_be(&combined, 16))
	expect_write_ok(t, safe_append_slice(&combined, fragmented[:]))
	expect_write_ok(t, put_u32_be(&combined, 100))
	expect_write_ok(t, safe_append_slice(&combined, []byte{'f', 'r', 'e', 'e'}))
	testing.expect(t, test_write_file(t, path, combined[:]), "write combined failed")
	tracks, combined_warnings, rerr := mp4_read(input, 0, context.allocator)
	testing.expect(t, rerr == nil, "combined mp4_read failed")
	testing.expect_value(t, warnings_count(&combined_warnings, Warning_Code.Truncated_Box), u64(1))
	if rerr == nil {
		testing.expect_value(t, len(tracks), 1)
		free_tracks(tracks, context.allocator)
	}
	// Encrypted sample entry type is protected content.
	protected_data := test_progressive_mp4(t, make_fourcc('e', 'n', 'c', 'v'), context.allocator)
	if cap(protected_data) == 0 {
		return
	}
	defer delete(protected_data)
	testing.expect(t, test_write_file(t, path, protected_data[:]), "write protected failed")
	_, _, prot_err := mp4_read(input, 0, context.allocator)
	testing.expect(t, prot_err == Mux_Error.Protected_Content, "expected protected content")
}

@(test)
test_mp4_read_reports_dropped_samples :: proc(t: ^testing.T) {
	dir, dir_ok := test_temp_dir(t, "fdm-mux-dropped-")
	if !dir_ok {
		return
	}
	defer delete(dir, context.allocator)
	defer _ = os.remove_all(dir)
	path := test_join_path(t, dir, "dropped.mp4")
	if len(path) == 0 {
		return
	}
	defer delete(path, context.allocator)
	data := test_fragmented_mp4(t, context.allocator)
	if cap(data) == 0 {
		return
	}
	defer delete(data)
	// Cut the last 10 bytes: the second fragment keeps its first
	// sample and drops the other two, inside a truncated mdat box.
	testing.expect(t, test_write_file(t, path, data[:len(data) - 10]), "write dropped failed")
	input, ierr := input_file(path, context.allocator)
	testing.expect(t, ierr == nil, "input failed")
	if ierr != nil {
		return
	}
	defer input_free(input, context.allocator)
	tracks, read_warnings, rerr := mp4_read(input, 0, context.allocator)
	testing.expect(t, rerr == nil, "mp4_read dropped failed")
	if rerr != nil {
		return
	}
	defer free_tracks(tracks, context.allocator)
	testing.expect_value(t, len(tracks), 1)
	if len(tracks) == 1 {
		testing.expect_value(t, len(tracks[0].samples), 4)
	}
	testing.expect_value(t, warnings_count(&read_warnings, Warning_Code.Samples_Past_End), u64(2))
	testing.expect_value(t, warnings_count(&read_warnings, Warning_Code.Truncated_Box), u64(1))
}

@(test)
test_trun_flagless_count_bounded_by_input :: proc(t: ^testing.T) {
	// A flagless trun stores no per-sample bytes, so an oversized
	// sample_count must not expand into an unbounded sample list:
	// the count is capped by the input bytes left (10 bytes per
	// sample here, 1000 bytes left, so exactly 100 samples).
	body, berr := make([dynamic]byte, 0, 16, context.allocator)
	testing.expect(t, berr == nil, "trun body alloc failed")
	if berr != nil {
		return
	}
	defer delete(body)
	expect_write_ok(t, put_u32_be(&body, 0))
	expect_write_ok(t, put_u32_be(&body, 1_000_000))
	boxes := []Box_View{{kind = make_fourcc('t', 'r', 'u', 'n'), body = body[:]}}
	trak: Mp4_Trak
	samples, serr := make([dynamic]Sample, 0, 4, context.allocator)
	testing.expect(t, serr == nil, "samples alloc failed")
	if serr != nil {
		return
	}
	trak.samples = samples
	defer destroy_dynamic(&trak.samples)
	data_end, rerr := mp4_read_truns(boxes, &trak, 0, Defaults{duration = 1, size = 10}, 1000)
	testing.expect(t, rerr == nil, "flagless trun failed")
	testing.expect_value(t, len(trak.samples), 100)
	testing.expect_value(t, data_end, u64(1000))
}

@(test)
test_trun_flagless_zero_size_bounded :: proc(t: ^testing.T) {
	// Zero-size defaults consume no media bytes, yet the count is
	// still bounded (at least one input byte per sample).
	body, berr := make([dynamic]byte, 0, 16, context.allocator)
	testing.expect(t, berr == nil, "trun body alloc failed")
	if berr != nil {
		return
	}
	defer delete(body)
	expect_write_ok(t, put_u32_be(&body, 0))
	expect_write_ok(t, put_u32_be(&body, 1_000_000))
	boxes := []Box_View{{kind = make_fourcc('t', 'r', 'u', 'n'), body = body[:]}}
	trak: Mp4_Trak
	samples, serr := make([dynamic]Sample, 0, 4, context.allocator)
	testing.expect(t, serr == nil, "samples alloc failed")
	if serr != nil {
		return
	}
	trak.samples = samples
	defer destroy_dynamic(&trak.samples)
	_, rerr := mp4_read_truns(boxes, &trak, 500, Defaults{duration = 1, size = 0}, 1500)
	testing.expect(t, rerr == nil, "zero-size flagless trun failed")
	testing.expect_value(t, len(trak.samples), 1000)
}

@(test)
test_trun_flagless_legit_count_kept :: proc(t: ^testing.T) {
	body, berr := make([dynamic]byte, 0, 16, context.allocator)
	testing.expect(t, berr == nil, "trun body alloc failed")
	if berr != nil {
		return
	}
	defer delete(body)
	expect_write_ok(t, put_u32_be(&body, 0))
	expect_write_ok(t, put_u32_be(&body, 3))
	boxes := []Box_View{{kind = make_fourcc('t', 'r', 'u', 'n'), body = body[:]}}
	trak: Mp4_Trak
	samples, serr := make([dynamic]Sample, 0, 4, context.allocator)
	testing.expect(t, serr == nil, "samples alloc failed")
	if serr != nil {
		return
	}
	trak.samples = samples
	defer destroy_dynamic(&trak.samples)
	data_end, rerr := mp4_read_truns(boxes, &trak, 0, Defaults{duration = 1, size = 10}, 1000)
	testing.expect(t, rerr == nil, "small flagless trun failed")
	testing.expect_value(t, len(trak.samples), 3)
	testing.expect_value(t, data_end, u64(30))
}

@(test)
test_trun_count_past_box_refused :: proc(t: ^testing.T) {
	// With per-sample size fields, the count cannot exceed the
	// entry bytes actually present in the box.
	body, berr := make([dynamic]byte, 0, 16, context.allocator)
	testing.expect(t, berr == nil, "trun body alloc failed")
	if berr != nil {
		return
	}
	defer delete(body)
	expect_write_ok(t, put_u32_be(&body, TRUN_SIZE))
	expect_write_ok(t, put_u32_be(&body, 1_000_000))
	boxes := []Box_View{{kind = make_fourcc('t', 'r', 'u', 'n'), body = body[:]}}
	trak: Mp4_Trak
	samples, serr := make([dynamic]Sample, 0, 4, context.allocator)
	testing.expect(t, serr == nil, "samples alloc failed")
	if serr != nil {
		return
	}
	trak.samples = samples
	defer destroy_dynamic(&trak.samples)
	_, rerr := mp4_read_truns(boxes, &trak, 0, Defaults{duration = 1, size = 10}, 1 << 20)
	testing.expect(t, rerr == Mux_Error.Bad_Sample_Table, "oversized trun count accepted")
	testing.expect_value(t, len(trak.samples), 0)
}
