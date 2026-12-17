// Table B-tree page rewriting, cell codecs, overflow chains and root creation.
package sqlite

import "base:runtime"

@(private = "package")
Cell_Array :: [dynamic][]u8

@(private = "package")
cells_destroy :: proc(cells: ^[dynamic][]u8, allocator: runtime.Allocator) {
	for i in 0 ..< len(cells^) {
		if raw_data(cells^[i]) != nil {
			delete(cells^[i], allocator)
		}
	}
	delete(cells^)
	cells^ = {}
}

@(private = "package", require_results)
cell_clone :: proc(cell: []u8, allocator: runtime.Allocator) -> ([]u8, Error) {
	out, aerr := make([]u8, len(cell), allocator)
	if aerr != nil {
		return nil, .Out_Of_Memory
	}
	copy(out, cell)
	return out, .None
}

@(private = "package", require_results)
btree_page_header_offset :: proc(pgno: u32) -> int {
	return HEADER_SIZE if pgno == 1 else 0
}

@(private = "package", require_results)
btree_page_header_size :: proc(page_type: u8) -> int {
	return 12 if page_type == PAGE_TYPE_TABLE_INTERIOR || page_type == PAGE_TYPE_INDEX_INTERIOR else 8
}

@(private = "package", require_results)
leaf_cell_length :: proc(page: []u8, info: Page_Info, index, usable: int) -> (int, Error) {
	offset, oerr := cell_offset(page, info, index, usable)
	if oerr != .None {
		return 0, oerr
	}
	payload_u64, psize, perr := decode_varint_at(page[:usable], offset)
	if perr != .None || psize <= 0 {
		return 0, .Corrupt_Page
	}
	_, rsize, rerr := decode_varint_at(page[:usable], offset + psize)
	if rerr != .None || rsize <= 0 {
		return 0, .Corrupt_Page
	}
	local, overflow, lerr := local_payload_size(payload_u64, u32(usable), true)
	if lerr != .None {
		return 0, lerr
	}
	if local > u64(usable) {
		return 0, .Corrupt_Page
	}
	total := psize + rsize + int(local) + (4 if overflow else 0)
	if offset + total > usable {
		return 0, .Corrupt_Page
	}
	return total, .None
}

@(private = "package", require_results)
interior_cell_length :: proc(page: []u8, info: Page_Info, index, usable: int) -> (int, Error) {
	offset, oerr := cell_offset(page, info, index, usable)
	if oerr != .None {
		return 0, oerr
	}
	if offset + 4 > usable {
		return 0, .Corrupt_Page
	}
	_, ksize, kerr := decode_varint_at(page[:usable], offset + 4)
	if kerr != .None || ksize <= 0 {
		return 0, .Corrupt_Page
	}
	total := 4 + ksize
	if offset + total > usable {
		return 0, .Corrupt_Page
	}
	return total, .None
}

// btree_read_cells copies every cell of a table page into owned byte slices.
@(require_results)
btree_read_cells :: proc(
	p: ^Pager,
	pgno: u32,
	allocator := context.allocator,
) -> (page_type: u8, cells: [dynamic][]u8, rightmost: u32, err: Error) {
	page, perr := pager_get_page(p, pgno)
	if perr != .None {
		return 0, cells, 0, perr
	}
	info, ierr := parse_btree_page(page, p.usable_size, pgno)
	if ierr != .None {
		return 0, cells, 0, ierr
	}
	if info.page_type != PAGE_TYPE_TABLE_LEAF && info.page_type != PAGE_TYPE_TABLE_INTERIOR {
		return 0, cells, 0, .Corrupt_Page
	}
	cells = make([dynamic][]u8, 0, info.cell_count, allocator)
	ok := false
	defer if !ok {
		for i in 0 ..< len(cells) {
			delete(cells[i], allocator)
		}
		delete(cells)
		cells = {}
	}
	usable := int(p.usable_size)
	for i in 0 ..< info.cell_count {
		offset, oerr := cell_offset(page, info, i, usable)
		if oerr != .None {
			return 0, cells, 0, oerr
		}
		clen := 0
		if info.page_type == PAGE_TYPE_TABLE_LEAF {
			clen, err = leaf_cell_length(page, info, i, usable)
		} else {
			clen, err = interior_cell_length(page, info, i, usable)
		}
		if err != .None {
			return 0, cells, 0, err
		}
		buf, aerr := make([]u8, clen, allocator)
		if aerr != nil {
			return 0, cells, 0, .Out_Of_Memory
		}
		copy(buf, page[offset:offset + clen])
		if _, app_err := append(&cells, buf); app_err != nil {
			delete(buf)
			return 0, cells, 0, .Out_Of_Memory
		}
	}
	ok = true
	return info.page_type, cells, info.rightmost_child, .None
}

@(private = "package", require_results)
leaf_cell_rowid :: proc(cell: []u8) -> (i64, Error) {
	_, psize, perr := decode_varint_at(cell, 0)
	if perr != .None || psize <= 0 || psize >= len(cell) {
		return 0, .Corrupt_Page
	}
	rowid, rsize, rerr := decode_varint_at(cell, psize)
	if rerr != .None || rsize <= 0 {
		return 0, .Corrupt_Page
	}
	return i64(rowid), .None
}

@(private = "package", require_results)
interior_cell_key :: proc(cell: []u8) -> (i64, Error) {
	if len(cell) < 5 {
		return 0, .Corrupt_Page
	}
	key, ksize, kerr := decode_varint_at(cell, 4)
	if kerr != .None || ksize <= 0 {
		return 0, .Corrupt_Page
	}
	return i64(key), .None
}

@(private = "package", require_results)
interior_cell_child :: proc(cell: []u8) -> (u32, Error) {
	if len(cell) < 4 {
		return 0, .Corrupt_Page
	}
	child := be32(cell[:4])
	if child == 0 {
		return 0, .Corrupt_Page
	}
	return child, .None
}

@(private = "package", require_results)
make_interior_cell :: proc(
	child: u32,
	key: i64,
	allocator: runtime.Allocator,
) -> ([]u8, Error) {
	ksize := varint_size(u64(key))
	out, aerr := make([]u8, 4 + ksize, allocator)
	if aerr != nil {
		return nil, .Out_Of_Memory
	}
	store_be32(out, 0, child)
	_ = encode_varint(u64(key), out[4:])
	return out, .None
}

// btree_page_fits reports whether header, pointers and cells fit in the page.
@(private = "package", require_results)
btree_page_fits :: proc(
	p: ^Pager,
	pgno: u32,
	page_type: u8,
	cells: [][]u8,
) -> bool {
	hs := btree_page_header_size(page_type)
	off := btree_page_header_offset(pgno)
	total := off + hs + len(cells) * 2
	for cell in cells {
		total += len(cell)
	}
	return total <= int(p.usable_size)
}

// btree_write_page rewrites a table page from packed cells with no freeblocks.
@(require_results)
btree_write_page :: proc(
	p: ^Pager,
	pgno: u32,
	page_type: u8,
	cells: [][]u8,
	rightmost: u32,
) -> Error {
	if page_type != PAGE_TYPE_TABLE_LEAF && page_type != PAGE_TYPE_TABLE_INTERIOR {
		return .Invalid_Argument
	}
	if page_type == PAGE_TYPE_TABLE_INTERIOR && rightmost == 0 {
		return .Invalid_Argument
	}
	if !btree_page_fits(p, pgno, page_type, cells) {
		return .Corrupt_Database
	}
	page, perr := pager_get_write_page(p, pgno)
	if perr != .None {
		return perr
	}
	usable := int(p.usable_size)
	if usable > len(page) {
		return .Corrupt_Page
	}
	off := btree_page_header_offset(pgno)
	if off + 12 > usable {
		return .Corrupt_Page
	}
	for i := off; i < usable; i += 1 {
		page[i] = 0
	}
	hs := btree_page_header_size(page_type)
	page[off] = page_type
	store_be16(page, off + 3, u16(len(cells)))
	page[off + 7] = 0
	if page_type == PAGE_TYPE_TABLE_INTERIOR {
		store_be32(page, off + 8, rightmost)
	}
	content_start := usable
	for i in 0 ..< len(cells) {
		clen := len(cells[i])
		content_start -= clen
		copy(page[content_start:content_start + clen], cells[i])
		store_be16(page, off + hs + i * 2, u16(content_start))
	}
	raw_start: u16 = 0
	if content_start > 0 && content_start < 65536 {
		raw_start = u16(content_start)
	}
	store_be16(page, off + 5, raw_start)
	return .None
}

// btree_create_table_root initializes pgno as an empty table leaf page.
@(require_results)
btree_create_table_root :: proc(p: ^Pager, pgno: u32) -> Error {
	if p == nil {
		return .Invalid_Argument
	}
	return btree_write_page(p, pgno, PAGE_TYPE_TABLE_LEAF, nil, 0)
}

// btree_max_rowid returns the largest rowid in the table tree, if nonempty.
@(require_results)
btree_max_rowid :: proc(p: ^Pager, root_page: u32) -> (rowid: i64, found: bool, err: Error) {
	if p == nil {
		return 0, false, .Invalid_Argument
	}
	pgno := root_page
	for depth := 0; depth < MAX_BTREE_DEPTH; depth += 1 {
		page, perr := pager_get_page(p, pgno)
		if perr != .None {
			return 0, false, perr
		}
		info, ierr := parse_btree_page(page, p.usable_size, pgno)
		if ierr != .None {
			return 0, false, ierr
		}
		if info.page_type == PAGE_TYPE_TABLE_LEAF {
			if info.cell_count == 0 {
				return 0, false, .None
			}
			rid, rerr := table_leaf_rowid(page, info, info.cell_count - 1, int(p.usable_size))
			if rerr != .None {
				return 0, false, rerr
			}
			return rid, true, .None
		}
		if info.page_type != PAGE_TYPE_TABLE_INTERIOR {
			return 0, false, .Corrupt_Page
		}
		if info.rightmost_child == 0 || info.rightmost_child > p.total_pages {
			return 0, false, .Corrupt_Page
		}
		pgno = info.rightmost_child
	}
	return 0, false, .Corrupt_Database
}

// btree_encode_leaf_cell builds a table leaf cell, allocating overflow pages.
@(require_results)
btree_encode_leaf_cell :: proc(
	p: ^Pager,
	rowid: i64,
	payload: []u8,
	allocator := context.allocator,
) -> ([]u8, Error) {
	local_u64, has_overflow, lerr := local_payload_size(u64(len(payload)), p.usable_size, true)
	if lerr != .None {
		return nil, lerr
	}
	local := int(local_u64)
	overflow_first: u32 = 0
	if has_overflow {
		if p.usable_size <= 4 {
			return nil, .Corrupt_Page
		}
		chunk_cap := int(p.usable_size) - 4
		remaining := len(payload) - local
		if remaining <= 0 {
			return nil, .Corrupt_Page
		}
		n_chunks := (remaining + chunk_cap - 1) / chunk_cap
		pages, perr := make([]u32, n_chunks, allocator)
		if perr != nil {
			return nil, .Out_Of_Memory
		}
		defer delete(pages, allocator)
		for i in 0 ..< n_chunks {
			pg, aerr := pager_alloc_page(p)
			if aerr != .None {
				return nil, aerr
			}
			pages[i] = pg
		}
		copied := 0
		for i in 0 ..< n_chunks {
			page, werr := pager_get_write_page(p, pages[i])
			if werr != .None {
				return nil, werr
			}
			for j in 0 ..< len(page) {
				page[j] = 0
			}
			next: u32 = 0
			if i + 1 < n_chunks {
				next = pages[i + 1]
			}
			store_be32(page, 0, next)
			chunk := min(chunk_cap, remaining - copied)
			copy(page[4:4 + chunk], payload[local + copied:local + copied + chunk])
			copied += chunk
		}
		overflow_first = pages[0]
	}
	psize := varint_size(u64(len(payload)))
	rsize := varint_size(u64(rowid))
	total := psize + rsize + local + (4 if has_overflow else 0)
	out, oerr := make([]u8, total, allocator)
	if oerr != nil {
		return nil, .Out_Of_Memory
	}
	pos := encode_varint(u64(len(payload)), out)
	pos += encode_varint(u64(rowid), out[pos:])
	copy(out[pos:pos + local], payload[:local])
	pos += local
	if has_overflow {
		store_be32(out, pos, overflow_first)
	}
	return out, .None
}
