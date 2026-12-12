// H.264 (AVC) bitstream pieces the TS to MP4 path needs: Annex B start
// code splitting, Annex B to length-prefixed conversion, the SPS fields
// a sample entry needs, and the avc1/avcC sample entry itself.

package mux

NAL_IDR :: 5
NAL_SPS :: 7
NAL_PPS :: 8
NAL_AUD :: 9

find_start_code :: proc(data: []byte) -> (at: int, code_len: int, ok: bool) {
	i := 0
	for i + 3 <= len(data) {
		// Skip ahead quickly: a start code needs data[i+2] == 1 and two zeros.
		if data[i + 2] > 1 {
			i += 3
		} else if data[i + 2] == 1 && data[i] == 0 && data[i + 1] == 0 {
			return i, 3, true
		} else {
			i += 1
		}
	}
	return 0, 0, false
}

// first_start_code is the offset of the first start code (00 00 01, or
// 00 00 00 01 including the extra leading zero when present).
first_start_code :: proc(data: []byte) -> (offset: int, ok: bool) {
	at, _, found := find_start_code(data)
	if !found {
		return 0, false
	}
	if at > 0 && data[at - 1] == 0 {
		return at - 1, true
	}
	return at, true
}

// Nal_Cursor iterates NAL units of an Annex B stream explicitly: call
// nal_next until it reports false. Empty units are skipped, as in the
// Rust iterator chain.
Nal_Cursor :: struct {
	data: []byte,
	pos:  int,
}

nal_cursor_new :: proc(data: []byte) -> Nal_Cursor {
	at, code_len, found := find_start_code(data)
	if !found {
		return Nal_Cursor{data = data, pos = len(data)}
	}
	return Nal_Cursor{data = data, pos = at + code_len}
}

nal_next :: proc(cursor: ^Nal_Cursor) -> (nal: []byte, ok: bool) {
	for cursor.pos < len(cursor.data) {
		rest := cursor.data[cursor.pos:]
		at, code_len, found := find_start_code(rest)
		nal_end := len(rest)
		next_pos := len(cursor.data)
		if found {
			nal_end = at
			next_pos = cursor.pos + at + code_len
		}
		cursor.pos = next_pos
		end := nal_end
		for end > 0 && rest[end - 1] == 0 {
			end -= 1
		}
		if end == 0 {
			continue
		}
		return rest[:end], true
	}
	return nil, false
}

nal_type :: proc(nal: []byte) -> u8 {
	if len(nal) == 0 {
		return 0
	}
	return nal[0] & 0x1f
}

// avcc_size is the size of an access unit once converted by to_avcc.
// It is a byte size, so the total uses checked arithmetic and an
// overflowing sum (or a total past max(int)) is an error.
avcc_size :: proc(au: []byte) -> (size: int, err: Error) {
	total: u64 = 0
	cursor := nal_cursor_new(au)
	for {
		nal, ok := nal_next(&cursor)
		if !ok {
			break
		}
		if nal_type(nal) != NAL_AUD {
			increment, inc_ok := checked_add_u64(u64(4), u64(len(nal)))
			if !inc_ok {
				return 0, Mux_Error.Overflow
			}
			next_total, add_ok := checked_add_u64(total, increment)
			if !add_ok {
				return 0, Mux_Error.Overflow
			}
			total = next_total
		}
	}
	return index_from_u64(total)
}

// to_avcc converts an Annex B access unit to 4-byte length-prefixed NAL
// units, without access unit delimiters. SPS/PPS stay in-band.
to_avcc :: proc(au: []byte, out: ^[dynamic]byte) -> Error {
	cursor := nal_cursor_new(au)
	for {
		nal, ok := nal_next(&cursor)
		if !ok {
			break
		}
		if nal_type(nal) == NAL_AUD {
			continue
		}
		size, ferr := fit_u32_from_u64(u64(len(nal)))
		if ferr != nil {
			return ferr
		}
		if err := put_u32_be(out, size); err != nil {
			return err
		}
		if err := safe_append_slice(out, nal); err != nil {
			return err
		}
	}
	return nil
}

// unescape removes emulation prevention bytes (00 00 03 becomes 00 00).
unescape :: proc(nal: []byte, allocator := context.allocator) -> (out: [dynamic]byte, err: Error) {
	result, aerr := make([dynamic]byte, 0, len(nal), allocator)
	if aerr != nil {
		return {}, aerr
	}
	zeros := 0
	for b in nal {
		if zeros >= 2 && b == 3 {
			zeros = 0
			continue
		}
		if b == 0 {
			zeros += 1
		} else {
			zeros = 0
		}
		if serr := safe_append(&result, b); serr != nil {
			delete(result)
			return {}, serr
		}
	}
	return result, nil
}
// sample_entry builds the avc1 sample entry with its avcC (and pasp
// when the SAR is not 1:1). Returns an owned dynamic buffer.
sample_entry :: proc(sps_list: [][]byte, pps_list: [][]byte, allocator := context.allocator) -> (entry: [dynamic]byte, sps: Sps, err: Error) {
	if len(sps_list) == 0 {
		return {}, {}, Mux_Error.No_Sps
	}
	if len(pps_list) == 0 {
		return {}, {}, Mux_Error.No_Pps
	}
	first := sps_list[0]
	parsed, perr := parse_sps(first, allocator)
	if perr != nil {
		return {}, {}, perr
	}
	sps = parsed
	out, oerr := make([dynamic]byte, 0, 128, allocator)
	if oerr != nil {
		return {}, {}, oerr
	}
	if _, berr := box_begin(&out, make_fourcc('a', 'v', 'c', '1')); berr != nil {
		delete(out)
		return {}, {}, berr
	}
	width16, werr := fit_u16(u64(sps.width))
	if werr != nil {
		delete(out)
		return {}, {}, werr
	}
	height16, herr := fit_u16(u64(sps.height))
	if herr != nil {
		delete(out)
		return {}, {}, herr
	}
	failed := false
	fail_err: Error = nil
	if fail_err = append_zeros(&out, 6); fail_err != nil {
		failed = true
	}
	if !failed {
		if fail_err = put_u16_be(&out, 1); fail_err != nil {
			failed = true
		}
	}
	if !failed {
		if fail_err = append_zeros(&out, 16); fail_err != nil {
			failed = true
		}
	}
	if !failed {
		if fail_err = put_u16_be(&out, width16); fail_err != nil {
			failed = true
		}
	}
	if !failed {
		if fail_err = put_u16_be(&out, height16); fail_err != nil {
			failed = true
		}
	}
	if !failed {
		if fail_err = put_u32_be(&out, 0x0048_0000); fail_err != nil {
			failed = true
		}
	}
	if !failed {
		if fail_err = put_u32_be(&out, 0x0048_0000); fail_err != nil {
			failed = true
		}
	}
	if !failed {
		if fail_err = put_u32_be(&out, 0); fail_err != nil {
			failed = true
		}
	}
	if !failed {
		if fail_err = put_u16_be(&out, 1); fail_err != nil {
			failed = true
		}
	}
	if !failed {
		if fail_err = append_zeros(&out, 32); fail_err != nil {
			failed = true
		}
	}
	if !failed {
		if fail_err = put_u16_be(&out, 0x0018); fail_err != nil {
			failed = true
		}
	}
	if !failed {
		if fail_err = put_u16_be(&out, 0xffff); fail_err != nil {
			failed = true
		}
	}
	if failed {
		delete(out)
		return {}, {}, fail_err
	}
	avcc_start, aberr := box_begin(&out, make_fourcc('a', 'v', 'c', 'C'))
	if aberr != nil {
		delete(out)
		return {}, {}, aberr
	}
	// parse_sps checked first.len() >= 4.
	sps_take := min(len(sps_list), 31)
	pps_take := min(len(pps_list), 255)
	header_bytes := [5]byte{1, first[1], first[2], first[3], 0xff}
	if aerr := safe_append_slice(&out, header_bytes[:]); aerr != nil {
		delete(out)
		return {}, {}, aerr
	}
	if perr2 := put_u8(&out, 0xe0 | byte(sps_take)); perr2 != nil {
		delete(out)
		return {}, {}, perr2
	}
	for i in 0 ..< sps_take {
		entry_bytes := sps_list[i]
		size16, serr := fit_u16(u64(len(entry_bytes)))
		if serr != nil {
			delete(out)
			return {}, {}, serr
		}
		if perr3 := put_u16_be(&out, size16); perr3 != nil {
			delete(out)
			return {}, {}, perr3
		}
		if aerr := safe_append_slice(&out, entry_bytes); aerr != nil {
			delete(out)
			return {}, {}, aerr
		}
	}
	if perr4 := put_u8(&out, byte(pps_take)); perr4 != nil {
		delete(out)
		return {}, {}, perr4
	}
	for i in 0 ..< pps_take {
		entry_bytes := pps_list[i]
		size16, serr := fit_u16(u64(len(entry_bytes)))
		if serr != nil {
			delete(out)
			return {}, {}, serr
		}
		if perr3 := put_u16_be(&out, size16); perr3 != nil {
			delete(out)
			return {}, {}, perr3
		}
		if aerr := safe_append_slice(&out, entry_bytes); aerr != nil {
			delete(out)
			return {}, {}, aerr
		}
	}
	high_profile := sps.profile == 100 || sps.profile == 110 || sps.profile == 122 || sps.profile == 144
	if high_profile {
		// Depths come from parse_sps, where they are >= 8.
		extra := [4]byte{
			0xfc | byte(sps.chroma_format & 3),
			0xf8 | byte((sps.bit_depth_luma - 8) & 7),
			0xf8 | byte((sps.bit_depth_chroma - 8) & 7),
			0,
		}
		if aerr := safe_append_slice(&out, extra[:]); aerr != nil {
			delete(out)
			return {}, {}, aerr
		}
	}
	if berr := box_end(&out, avcc_start); berr != nil {
		delete(out)
		return {}, {}, berr
	}
	if sps.sar.num != 1 || sps.sar.den != 1 {
		pasp_start, perr5 := box_begin(&out, make_fourcc('p', 'a', 's', 'p'))
		if perr5 != nil {
			delete(out)
			return {}, {}, perr5
		}
		if perr6 := put_u32_be(&out, sps.sar.num); perr6 != nil {
			delete(out)
			return {}, {}, perr6
		}
		if perr6 := put_u32_be(&out, sps.sar.den); perr6 != nil {
			delete(out)
			return {}, {}, perr6
		}
		if berr := box_end(&out, pasp_start); berr != nil {
			delete(out)
			return {}, {}, berr
		}
	}
	if berr := box_end(&out, 0); berr != nil {
		delete(out)
		return {}, {}, berr
	}
	return out, sps, nil
}