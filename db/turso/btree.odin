// Read-only SQLite table and index B-tree cursor with overflow-chain guard.
package turso

BTree_Kind :: enum {
	Table,
	Index,
}


Cursor_Frame :: struct {
	page_no:     u32,
	cell_count:  int,
	right_child: u32,
	next_action: int,
}

// State-machine cursor over one table or index B-tree.
BTree_Cursor :: struct {
	pager:            ^Pager,
	root_page:        u32,
	kind:             BTree_Kind,
	stack:            [BTREE_MAX_DEPTH]Cursor_Frame,
	depth:            int,
	valid:            bool,
	leaf_page:        u32,
	leaf_type:        u8,
	leaf_cell_index:  int,
	leaf_cell_count:  int,
	cell_offset:      int,
	rowid:            i64,
	payload_size:     u64,
	has_overflow:     bool,
	first_overflow:   u32,
	local_size:       int,
}

// Initializes a cursor over root_page of kind; the cursor holds no allocations.
cursor_init :: proc(c: ^BTree_Cursor, pager: ^Pager, root_page: u32, kind: BTree_Kind) -> Error {
	if c == nil || pager == nil {
		return .Invalid_Argument
	}
	if root_page == 0 || root_page > pager.page_count {
		return .Page_Out_Of_Range
	}
	c^ = BTree_Cursor{
		pager     = pager,
		root_page = root_page,
		kind      = kind,
	}
	return .None
}

@(private = "package")
_parse_page_for_cursor :: proc(c: ^BTree_Cursor, page: []u8, page_no: u32) -> (BTree_Page_Header, Error) {
	hdr, herr := parse_btree_page_header(page, page_no, c.pager.usable_size)
	if herr != .None {
		return {}, herr
	}
	ok := false
	switch c.kind {
	case .Table:
		ok = hdr.page_type == BTREE_PAGE_TABLE_LEAF || hdr.page_type == BTREE_PAGE_TABLE_INTERIOR
	case .Index:
		ok = hdr.page_type == BTREE_PAGE_INDEX_LEAF || hdr.page_type == BTREE_PAGE_INDEX_INTERIOR
	}
	if !ok {
		return {}, .Corrupt_Page
	}
	return hdr, .None
}

@(private = "package")
_is_leaf_type :: proc(page_type: u8) -> bool {
	return page_type == BTREE_PAGE_TABLE_LEAF || page_type == BTREE_PAGE_INDEX_LEAF
}

@(private = "package")
_parse_cell_at :: proc(
	c: ^BTree_Cursor,
	page: []u8,
	h: BTree_Page_Header,
	page_no: u32,
	index: int,
) -> (cell: BTree_Cell, offset: int, err: Error) {
	off, perr := _cell_pointer(page, h, index)
	if perr != .None {
		return {}, 0, perr
	}
	parsed, cerr := parse_cell(page, page_no, h.page_type, off, c.pager.usable_size)
	if cerr != .None {
		return {}, 0, cerr
	}
	return parsed, off, .None
}

@(private = "package")
_child_at :: proc(
	c: ^BTree_Cursor,
	page: []u8,
	h: BTree_Page_Header,
	page_no: u32,
	index: int,
) -> (child: u32, err: Error) {
	if index < 0 || index > h.cell_count {
		return 0, .Corrupt_Page
	}
	if index == h.cell_count {
		if h.right_child == 0 {
			return 0, .Corrupt_Page
		}
		return h.right_child, .None
	}
	cell, _, cerr := _parse_cell_at(c, page, h, page_no, index)
	if cerr != .None {
		return 0, cerr
	}
	if cell.child_page == 0 {
		return 0, .Corrupt_Page
	}
	return cell.child_page, .None
}

@(private = "package")
_set_leaf_cell :: proc(
	c: ^BTree_Cursor,
	page: []u8,
	h: BTree_Page_Header,
	page_no: u32,
	index: int,
) -> Error {
	cell, off, perr := _parse_cell_at(c, page, h, page_no, index)
	if perr != .None {
		return perr
	}
	c.leaf_page = page_no
	c.leaf_type = h.page_type
	c.leaf_cell_index = index
	c.leaf_cell_count = h.cell_count
	c.cell_offset = off
	c.rowid = cell.rowid
	c.payload_size = cell.payload_size
	c.has_overflow = cell.has_overflow
	c.first_overflow = cell.first_overflow
	c.local_size = len(cell.local_payload)
	c.valid = true
	return .None
}

@(private = "package")
_enter_subtree_leftmost :: proc(c: ^BTree_Cursor, start_page: u32) -> (found: bool, err: Error) {
	cur := start_page
	for {
		page, rerr := pager_read_page_sync(c.pager, cur)
		if rerr != .None {
			return false, rerr
		}
		h, herr := _parse_page_for_cursor(c, page, cur)
		if herr != .None {
			return false, herr
		}
		if _is_leaf_type(h.page_type) {
			if h.cell_count == 0 {
				c.valid = false
				return false, .None
			}
			serr := _set_leaf_cell(c, page, h, cur, 0)
			if serr != .None {
				return false, serr
			}
			return true, .None
		}
		if c.depth >= BTREE_MAX_DEPTH {
			return false, .Corrupt_Page
		}
		child, cerr := _child_at(c, page, h, cur, 0)
		if cerr != .None {
			return false, cerr
		}
		c.stack[c.depth] = Cursor_Frame{
			page_no     = cur,
			cell_count  = h.cell_count,
			right_child = h.right_child,
			next_action = 1,
		}
		c.depth += 1
		cur = child
	}
}

@(private = "package")
_advance_to_next_entry :: proc(c: ^BTree_Cursor) -> (found: bool, err: Error) {
	for c.depth > 0 {
		fi := c.depth - 1
		parent_no := c.stack[fi].page_no
		page, rerr := pager_read_page_sync(c.pager, parent_no)
		if rerr != .None {
			return false, rerr
		}
		h, herr := _parse_page_for_cursor(c, page, parent_no)
		if herr != .None {
			return false, herr
		}
		if _is_leaf_type(h.page_type) {
			return false, .Corrupt_Page
		}
		if c.kind == .Index {
			total_actions := h.cell_count * 2 + 1
			action := c.stack[fi].next_action
			if action >= total_actions {
				c.depth -= 1
				continue
			}
			c.stack[fi].next_action = action + 1
			if (action & 1) == 1 {
				cell_index := action / 2
				serr := _set_leaf_cell(c, page, h, parent_no, cell_index)
				if serr != .None {
					return false, serr
				}
				return true, .None
			}
			child_index := action / 2
			child, cerr := _child_at(c, page, h, parent_no, child_index)
			if cerr != .None {
				return false, cerr
			}
			child_found, derr := _enter_subtree_leftmost(c, child)
			if derr != .None {
				return false, derr
			}
			if child_found {
				return true, .None
			}
			continue
		}
		index := c.stack[fi].next_action
		if index > h.cell_count {
			c.depth -= 1
			continue
		}
		c.stack[fi].next_action = index + 1
		child, cerr := _child_at(c, page, h, parent_no, index)
		if cerr != .None {
			return false, cerr
		}
		child_found, derr := _enter_subtree_leftmost(c, child)
		if derr != .None {
			return false, derr
		}
		if child_found {
			return true, .None
		}
	}
	return false, .None
}

// Positions the cursor on the first row or index entry; returns .Not_Found when empty.
@(require_results)
cursor_first :: proc(c: ^BTree_Cursor) -> Error {
	if c == nil || c.pager == nil {
		return .Invalid_Argument
	}
	c.valid = false
	c.depth = 0
	found, err := _enter_subtree_leftmost(c, c.root_page)
	if err != .None {
		return err
	}
	if found {
		return .None
	}
	found_next, next_err := _advance_to_next_entry(c)
	if next_err != .None {
		return next_err
	}
	if !found_next {
		return .Not_Found
	}
	return .None
}

// Advances to the next row or index entry; returns .Not_Found at the end.
@(require_results)
cursor_next :: proc(c: ^BTree_Cursor) -> Error {
	if c == nil || c.pager == nil {
		return .Invalid_Argument
	}
	if !c.valid {
		return .Not_Found
	}
	if c.leaf_type != BTREE_PAGE_INDEX_INTERIOR && c.leaf_cell_index + 1 < c.leaf_cell_count {
		page, rerr := pager_read_page_sync(c.pager, c.leaf_page)
		if rerr != .None {
			return rerr
		}
		h, herr := _parse_page_for_cursor(c, page, c.leaf_page)
		if herr != .None {
			return herr
		}
		next_index := c.leaf_cell_index + 1
		if next_index >= h.cell_count {
			return .Corrupt_Page
		}
		serr := _set_leaf_cell(c, page, h, c.leaf_page, next_index)
		if serr != .None {
			return serr
		}
		return .None
	}
	found, err := _advance_to_next_entry(c)
	if err != .None {
		c.valid = false
		return err
	}
	if !found {
		c.valid = false
		return .Not_Found
	}
	return .None
}

@(private = "package")
_table_interior_child_index :: proc(
	c: ^BTree_Cursor,
	page: []u8,
	h: BTree_Page_Header,
	page_no: u32,
	target: i64,
) -> (index: int, err: Error) {
	lo := 0
	hi := h.cell_count
	for lo < hi {
		mid := lo + (hi - lo) / 2
		cell, _, cerr := _parse_cell_at(c, page, h, page_no, mid)
		if cerr != .None {
			return 0, cerr
		}
		if cell.rowid < target {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return lo, .None
}

@(require_results)
cursor_seek_rowid :: proc(c: ^BTree_Cursor, target: i64) -> Error {
	if c == nil || c.pager == nil {
		return .Invalid_Argument
	}
	if c.kind != .Table {
		return .Invalid_Argument
	}
	c.valid = false
	c.depth = 0
	cur := c.root_page
	for {
		page, rerr := pager_read_page_sync(c.pager, cur)
		if rerr != .None {
			return rerr
		}
		h, herr := _parse_page_for_cursor(c, page, cur)
		if herr != .None {
			return herr
		}
		if h.page_type == BTREE_PAGE_TABLE_LEAF {
			lo := 0
			hi := h.cell_count
			for lo < hi {
				mid := lo + (hi - lo) / 2
				cell, _, cerr := _parse_cell_at(c, page, h, cur, mid)
				if cerr != .None {
					return cerr
				}
				if cell.rowid < target {
					lo = mid + 1
				} else {
					hi = mid
				}
			}
			if lo >= h.cell_count {
				return .Not_Found
			}
			cell, _, cerr := _parse_cell_at(c, page, h, cur, lo)
			if cerr != .None {
				return cerr
			}
			if cell.rowid != target {
				return .Not_Found
			}
			return _set_leaf_cell(c, page, h, cur, lo)
		}
		if h.page_type != BTREE_PAGE_TABLE_INTERIOR {
			return .Corrupt_Page
		}
		if c.depth >= BTREE_MAX_DEPTH {
			return .Corrupt_Page
		}
		idx, ierr := _table_interior_child_index(c, page, h, cur, target)
		if ierr != .None {
			return ierr
		}
		child, cerr := _child_at(c, page, h, cur, idx)
		if cerr != .None {
			return cerr
		}
		c.stack[c.depth] = Cursor_Frame{
			page_no     = cur,
			cell_count  = h.cell_count,
			right_child = h.right_child,
			next_action = idx + 1,
		}
		c.depth += 1
		cur = child
	}
}

// Returns the current integer rowid of a table cursor.
@(require_results)
cursor_rowid :: proc(c: ^BTree_Cursor) -> (i64, Error) {
	if c == nil || !c.valid {
		return 0, .Not_Found
	}
	if c.kind != .Table {
		return 0, .Invalid_Argument
	}
	return c.rowid, .None
}

// Returns the current cell's full logical payload size in bytes.
@(require_results)
cursor_payload_size :: proc(c: ^BTree_Cursor) -> (u64, Error) {
	if c == nil || !c.valid {
		return 0, .Not_Found
	}
	if c.pager == nil {
		return 0, .Invalid_Argument
	}
	capacity := u64(c.pager.page_count) * u64(c.pager.usable_size)
	if c.payload_size > capacity {
		return 0, .Corrupt_Record
	}
	return c.payload_size, .None
}

@(private = "package")
_copy_overflow_payload :: proc(c: ^BTree_Cursor, cell: BTree_Cell, out: []u8) -> ([]u8, Error) {
	size := int(cell.payload_size)
	copied := copy(out[:size], cell.local_payload)
	cur := cell.first_overflow
	if cur == 0 {
		return nil, .Corrupt_Record
	}
	usable := int(c.pager.usable_size)
	chunk_cap := usable - 4
	if chunk_cap <= 0 {
		return nil, .Corrupt_Page
	}
	overflow_remaining := u64(0)
	if cell.payload_size >= u64(len(cell.local_payload)) {
		overflow_remaining = cell.payload_size - u64(len(cell.local_payload))
	}
	capacity := u64(c.pager.page_count) * u64(chunk_cap)
	if overflow_remaining > capacity {
		return nil, .Corrupt_Record
	}
	anchor := cur
	power := 1
	lam := 0
	steps := u32(0)
	for {
		if cur == 0 {
			return nil, .Corrupt_Record
		}
		if cur > c.pager.page_count {
			return nil, .Page_Out_Of_Range
		}
		opage, oerr := pager_read_page_sync(c.pager, cur)
		if oerr != .None {
			return nil, oerr
		}
		if len(opage) < usable {
			return nil, .Corrupt_Page
		}
		next := read_u32_be(opage[0:4])
		take := min(chunk_cap, size - copied)
		copy(out[copied:copied + take], opage[4:4 + take])
		copied += take
		steps += 1
		if steps > c.pager.page_count {
			return nil, .Overflow_Cycle
		}
		if next == anchor {
			return nil, .Overflow_Cycle
		}
		if next != 0 {
			lam += 1
			if lam == power {
				anchor = next
				power *= 2
				lam = 0
			}
		}
		cur = next
		if copied >= size {
			if cur != 0 {
				return nil, .Corrupt_Record
			}
			return out[:size], .None
		}
	}
}

// Returns the current payload, borrowing local bytes or filling out for overflow.
@(require_results)
cursor_payload :: proc(c: ^BTree_Cursor, out: []u8) -> ([]u8, Error) {
	if c == nil || c.pager == nil || !c.valid {
		return nil, .Not_Found
	}
	page, rerr := pager_read_page_sync(c.pager, c.leaf_page)
	if rerr != .None {
		return nil, rerr
	}
	h, herr := _parse_page_for_cursor(c, page, c.leaf_page)
	if herr != .None {
		return nil, herr
	}
	cell, _, cerr := _parse_cell_at(c, page, h, c.leaf_page, c.leaf_cell_index)
	if cerr != .None {
		return nil, cerr
	}
	if !cell.has_overflow {
		return cell.local_payload, .None
	}
	if cell.payload_size > u64(len(out)) {
		return nil, .Invalid_Argument
	}
	return _copy_overflow_payload(c, cell, out)
}
