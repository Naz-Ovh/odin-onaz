// SQLite page/record codecs shared by the writable B-tree implementation.
package turso

PAGE_TYPE_INDEX_INTERIOR :: u8(0x02)
PAGE_TYPE_TABLE_INTERIOR :: u8(0x05)
PAGE_TYPE_INDEX_LEAF :: u8(0x0a)
PAGE_TYPE_TABLE_LEAF :: u8(0x0d)
MAX_BTREE_DEPTH :: 32

// Page_Info describes one decoded b-tree page header.
@(private = "package")
Page_Info :: struct {
	page_type:          u8,
	cell_count:         int,
	cell_content_start: int,
	fragmented_free:    u8,
	rightmost_child:    u32,
	header_offset:      int,
	header_size:        int,
	ptr_end:            int,
}

@(private = "package", require_results)
be16 :: proc(b: []u8) -> u16 {
	return (u16(b[0]) << 8) | u16(b[1])
}

@(private = "package", require_results)
be32 :: proc(b: []u8) -> u32 {
	return (u32(b[0]) << 24) | (u32(b[1]) << 16) | (u32(b[2]) << 8) | u32(b[3])
}

@(private = "package", require_results)
decode_varint :: proc(data: []u8) -> (value: u64, size: int, err: Error) {
	return decode_varint_at(data, 0)
}

@(private = "package", require_results)
decode_varint_at :: proc(data: []u8, offset: int) -> (value: u64, size: int, err: Error) {
	if offset < 0 || offset >= len(data) {
		return 0, 0, .Corrupt_Record
	}
	value = 0
	for i in 0 ..< 8 {
		idx := offset + i
		if idx >= len(data) {
			return 0, 0, .Corrupt_Record
		}
		b := data[idx]
		value = (value << 7) | u64(b & 0x7f)
		if (b & 0x80) == 0 {
			return value, i + 1, .None
		}
	}
	idx9 := offset + 8
	if idx9 >= len(data) {
		return 0, 0, .Corrupt_Record
	}
	value = (value << 8) | u64(data[idx9])
	return value, 9, .None
}

@(private = "package", require_results)
parse_btree_page :: proc(page: []u8, usable_size: u32, pgno: u32) -> (info: Page_Info, err: Error) {
	if pgno == 0 {
		return info, .Invalid_Argument
	}
	if int(usable_size) > len(page) {
		return info, .Corrupt_Page
	}
	offset := 0
	if pgno == 1 {
		offset = HEADER_SIZE
	}
	if offset + 8 > int(usable_size) {
		return info, .Corrupt_Page
	}
	info.header_offset = offset
	page_type := page[offset]
	info.page_type = page_type
	switch page_type {
	case PAGE_TYPE_TABLE_LEAF, PAGE_TYPE_INDEX_LEAF:
		info.header_size = 8
	case PAGE_TYPE_TABLE_INTERIOR, PAGE_TYPE_INDEX_INTERIOR:
		info.header_size = 12
	case:
		return info, .Corrupt_Page
	}
	if offset + info.header_size > int(usable_size) {
		return info, .Corrupt_Page
	}
	first_freeblock := be16(page[offset + 1:offset + 3])
	if first_freeblock != 0 && int(first_freeblock) >= int(usable_size) {
		return info, .Corrupt_Page
	}
	info.cell_count = int(be16(page[offset + 3:offset + 5]))
	raw_start := be16(page[offset + 5:offset + 7])
	if raw_start == 0 {
		info.cell_content_start = MAX_PAGE_SIZE
	} else {
		info.cell_content_start = int(raw_start)
	}
	if info.cell_content_start > int(usable_size) {
		return info, .Corrupt_Page
	}
	info.fragmented_free = page[offset + 7]
	info.ptr_end = offset + info.header_size + info.cell_count * 2
	if info.ptr_end > int(usable_size) {
		return info, .Corrupt_Page
	}
	if info.cell_count > 0 && info.ptr_end > info.cell_content_start {
		return info, .Corrupt_Page
	}
	if info.header_size == 12 {
		info.rightmost_child = be32(page[offset + 8:offset + 12])
		if info.rightmost_child == 0 {
			return info, .Corrupt_Page
		}
	}
	return info, .None
}

@(private = "package", require_results)
cell_offset :: proc(page: []u8, info: Page_Info, index: int, usable_size: int) -> (int, Error) {
	if index < 0 || index >= info.cell_count {
		return 0, .Corrupt_Page
	}
	ptr_pos := info.header_offset + info.header_size + index * 2
	if ptr_pos < 0 || ptr_pos + 2 > usable_size {
		return 0, .Corrupt_Page
	}
	offset := int(be16(page[ptr_pos:ptr_pos + 2]))
	if offset < info.ptr_end || offset >= usable_size {
		return 0, .Corrupt_Page
	}
	return offset, .None
}

@(private = "package", require_results)
local_payload_size :: proc(payload_len: u64, usable: u32, is_table_leaf: bool) -> (local: u64, has_overflow: bool, err: Error) {
	u := u64(usable)
	if u < 35 {
		return 0, false, .Corrupt_Page
	}
	x: u64
	if is_table_leaf {
		x = u - 35
	} else {
		x = ((u - 12) * 64 / 255) - 23
	}
	if payload_len <= x {
		return payload_len, false, .None
	}
	m := ((u - 12) * 32 / 255) - 23
	k := m + ((payload_len - m) % (u - 4))
	if k <= x {
		return k, true, .None
	}
	return m, true, .None
}

@(private = "package", require_results)
page_child :: proc(page: []u8, info: Page_Info, child_index: int, usable_size: int) -> (u32, Error) {
	if info.header_size != 12 || child_index < 0 || child_index > info.cell_count {
		return 0, .Corrupt_Page
	}
	if child_index == info.cell_count {
		if info.rightmost_child == 0 {
			return 0, .Corrupt_Page
		}
		return info.rightmost_child, .None
	}
	offset, oerr := cell_offset(page, info, child_index, usable_size)
	if oerr != .None {
		return 0, oerr
	}
	if offset + 4 > usable_size {
		return 0, .Corrupt_Page
	}
	child := be32(page[offset:offset + 4])
	if child == 0 {
		return 0, .Corrupt_Page
	}
	return child, .None
}

@(private = "package", require_results)
table_leaf_rowid :: proc(page: []u8, info: Page_Info, cell_index: int, usable: int) -> (i64, Error) {
	offset, oerr := cell_offset(page, info, cell_index, usable)
	if oerr != .None {
		return 0, oerr
	}
	_, payload_size, perr := decode_varint_at(page[:usable], offset)
	if perr != .None {
		return 0, .Corrupt_Page
	}
	rowid_u64, rowid_size, rerr := decode_varint_at(page[:usable], offset + payload_size)
	if rerr != .None || rowid_size <= 0 {
		return 0, .Corrupt_Page
	}
	return i64(rowid_u64), .None
}

@(private = "package", require_results)
table_interior_key :: proc(page: []u8, info: Page_Info, cell_index: int, usable: int) -> (i64, Error) {
	offset, oerr := cell_offset(page, info, cell_index, usable)
	if oerr != .None {
		return 0, oerr
	}
	if offset + 4 > usable {
		return 0, .Corrupt_Page
	}
	key_u64, key_size, kerr := decode_varint_at(page[:usable], offset + 4)
	if kerr != .None || key_size <= 0 {
		return 0, .Corrupt_Page
	}
	return i64(key_u64), .None
}

@(private = "package", require_results)
sign_extend_u64 :: proc(v: u64, bits: int) -> i64 {
	result := v
	if bits < 64 && (result & (u64(1) << uint(bits - 1))) != 0 {
		result |= (~u64(0)) << uint(bits)
	}
	return i64(result)
}

@(private = "package", require_results)
read_int_be :: proc(data: []u8, size: int) -> i64 {
	v := u64(0)
	for i in 0 ..< size {
		v = (v << 8) | u64(data[i])
	}
	return sign_extend_u64(v, size * 8)
}

@(private = "package", require_results)
read_float_be :: proc(data: []u8) -> f64 {
	v := u64(0)
	for i in 0 ..< 8 {
		v = (v << 8) | u64(data[i])
	}
	return transmute(f64)v
}

@(private)
Serial_Kind :: enum {
	Null,
	Int,
	Float,
	Blob,
	Text,
	Const_Zero,
	Const_One,
}

@(private = "package", require_results)
serial_info :: proc(serial: u64) -> (size: int, kind: Serial_Kind, err: Error) {
	switch serial {
	case 0:
		return 0, .Null, .None
	case 1:
		return 1, .Int, .None
	case 2:
		return 2, .Int, .None
	case 3:
		return 3, .Int, .None
	case 4:
		return 4, .Int, .None
	case 5:
		return 6, .Int, .None
	case 6:
		return 8, .Int, .None
	case 7:
		return 8, .Float, .None
	case 8:
		return 0, .Const_Zero, .None
	case 9:
		return 0, .Const_One, .None
	case 10, 11:
		return 0, .Null, .Corrupt_Record
	}
	if serial >= 12 {
		length := (serial - 12) / 2
		if length > u64(max(int)) {
			return 0, .Null, .Corrupt_Record
		}
		if (serial & 1) == 0 {
			return int(length), .Blob, .None
		}
		return int(length), .Text, .None
	}
	return 0, .Null, .Corrupt_Record
}

// record_parse decodes a record payload into cols; slices borrow payload.
@(private = "package", require_results)
record_parse :: proc(payload: []u8, cols: []Value) -> (count: int, err: Error) {
	if len(payload) == 0 {
		return 0, .Corrupt_Record
	}
	header_size_u64, header_varint_size, verr := decode_varint(payload)
	if verr != .None {
		return 0, .Corrupt_Record
	}
	if header_size_u64 < u64(header_varint_size) || header_size_u64 > u64(len(payload)) {
		return 0, .Corrupt_Record
	}
	header_size := int(header_size_u64)
	pos := header_varint_size
	body := header_size
	written := 0
	for pos < header_size {
		serial, serial_size, serr := decode_varint_at(payload[:header_size], pos)
		if serr != .None || serial_size <= 0 {
			return 0, .Corrupt_Record
		}
		pos += serial_size
		value_size, kind, kerr := serial_info(serial)
		if kerr != .None {
			return 0, kerr
		}
		if body > len(payload) || value_size > len(payload) - body {
			return 0, .Corrupt_Record
		}
		if written < len(cols) {
			switch kind {
			case .Null:
				cols[written] = nil
			case .Int:
				cols[written] = read_int_be(payload[body:body + value_size], value_size)
			case .Float:
				cols[written] = read_float_be(payload[body:body + value_size])
			case .Blob:
				cols[written] = payload[body:body + value_size]
			case .Text:
				cols[written] = string(payload[body:body + value_size])
			case .Const_Zero:
				cols[written] = i64(0)
			case .Const_One:
				cols[written] = i64(1)
			}
			written += 1
		}
		body += value_size
	}
	if body != len(payload) {
		return 0, .Corrupt_Record
	}
	return written, .None
}
