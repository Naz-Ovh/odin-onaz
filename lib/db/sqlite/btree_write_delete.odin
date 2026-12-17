// Table B-tree deletion, ancestor key maintenance and full-tree page freeing.
package sqlite

import "base:runtime"

@(private, require_results)
leaf_cell_overflow_pgno :: proc(
	p: ^Pager,
	page: []u8,
	info: Page_Info,
	index: int,
) -> (u32, Error) {
	usable := int(p.usable_size)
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
	if !overflow {
		return 0, .None
	}
	pos := offset + psize + rsize + int(local)
	if pos + 4 > usable {
		return 0, .Corrupt_Page
	}
	pg := be32(page[pos:pos + 4])
	if pg == 0 || pg > p.total_pages {
		return 0, .Corrupt_Page
	}
	return pg, .None
}

@(private, require_results)
free_overflow_chain :: proc(p: ^Pager, first: u32, allocator: runtime.Allocator) -> Error {
	_ = allocator
	cur := first
	hops := 0
	max_hops := u64(p.total_pages) + 1
	for cur != 0 {
		hops += 1
		if u64(hops) > max_hops {
			return .Overflow_Cycle
		}
		if cur > p.total_pages {
			return .Page_Out_Of_Range
		}
		page, perr := pager_get_page(p, cur)
		if perr != .None {
			return perr
		}
		next := be32(page[:4])
		if ferr := pager_free_page(p, cur); ferr != .None {
			return ferr
		}
		cur = next
	}
	return .None
}

@(private, require_results)
remove_child_slot :: proc(
	p: ^Pager,
	parent_pgno: u32,
	child_index: int,
	allocator: runtime.Allocator,
) -> (parent_empty: bool, sole_child: u32, err: Error) {
	_, cells, rightmost, rerr := btree_read_cells(p, parent_pgno, allocator)
	if rerr != .None {
		return false, 0, rerr
	}
	defer cells_destroy(&cells, allocator)
	n := len(cells)
	new_rightmost := rightmost
	if child_index < n {
		cells_remove_at(&cells, child_index, allocator)
	} else if child_index == n {
		if n == 0 {
			return false, 0, .Corrupt_Page
		}
		ptr, cerr := interior_cell_child(cells[n - 1])
		if cerr != .None {
			return false, 0, cerr
		}
		new_rightmost = ptr
		cells_remove_at(&cells, n - 1, allocator)
	} else {
		return false, 0, .Corrupt_Page
	}
	if len(cells) > 0 {
		werr := btree_write_page(
			p, parent_pgno, PAGE_TYPE_TABLE_INTERIOR, cells[:], new_rightmost)
		return false, 0, werr
	}
	if new_rightmost == 0 {
		return false, 0, .Corrupt_Page
	}
	return true, new_rightmost, .None
}

@(private, require_results)
replace_child_slot :: proc(
	p: ^Pager,
	gp_pgno: u32,
	slot_index: int,
	old_child: u32,
	new_child: u32,
	new_key: i64,
	allocator: runtime.Allocator,
) -> Error {
	_, cells, rightmost, rerr := btree_read_cells(p, gp_pgno, allocator)
	if rerr != .None {
		return rerr
	}
	defer cells_destroy(&cells, allocator)
	n := len(cells)
	if slot_index < n {
		ptr, cerr := interior_cell_child(cells[slot_index])
		if cerr != .None {
			return cerr
		}
		if ptr != old_child {
			return .Corrupt_Page
		}
		newcell, nerr := make_interior_cell(new_child, new_key, allocator)
		if nerr != .None {
			return nerr
		}
		delete(cells[slot_index], allocator)
		cells[slot_index] = newcell
	} else if slot_index == n {
		if rightmost != old_child {
			return .Corrupt_Page
		}
		rightmost = new_child
	} else {
		return .Corrupt_Page
	}
	return btree_write_page(p, gp_pgno, PAGE_TYPE_TABLE_INTERIOR, cells[:], rightmost)
}

@(private, require_results)
collapse_root_to_child :: proc(
	p: ^Pager,
	root_pgno: u32,
	child_pgno: u32,
	allocator: runtime.Allocator,
) -> Error {
	ptype, cells, rightmost, rerr := btree_read_cells(p, child_pgno, allocator)
	if rerr != .None {
		return rerr
	}
	defer cells_destroy(&cells, allocator)
	if ptype == PAGE_TYPE_TABLE_LEAF {
		return btree_write_page(p, root_pgno, PAGE_TYPE_TABLE_LEAF, cells[:], 0)
	}
	return btree_write_page(
		p, root_pgno, PAGE_TYPE_TABLE_INTERIOR, cells[:], rightmost)
}

@(private, require_results)
update_ancestor_keys :: proc(
	p: ^Pager,
	path: []Delete_Frame,
	levels: int,
	child_pgno: u32,
	allocator: runtime.Allocator,
) -> Error {
	child := child_pgno
	for level := levels - 1; level >= 0; level -= 1 {
		parent_pgno := path[level].pgno
		idx := path[level].child_index
		child_max, found, merr := subtree_max_rowid(p, child)
		if merr != .None {
			return merr
		}
		if !found {
			break
		}
		_, cells, rightmost, rerr := btree_read_cells(p, parent_pgno, allocator)
		if rerr != .None {
			return rerr
		}
		if idx < len(cells) {
			newcell, nerr := make_interior_cell(child, child_max, allocator)
			if nerr != .None {
				cells_destroy(&cells, allocator)
				return nerr
			}
			delete(cells[idx], allocator)
			cells[idx] = newcell
			werr := btree_write_page(
				p, parent_pgno, PAGE_TYPE_TABLE_INTERIOR, cells[:], rightmost)
			cells_destroy(&cells, allocator)
			if werr != .None {
				return werr
			}
		} else {
			cells_destroy(&cells, allocator)
		}
		child = parent_pgno
	}
	return .None
}

@(private, require_results)
btree_descend_search :: proc(
	p: ^Pager,
	root_page: u32,
	rowid: i64,
	path: ^[MAX_BTREE_DEPTH]Delete_Frame,
) -> (leaf_pgno: u32, depth: int, err: Error) {
	pgno := root_page
	for {
		page, perr := pager_get_page(p, pgno)
		if perr != .None {
			return 0, 0, perr
		}
		info, ierr := parse_btree_page(page, p.usable_size, pgno)
		if ierr != .None {
			return 0, 0, ierr
		}
		if info.page_type == PAGE_TYPE_TABLE_LEAF {
			return pgno, depth, .None
		}
		if info.page_type != PAGE_TYPE_TABLE_INTERIOR {
			return 0, 0, .Corrupt_Page
		}
		if depth >= MAX_BTREE_DEPTH {
			return 0, 0, .Corrupt_Database
		}
		usable := int(p.usable_size)
		lo := 0
		hi := info.cell_count
		for lo < hi {
			mid := lo + (hi - lo) / 2
			key, kerr := table_interior_key(page, info, mid, usable)
			if kerr != .None {
				return 0, 0, kerr
			}
			if key < rowid {
				lo = mid + 1
			} else {
				hi = mid
			}
		}
		child, cerr := page_child(page, info, lo, usable)
		if cerr != .None {
			return 0, 0, cerr
		}
		path[depth] = Delete_Frame{pgno = pgno, child_index = lo}
		depth += 1
		pgno = child
	}
}

@(private, require_results)
btree_find_leaf_row :: proc(
	p: ^Pager,
	pgno: u32,
	rowid: i64,
) -> (index: int, overflow_pg: u32, found: bool, err: Error) {
	page, perr := pager_get_page(p, pgno)
	if perr != .None {
		return 0, 0, false, perr
	}
	info, ierr := parse_btree_page(page, p.usable_size, pgno)
	if ierr != .None {
		return 0, 0, false, ierr
	}
	if info.page_type != PAGE_TYPE_TABLE_LEAF {
		return 0, 0, false, .Corrupt_Page
	}
	usable := int(p.usable_size)
	lo := 0
	hi := info.cell_count
	for lo < hi {
		mid := lo + (hi - lo) / 2
		rid, rerr := table_leaf_rowid(page, info, mid, usable)
		if rerr != .None {
			return 0, 0, false, rerr
		}
		if rid < rowid {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	if lo >= info.cell_count {
		return 0, 0, false, .None
	}
	found_rid, ferr := table_leaf_rowid(page, info, lo, usable)
	if ferr != .None {
		return 0, 0, false, ferr
	}
	if found_rid != rowid {
		return 0, 0, false, .None
	}
	pg_out, oerr := leaf_cell_overflow_pgno(p, page, info, lo)
	if oerr != .None {
		return 0, 0, false, oerr
	}
	return lo, pg_out, true, .None
}

// btree_delete_rowid removes one rowid, its overflow chain and empty pages.
@(require_results)
btree_delete_rowid :: proc(
	p: ^Pager,
	root_page: u32,
	rowid: i64,
	allocator := context.allocator,
) -> Error {
	if p == nil || root_page == 0 {
		return .Invalid_Argument
	}
	path: [MAX_BTREE_DEPTH]Delete_Frame
	leaf_pgno, depth, serr := btree_descend_search(p, root_page, rowid, &path)
	if serr != .None {
		return serr
	}
	leaf_index, overflow_pg, found, ferr := btree_find_leaf_row(p, leaf_pgno, rowid)
	if ferr != .None {
		return ferr
	}
	if !found {
		return .Not_Found
	}
	_, cells, _, cerr := btree_read_cells(p, leaf_pgno, allocator)
	if cerr != .None {
		return cerr
	}
	if len(cells) > 1 || depth == 0 {
		if overflow_pg != 0 {
			if oerr := free_overflow_chain(p, overflow_pg, allocator); oerr != .None {
				cells_destroy(&cells, allocator)
				return oerr
			}
		}
		cells_remove_at(&cells, leaf_index, allocator)
		werr := btree_write_page(p, leaf_pgno, PAGE_TYPE_TABLE_LEAF, cells[:], 0)
		cells_destroy(&cells, allocator)
		if werr != .None {
			return werr
		}
		if depth > 0 {
			return update_ancestor_keys(p, path[:depth], depth, leaf_pgno, allocator)
		}
		return .None
	}
	if overflow_pg != 0 {
		if oerr := free_overflow_chain(p, overflow_pg, allocator); oerr != .None {
			cells_destroy(&cells, allocator)
			return oerr
		}
	}
	cells_destroy(&cells, allocator)
	return remove_empty_leaf(p, root_page, path[:depth], depth, leaf_pgno, allocator)
}

@(private, require_results)
remove_empty_leaf :: proc(
	p: ^Pager,
	root_page: u32,
	path: []Delete_Frame,
	depth: int,
	leaf_pgno: u32,
	allocator: runtime.Allocator,
) -> Error {
	level := depth - 1
	parent_pgno := path[level].pgno
	parent_idx := path[level].child_index
	empty, sole, err := remove_child_slot(p, parent_pgno, parent_idx, allocator)
	if err != .None {
		return err
	}
	if ferr := pager_free_page(p, leaf_pgno); ferr != .None {
		return ferr
	}
	if !empty {
		return update_ancestor_keys(p, path[:level], level, parent_pgno, allocator)
	}
	if level == 0 {
		if cerr := collapse_root_to_child(p, root_page, sole, allocator); cerr != .None {
			return cerr
		}
		return pager_free_page(p, sole)
	}
	gp_pgno := path[level - 1].pgno
	gp_idx := path[level - 1].child_index
	sole_max, found, merr := subtree_max_rowid(p, sole)
	if merr != .None {
		return merr
	}
	if !found {
		return .Corrupt_Page
	}
	if rerr := replace_child_slot(
		p, gp_pgno, gp_idx, parent_pgno, sole, sole_max, allocator); rerr != .None {
		return rerr
	}
	if ferr := pager_free_page(p, parent_pgno); ferr != .None {
		return ferr
	}
	return update_ancestor_keys(p, path[:level - 1], level - 1, gp_pgno, allocator)
}

// btree_update_rowid replaces the payload stored under an existing rowid.
@(require_results)
btree_update_rowid :: proc(
	p: ^Pager,
	root_page: u32,
	rowid: i64,
	payload: []u8,
	allocator := context.allocator,
) -> Error {
	if p == nil || root_page == 0 {
		return .Invalid_Argument
	}
	if derr := btree_delete_rowid(p, root_page, rowid, allocator); derr != .None {
		return derr
	}
	_, ierr := btree_insert_cell(p, root_page, payload, rowid, true, allocator)
	return ierr
}

@(private, require_results)
collect_overflow_pages :: proc(
	p: ^Pager,
	first_pg: u32,
	visited: []u8,
	collected: ^[dynamic]u32,
) -> Error {
	cur := first_pg
	hops := 0
	for cur != 0 {
		hops += 1
		if u64(hops) > u64(p.total_pages) + 1 {
			return .Overflow_Cycle
		}
		if cur > p.total_pages || visited[cur] != 0 {
			return .Corrupt_Page
		}
		visited[cur] = 1
		if _, aerr := append(collected, cur); aerr != nil {
			return .Out_Of_Memory
		}
		opage, operr := pager_get_page(p, cur)
		if operr != .None {
			return operr
		}
		cur = be32(opage[:4])
	}
	return .None
}

@(private, require_results)
collect_tree_pages :: proc(
	p: ^Pager,
	root_pgno: u32,
	visited: []u8,
	stack: ^[dynamic]u32,
	collected: ^[dynamic]u32,
) -> Error {
	usable := int(p.usable_size)
	for len(stack^) > 0 {
		pg := pop(stack)
		if pg == 0 || pg > p.total_pages {
			return .Corrupt_Page
		}
		if visited[pg] != 0 {
			continue
		}
		visited[pg] = 1
		if _, aerr := append(collected, pg); aerr != nil {
			return .Out_Of_Memory
		}
		page, perr := pager_get_page(p, pg)
		if perr != .None {
			return perr
		}
		info, ierr := parse_btree_page(page, p.usable_size, pg)
		if ierr != .None {
			return ierr
		}
		if info.page_type == PAGE_TYPE_TABLE_LEAF {
			for i in 0 ..< info.cell_count {
				ov, oerr := leaf_cell_overflow_pgno(p, page, info, i)
				if oerr != .None {
					return oerr
				}
				if ov != 0 {
					if ferr := collect_overflow_pages(p, ov, visited, collected); ferr != .None {
						return ferr
					}
				}
			}
		} else if info.page_type == PAGE_TYPE_TABLE_INTERIOR {
			if info.rightmost_child == 0 {
				return .Corrupt_Page
			}
			if _, aerr := append(stack, info.rightmost_child); aerr != nil {
				return .Out_Of_Memory
			}
			for i in 0 ..< info.cell_count {
				offset, oerr := cell_offset(page, info, i, usable)
				if oerr != .None {
					return oerr
				}
				if offset + 4 > usable {
					return .Corrupt_Page
				}
				child := be32(page[offset:offset + 4])
				if child == 0 {
					return .Corrupt_Page
				}
				if _, aerr := append(stack, child); aerr != nil {
					return .Out_Of_Memory
				}
			}
		} else {
			return .Corrupt_Page
		}
	}
	_ = root_pgno
	return .None
}

// btree_free_tree returns every page of the table tree and its overflow chains
// to the freelist.
@(require_results)
btree_free_tree :: proc(
	p: ^Pager,
	root_pgno: u32,
	keep_root := false,
	allocator := context.allocator,
) -> Error {
	if p == nil || root_pgno == 0 || root_pgno > p.total_pages {
		return .Invalid_Argument
	}
	visited, verr := make([]u8, int(p.total_pages) + 1, allocator)
	if verr != nil {
		return .Out_Of_Memory
	}
	defer delete(visited, allocator)
	stack, serr := make([dynamic]u32, 0, 32, allocator)
	if serr != nil {
		return .Out_Of_Memory
	}
	defer delete(stack)
	collected, cerr := make([dynamic]u32, 0, 64, allocator)
	if cerr != nil {
		return .Out_Of_Memory
	}
	defer delete(collected)
	if _, aerr := append(&stack, root_pgno); aerr != nil {
		return .Out_Of_Memory
	}
	if err := collect_tree_pages(p, root_pgno, visited, &stack, &collected); err != .None {
		return err
	}
	for pg in collected {
		if keep_root && pg == root_pgno {
			continue
		}
		if ferr := pager_free_page(p, pg); ferr != .None {
			return ferr
		}
	}
	return .None
}
