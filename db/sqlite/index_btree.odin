// Index B-tree shared codecs: cell payload views, key comparison and page I/O.
package sqlite

import "base:runtime"

MAX_INDEX_COLS :: 31

@(private = "package")
INDEX_KEY_STACK :: 32

@(private, require_results)
index_compare_payloads :: proc(a, b: []u8) -> (int, Error) {
	av, bv: [INDEX_KEY_STACK]Value
	ac, aerr := record_parse(a, av[:])
	if aerr != .None {
		return 0, aerr
	}
	bc, berr := record_parse(b, bv[:])
	if berr != .None {
		return 0, berr
	}
	n := min(ac, bc)
	for i in 0 ..< n {
		cmp := sqlite_compare(mem_from_value(av[i]), mem_from_value(bv[i]))
		if cmp != 0 {
			return cmp, .None
		}
	}
	if ac < bc {
		return -1, .None
	}
	if ac > bc {
		return 1, .None
	}
	return 0, .None
}

@(private, require_results)
index_values_have_null :: proc(values: []Value) -> bool {
	for v in values {
		if v == nil {
			return true
		}
	}
	return false
}

@(private, require_results)
index_values_equal_prefix :: proc(a, b: []Value, count: int) -> bool {
	if len(a) < count || len(b) < count {
		return false
	}
	for i in 0 ..< count {
		if sqlite_compare(mem_from_value(a[i]), mem_from_value(b[i])) != 0 {
			return false
		}
	}
	return true
}

@(private = "package", require_results)
index_cell_components :: proc(
	p: ^Pager,
	cell: []u8,
	interior: bool,
) -> (local: []u8, total: u64, overflow_pg: u32, has_overflow: bool, err: Error) {
	pos := 4 if interior else 0
	if pos >= len(cell) {
		return nil, 0, 0, false, .Corrupt_Page
	}
	payload_u64, psize, perr := decode_varint_at(cell, pos)
	if perr != .None || psize <= 0 {
		return nil, 0, 0, false, .Corrupt_Page
	}
	pos += psize
	loc_u64, over, lerr := local_payload_size(payload_u64, p.usable_size, false)
	if lerr != .None {
		return nil, 0, 0, false, lerr
	}
	if loc_u64 > u64(max(int)) || pos + int(loc_u64) > len(cell) {
		return nil, 0, 0, false, .Corrupt_Page
	}
	local = cell[pos:pos + int(loc_u64)]
	if over {
		if pos + int(loc_u64) + 4 > len(cell) {
			return nil, 0, 0, false, .Corrupt_Page
		}
		overflow_pg = be32(cell[pos + int(loc_u64):pos + int(loc_u64) + 4])
		if overflow_pg == 0 || overflow_pg > p.total_pages {
			return nil, 0, 0, false, .Corrupt_Page
		}
	}
	return local, payload_u64, overflow_pg, over, .None
}

@(private = "package", require_results)
index_cell_payload :: proc(
	p: ^Pager,
	cell: []u8,
	interior: bool,
	allocator: runtime.Allocator,
) -> (data: []u8, owned: bool, err: Error) {
	local, total_u64, overflow_pg, over, cerr := index_cell_components(p, cell, interior)
	if cerr != .None {
		return nil, false, cerr
	}
	if !over {
		return local, false, .None
	}
	if total_u64 > u64(max(int)) {
		return nil, false, .Corrupt_Page
	}
	total := int(total_u64)
	buf, aerr := make([]u8, total, allocator)
	if aerr != nil {
		return nil, false, .Out_Of_Memory
	}
	copy(buf[:len(local)], local)
	remaining := total - len(local)
	dst := len(local)
	pgno := overflow_pg
	hops := 0
	for remaining > 0 {
		hops += 1
		if u64(hops) > u64(p.total_pages) {
			delete(buf, allocator)
			return nil, false, .Overflow_Cycle
		}
		if pgno == 0 || pgno > p.total_pages {
			delete(buf, allocator)
			return nil, false, .Corrupt_Page
		}
		page, perr := pager_get_page(p, pgno)
		if perr != .None {
			delete(buf, allocator)
			return nil, false, perr
		}
		usable := int(p.usable_size)
		if usable <= 4 {
			delete(buf, allocator)
			return nil, false, .Corrupt_Page
		}
		next_pg := be32(page[:4])
		chunk := min(remaining, usable - 4)
		copy(buf[dst:dst + chunk], page[4:4 + chunk])
		dst += chunk
		remaining -= chunk
		pgno = next_pg
	}
	return buf, true, .None
}

@(private = "package", require_results)
index_payload_compare_cell :: proc(
	p: ^Pager,
	payload: []u8,
	cell: []u8,
	interior: bool,
	allocator: runtime.Allocator,
) -> (int, Error) {
	cell_payload, owned, perr := index_cell_payload(p, cell, interior, allocator)
	if perr != .None {
		return 0, perr
	}
	defer if owned {
		delete(cell_payload, allocator)
	}
	return index_compare_payloads(payload, cell_payload)
}

@(private)
index_cell_length :: proc(
	p: ^Pager,
	page: []u8,
	info: Page_Info,
	index: int,
) -> (int, Error) {
	usable := int(p.usable_size)
	offset, oerr := cell_offset(page, info, index, usable)
	if oerr != .None {
		return 0, oerr
	}
	interior := info.page_type == PAGE_TYPE_INDEX_INTERIOR
	pos := offset + (4 if interior else 0)
	if pos >= usable {
		return 0, .Corrupt_Page
	}
	payload_u64, psize, perr := decode_varint_at(page[:usable], pos)
	if perr != .None || psize <= 0 {
		return 0, .Corrupt_Page
	}
	local, overflow, lerr := local_payload_size(payload_u64, p.usable_size, false)
	if lerr != .None {
		return 0, lerr
	}
	if local > u64(usable) {
		return 0, .Corrupt_Page
	}
	total := (4 if interior else 0) + psize + int(local) + (4 if overflow else 0)
	if offset + total > usable {
		return 0, .Corrupt_Page
	}
	return total, .None
}

@(private, require_results)
btree_read_index_cells :: proc(
	p: ^Pager,
	pgno: u32,
	allocator: runtime.Allocator,
) -> (page_type: u8, cells: [dynamic][]u8, rightmost: u32, err: Error) {
	page, perr := pager_get_page(p, pgno)
	if perr != .None {
		return 0, cells, 0, perr
	}
	info, ierr := parse_btree_page(page, p.usable_size, pgno)
	if ierr != .None {
		return 0, cells, 0, ierr
	}
	if info.page_type != PAGE_TYPE_INDEX_LEAF && info.page_type != PAGE_TYPE_INDEX_INTERIOR {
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
		clen, cerr := index_cell_length(p, page, info, i)
		if cerr != .None {
			return 0, cells, 0, cerr
		}
		buf, aerr := make([]u8, clen, allocator)
		if aerr != nil {
			return 0, cells, 0, .Out_Of_Memory
		}
		copy(buf, page[offset:offset + clen])
		if _, app_err := append(&cells, buf); app_err != nil {
			delete(buf, allocator)
			return 0, cells, 0, .Out_Of_Memory
		}
	}
	ok = true
	return info.page_type, cells, info.rightmost_child, .None
}

@(private, require_results)
btree_write_index_page :: proc(
	p: ^Pager,
	pgno: u32,
	page_type: u8,
	cells: [][]u8,
	rightmost: u32,
) -> Error {
	if page_type != PAGE_TYPE_INDEX_LEAF && page_type != PAGE_TYPE_INDEX_INTERIOR {
		return .Invalid_Argument
	}
	if page_type == PAGE_TYPE_INDEX_INTERIOR && rightmost == 0 {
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
	if page_type == PAGE_TYPE_INDEX_INTERIOR {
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

@(private, require_results)
btree_create_index_root :: proc(p: ^Pager, pgno: u32) -> Error {
	if p == nil {
		return .Invalid_Argument
	}
	return btree_write_index_page(p, pgno, PAGE_TYPE_INDEX_LEAF, nil, 0)
}

@(private, require_results)
index_choose_split_m :: proc(
	p: ^Pager,
	page_type: u8,
	cells: [][]u8,
) -> int {
	n := len(cells)
	if n < 2 {
		return 1
	}
	hs := btree_page_header_size(page_type)
	budget := int(p.usable_size) - hs
	total := 0
	for cell in cells {
		total += len(cell) + 2
	}
	prefix := 0
	best := 1
	best_diff := max(int)
	found := false
	for m := 1; m < n; m += 1 {
		prefix += len(cells[m - 1]) + 2
		promoted_size := len(cells[m]) + 2
		left := prefix
		right := total - prefix - promoted_size
		if left > budget || right > budget {
			continue
		}
		diff := left - right
		if diff < 0 {
			diff = -diff
		}
		if !found || diff < best_diff {
			found = true
			best_diff = diff
			best = m
		}
	}
	return best
}
