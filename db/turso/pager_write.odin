// Writable pager overlay over the fixed page cache: dirty page tracking,
// page allocation/freelist and WAL-first commit/rollback.
package turso

// pager_enable_write switches an initialized pager into writable mode.
@(require_results)
pager_enable_write :: proc(p: ^Pager) -> Error {
	if p == nil {
		return .Invalid_Argument
	}
	if p.writable {
		return .None
	}
	dirty, derr := make([dynamic]Dirty_Page, 0, 16, p.allocator)
	if derr != nil {
		return .Out_Of_Memory
	}
	p.dirty_pages = dirty
	p.writable = true
	p.txn_active = false
	p.total_pages = p.page_count
	return .None
}

@(private = "package")
pager_invalidate_cache :: proc(p: ^Pager) {
	for i in 0 ..< p.cache_slots {
		p.cache_valid[i] = false
		p.cache_pages[i] = 0
	}
	p.pending_active = false
}

@(private = "package")
pager_free_dirty :: proc(p: ^Pager) {
	for i in 0 ..< len(p.dirty_pages) {
		d := &p.dirty_pages[i]
		if d.data != nil {
			delete(d.data, p.allocator)
		}
		d^ = {}
	}
	clear(&p.dirty_pages)
}

// pager_release_write_state frees dirty pages and disables writable mode.
pager_release_write_state :: proc(p: ^Pager) {
	if p == nil || !p.writable {
		return
	}
	pager_savepoints_destroy(p)
	pager_free_dirty(p)
	if p.dirty_pages != nil {
		delete(p.dirty_pages)
	}
	p.dirty_pages = {}
	p.txn_active = false
	p.writable = false
}

@(private = "package", require_results)
_pager_find_dirty :: proc(p: ^Pager, pgno: u32) -> int {
	for i in 0 ..< len(p.dirty_pages) {
		if p.dirty_pages[i].pgno == pgno {
			return i
		}
	}
	return -1
}

// pager_get_write_page returns a mutable dirty copy of pgno for a transaction.
@(require_results)
pager_get_write_page :: proc(p: ^Pager, pgno: u32) -> ([]u8, Error) {
	if p == nil || !p.writable {
		return nil, .Read_Only
	}
	if pgno == 0 || pgno > p.total_pages {
		return nil, .Page_Out_Of_Range
	}
	if !p.txn_active {
		if err := pager_begin(p); err != .None {
			return nil, err
		}
	}
	if idx := _pager_find_dirty(p, pgno); idx >= 0 {
		return p.dirty_pages[idx].data, .None
	}
	data, derr := make([]u8, int(p.page_size), p.allocator)
	if derr != nil {
		return nil, .Out_Of_Memory
	}
	if pgno <= p.txn_original_pages {
		page, rerr := pager_read_page_sync(p, pgno)
		if rerr != .None {
			delete(data, p.allocator)
			return nil, rerr
		}
		copy(data, page)
	}
	if _, aerr := append(&p.dirty_pages, Dirty_Page{pgno = pgno, data = data}); aerr != nil {
		delete(data, p.allocator)
		return nil, .Out_Of_Memory
	}
	return data, .None
}

// pager_get_page returns a borrowed page from dirty state, cache or storage.
@(require_results)
pager_get_page :: proc(p: ^Pager, pgno: u32) -> ([]u8, Error) {
	if p == nil {
		return nil, .Invalid_Argument
	}
	return pager_read_page_sync(p, pgno)
}

@(private = "package", require_results)
pager_store_header :: proc(p: ^Pager) -> Error {
	page, perr := pager_get_write_page(p, 1)
	if perr != .None {
		return perr
	}
	return header_encode(p.header, page[:HEADER_SIZE])
}

// pager_begin starts a transaction and snapshots the original header and size.
@(require_results)
pager_begin :: proc(p: ^Pager) -> Error {
	if p == nil || !p.writable {
		return .Read_Only
	}
	if p.txn_active {
		return .None
	}
	pager_savepoints_destroy(p)
	pager_free_dirty(p)
	p.txn_header = p.header
	p.txn_original_pages = p.total_pages
	p.txn_active = true
	return .None
}

// pager_commit appends dirty pages to WAL and publishes an atomic commit.
@(require_results)
pager_commit :: proc(p: ^Pager) -> Error {
	if p == nil || !p.writable {
		return .Read_Only
	}
	if !p.txn_active {
		return .None
	}
	if len(p.dirty_pages) == 0 {
		pager_savepoints_destroy(p)
		pager_free_dirty(p)
		p.header = p.txn_header
		p.total_pages = p.txn_original_pages
		p.page_count = p.total_pages
		p.txn_active = false
		return .None
	}
	h := p.header
	h.change_counter += 1
	if h.change_counter == 0 {
		h.change_counter = 1
	}
	h.database_size = p.total_pages
	h.version_valid_for = h.change_counter
	h.sqlite_version = 3053004
	h.write_version = 2
	h.read_version = 2
	p.header = h
	if herr := pager_store_header(p); herr != .None {
		return herr
	}
	c := p.owner
	if c == nil {
		_ = pager_rollback(p)
		return .Corrupt_Database
	}
	for i in 0 ..< len(p.dirty_pages) {
		d := &p.dirty_pages[i]
		last := i + 1 == len(p.dirty_pages)
		if werr := wal_append_frame(c, d.pgno, d.data, last); werr != .None {
			wal_rollback_txn(c)
			_ = pager_rollback(p)
			return werr
		}
	}
	pager_savepoints_destroy(p)
	pager_free_dirty(p)
	p.txn_active = false
	p.page_count = p.total_pages
	p.main_page_count = p.total_pages
	pager_invalidate_cache(p)
	return .None
}

// pager_rollback discards uncommitted page changes and restores size/header.
@(require_results)
pager_rollback :: proc(p: ^Pager) -> Error {
	if p == nil || !p.writable {
		return .Read_Only
	}
	if !p.txn_active {
		return .None
	}
	pager_savepoints_destroy(p)
	pager_free_dirty(p)
	p.header = p.txn_header
	p.total_pages = p.txn_original_pages
	p.page_count = p.total_pages
	p.txn_active = false
	pager_invalidate_cache(p)
	return .None
}

// pager_alloc_page allocates a page from the freelist or extends the database.
@(require_results)
pager_alloc_page :: proc(p: ^Pager) -> (pgno: u32, err: Error) {
	if p == nil || !p.writable {
		return 0, .Read_Only
	}
	if !p.txn_active {
		if berr := pager_begin(p); berr != .None {
			return 0, berr
		}
	}
	if p.total_pages == max(u32) {
		return 0, .Out_Of_Memory
	}
	h := p.header
	if h.freelist_trunk != 0 {
		trunk_pg := h.freelist_trunk
		trunk, terr := pager_get_write_page(p, trunk_pg)
		if terr != .None {
			return 0, terr
		}
		next_trunk := read_u32_be(trunk[0:4])
		count := read_u32_be(trunk[4:8])
		capacity := (p.usable_size - 8) / 4
		if count > capacity {
			return 0, .Corrupt_Database
		}
		if count > 0 {
			pos := 8 + int(count - 1) * 4
			leaf := read_u32_be(trunk[pos:pos + 4])
			if leaf == 0 || leaf > p.total_pages || leaf == 1 {
				return 0, .Corrupt_Database
			}
			store_be32(trunk, 4, count - 1)
			if h.freelist_pages > 0 {
				h.freelist_pages -= 1
			}
			p.header = h
			page, perr := pager_get_write_page(p, leaf)
			if perr != .None {
				return 0, perr
			}
			for i in 0 ..< len(page) {
				page[i] = 0
			}
			return leaf, .None
		}
		h.freelist_trunk = next_trunk
		if h.freelist_pages > 0 {
			h.freelist_pages -= 1
		}
		p.header = h
		page, perr := pager_get_write_page(p, trunk_pg)
		if perr != .None {
			return 0, perr
		}
		for i in 0 ..< len(page) {
			page[i] = 0
		}
		return trunk_pg, .None
	}
	p.total_pages += 1
	p.page_count = p.total_pages
	pgno = p.total_pages
	page, perr := pager_get_write_page(p, pgno)
	if perr != .None {
		return 0, perr
	}
	for i in 0 ..< len(page) {
		page[i] = 0
	}
	return pgno, .None
}

// pager_free_page returns pgno to the freelist for later reuse.
@(require_results)
pager_free_page :: proc(p: ^Pager, pgno: u32) -> Error {
	if p == nil || !p.writable {
		return .Read_Only
	}
	if pgno <= 1 || pgno > p.total_pages {
		return .Page_Out_Of_Range
	}
	if !p.txn_active {
		if berr := pager_begin(p); berr != .None {
			return berr
		}
	}
	h := p.header
	capacity := int((p.usable_size - 8) / 4)
	if h.freelist_trunk == 0 {
		page, perr := pager_get_write_page(p, pgno)
		if perr != .None {
			return perr
		}
		for i in 0 ..< len(page) {
			page[i] = 0
		}
		h.freelist_trunk = pgno
		if h.freelist_pages < max(u32) {
			h.freelist_pages += 1
		}
		p.header = h
		return pager_store_header(p)
	}
	trunk_pg := h.freelist_trunk
	trunk, terr := pager_get_write_page(p, trunk_pg)
	if terr != .None {
		return terr
	}
	count := read_u32_be(trunk[4:8])
	if int(count) < capacity {
		pos := 8 + int(count) * 4
		if pos + 4 > int(p.usable_size) {
			return .Corrupt_Database
		}
		store_be32(trunk, pos, pgno)
		store_be32(trunk, 4, count + 1)
		if h.freelist_pages < max(u32) {
			h.freelist_pages += 1
		}
		p.header = h
		return pager_store_header(p)
	}
	page, perr := pager_get_write_page(p, pgno)
	if perr != .None {
		return perr
	}
	for i in 0 ..< len(page) {
		page[i] = 0
	}
	store_be32(page, 0, trunk_pg)
	store_be32(page, 4, 0)
	h.freelist_trunk = pgno
	if h.freelist_pages < max(u32) {
		h.freelist_pages += 1
	}
	p.header = h
	return pager_store_header(p)
}

@(private = "package", require_results)
_pager_write_header_and_page1 :: proc(c: ^Conn, page_size: u32) -> Error {
	h := header_default_new(page_size)
	h.write_version = 2
	h.read_version = 2
	page, aerr := make([]u8, int(page_size), c.allocator)
	if aerr != nil {
		return .Out_Of_Memory
	}
	defer delete(page, c.allocator)
	if herr := header_encode(h, page[:HEADER_SIZE]); herr != .None {
		return herr
	}
	page[HEADER_SIZE] = PAGE_TYPE_TABLE_LEAF
	if page_size == 65536 {
		store_be16(page, HEADER_SIZE + 5, 0)
	} else {
		store_be16(page, HEADER_SIZE + 5, u16(page_size))
	}
	if werr := _wal_io_write(c, FILE_MAIN, 0, page); werr != .None {
		return werr
	}
	if serr := _wal_io_sync(c, FILE_MAIN); serr != .None {
		return serr
	}
	return .None
}
