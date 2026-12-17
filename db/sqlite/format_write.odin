// SQLite 3 write-side codecs: varint, serial types, record and header encoders.
package sqlite

// varint_size returns the number of bytes encode_varint writes (1 to 9).
@(require_results)
varint_size :: proc(value: u64) -> int {
	if value <= 0x7f {
		return 1
	}
	if value > (u64(1) << 56) - 1 {
		return 9
	}
	n := 1
	v := value
	for v > 0x7f {
		v >>= 7
		n += 1
	}
	return n
}

// encode_varint writes value as a SQLite big-endian varint and returns its size.
@(require_results)
encode_varint :: proc(value: u64, dst: []u8) -> int {
	size := varint_size(value)
	if len(dst) < size {
		return 0
	}
	if size == 9 {
		dst[8] = u8(value & 0xff)
		v := value >> 8
		for i := 7; i >= 0; i -= 1 {
			dst[i] = u8(v & 0x7f) | 0x80
			v >>= 7
		}
		return 9
	}
	v := value
	for i := size - 1; i >= 0; i -= 1 {
		low := u8(v & 0x7f)
		if i < size - 1 {
			low |= 0x80
		}
		dst[i] = low
		v >>= 7
	}
	return size
}

// varint_encode is an alias kept for symmetry with decode_varint.
@(require_results)
varint_encode :: proc(value: u64, dst: []u8) -> int {
	return encode_varint(value, dst)
}

@(private = "package")
store_be16 :: proc(dst: []u8, offset: int, value: u16) {
	dst[offset] = u8(value >> 8)
	dst[offset + 1] = u8(value)
}

@(private = "package")
store_be32 :: proc(dst: []u8, offset: int, value: u32) {
	dst[offset] = u8(value >> 24)
	dst[offset + 1] = u8(value >> 16)
	dst[offset + 2] = u8(value >> 8)
	dst[offset + 3] = u8(value)
}

@(private = "package")
store_be64 :: proc(dst: []u8, offset: int, value: u64) {
	for i in 0 ..< 8 {
		shift := uint((7 - i) * 8)
		dst[offset + i] = u8(value >> shift)
	}
}

// int_serial_info returns the minimal SQLite serial type and byte width for v.
@(require_results)
int_serial_info :: proc(v: i64) -> (serial: u64, width: int) {
	if v == 0 {
		return 8, 0
	}
	if v == 1 {
		return 9, 0
	}
	if v >= -128 && v <= 127 {
		return 1, 1
	}
	if v >= -32768 && v <= 32767 {
		return 2, 2
	}
	if v >= -8388608 && v <= 8388607 {
		return 3, 3
	}
	if v >= -2147483648 && v <= 2147483647 {
		return 4, 4
	}
	if v >= -140737488355328 && v <= 140737488355327 {
		return 5, 6
	}
	return 6, 8
}

@(private = "package")
store_int_width :: proc(dst: []u8, v: i64, width: int) {
	raw := u64(v)
	for i in 0 ..< width {
		shift := uint((width - 1 - i) * 8)
		dst[i] = u8(raw >> shift)
	}
}

@(private = "package", require_results)
value_serial_info :: proc(v: Value) -> (serial: u64, width: int) {
	switch x in v {
	case nil:
		return 0, 0
	case i64:
		return int_serial_info(x)
	case f64:
		return 7, 8
	case string:
		return 13 + u64(len(x)) * 2, len(x)
	case []u8:
		return 12 + u64(len(x)) * 2, len(x)
	}
	return 0, 0
}

// record_encode builds one SQLite record payload from typed columns.
@(require_results)
record_encode :: proc(fields: []Value, allocator := context.allocator) -> (payload: []u8, err: Error) {
	serial_total := 0
	body_size := 0
	for field in fields {
		serial, width := value_serial_info(field)
		serial_total += varint_size(serial)
		body_size += width
	}
	header_size := serial_total + 1
	for {
		n := varint_size(u64(header_size))
		next := serial_total + n
		if next == header_size {
			break
		}
		header_size = next
	}
	total := header_size + body_size
	out, aerr := make([]u8, total, allocator)
	if aerr != nil {
		return nil, .Out_Of_Memory
	}
	hdr_pos := encode_varint(u64(header_size), out)
	body_pos := header_size
	for field in fields {
		serial, width := value_serial_info(field)
		hdr_pos += encode_varint(serial, out[hdr_pos:])
		switch x in field {
		case nil:
		case i64:
			if width > 0 {
				store_int_width(out[body_pos:body_pos + width], x, width)
			}
		case f64:
			store_be64(out[body_pos:body_pos + 8], 0, transmute(u64)x)
		case string:
			if width > 0 {
				copy(out[body_pos:body_pos + width], transmute([]u8)x)
			}
		case []u8:
			if width > 0 {
				copy(out[body_pos:body_pos + width], x)
			}
		}
		body_pos += width
	}
	return out, .None
}

// encode_record is an alias for record_encode.
@(require_results)
encode_record :: proc(fields: []Value, allocator := context.allocator) -> ([]u8, Error) {
	return record_encode(fields, allocator)
}

// header_encode writes the 100-byte SQLite database header into dst.
@(require_results)
header_encode :: proc(h: Header, dst: []u8) -> Error {
	if len(dst) < HEADER_SIZE {
		return .Invalid_Argument
	}
	page_size := h.page_size
	if page_size != 512 && page_size != 1024 && page_size != 2048 &&
		page_size != 4096 && page_size != 8192 && page_size != 16384 &&
		page_size != 32768 && page_size != 65536 {
		return .Invalid_Header
	}
	if h.text_encoding < 1 || h.text_encoding > 3 {
		return .Unsupported_Format
	}
	for i in 0 ..< HEADER_SIZE {
		dst[i] = 0
	}
	magic := SQLITE_MAGIC
	for i in 0 ..< len(magic) {
		dst[i] = magic[i]
	}
	raw_ps: u16 = 1 if page_size == 65536 else u16(page_size)
	store_be16(dst, 16, raw_ps)
	dst[18] = h.write_version
	dst[19] = h.read_version
	dst[20] = h.reserved_space
	dst[21] = 64
	dst[22] = 32
	dst[23] = 32
	store_be32(dst, 24, h.change_counter)
	store_be32(dst, 28, h.db_size_pages)
	store_be32(dst, 32, h.first_freelist_page)
	store_be32(dst, 36, h.freelist_count)
	store_be32(dst, 40, h.schema_cookie)
	store_be32(dst, 44, h.schema_format)
	store_be32(dst, 48, u32(h.default_cache_size))
	store_be32(dst, 52, h.largest_root_page)
	store_be32(dst, 56, h.text_encoding)
	store_be32(dst, 60, h.user_version)
	store_be32(dst, 64, h.incremental_vacuum)
	store_be32(dst, 68, h.application_id)
	store_be32(dst, 92, h.version_valid_for)
	store_be32(dst, 96, h.sqlite_version)
	return .None
}

// encode_header is an alias for header_encode.
@(require_results)
encode_header :: proc(h: Header, dst: []u8) -> Error {
	return header_encode(h, dst)
}

@(private = "package", require_results)
header_default_new :: proc(page_size: u32) -> Header {
	return Header{
		page_size = page_size,
		write_version = 1,
		read_version = 1,
		reserved_space = 0,
		change_counter = 1,
		db_size_pages = 1,
		first_freelist_page = 0,
		freelist_count = 0,
		schema_cookie = 1,
		schema_format = 4,
		default_cache_size = 0,
		largest_root_page = 0,
		text_encoding = 1,
		user_version = 0,
		incremental_vacuum = 0,
		application_id = 0,
		version_valid_for = 1,
		sqlite_version = 3053004,
	}
}

