// Read-only SQLite B-tree traversal for table and index pages. All offsets,
// counts and overflow chains are checked before use.
package sqlite

import "base:runtime"

PAGE_TYPE_INDEX_INTERIOR :: u8(0x02)
PAGE_TYPE_TABLE_INTERIOR :: u8(0x05)
PAGE_TYPE_INDEX_LEAF :: u8(0x0a)
PAGE_TYPE_TABLE_LEAF :: u8(0x0d)

MAX_BTREE_DEPTH :: 32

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

Frame_Phase :: enum {
	Child,
	Cell,
}

@(private = "package")
Cursor_Frame :: struct {
	pgno:      u32,
	page_type: u8,
	index:     int,
	phase:     Frame_Phase,
}

// BTree_Cursor walks one table or index B-tree in order. Payloads are borrowed
// until the next cursor step; overflow rows reuse an internal buffer.
BTree_Cursor :: struct {
	pager:          ^Pager,
	root_page:      u32,
	is_index:       bool,
	valid:          bool,
	rowid:          i64,
	payload:        []u8,
	stack:          [MAX_BTREE_DEPTH]Cursor_Frame,
	depth:          int,
	overflow_buf:   [dynamic]u8,
	visited_bits:   [dynamic]u8,
	visited_pages:  [dynamic]u32,
	allocator:      runtime.Allocator,
}

@(private = "package", require_results)
page_is_index :: proc(page_type: u8) -> bool {
	return page_type == PAGE_TYPE_INDEX_LEAF || page_type == PAGE_TYPE_INDEX_INTERIOR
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
max_payload_size :: proc(c: ^BTree_Cursor) -> u64 {
	return u64(c.pager.total_pages) * u64(c.pager.usable_size)
}

@(private = "package", require_results)
load_overflow_payload :: proc(c: ^BTree_Cursor, local: []u8, total_len_u64: u64, local_len: u64, first_pgno: u32) -> Error {
	if total_len_u64 > u64(max(int)) {
		return .Corrupt_Page
	}
	total_len := int(total_len_u64)
	if rerr := resize(&c.overflow_buf, total_len); rerr != nil {
		return .Out_Of_Memory
	}
	copy(c.overflow_buf[:int(local_len)], local)
	if first_pgno == 0 {
		return .Corrupt_Page
	}
	need_bits := (int(c.pager.total_pages) + 7) / 8
	if len(c.visited_bits) < need_bits {
		old_len := len(c.visited_bits)
		if rerr := resize(&c.visited_bits, need_bits); rerr != nil {
			return .Out_Of_Memory
		}
		for i in old_len ..< need_bits {
			c.visited_bits[i] = 0
		}
	}
	clear(&c.visited_pages)
	defer {
		for pg in c.visited_pages {
			bit := int(pg) - 1
			c.visited_bits[bit >> 3] &= ~(u8(1) << uint(bit & 7))
		}
		clear(&c.visited_pages)
	}
	remaining := total_len_u64 - local_len
	dst_offset := int(local_len)
	pgno := first_pgno
	hops := 0
	max_hops := u64(c.pager.total_pages)
	for remaining > 0 {
		hops += 1
		if u64(hops) > max_hops {
			return .Overflow_Cycle
		}
		if pgno == 0 {
			return .Corrupt_Page
		}
		if pgno > c.pager.total_pages {
			return .Page_Out_Of_Range
		}
		bit := int(pgno) - 1
		byte_index := bit >> 3
		mask := u8(1) << uint(bit & 7)
		if (c.visited_bits[byte_index] & mask) != 0 {
			return .Overflow_Cycle
		}
		if _, aerr := append(&c.visited_pages, pgno); aerr != nil {
			return .Out_Of_Memory
		}
		c.visited_bits[byte_index] |= mask
		page, perr := pager_get_page(c.pager, pgno)
		if perr != .None {
			return perr
		}
		usable := int(c.pager.usable_size)
		if usable <= 4 {
			return .Corrupt_Page
		}
		next_pgno := be32(page[:4])
		chunk := min(remaining, u64(usable - 4))
		copy(c.overflow_buf[dst_offset:dst_offset + int(chunk)], page[4:4 + int(chunk)])
		dst_offset += int(chunk)
		remaining -= chunk
		pgno = next_pgno
	}
	return .None
}

@(private = "package", require_results)
load_table_leaf_cell :: proc(c: ^BTree_Cursor, page: []u8, info: Page_Info, cell_index: int) -> Error {
	usable := int(c.pager.usable_size)
	offset, oerr := cell_offset(page, info, cell_index, usable)
	if oerr != .None {
		return oerr
	}
	payload_u64, payload_varint_size, perr := decode_varint_at(page[:usable], offset)
	if perr != .None {
		return .Corrupt_Page
	}
	pos := offset + payload_varint_size
	rowid_u64, rowid_size, rerr := decode_varint_at(page[:usable], pos)
	if rerr != .None {
		return .Corrupt_Page
	}
	pos += rowid_size
	if payload_u64 > max_payload_size(c) || payload_u64 > u64(max(int)) {
		return .Corrupt_Page
	}
	local, has_overflow, lerr := local_payload_size(payload_u64, c.pager.usable_size, true)
	if lerr != .None {
		return lerr
	}
	cell_end_u64 := u64(pos) + local + (has_overflow ? 4 : 0)
	if cell_end_u64 > u64(usable) {
		return .Corrupt_Page
	}
	if has_overflow {
		overflow_pgno := be32(page[pos + int(local):pos + int(local) + 4])
		if err := load_overflow_payload(c, page[pos:pos + int(local)], payload_u64, local, overflow_pgno); err != .None {
			return err
		}
		c.payload = c.overflow_buf[:]
	} else {
		c.payload = page[pos:pos + int(local)]
	}
	c.rowid = i64(rowid_u64)
	c.valid = true
	return .None
}

@(private = "package", require_results)
load_index_cell :: proc(c: ^BTree_Cursor, page: []u8, info: Page_Info, cell_index: int) -> Error {
	usable := int(c.pager.usable_size)
	offset, oerr := cell_offset(page, info, cell_index, usable)
	if oerr != .None {
		return oerr
	}
	pos := offset
	if info.page_type == PAGE_TYPE_INDEX_INTERIOR {
		if pos + 4 > usable {
			return .Corrupt_Page
		}
		pos += 4
	}
	payload_u64, payload_varint_size, perr := decode_varint_at(page[:usable], pos)
	if perr != .None {
		return .Corrupt_Page
	}
	pos += payload_varint_size
	if payload_u64 > max_payload_size(c) || payload_u64 > u64(max(int)) {
		return .Corrupt_Page
	}
	local, has_overflow, lerr := local_payload_size(payload_u64, c.pager.usable_size, false)
	if lerr != .None {
		return lerr
	}
	cell_end_u64 := u64(pos) + local + (has_overflow ? 4 : 0)
	if cell_end_u64 > u64(usable) {
		return .Corrupt_Page
	}
	if has_overflow {
		overflow_pgno := be32(page[pos + int(local):pos + int(local) + 4])
		if err := load_overflow_payload(c, page[pos:pos + int(local)], payload_u64, local, overflow_pgno); err != .None {
			return err
		}
		c.payload = c.overflow_buf[:]
	} else {
		c.payload = page[pos:pos + int(local)]
	}
	c.rowid = 0
	c.valid = true
	return .None
}

@(private = "package", require_results)
push_descend_leftmost :: proc(c: ^BTree_Cursor, start_pgno: u32) -> Error {
	pgno := start_pgno
	for {
		if c.depth >= MAX_BTREE_DEPTH {
			return .Corrupt_Database
		}
		page, perr := pager_get_page(c.pager, pgno)
		if perr != .None {
			return perr
		}
		info, ierr := parse_btree_page(page, c.pager.usable_size, pgno)
		if ierr != .None {
			return ierr
		}
		if page_is_index(info.page_type) != c.is_index {
			return .Corrupt_Page
		}
		switch info.page_type {
		case PAGE_TYPE_TABLE_LEAF, PAGE_TYPE_INDEX_LEAF:
			c.stack[c.depth] = Cursor_Frame{pgno = pgno, page_type = info.page_type, index = 0, phase = .Child}
			c.depth += 1
			return .None
		case PAGE_TYPE_TABLE_INTERIOR:
			child, cerr := page_child(page, info, 0, int(c.pager.usable_size))
			if cerr != .None {
				return cerr
			}
			c.stack[c.depth] = Cursor_Frame{pgno = pgno, page_type = info.page_type, index = 1, phase = .Child}
			c.depth += 1
			pgno = child
		case PAGE_TYPE_INDEX_INTERIOR:
			child, cerr := page_child(page, info, 0, int(c.pager.usable_size))
			if cerr != .None {
				return cerr
			}
			c.stack[c.depth] = Cursor_Frame{pgno = pgno, page_type = info.page_type, index = 0, phase = .Cell}
			c.depth += 1
			pgno = child
		}
	}
}

@(private = "package", require_results)
advance_entry :: proc(c: ^BTree_Cursor) -> Error {
	for {
		if c.depth == 0 {
			c.valid = false
			return .Not_Found
		}
		frame := &c.stack[c.depth - 1]
		page, perr := pager_get_page(c.pager, frame.pgno)
		if perr != .None {
			return perr
		}
		info, ierr := parse_btree_page(page, c.pager.usable_size, frame.pgno)
		if ierr != .None {
			return ierr
		}
		if info.page_type != frame.page_type || page_is_index(info.page_type) != c.is_index {
			return .Corrupt_Page
		}
		switch info.page_type {
		case PAGE_TYPE_TABLE_LEAF:
			if frame.index >= info.cell_count {
				c.depth -= 1
				continue
			}
			cell_index := frame.index
			frame.index += 1
			return load_table_leaf_cell(c, page, info, cell_index)
		case PAGE_TYPE_INDEX_LEAF:
			if frame.index >= info.cell_count {
				c.depth -= 1
				continue
			}
			cell_index := frame.index
			frame.index += 1
			return load_index_cell(c, page, info, cell_index)
		case PAGE_TYPE_TABLE_INTERIOR:
			if frame.index > info.cell_count {
				c.depth -= 1
				continue
			}
			child_index := frame.index
			frame.index += 1
			child, cerr := page_child(page, info, child_index, int(c.pager.usable_size))
			if cerr != .None {
				return cerr
			}
			if err := push_descend_leftmost(c, child); err != .None {
				return err
			}
			continue
		case PAGE_TYPE_INDEX_INTERIOR:
			if frame.phase == .Child {
				if frame.index > info.cell_count {
					c.depth -= 1
					continue
				}
				child_index := frame.index
				child, cerr := page_child(page, info, child_index, int(c.pager.usable_size))
				if cerr != .None {
					return cerr
				}
				frame.phase = .Cell
				if err := push_descend_leftmost(c, child); err != .None {
					return err
				}
				continue
			}
			if frame.index < info.cell_count {
				cell_index := frame.index
				frame.index += 1
				frame.phase = .Child
				return load_index_cell(c, page, info, cell_index)
			}
			c.depth -= 1
			continue
		}
	}
}

// cursor_init binds c to pager and validates the root page type.
@(require_results)
cursor_init :: proc(c: ^BTree_Cursor, pager: ^Pager, root_page: u32, allocator := context.allocator) -> Error {
	if c == nil || pager == nil {
		return .Invalid_Argument
	}
	c^ = {}
	if root_page == 0 || root_page > pager.total_pages {
		return .Page_Out_Of_Range
	}
	page, perr := pager_get_page(pager, root_page)
	if perr != .None {
		return perr
	}
	info, ierr := parse_btree_page(page, pager.usable_size, root_page)
	if ierr != .None {
		return ierr
	}
	c.pager = pager
	c.root_page = root_page
	c.allocator = allocator
	c.is_index = page_is_index(info.page_type)
	c.overflow_buf.allocator = allocator
	c.visited_bits.allocator = allocator
	c.visited_pages.allocator = allocator
	return .None
}

// cursor_destroy releases overflow scratch buffers and clears the cursor.
cursor_destroy :: proc(c: ^BTree_Cursor) {
	if c == nil {
		return
	}
	delete(c.overflow_buf)
	delete(c.visited_bits)
	delete(c.visited_pages)
	c^ = {}
}

// cursor_first positions at the first entry, or returns Not_Found if empty.
@(require_results)
cursor_first :: proc(c: ^BTree_Cursor) -> Error {
	if c == nil || c.pager == nil {
		return .Invalid_Argument
	}
	c.valid = false
	c.depth = 0
	c.payload = nil
	c.rowid = 0
	if err := push_descend_leftmost(c, c.root_page); err != .None {
		return err
	}
	return advance_entry(c)
}

// cursor_next advances to the next entry, or returns Not_Found at the end.
@(require_results)
cursor_next :: proc(c: ^BTree_Cursor) -> Error {
	if c == nil || c.pager == nil {
		return .Invalid_Argument
	}
	if !c.valid {
		return .Not_Found
	}
	c.valid = false
	c.payload = nil
	return advance_entry(c)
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

// cursor_seek_rowid positions at the first table row with rowid >= target.
// It returns Invalid_Argument on index cursors and Not_Found past the end.
@(require_results)
cursor_seek_rowid :: proc(c: ^BTree_Cursor, rowid: i64) -> Error {
	if c == nil || c.pager == nil {
		return .Invalid_Argument
	}
	if c.is_index {
		return .Invalid_Argument
	}
	c.valid = false
	c.depth = 0
	c.payload = nil
	pgno := c.root_page
	for {
		if c.depth >= MAX_BTREE_DEPTH {
			return .Corrupt_Database
		}
		page, perr := pager_get_page(c.pager, pgno)
		if perr != .None {
			return perr
		}
		info, ierr := parse_btree_page(page, c.pager.usable_size, pgno)
		if ierr != .None {
			return ierr
		}
		if page_is_index(info.page_type) {
			return .Corrupt_Page
		}
		switch info.page_type {
		case PAGE_TYPE_TABLE_LEAF:
			lo := 0
			hi := info.cell_count
			for lo < hi {
				mid := lo + (hi - lo) / 2
				mid_rowid, rerr := table_leaf_rowid(page, info, mid, int(c.pager.usable_size))
				if rerr != .None {
					return rerr
				}
				if mid_rowid < rowid {
					lo = mid + 1
				} else {
					hi = mid
				}
			}
			c.stack[c.depth] = Cursor_Frame{pgno = pgno, page_type = info.page_type, index = lo, phase = .Child}
			c.depth += 1
			return advance_entry(c)
		case PAGE_TYPE_TABLE_INTERIOR:
			lo := 0
			hi := info.cell_count
			for lo < hi {
				mid := lo + (hi - lo) / 2
				key, kerr := table_interior_key(page, info, mid, int(c.pager.usable_size))
				if kerr != .None {
					return kerr
				}
				if key < rowid {
					lo = mid + 1
				} else {
					hi = mid
				}
			}
			child, cerr := page_child(page, info, lo, int(c.pager.usable_size))
			if cerr != .None {
				return cerr
			}
			c.stack[c.depth] = Cursor_Frame{pgno = pgno, page_type = info.page_type, index = lo + 1, phase = .Child}
			c.depth += 1
			pgno = child
		case:
			return .Corrupt_Page
		}
	}
}

// cursor_rowid returns the current table rowid.
@(require_results)
cursor_rowid :: proc(c: ^BTree_Cursor) -> (i64, Error) {
	if c == nil {
		return 0, .Invalid_Argument
	}
	if !c.valid {
		return 0, .Not_Found
	}
	if c.is_index {
		return 0, .Invalid_Argument
	}
	return c.rowid, .None
}

// cursor_payload returns the current record payload, borrowed until the next
// cursor step or reset.
@(require_results)
cursor_payload :: proc(c: ^BTree_Cursor) -> ([]u8, Error) {
	if c == nil {
		return nil, .Invalid_Argument
	}
	if !c.valid {
		return nil, .Not_Found
	}
	return c.payload, .None
}

// cursor_valid reports whether the cursor points at an entry.
@(require_results)
cursor_valid :: proc(c: ^BTree_Cursor) -> bool {
	return c != nil && c.valid
}
