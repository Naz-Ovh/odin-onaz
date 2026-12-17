// Writable table B-tree: insertion with page splits, deletion and rebuild.
package sqlite

import "base:runtime"

@(private)
Insert_Split :: struct {
	split:      bool,
	right_pgno: u32,
	left_key:   i64,
	right_key:  i64,
}

@(private)
Delete_Frame :: struct {
	pgno:        u32,
	child_index: int,
}

@(private, require_results)
cells_insert_at :: proc(
	cells: ^[dynamic][]u8,
	idx: int,
	cell: []u8,
	allocator: runtime.Allocator,
) -> Error {
	if _, aerr := append(cells, cell); aerr != nil {
		return .Out_Of_Memory
	}
	for i := len(cells^) - 1; i > idx; i -= 1 {
		cells[i] = cells[i - 1]
	}
	cells[idx] = cell
	_ = allocator
	return .None
}

@(private)
cells_remove_at :: proc(cells: ^[dynamic][]u8, idx: int, allocator: runtime.Allocator) {
	if idx < 0 || idx >= len(cells^) {
		return
	}
	if raw_data(cells[idx]) != nil {
		delete(cells[idx], allocator)
	}
	for i := idx; i + 1 < len(cells^); i += 1 {
		cells[i] = cells[i + 1]
	}
	_ = pop(cells)
}

@(private, require_results)
cells_total_size :: proc(cells: [][]u8) -> int {
	total := 0
	for cell in cells {
		total += len(cell) + 2
	}
	return total
}

@(private, require_results)
choose_split_index :: proc(
	p: ^Pager,
	page_type: u8,
	cells: [][]u8,
	min_left: int,
	max_left: int,
) -> int {
	n := len(cells)
	if n < 2 {
		return 1
	}
	hs := btree_page_header_size(page_type)
	budget := int(p.usable_size) - hs
	lo := max(1, min_left)
	hi := min(n - 1, max_left)
	if lo > hi {
		lo = max(1, min(n - 1, min_left))
		hi = min(n - 1, max(lo, max_left))
	}
	total := cells_total_size(cells)
	prefix := 0
	best := lo
	best_diff := max(int)
	for m := 1; m < n; m += 1 {
		prefix += len(cells[m - 1]) + 2
		if m < lo || m > hi {
			continue
		}
		right := total - prefix
		if prefix > budget || right > budget {
			continue
		}
		diff := prefix - right
		if diff < 0 {
			diff = -diff
		}
		if diff < best_diff {
			best_diff = diff
			best = m
		}
	}
	return best
}

@(private, require_results)
subtree_max_rowid :: proc(p: ^Pager, pgno: u32) -> (i64, bool, Error) {
	cur := pgno
	for depth := 0; depth < MAX_BTREE_DEPTH; depth += 1 {
		page, perr := pager_get_page(p, cur)
		if perr != .None {
			return 0, false, perr
		}
		info, ierr := parse_btree_page(page, p.usable_size, cur)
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
		if info.page_type != PAGE_TYPE_TABLE_INTERIOR ||
			info.rightmost_child == 0 || info.rightmost_child > p.total_pages {
			return 0, false, .Corrupt_Page
		}
		cur = info.rightmost_child
	}
	return 0, false, .Corrupt_Database
}

@(private, require_results)
split_root_leaf :: proc(
	p: ^Pager,
	root_pgno: u32,
	cells: ^[dynamic][]u8,
	allocator: runtime.Allocator,
) -> Error {
	n := len(cells^)
	m := choose_split_index(p, PAGE_TYPE_TABLE_LEAF, cells^[:], 1, n - 1)
	left_key, lerr := leaf_cell_rowid(cells^[m - 1])
	if lerr != .None {
		return lerr
	}
	pg_left, aerr := pager_alloc_page(p)
	if aerr != .None {
		return aerr
	}
	pg_right, berr := pager_alloc_page(p)
	if berr != .None {
		return berr
	}
	if err := btree_write_page(p, pg_left, PAGE_TYPE_TABLE_LEAF, cells^[:m], 0); err != .None {
		return err
	}
	if err := btree_write_page(p, pg_right, PAGE_TYPE_TABLE_LEAF, cells^[m:], 0); err != .None {
		return err
	}
	root_cell, cerr := make_interior_cell(pg_left, left_key, allocator)
	if cerr != .None {
		return cerr
	}
	root_cells := [1][]u8{root_cell}
	werr := btree_write_page(p, root_pgno, PAGE_TYPE_TABLE_INTERIOR, root_cells[:], pg_right)
	delete(root_cell, allocator)
	return werr
}

@(private, require_results)
split_interior_cells :: proc(
	p: ^Pager,
	pgno: u32,
	cells: [][]u8,
	rightmost: u32,
	allocator: runtime.Allocator,
) -> (res: Insert_Split, err: Error) {
	n := len(cells)
	min_m := 1
	max_m := n - 2
	if max_m < min_m {
		max_m = n - 1
	}
	m := choose_split_index(p, PAGE_TYPE_TABLE_INTERIOR, cells, min_m, max_m)
	if m < 1 || m >= n {
		return res, .Corrupt_Database
	}
	promoted_key, kerr := interior_cell_key(cells[m])
	if kerr != .None {
		return res, kerr
	}
	left_rightmost, cerr := interior_cell_child(cells[m])
	if cerr != .None {
		return res, cerr
	}
	right_max, found, merr := subtree_max_rowid(p, rightmost)
	if merr != .None {
		return res, merr
	}
	if !found {
		return res, .Corrupt_Page
	}
	right_pg, aerr := pager_alloc_page(p)
	if aerr != .None {
		return res, aerr
	}
	if werr := btree_write_page(
		p, pgno, PAGE_TYPE_TABLE_INTERIOR, cells[:m], left_rightmost); werr != .None {
		return res, werr
	}
	if werr := btree_write_page(
		p, right_pg, PAGE_TYPE_TABLE_INTERIOR, cells[m + 1:], rightmost); werr != .None {
		return res, werr
	}
	_ = allocator
	res = Insert_Split{
		split = true,
		right_pgno = right_pg,
		left_key = promoted_key,
		right_key = right_max,
	}
	return res, .None
}

@(private, require_results)
split_root_interior :: proc(
	p: ^Pager,
	root_pgno: u32,
	cells: [][]u8,
	rightmost: u32,
	allocator: runtime.Allocator,
) -> Error {
	n := len(cells)
	min_m := 1
	max_m := n - 2
	if max_m < min_m {
		max_m = n - 1
	}
	m := choose_split_index(p, PAGE_TYPE_TABLE_INTERIOR, cells, min_m, max_m)
	if m < 1 || m >= n {
		return .Corrupt_Database
	}
	promoted_key, kerr := interior_cell_key(cells[m])
	if kerr != .None {
		return kerr
	}
	left_rightmost, cerr := interior_cell_child(cells[m])
	if cerr != .None {
		return cerr
	}
	pg_left, aerr := pager_alloc_page(p)
	if aerr != .None {
		return aerr
	}
	pg_right, berr := pager_alloc_page(p)
	if berr != .None {
		return berr
	}
	if err := btree_write_page(
		p, pg_left, PAGE_TYPE_TABLE_INTERIOR, cells[:m], left_rightmost); err != .None {
		return err
	}
	if err := btree_write_page(
		p, pg_right, PAGE_TYPE_TABLE_INTERIOR, cells[m + 1:], rightmost); err != .None {
		return err
	}
	root_cell, rerr := make_interior_cell(pg_left, promoted_key, allocator)
	if rerr != .None {
		return rerr
	}
	root_cells := [1][]u8{root_cell}
	werr := btree_write_page(
		p, root_pgno, PAGE_TYPE_TABLE_INTERIOR, root_cells[:], pg_right)
	delete(root_cell, allocator)
	return werr
}

@(private, require_results)
insert_into_leaf :: proc(
	p: ^Pager,
	root_page: u32,
	pgno: u32,
	is_root: bool,
	rowid: i64,
	new_cell: []u8,
	allocator: runtime.Allocator,
) -> (res: Insert_Split, err: Error) {
	_, cells, _, rerr := btree_read_cells(p, pgno, allocator)
	if rerr != .None {
		return res, rerr
	}
	defer cells_destroy(&cells, allocator)
	insert_idx := len(cells)
	for i in 0 ..< len(cells) {
		rid, rid_err := leaf_cell_rowid(cells[i])
		if rid_err != .None {
			return res, rid_err
		}
		if rid == rowid {
			return res, .Constraint_Violation
		}
		if rid > rowid {
			insert_idx = i
			break
		}
	}
	dup, cerr := cell_clone(new_cell, allocator)
	if cerr != .None {
		return res, cerr
	}
	if ierr := cells_insert_at(&cells, insert_idx, dup, allocator); ierr != .None {
		delete(dup, allocator)
		return res, ierr
	}
	if btree_page_fits(p, pgno, PAGE_TYPE_TABLE_LEAF, cells[:]) {
		werr := btree_write_page(p, pgno, PAGE_TYPE_TABLE_LEAF, cells[:], 0)
		return res, werr
	}
	if is_root {
		return res, split_root_leaf(p, root_page, &cells, allocator)
	}
	n := len(cells)
	m := choose_split_index(p, PAGE_TYPE_TABLE_LEAF, cells[:], 1, n - 1)
	left_key, lerr := leaf_cell_rowid(cells[m - 1])
	if lerr != .None {
		return res, lerr
	}
	right_key, rkerr := leaf_cell_rowid(cells[n - 1])
	if rkerr != .None {
		return res, rkerr
	}
	right_pg, aerr := pager_alloc_page(p)
	if aerr != .None {
		return res, aerr
	}
	if werr := btree_write_page(p, pgno, PAGE_TYPE_TABLE_LEAF, cells[:m], 0); werr != .None {
		return res, werr
	}
	if werr := btree_write_page(
		p, right_pg, PAGE_TYPE_TABLE_LEAF, cells[m:], 0); werr != .None {
		return res, werr
	}
	res = Insert_Split{
		split = true,
		right_pgno = right_pg,
		left_key = left_key,
		right_key = right_key,
	}
	return res, .None
}

@(private, require_results)
insert_into_interior :: proc(
	p: ^Pager,
	root_page: u32,
	pgno: u32,
	is_root: bool,
	child_rowid: i64,
	new_cell: []u8,
	allocator: runtime.Allocator,
) -> (res: Insert_Split, err: Error) {
	_, cells, rightmost, rerr := btree_read_cells(p, pgno, allocator)
	if rerr != .None {
		return res, rerr
	}
	defer cells_destroy(&cells, allocator)
	child_index := len(cells)
	for i in 0 ..< len(cells) {
		key, kerr := interior_cell_key(cells[i])
		if kerr != .None {
			return res, kerr
		}
		if key >= child_rowid {
			child_index = i
			break
		}
	}
	child_pgno: u32 = rightmost
	if child_index < len(cells) {
		cp, cerr := interior_cell_child(cells[child_index])
		if cerr != .None {
			return res, cerr
		}
		child_pgno = cp
	}
	sub, sub_err := btree_insert_rec(
		p, root_page, child_pgno, false, child_rowid, new_cell, allocator)
	if sub_err != .None {
		return res, sub_err
	}
	if sub.split {
		if child_index < len(cells) {
			left_cell, lerr := make_interior_cell(child_pgno, sub.left_key, allocator)
			if lerr != .None {
				return res, lerr
			}
			right_cell, rc_err := make_interior_cell(sub.right_pgno, sub.right_key, allocator)
			if rc_err != .None {
				delete(left_cell, allocator)
				return res, rc_err
			}
			delete(cells[child_index], allocator)
			cells[child_index] = left_cell
			if ierr := cells_insert_at(&cells, child_index + 1, right_cell, allocator); ierr != .None {
				delete(right_cell, allocator)
				return res, ierr
			}
		} else {
			left_cell, lerr := make_interior_cell(child_pgno, sub.left_key, allocator)
			if lerr != .None {
				return res, lerr
			}
			if _, aerr := append(&cells, left_cell); aerr != nil {
				delete(left_cell, allocator)
				return res, .Out_Of_Memory
			}
			rightmost = sub.right_pgno
		}
	}
	if btree_page_fits(p, pgno, PAGE_TYPE_TABLE_INTERIOR, cells[:]) {
		return res, btree_write_page(p, pgno, PAGE_TYPE_TABLE_INTERIOR, cells[:], rightmost)
	}
	if is_root {
		return res, split_root_interior(p, root_page, cells[:], rightmost, allocator)
	}
	return split_interior_cells(p, pgno, cells[:], rightmost, allocator)
}

@(private, require_results)
btree_insert_rec :: proc(
	p: ^Pager,
	root_page: u32,
	pgno: u32,
	is_root: bool,
	rowid: i64,
	new_cell: []u8,
	allocator: runtime.Allocator,
) -> (res: Insert_Split, err: Error) {
	page, perr := pager_get_page(p, pgno)
	if perr != .None {
		return res, perr
	}
	info, ierr := parse_btree_page(page, p.usable_size, pgno)
	if ierr != .None {
		return res, ierr
	}
	if info.page_type == PAGE_TYPE_TABLE_LEAF {
		return insert_into_leaf(p, root_page, pgno, is_root, rowid, new_cell, allocator)
	}
	if info.page_type == PAGE_TYPE_TABLE_INTERIOR {
		return insert_into_interior(
			p, root_page, pgno, is_root, rowid, new_cell, allocator)
	}
	return res, .Corrupt_Page
}

@(private, require_results)
btree_try_append_rightmost :: proc(
	p: ^Pager,
	root_page: u32,
	rowid: i64,
	new_cell: []u8,
) -> (handled: bool, err: Error) {
	pgno := root_page
	for depth := 0; depth < MAX_BTREE_DEPTH; depth += 1 {
		page, perr := pager_get_page(p, pgno)
		if perr != .None {
			return false, perr
		}
		info, ierr := parse_btree_page(page, p.usable_size, pgno)
		if ierr != .None {
			return false, ierr
		}
		if info.page_type == PAGE_TYPE_TABLE_INTERIOR {
			if info.rightmost_child == 0 || info.rightmost_child > p.total_pages {
				return false, .Corrupt_Page
			}
			pgno = info.rightmost_child
			continue
		}
		if info.page_type != PAGE_TYPE_TABLE_LEAF {
			return false, .Corrupt_Page
		}
		wpage, werr := pager_get_write_page(p, pgno)
		if werr != .None {
			return false, werr
		}
		usable := int(p.usable_size)
		winfo, wierr := parse_btree_page(wpage, p.usable_size, pgno)
		if wierr != .None {
			return false, wierr
		}
		if winfo.page_type != PAGE_TYPE_TABLE_LEAF {
			return false, .Corrupt_Page
		}
		n := winfo.cell_count
		if n > 0 {
			last, lerr := table_leaf_rowid(wpage, winfo, n - 1, usable)
			if lerr != .None {
				return false, lerr
			}
			if last == rowid {
				return false, .Constraint_Violation
			}
			if last > rowid {
				return false, .None
			}
		}
		off := btree_page_header_offset(pgno)
		if off + 8 > usable {
			return false, .Corrupt_Page
		}
		first_free := be16(wpage[off + 1:off + 3])
		if first_free != 0 || winfo.fragmented_free != 0 {
			return false, .None
		}
		arr_end := off + 8 + (n + 1) * 2
		if arr_end > usable || len(new_cell) > usable {
			return false, .None
		}
		base := usable
		if n > 0 {
			base = winfo.cell_content_start
		}
		new_start := base - len(new_cell)
		if new_start < arr_end || new_start < 0 {
			return false, .None
		}
		copy(wpage[new_start:new_start + len(new_cell)], new_cell)
		store_be16(wpage, off + 8 + n * 2, u16(new_start))
		store_be16(wpage, off + 3, u16(n + 1))
		store_be16(wpage, off + 5, u16(new_start))
		return true, .None
	}
	return false, .Corrupt_Database
}

// btree_insert_cell inserts a record payload under rowid, assigning max+1 when
// has_rowid is false. Root splits keep the root page number stable.
@(require_results)
btree_insert_cell :: proc(
	p: ^Pager,
	root_page: u32,
	payload: []u8,
	rowid: i64,
	has_rowid: bool,
	allocator := context.allocator,
) -> (used_rowid: i64, err: Error) {
	if p == nil || root_page == 0 {
		return 0, .Invalid_Argument
	}
	if has_rowid {
		used_rowid = rowid
	} else {
		max_rid, found, merr := btree_max_rowid(p, root_page)
		if merr != .None {
			return 0, merr
		}
		if found {
			if max_rid == max(i64) {
				return 0, .Constraint_Violation
			}
			used_rowid = max_rid + 1
		} else {
			used_rowid = 1
		}
	}
	cell, cerr := btree_encode_leaf_cell(p, used_rowid, payload, allocator)
	if cerr != .None {
		return 0, cerr
	}
	defer delete(cell, allocator)
	if handled, aerr := btree_try_append_rightmost(p, root_page, used_rowid, cell); aerr != .None {
		return 0, aerr
	} else if handled {
		return used_rowid, .None
	}
	res, ierr := btree_insert_rec(
		p, root_page, root_page, true, used_rowid, cell, allocator)
	if ierr != .None {
		return 0, ierr
	}
	if res.split {
		return 0, .Corrupt_Database
	}
	return used_rowid, .None
}
