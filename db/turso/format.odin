// SQLite-compatible database header, varint and record decoders.
package turso

// Size and magic of the SQLite database header.
HEADER_SIZE :: 100
HEADER_MAGIC :: "SQLite format 3\x00"
MIN_PAGE_SIZE :: 512
MAX_PAGE_SIZE :: 65536

// Decoded 100-byte SQLite database header.
Header :: struct {
	page_size:          u32,
	write_version:      u8,
	read_version:       u8,
	reserved_space:     u8,
	max_payload_frac:   u8,
	min_payload_frac:   u8,
	leaf_payload_frac:  u8,
	change_counter:     u32,
	database_size:      u32,
	freelist_trunk:     u32,
	freelist_pages:     u32,
	schema_cookie:      u32,
	schema_format:      u32,
	default_cache_size: i32,
	largest_root_page:  u32,
	text_encoding:      u32,
	user_version:       u32,
	incremental_vacuum: u32,
	application_id:     u32,
	version_valid_for:  u32,
	sqlite_version:     u32,
}

// Borrowed SQLite record value; nil represents SQL NULL.
Value :: union {
	i64,
	f64,
	[]u8,
	string,
}

@(private = "package")
read_u16_be :: proc(b: []u8) -> u16 {
	return (u16(b[0]) << 8) | u16(b[1])
}

@(private = "package")
read_u32_be :: proc(b: []u8) -> u32 {
	return (u32(b[0]) << 24) | (u32(b[1]) << 16) | (u32(b[2]) << 8) | u32(b[3])
}

@(private = "package")
read_u32_le :: proc(b: []u8) -> u32 {
	return u32(b[0]) | (u32(b[1]) << 8) | (u32(b[2]) << 16) | (u32(b[3]) << 24)
}

@(private = "package")
read_u64_be :: proc(b: []u8) -> u64 {
	v := u64(0)
	for byte in b {
		v = (v << 8) | u64(byte)
	}
	return v
}

@(require_results)
parse_header :: proc(data: []u8) -> (h: Header, err: Error) {
	if len(data) < HEADER_SIZE {
		return {}, .Invalid_Header
	}
	if string(data[:16]) != HEADER_MAGIC {
		return {}, .Invalid_Header
	}
	raw_page_size := read_u16_be(data[16:18])
	page_size := u32(raw_page_size)
	if raw_page_size == 1 {
		page_size = 65536
	}
	if page_size < MIN_PAGE_SIZE || page_size > MAX_PAGE_SIZE || (page_size & (page_size - 1)) != 0 {
		return {}, .Invalid_Header
	}
	write_version := data[18]
	read_version := data[19]
	if (write_version != 1 && write_version != 2) || (read_version != 1 && read_version != 2) {
		return {}, .Invalid_Header
	}
	reserved_space := data[20]
	if u32(reserved_space) >= page_size {
		return {}, .Invalid_Header
	}
	if data[21] != 64 || data[22] != 32 || data[23] != 32 {
		return {}, .Invalid_Header
	}
	schema_format := read_u32_be(data[44:48])
	if schema_format > 4 {
		return {}, .Invalid_Header
	}
	return Header{
		page_size          = page_size,
		write_version      = write_version,
		read_version       = read_version,
		reserved_space     = reserved_space,
		max_payload_frac   = data[21],
		min_payload_frac   = data[22],
		leaf_payload_frac  = data[23],
		change_counter     = read_u32_be(data[24:28]),
		database_size      = read_u32_be(data[28:32]),
		freelist_trunk     = read_u32_be(data[32:36]),
		freelist_pages     = read_u32_be(data[36:40]),
		schema_cookie      = read_u32_be(data[40:44]),
		schema_format      = schema_format,
		default_cache_size = i32(read_u32_be(data[48:52])),
		largest_root_page  = read_u32_be(data[52:56]),
		text_encoding      = read_u32_be(data[56:60]),
		user_version       = read_u32_be(data[60:64]),
		incremental_vacuum = read_u32_be(data[64:68]),
		application_id     = read_u32_be(data[68:72]),
		version_valid_for  = read_u32_be(data[92:96]),
		sqlite_version     = read_u32_be(data[96:100]),
	}, .None
}

@(require_results)
parse_varint :: proc(data: []u8) -> (value: u64, n: int, err: Error) {
	if len(data) == 0 {
		return 0, 0, .Corrupt_Record
	}
	v := u64(0)
	for i in 0 ..< 8 {
		if i >= len(data) {
			return 0, 0, .Corrupt_Record
		}
		b := data[i]
		v = (v << 7) | u64(b & 0x7f)
		if (b & 0x80) == 0 {
			return v, i + 1, .None
		}
	}
	if len(data) < 9 {
		return 0, 0, .Corrupt_Record
	}
	v = (v << 8) | u64(data[8])
	return v, 9, .None
}

@(private = "package")
_serial_size :: proc(serial_type: u64) -> (size: u64, ok: bool) {
	switch serial_type {
	case 0, 8, 9:
		return 0, true
	case 1:
		return 1, true
	case 2:
		return 2, true
	case 3:
		return 3, true
	case 4:
		return 4, true
	case 5:
		return 6, true
	case 6:
		return 8, true
	case 7:
		return 8, true
	case 10, 11:
		return 0, false
	case:
		if serial_type >= 12 {
			if (serial_type & 1) == 0 {
				return (serial_type - 12) / 2, true
			}
			return (serial_type - 13) / 2, true
		}
		return 0, false
	}
}

@(private = "package")
_signed_be :: proc(b: []u8) -> i64 {
	v := u64(0)
	if len(b) > 0 && (b[0] & 0x80) != 0 {
		v = ~u64(0)
	}
	for byte in b {
		v = (v << 8) | u64(byte)
	}
	return i64(v)
}

// Decodes one SQLite record into an allocated Value slice; slices borrow payload.
@(require_results)
parse_record :: proc(payload: []u8, allocator := context.allocator) -> (values: []Value, err: Error) {
	header_size_u64, header_varint_len, varint_err := parse_varint(payload)
	if varint_err != .None {
		return nil, .Corrupt_Record
	}
	if header_size_u64 < u64(header_varint_len) || header_size_u64 > u64(len(payload)) {
		return nil, .Corrupt_Record
	}
	header_size := int(header_size_u64)
	out: [dynamic]Value
	out.allocator = allocator
	pos := header_varint_len
	body := header_size
	for pos < header_size {
		if pos > header_size || pos >= len(payload) {
			delete(out[:], allocator)
			return nil, .Corrupt_Record
		}
		serial_type, n, serr := parse_varint(payload[pos:header_size])
		if serr != .None || n <= 0 || n > header_size - pos {
			delete(out[:], allocator)
			return nil, .Corrupt_Record
		}
		pos += n
		size, ok := _serial_size(serial_type)
		if !ok || size > u64(len(payload) - body) {
			delete(out[:], allocator)
			return nil, .Corrupt_Record
		}
		end := body + int(size)
		val: Value
		switch serial_type {
		case 0:
			val = nil
		case 1, 2, 3, 4, 5, 6:
			val = _signed_be(payload[body:end])
		case 7:
			val = transmute(f64)read_u64_be(payload[body:end])
		case 8:
			val = i64(0)
		case 9:
			val = i64(1)
		case 10, 11:
			delete(out[:], allocator)
			return nil, .Corrupt_Record
		case:
			if (serial_type & 1) == 0 {
				val = payload[body:end]
			} else {
				val = string(payload[body:end])
			}
		}
		if _, aerr := append(&out, val); aerr != nil {
			delete(out[:], allocator)
			return nil, .Out_Of_Memory
		}
		body = end
	}
	return out[:], .None
}

// SQLite b-tree page type bytes and traversal limits.
// SQLite b-tree page type bytes.
BTREE_PAGE_INDEX_INTERIOR :: u8(0x02)
BTREE_PAGE_TABLE_INTERIOR :: u8(0x05)
BTREE_PAGE_INDEX_LEAF :: u8(0x0a)
BTREE_PAGE_TABLE_LEAF :: u8(0x0d)
BTREE_MAX_DEPTH :: 32

BTree_Page_Header :: struct {
	page_type:          u8,
	cell_count:         int,
	cell_content_start: int,
	right_child:        u32,
	header_start:       int,
	header_size:        int,
	usable_size:        int,
}

BTree_Cell :: struct {
	rowid:           i64,
	child_page:      u32,
	payload_size:    u64,
	local_payload:   []u8,
	first_overflow:  u32,
	has_overflow:    bool,
}

@(require_results)
parse_btree_page_header :: proc(page: []u8, page_no: u32, usable_size: u32) -> (h: BTree_Page_Header, err: Error) {
	usable := int(usable_size)
	if usable < 8 || usable > len(page) {
		return {}, .Corrupt_Page
	}
	header_start := page_no == 1 ? HEADER_SIZE : 0
	if header_start + 8 > usable {
		return {}, .Corrupt_Page
	}
	page_type := page[header_start]
	interior := page_type == BTREE_PAGE_INDEX_INTERIOR || page_type == BTREE_PAGE_TABLE_INTERIOR
	if !interior && page_type != BTREE_PAGE_INDEX_LEAF && page_type != BTREE_PAGE_TABLE_LEAF {
		return {}, .Corrupt_Page
	}
	header_size := interior ? 12 : 8
	if header_start + header_size > usable {
		return {}, .Corrupt_Page
	}
	cell_count := int(read_u16_be(page[header_start + 3:header_start + 5]))
	cell_content_start := int(read_u16_be(page[header_start + 5:header_start + 7]))
	ptr_start := header_start + header_size
	if cell_count * 2 > usable - ptr_start {
		return {}, .Corrupt_Page
	}
	right_child := u32(0)
	if interior {
		right_child = read_u32_be(page[header_start + 8:header_start + 12])
	}
	return BTree_Page_Header{
		page_type          = page_type,
		cell_count         = cell_count,
		cell_content_start = cell_content_start,
		right_child        = right_child,
		header_start       = header_start,
		header_size        = header_size,
		usable_size        = usable,
	}, .None
}

@(private = "package")
_cell_pointer :: proc(page: []u8, h: BTree_Page_Header, index: int) -> (offset: int, err: Error) {
	if index < 0 || index >= h.cell_count {
		return 0, .Corrupt_Page
	}
	ptr_off := h.header_start + h.header_size + index * 2
	if ptr_off < 0 || ptr_off + 2 > len(page) {
		return 0, .Corrupt_Page
	}
	off := int(read_u16_be(page[ptr_off:ptr_off + 2]))
	ptr_end := h.header_start + h.header_size + h.cell_count * 2
	if off < ptr_end || off >= h.usable_size {
		return 0, .Corrupt_Page
	}
	return off, .None
}

@(private = "package")
_cell_varint :: proc(page: []u8, off: int, usable: int) -> (value: u64, n: int, err: Error) {
	if off < 0 || off >= usable || usable > len(page) {
		return 0, 0, .Corrupt_Page
	}
	val, count, verr := parse_varint(page[off:usable])
	if verr != .None || count <= 0 || count > usable - off {
		return 0, 0, .Corrupt_Page
	}
	return val, count, .None
}

@(private = "package")
_payload_local_size :: proc(payload_size: u64, usable: int, table_leaf: bool) -> (local: int, ok: bool) {
	if usable < 480 {
		return 0, false
	}
	u := u64(usable)
	max_local: u64
	min_local: u64
	if table_leaf {
		max_local = u - 35
		min_local = ((u - 12) * 32 / 255) - 23
	} else {
		max_local = ((u - 12) * 64 / 255) - 23
		min_local = ((u - 12) * 32 / 255) - 23
	}
	if payload_size <= max_local {
		return int(payload_size), true
	}
	if payload_size < min_local {
		return 0, false
	}
	k := min_local + ((payload_size - min_local) % (u - 4))
	if k > max_local {
		k = min_local
	}
	if k > payload_size {
		return 0, false
	}
	return int(k), true
}

@(private = "package")
_finish_payload_cell :: proc(
	page: []u8,
	cell: ^BTree_Cell,
	payload_size: u64,
	payload_off: int,
	usable: int,
	table_leaf: bool,
) -> (BTree_Cell, Error) {
	local_sz, ok := _payload_local_size(payload_size, usable, table_leaf)
	if !ok || payload_off < 0 || payload_off > usable || local_sz > usable - payload_off {
		return {}, .Corrupt_Page
	}
	local_end := payload_off + local_sz
	has_overflow := payload_size > u64(local_sz)
	extra := has_overflow ? 4 : 0
	if extra > usable - local_end {
		return {}, .Corrupt_Page
	}
	cell.payload_size = payload_size
	cell.local_payload = page[payload_off:local_end]
	cell.has_overflow = has_overflow
	if has_overflow {
		overflow := read_u32_be(page[local_end:local_end + 4])
		if overflow == 0 {
			return {}, .Corrupt_Page
		}
		cell.first_overflow = overflow
	}
	return cell^, .None
}

// Parses one b-tree cell of page_type at an absolute page offset.
@(require_results)
parse_cell :: proc(
	page: []u8,
	page_no: u32,
	page_type: u8,
	cell_offset: int,
	usable_size: u32,
) -> (cell: BTree_Cell, err: Error) {
	usable := int(usable_size)
	if usable < 480 || usable > len(page) || cell_offset < 0 || cell_offset >= usable {
		return {}, .Corrupt_Page
	}
	off := cell_offset
	switch page_type {
	case BTREE_PAGE_TABLE_INTERIOR:
		if usable - off < 4 {
			return {}, .Corrupt_Page
		}
		child := read_u32_be(page[off:off + 4])
		off += 4
		if child == 0 {
			return {}, .Corrupt_Page
		}
		rv, rn, rerr := _cell_varint(page, off, usable)
		if rerr != .None {
			return {}, rerr
		}
		off += rn
		if off > usable {
			return {}, .Corrupt_Page
		}
		return BTree_Cell{rowid = i64(rv), child_page = child}, .None
	case BTREE_PAGE_INDEX_INTERIOR:
		if usable - off < 4 {
			return {}, .Corrupt_Page
		}
		child := read_u32_be(page[off:off + 4])
		off += 4
		if child == 0 {
			return {}, .Corrupt_Page
		}
		psize, pn, perr := _cell_varint(page, off, usable)
		if perr != .None {
			return {}, perr
		}
		off += pn
		cell.child_page = child
		return _finish_payload_cell(page, &cell, psize, off, usable, false)
	case BTREE_PAGE_TABLE_LEAF:
		psize, pn, perr := _cell_varint(page, off, usable)
		if perr != .None {
			return {}, perr
		}
		off += pn
		rv, rn, rerr := _cell_varint(page, off, usable)
		if rerr != .None {
			return {}, rerr
		}
		off += rn
		cell.rowid = i64(rv)
		return _finish_payload_cell(page, &cell, psize, off, usable, true)
	case BTREE_PAGE_INDEX_LEAF:
		psize, pn, perr := _cell_varint(page, off, usable)
		if perr != .None {
			return {}, perr
		}
		off += pn
		return _finish_payload_cell(page, &cell, psize, off, usable, false)
	}
	return {}, .Corrupt_Page
}
