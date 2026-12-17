// SQLite 3 file-format codecs: 100-byte database header, big-endian varints,
// serial types and record payloads.
package sqlite

SQLITE_MAGIC :: "SQLite format 3\x00"
HEADER_SIZE :: 100
MIN_PAGE_SIZE :: 512
MAX_PAGE_SIZE :: 65536
MIN_USABLE_SIZE :: 480

// Value is one decoded record column. nil means SQL NULL. []u8 and string
// slices borrow the record payload and last until the next cursor step.
Value :: union {
	i64,
	f64,
	[]u8,
	string,
}

// Header is the parsed 100-byte SQLite database header.
Header :: struct {
	page_size:           u32,
	write_version:       u8,
	read_version:        u8,
	reserved_space:      u8,
	change_counter:      u32,
	db_size_pages:       u32,
	first_freelist_page: u32,
	freelist_count:      u32,
	schema_cookie:       u32,
	schema_format:       u32,
	default_cache_size:  i32,
	largest_root_page:   u32,
	text_encoding:       u32,
	user_version:        u32,
	incremental_vacuum:  u32,
	application_id:      u32,
	version_valid_for:   u32,
	sqlite_version:      u32,
}

// Record_View describes a borrowed record payload.
Record_View :: struct {
	payload:      []u8,
	column_count: int,
}

@(private = "package", require_results)
be16 :: proc(b: []u8) -> u16 {
	return (u16(b[0]) << 8) | u16(b[1])
}

@(private = "package", require_results)
be32 :: proc(b: []u8) -> u32 {
	return (u32(b[0]) << 24) | (u32(b[1]) << 16) | (u32(b[2]) << 8) | u32(b[3])
}

// header_usable_size returns page_size minus trailing reserved bytes.
@(require_results)
header_usable_size :: proc(h: Header) -> u32 {
	return h.page_size - u32(h.reserved_space)
}

// parse_header validates and decodes the first 100 bytes of a database.
@(require_results)
parse_header :: proc(data: []u8) -> (h: Header, err: Error) {
	if len(data) < HEADER_SIZE {
		return h, .Invalid_Header
	}
	if string(data[:16]) != SQLITE_MAGIC {
		return h, .Invalid_Header
	}
	raw_page_size := u32(be16(data[16:18]))
	switch raw_page_size {
	case 1:
		h.page_size = 65536
	case 512, 1024, 2048, 4096, 8192, 16384, 32768:
		h.page_size = raw_page_size
	case:
		return h, .Invalid_Header
	}
	h.write_version = data[18]
	h.read_version = data[19]
	if h.write_version < 1 || h.write_version > 2 || h.read_version < 1 || h.read_version > 2 {
		return h, .Unsupported_Format
	}
	h.reserved_space = data[20]
	if u32(h.reserved_space) > h.page_size - MIN_USABLE_SIZE {
		return h, .Invalid_Header
	}
	if data[21] != 64 || data[22] != 32 || data[23] != 32 {
		return h, .Invalid_Header
	}
	h.change_counter = be32(data[24:28])
	h.db_size_pages = be32(data[28:32])
	h.first_freelist_page = be32(data[32:36])
	h.freelist_count = be32(data[36:40])
	h.schema_cookie = be32(data[40:44])
	h.schema_format = be32(data[44:48])
	if h.schema_format > 4 {
		return h, .Unsupported_Format
	}
	if h.schema_format == 0 {
		return h, .Invalid_Header
	}
	h.default_cache_size = i32(be32(data[48:52]))
	h.largest_root_page = be32(data[52:56])
	h.text_encoding = be32(data[56:60])
	if h.text_encoding < 1 || h.text_encoding > 3 {
		return h, .Unsupported_Format
	}
	h.user_version = be32(data[60:64])
	h.incremental_vacuum = be32(data[64:68])
	h.application_id = be32(data[68:72])
	h.version_valid_for = be32(data[92:96])
	h.sqlite_version = be32(data[96:100])
	return h, .None
}

// decode_varint decodes one SQLite 1-to-9-byte big-endian varint at the start.
// The ninth byte contributes all eight bits.
@(require_results)
decode_varint :: proc(data: []u8) -> (value: u64, size: int, err: Error) {
	return decode_varint_at(data, 0)
}

// decode_varint_at decodes a varint starting at offset within data.
@(require_results)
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

// record_parse decodes a record payload into cols. It returns the number of
// columns written (at most len(cols)); every decoded slice borrows payload.
@(require_results)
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
