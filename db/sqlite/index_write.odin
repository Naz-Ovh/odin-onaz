// Index B-tree writes: cell encoding, recursive split insert, tree freeing and
// population from table rows.
package sqlite

import "base:runtime"

@(private)
Index_Split :: struct {
	split:     bool,
	right_pgno: u32,
	promoted:  []u8,
}

@(private, require_results)
encode_index_cell :: proc(
	p: ^Pager,
	payload: []u8,
	interior: bool,
	child: u32,
	allocator: runtime.Allocator,
) -> ([]u8, Error) {
	local_u64, has_overflow, lerr := local_payload_size(u64(len(payload)), p.usable_size, false)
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
	total := (4 if interior else 0) + psize + local + (4 if has_overflow else 0)
	out, oerr := make([]u8, total, allocator)
	if oerr != nil {
		return nil, .Out_Of_Memory
	}
	pos := 0
	if interior {
		store_be32(out, 0, child)
		pos = 4
	}
	pos += encode_varint(u64(len(payload)), out[pos:])
	copy(out[pos:pos + local], payload[:local])
	pos += local
	if has_overflow {
		store_be32(out, pos, overflow_first)
	}
	return out, .None
}

@(private, require_results)
promote_leaf_to_interior :: proc(
	cell: []u8,
	child: u32,
	allocator: runtime.Allocator,
) -> ([]u8, Error) {
	out, aerr := make([]u8, len(cell) + 4, allocator)
	if aerr != nil {
		return nil, .Out_Of_Memory
	}
	store_be32(out, 0, child)
	copy(out[4:], cell)
	return out, .None
}

@(private, require_results)
promote_interior_to_interior :: proc(
	cell: []u8,
	child: u32,
	allocator: runtime.Allocator,
) -> ([]u8, Error) {
	out, cerr := cell_clone(cell, allocator)
	if cerr != .None {
		return nil, cerr
	}
	store_be32(out, 0, child)
	return out, .None
}

@(private, require_results)
index_split_root_leaf :: proc(
	p: ^Pager,
	root_pgno: u32,
	cells: [][]u8,
	allocator: runtime.Allocator,
) -> Error {
	m := index_choose_split_m(p, PAGE_TYPE_INDEX_LEAF, cells)
	if m < 1 || m >= len(cells) {
		return .Corrupt_Database
	}
	pg_left, lerr := pager_alloc_page(p)
	if lerr != .None {
		return lerr
	}
	pg_right, rerr := pager_alloc_page(p)
	if rerr != .None {
		return rerr
	}
	if err := btree_write_index_page(p, pg_left, PAGE_TYPE_INDEX_LEAF, cells[:m], 0); err != .None {
		return err
	}
	if err := btree_write_index_page(p, pg_right, PAGE_TYPE_INDEX_LEAF, cells[m + 1:], 0); err != .None {
		return err
	}
	promoted, perr := promote_leaf_to_interior(cells[m], pg_left, allocator)
	if perr != .None {
		return perr
	}
	root_cells := [1][]u8{promoted}
	werr := btree_write_index_page(
		p, root_pgno, PAGE_TYPE_INDEX_INTERIOR, root_cells[:], pg_right)
	delete(promoted, allocator)
	return werr
}

@(private, require_results)
index_split_root_interior :: proc(
	p: ^Pager,
	root_pgno: u32,
	cells: [][]u8,
	rightmost: u32,
	allocator: runtime.Allocator,
) -> Error {
	m := index_choose_split_m(p, PAGE_TYPE_INDEX_INTERIOR, cells)
	if m < 1 || m >= len(cells) {
		return .Corrupt_Database
	}
	left_rightmost, cerr := interior_cell_child(cells[m])
	if cerr != .None {
		return cerr
	}
	pg_left, lerr := pager_alloc_page(p)
	if lerr != .None {
		return lerr
	}
	pg_right, rerr := pager_alloc_page(p)
	if rerr != .None {
		return rerr
	}
	if err := btree_write_index_page(
		p, pg_left, PAGE_TYPE_INDEX_INTERIOR, cells[:m], left_rightmost); err != .None {
		return err
	}
	if err := btree_write_index_page(
		p, pg_right, PAGE_TYPE_INDEX_INTERIOR, cells[m + 1:], rightmost); err != .None {
		return err
	}
	promoted, perr := promote_interior_to_interior(cells[m], pg_left, allocator)
	if perr != .None {
		return perr
	}
	root_cells := [1][]u8{promoted}
	werr := btree_write_index_page(
		p, root_pgno, PAGE_TYPE_INDEX_INTERIOR, root_cells[:], pg_right)
	delete(promoted, allocator)
	return werr
}

@(private, require_results)
index_split_leaf_nonroot :: proc(
	p: ^Pager,
	pgno: u32,
	cells: [][]u8,
	allocator: runtime.Allocator,
) -> (res: Index_Split, err: Error) {
	m := index_choose_split_m(p, PAGE_TYPE_INDEX_LEAF, cells)
	if m < 1 || m >= len(cells) {
		return res, .Corrupt_Database
	}
	promoted, perr := promote_leaf_to_interior(cells[m], pgno, allocator)
	if perr != .None {
		return res, perr
	}
	right_pg, aerr := pager_alloc_page(p)
	if aerr != .None {
		delete(promoted, allocator)
		return res, aerr
	}
	if werr := btree_write_index_page(
		p, pgno, PAGE_TYPE_INDEX_LEAF, cells[:m], 0); werr != .None {
		delete(promoted, allocator)
		return res, werr
	}
	if werr := btree_write_index_page(
		p, right_pg, PAGE_TYPE_INDEX_LEAF, cells[m + 1:], 0); werr != .None {
		delete(promoted, allocator)
		return res, werr
	}
	return Index_Split{split = true, right_pgno = right_pg, promoted = promoted}, .None
}

@(private, require_results)
index_split_interior_nonroot :: proc(
	p: ^Pager,
	pgno: u32,
	cells: [][]u8,
	rightmost: u32,
	allocator: runtime.Allocator,
) -> (res: Index_Split, err: Error) {
	m := index_choose_split_m(p, PAGE_TYPE_INDEX_INTERIOR, cells)
	if m < 1 || m >= len(cells) {
		return res, .Corrupt_Database
	}
	left_rightmost, cerr := interior_cell_child(cells[m])
	if cerr != .None {
		return res, cerr
	}
	promoted, perr := promote_interior_to_interior(cells[m], pgno, allocator)
	if perr != .None {
		return res, perr
	}
	right_pg, aerr := pager_alloc_page(p)
	if aerr != .None {
		delete(promoted, allocator)
		return res, aerr
	}
	if werr := btree_write_index_page(
		p, pgno, PAGE_TYPE_INDEX_INTERIOR, cells[:m], left_rightmost); werr != .None {
		delete(promoted, allocator)
		return res, werr
	}
	if werr := btree_write_index_page(
		p, right_pg, PAGE_TYPE_INDEX_INTERIOR, cells[m + 1:], rightmost); werr != .None {
		delete(promoted, allocator)
		return res, werr
	}
	return Index_Split{split = true, right_pgno = right_pg, promoted = promoted}, .None
}

@(private, require_results)
index_insert_into_leaf :: proc(
	p: ^Pager,
	root_pgno: u32,
	pgno: u32,
	is_root: bool,
	payload: []u8,
	allocator: runtime.Allocator,
) -> (res: Index_Split, err: Error) {
	_, cells, _, rerr := btree_read_index_cells(p, pgno, allocator)
	if rerr != .None {
		return res, rerr
	}
	defer cells_destroy(&cells, allocator)
	insert_idx := len(cells)
	for i in 0 ..< len(cells) {
		cmp, cerr := index_payload_compare_cell(p, payload, cells[i], false, allocator)
		if cerr != .None {
			return res, cerr
		}
		if cmp == 0 {
			return res, .Constraint_Violation
		}
		if cmp < 0 {
			insert_idx = i
			break
		}
	}
	new_cell, nerr := encode_index_cell(p, payload, false, 0, allocator)
	if nerr != .None {
		return res, nerr
	}
	if ierr := cells_insert_at(&cells, insert_idx, new_cell, allocator); ierr != .None {
		delete(new_cell, allocator)
		return res, ierr
	}
	if btree_page_fits(p, pgno, PAGE_TYPE_INDEX_LEAF, cells[:]) {
		return res, btree_write_index_page(p, pgno, PAGE_TYPE_INDEX_LEAF, cells[:], 0)
	}
	if is_root {
		return res, index_split_root_leaf(p, root_pgno, cells[:], allocator)
	}
	return index_split_leaf_nonroot(p, pgno, cells[:], allocator)
}

@(private, require_results)
index_insert_into_interior :: proc(
	p: ^Pager,
	root_pgno: u32,
	pgno: u32,
	is_root: bool,
	payload: []u8,
	allocator: runtime.Allocator,
) -> (res: Index_Split, err: Error) {
	_, cells, rightmost, rerr := btree_read_index_cells(p, pgno, allocator)
	if rerr != .None {
		return res, rerr
	}
	defer cells_destroy(&cells, allocator)
	child_index := len(cells)
	for i in 0 ..< len(cells) {
		cmp, cerr := index_payload_compare_cell(p, payload, cells[i], true, allocator)
		if cerr != .None {
			return res, cerr
		}
		if cmp == 0 {
			return res, .Constraint_Violation
		}
		if cmp < 0 {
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
	sub, sub_err := index_insert_rec(
		p, root_pgno, child_pgno, false, payload, allocator)
	if sub_err != .None {
		return res, sub_err
	}
	if sub.split {
		if child_index < len(cells) {
			store_be32(cells[child_index], 0, sub.right_pgno)
			if ierr := cells_insert_at(
				&cells, child_index, sub.promoted, allocator); ierr != .None {
				delete(sub.promoted, allocator)
				return res, ierr
			}
		} else {
			rightmost = sub.right_pgno
			if _, aerr := append(&cells, sub.promoted); aerr != nil {
				delete(sub.promoted, allocator)
				return res, .Out_Of_Memory
			}
		}
	}
	if btree_page_fits(p, pgno, PAGE_TYPE_INDEX_INTERIOR, cells[:]) {
		return res, btree_write_index_page(
			p, pgno, PAGE_TYPE_INDEX_INTERIOR, cells[:], rightmost)
	}
	if is_root {
		return res, index_split_root_interior(p, root_pgno, cells[:], rightmost, allocator)
	}
	return index_split_interior_nonroot(p, pgno, cells[:], rightmost, allocator)
}

@(private, require_results)
index_insert_rec :: proc(
	p: ^Pager,
	root_pgno: u32,
	pgno: u32,
	is_root: bool,
	payload: []u8,
	allocator: runtime.Allocator,
) -> (res: Index_Split, err: Error) {
	page, perr := pager_get_page(p, pgno)
	if perr != .None {
		return res, perr
	}
	info, ierr := parse_btree_page(page, p.usable_size, pgno)
	if ierr != .None {
		return res, ierr
	}
	if info.page_type == PAGE_TYPE_INDEX_LEAF {
		return index_insert_into_leaf(p, root_pgno, pgno, is_root, payload, allocator)
	}
	if info.page_type == PAGE_TYPE_INDEX_INTERIOR {
		return index_insert_into_interior(p, root_pgno, pgno, is_root, payload, allocator)
	}
	return res, .Corrupt_Page
}

@(private, require_results)
index_insert_key_values :: proc(
	p: ^Pager,
	idx: ^Index_Def,
	key_values: []Value,
	allocator: runtime.Allocator,
) -> Error {
	payload, perr := record_encode(key_values, allocator)
	if perr != .None {
		return perr
	}
	defer delete(payload, allocator)
	_, ierr := index_insert_rec(
		p, idx.root_page, idx.root_page, true, payload, allocator)
	return ierr
}

@(private)
index_collect_cells :: proc(
	p: ^Pager,
	page: []u8,
	info: Page_Info,
	visited: []u8,
	stack: ^[dynamic]u32,
	collected: ^[dynamic]u32,
) -> Error {
	usable := int(p.usable_size)
	interior := info.page_type == PAGE_TYPE_INDEX_INTERIOR
	for i in 0 ..< info.cell_count {
		offset, oerr := cell_offset(page, info, i, usable)
		if oerr != .None {
			return oerr
		}
		clen, lerr := index_cell_length(p, page, info, i)
		if lerr != .None {
			return lerr
		}
		if interior {
			if offset + 4 > usable {
				return .Corrupt_Page
			}
			child := be32(page[offset:offset + 4])
			if child == 0 || child > p.total_pages {
				return .Corrupt_Page
			}
			if _, aerr := append(stack, child); aerr != nil {
				return .Out_Of_Memory
			}
		}
		cell := page[offset:offset + clen]
		_, _, overflow_pg, over, cerr := index_cell_components(p, cell, interior)
		if cerr != .None {
			return cerr
		}
		if over {
			if ferr := collect_overflow_pages(p, overflow_pg, visited, collected); ferr != .None {
				return ferr
			}
		}
	}
	return .None
}

@(private, require_results)
btree_free_index_tree :: proc(
	p: ^Pager,
	root_pgno: u32,
	keep_root: bool,
	allocator: runtime.Allocator,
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
	for len(stack) > 0 {
		pg := pop(&stack)
		if pg == 0 || pg > p.total_pages {
			return .Corrupt_Page
		}
		if visited[pg] != 0 {
			continue
		}
		visited[pg] = 1
		if _, aerr := append(&collected, pg); aerr != nil {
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
		if !page_is_index(info.page_type) {
			return .Corrupt_Page
		}
		if info.page_type == PAGE_TYPE_INDEX_INTERIOR {
			if info.rightmost_child == 0 || info.rightmost_child > p.total_pages {
				return .Corrupt_Page
			}
			if _, aerr := append(&stack, info.rightmost_child); aerr != nil {
				return .Out_Of_Memory
			}
		}
		if err := index_collect_cells(p, page, info, visited, &stack, &collected); err != .None {
			return err
		}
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

@(private)
index_fill_key_values :: proc(
	table: ^Table_Def,
	idx: ^Index_Def,
	fields: []Value,
	rowid: i64,
	out: []Value,
) {
	for ci in 0 ..< len(idx.columns) {
		col_idx, found := find_table_column(table, idx.columns[ci])
		if !found {
			out[ci] = nil
		} else if col_idx == int(table.rowid_alias) {
			out[ci] = rowid
		} else if col_idx < len(fields) {
			out[ci] = fields[col_idx]
		} else {
			out[ci] = nil
		}
	}
	out[len(idx.columns)] = rowid
}

@(private, require_results)
index_populate_from_table :: proc(
	p: ^Pager,
	table: ^Table_Def,
	idx: ^Index_Def,
	allocator: runtime.Allocator,
) -> Error {
	cursor: BTree_Cursor
	if cerr := cursor_init(&cursor, p, table.root_page, allocator); cerr != .None {
		return cerr
	}
	defer cursor_destroy(&cursor)
	values, verr := make([]Value, len(table.columns), allocator)
	if verr != nil {
		return .Out_Of_Memory
	}
	defer delete(values, allocator)
	key_vals, kerr := make([]Value, len(idx.columns) + 1, allocator)
	if kerr != nil {
		return .Out_Of_Memory
	}
	defer delete(key_vals, allocator)
	step := cursor_first(&cursor)
	for step == .None {
		payload, perr := cursor_payload(&cursor)
		if perr != .None {
			return perr
		}
		count, rerr := record_parse(payload, values)
		if rerr != .None {
			return rerr
		}
		for i in count ..< len(values) {
			values[i] = nil
		}
		rid, gerr := cursor_rowid(&cursor)
		if gerr != .None {
			return gerr
		}
		index_fill_key_values(table, idx, values, rid, key_vals)
		if idx.unique && !index_values_have_null(key_vals[:len(idx.columns)]) {
			found, _, ferr := index_find_prefix(
				p, idx, key_vals[:len(idx.columns)], 0, false, allocator)
			if ferr != .None {
				return ferr
			}
			if found {
				return .Constraint_Violation
			}
		}
		if ierr := index_insert_key_values(p, idx, key_vals, allocator); ierr != .None {
			return ierr
		}
		step = cursor_next(&cursor)
	}
	if step != .Not_Found {
		return step
	}
	return .None
}

@(private, require_results)
index_rebuild_table_indexes :: proc(
	db: ^DB,
	table: ^Table_Def,
	allocator: runtime.Allocator,
) -> Error {
	p := &db.reader.pager
	for i in 0 ..< len(db.catalog.indexes) {
		ix := &db.catalog.indexes[i]
		if !catalog_eq_fold(ix.table, table.name) {
			continue
		}
		if !ix.plain || ix.root_page == 0 {
			return .Unsupported_Query
		}
		if ferr := btree_free_index_tree(p, ix.root_page, true, allocator); ferr != .None {
			return ferr
		}
		if cerr := btree_create_index_root(p, ix.root_page); cerr != .None {
			return cerr
		}
		if perr := index_populate_from_table(p, table, ix, allocator); perr != .None {
			return perr
		}
	}
	return .None
}

@(private, require_results)
table_indexes_supported :: proc(cat: ^Catalog, table_name: string) -> bool {
	if cat == nil {
		return false
	}
	for ix in cat.indexes {
		if catalog_eq_fold(ix.table, table_name) && !ix.plain {
			return false
		}
	}
	return true
}
