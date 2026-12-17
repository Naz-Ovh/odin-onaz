// Read-side index B-tree lookup: prefix lower-bound seek and unique checks.
package sqlite

import "base:runtime"

@(private, require_results)
index_cell_compare_prefix :: proc(
	p: ^Pager,
	cell: []u8,
	interior: bool,
	target: []Mem,
	allocator: runtime.Allocator,
) -> (int, Error) {
	payload, owned, perr := index_cell_payload(p, cell, interior, allocator)
	if perr != .None {
		return 0, perr
	}
	defer if owned {
		delete(payload, allocator)
	}
	vals: [INDEX_KEY_STACK]Value
	count, rerr := record_parse(payload, vals[:])
	if rerr != .None {
		return 0, rerr
	}
	for i in 0 ..< len(target) {
		if i >= count {
			return -1, .None
		}
		cmp := sqlite_compare(mem_from_value(vals[i]), target[i])
		if cmp != 0 {
			return cmp, .None
		}
	}
	return 0, .None
}

@(private, require_results)
cursor_index_seek_prefix :: proc(c: ^BTree_Cursor, target: []Mem) -> Error {
	if c == nil || c.pager == nil {
		return .Invalid_Argument
	}
	if !c.is_index || len(target) == 0 || len(target) > MAX_INDEX_COLS {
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
		if !page_is_index(info.page_type) {
			return .Corrupt_Page
		}
		usable := int(c.pager.usable_size)
		interior := info.page_type == PAGE_TYPE_INDEX_INTERIOR
		lo := info.cell_count
		for i in 0 ..< info.cell_count {
			offset, oerr := cell_offset(page, info, i, usable)
			if oerr != .None {
				return oerr
			}
			clen, lerr := index_cell_length(c.pager, page, info, i)
			if lerr != .None {
				return lerr
			}
			cell := page[offset:offset + clen]
			cmp, cerr := index_cell_compare_prefix(
				c.pager, cell, interior, target, c.allocator)
			if cerr != .None {
				return cerr
			}
			if cmp >= 0 {
				lo = i
				break
			}
		}
		if !interior {
			if c.depth >= MAX_BTREE_DEPTH {
				return .Corrupt_Database
			}
			c.stack[c.depth] = Cursor_Frame{
				pgno = pgno,
				page_type = info.page_type,
				index = lo,
				phase = .Child,
			}
			c.depth += 1
			return advance_entry(c)
		}
		child, cerr := page_child(page, info, lo, usable)
		if cerr != .None {
			return cerr
		}
		c.stack[c.depth] = Cursor_Frame{
			pgno = pgno,
			page_type = info.page_type,
			index = lo,
			phase = .Cell,
		}
		c.depth += 1
		pgno = child
	}
}

@(private, require_results)
index_find_prefix :: proc(
	p: ^Pager,
	idx: ^Index_Def,
	prefix: []Value,
	skip_rowid: i64,
	has_skip: bool,
	allocator: runtime.Allocator,
) -> (found: bool, rowid: i64, err: Error) {
	if idx == nil || len(prefix) != len(idx.columns) || len(prefix) > MAX_INDEX_COLS {
		return false, 0, .Invalid_Argument
	}
	target: [INDEX_KEY_STACK]Mem
	for i in 0 ..< len(prefix) {
		target[i] = mem_from_value(prefix[i])
	}
	cursor: BTree_Cursor
	if cerr := cursor_init(&cursor, p, idx.root_page, allocator); cerr != .None {
		return false, 0, cerr
	}
	defer cursor_destroy(&cursor)
	serr := cursor_index_seek_prefix(&cursor, target[:len(prefix)])
	if serr == .Not_Found {
		return false, 0, .None
	}
	if serr != .None {
		return false, 0, serr
	}
	payload, perr := cursor_payload(&cursor)
	if perr != .None {
		return false, 0, perr
	}
	vals: [INDEX_KEY_STACK]Value
	count, rerr := record_parse(payload, vals[:])
	if rerr != .None {
		return false, 0, rerr
	}
	if count < len(prefix) + 1 {
		return false, 0, .Corrupt_Record
	}
	if !index_values_equal_prefix(vals[:], prefix, len(prefix)) {
		return false, 0, .None
	}
	rid, ok := vals[len(prefix)].(i64)
	if !ok {
		return false, 0, .Corrupt_Record
	}
	if has_skip && rid == skip_rowid {
		return false, 0, .None
	}
	return true, rid, .None
}
