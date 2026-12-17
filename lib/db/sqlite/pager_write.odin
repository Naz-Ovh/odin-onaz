// Writable pager: dirty page tracking, page allocation with freelist,
// crash-safe rollback journal, commit and rollback.
package sqlite

Dirty_Page :: struct {
	pgno:     u32,
	data:     []u8,
	original: []u8,
	existed:  bool,
}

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
	p.journal_open = false
	p.journal = {}
	return .None
}

@(private)
pager_invalidate_cache :: proc(p: ^Pager) {
	for i in 0 ..< len(p.slots) {
		p.slots[i].valid = false
		p.slots[i].pgno = 0
		p.slots[i].last_used = 0
	}
	p.last_slot = -1
	p.last_dirty = -1
}

@(private)
pager_free_dirty :: proc(p: ^Pager) {
	for i in 0 ..< len(p.dirty_pages) {
		d := &p.dirty_pages[i]
		if raw_data(d.data) != nil {
			delete(d.data, p.allocator)
		}
		if raw_data(d.original) != nil {
			delete(d.original, p.allocator)
		}
		d^ = {}
	}
	clear(&p.dirty_pages)
	p.last_dirty = -1
}

// pager_release_write_state frees dirty pages and closes any open journal.
pager_release_write_state :: proc(p: ^Pager) {
	if p == nil {
		return
	}
	pager_savepoints_release_all(p)
	if !p.writable {
		return
	}
	if p.journal_open {
		_ = vfs_journal_close(&p.journal, true)
		p.journal_open = false
	}
	pager_free_dirty(p)
	if raw_data(p.dirty_pages) != nil {
		delete(p.dirty_pages)
	}
	p.dirty_pages = {}
	p.txn_active = false
	p.writable = false
}

@(private, require_results)
pager_store_header :: proc(p: ^Pager) -> Error {
	page, perr := pager_get_write_page(p, 1)
	if perr != .None {
		return perr
	}
	return header_encode(p.header, page[:HEADER_SIZE])
}

// pager_get_write_page returns a mutable dirty copy of pgno, snapshotting the
// original page once per transaction for rollback.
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
	if p.last_dirty >= 0 && p.last_dirty < len(p.dirty_pages) &&
		p.dirty_pages[p.last_dirty].pgno == pgno {
		return p.dirty_pages[p.last_dirty].data, .None
	}
	for i in 0 ..< len(p.dirty_pages) {
		if p.dirty_pages[i].pgno == pgno {
			p.last_dirty = i
			return p.dirty_pages[i].data, .None
		}
	}
	data, derr := make([]u8, int(p.page_size), p.allocator)
	if derr != nil {
		return nil, .Out_Of_Memory
	}
	d := Dirty_Page{pgno = pgno, data = data}
	if pgno <= p.txn_original_pages {
		offset := i64(pgno - 1) * i64(p.page_size)
		if rerr := vfs_read_exact(p.vfs, offset, data); rerr != .None {
			delete(data, p.allocator)
			return nil, rerr
		}
		orig, oerr := make([]u8, int(p.page_size), p.allocator)
		if oerr != nil {
			delete(data, p.allocator)
			return nil, .Out_Of_Memory
		}
		copy(orig, data)
		d.original = orig
		d.existed = true
	}
	if _, aerr := append(&p.dirty_pages, d); aerr != nil {
		if raw_data(d.original) != nil {
			delete(d.original, p.allocator)
		}
		delete(data, p.allocator)
		return nil, .Out_Of_Memory
	}
	p.last_dirty = len(p.dirty_pages) - 1
	return data, .None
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
	pager_savepoints_reset(p)
	p.txn_header = p.header
	p.txn_original_pages = p.total_pages
	p.txn_active = true
	p.journal_open = false
	p.journal = {}
	return .None
}

@(private, require_results)
pager_journal_all :: proc(p: ^Pager) -> Error {
	jh, is_file, jerr := vfs_journal_open(
		p.vfs, p.page_size, p.txn_original_pages, p.allocator)
	if jerr != .None {
		return jerr
	}
	if is_file {
		p.journal = jh
		p.journal_open = true
	}
	count: u32 = 0
	for i in 0 ..< len(p.dirty_pages) {
		if p.dirty_pages[i].existed {
			count += 1
		}
	}
	if is_file {
		if err := vfs_journal_set_count(&p.journal, count); err != .None {
			return err
		}
		for i in 0 ..< len(p.dirty_pages) {
			d := &p.dirty_pages[i]
			if !d.existed {
				continue
			}
			if err := vfs_journal_append(&p.journal, d.pgno, d.original); err != .None {
				return err
			}
		}
		if err := vfs_journal_sync(&p.journal); err != .None {
			return err
		}
	}
	return .None
}

@(private, require_results)
pager_abort_commit :: proc(p: ^Pager) -> Error {
	result: Error = .None
	for i in 0 ..< len(p.dirty_pages) {
		d := &p.dirty_pages[i]
		if !d.existed {
			continue
		}
		offset := i64(d.pgno - 1) * i64(p.page_size)
		if werr := vfs_write_exact(p.vfs, offset, d.original); werr != .None && result == .None {
			result = werr
		}
	}
	orig_size := i64(p.txn_original_pages) * i64(p.page_size)
	if terr := vfs_truncate(p.vfs, orig_size); terr != .None && result == .None {
		result = terr
	}
	if serr := vfs_sync(p.vfs); serr != .None && result == .None {
		result = serr
	}
	if p.journal_open {
		_ = vfs_journal_close(&p.journal, true)
		p.journal_open = false
	}
	pager_free_dirty(p)
	p.header = p.txn_header
	p.total_pages = p.txn_original_pages
	p.txn_active = false
	pager_savepoints_reset(p)
	pager_invalidate_cache(p)
	return result
}

// pager_commit writes the rollback journal, flushes every dirty page, syncs
// the database and removes the journal.
@(require_results)
pager_commit :: proc(p: ^Pager) -> Error {
	if p == nil || !p.writable {
		return .Read_Only
	}
	if !p.txn_active {
		return .None
	}
	if len(p.dirty_pages) == 0 {
		p.header = p.txn_header
		p.total_pages = p.txn_original_pages
		p.txn_active = false
		pager_savepoints_reset(p)
		return .None
	}
	h := p.header
	h.change_counter += 1
	if h.change_counter == 0 {
		h.change_counter = 1
	}
	h.db_size_pages = p.total_pages
	h.version_valid_for = h.change_counter
	h.sqlite_version = 3053004
	p.header = h
	if herr := pager_store_header(p); herr != .None {
		_ = pager_abort_commit(p)
		return herr
	}
	if jerr := pager_journal_all(p); jerr != .None {
		_ = pager_abort_commit(p)
		return jerr
	}
	for i in 0 ..< len(p.dirty_pages) {
		d := &p.dirty_pages[i]
		offset := i64(d.pgno - 1) * i64(p.page_size)
		if werr := vfs_write_exact(p.vfs, offset, d.data); werr != .None {
			_ = pager_abort_commit(p)
			return werr
		}
	}
	if serr := vfs_sync(p.vfs); serr != .None {
		_ = pager_abort_commit(p)
		return serr
	}
	if p.journal_open {
		_ = vfs_journal_close(&p.journal, true)
		p.journal_open = false
	}
	pager_free_dirty(p)
	p.txn_active = false
	pager_savepoints_reset(p)
	pager_invalidate_cache(p)
	return .None
}

// pager_rollback discards every uncommitted page change and restores the
// original header and database size.
@(require_results)
pager_rollback :: proc(p: ^Pager) -> Error {
	if p == nil || !p.writable {
		return .Read_Only
	}
	if !p.txn_active {
		return .None
	}
	if p.journal_open {
		_ = vfs_journal_close(&p.journal, true)
		p.journal_open = false
	}
	pager_free_dirty(p)
	p.header = p.txn_header
	p.total_pages = p.txn_original_pages
	p.txn_active = false
	pager_savepoints_reset(p)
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
	h := p.header
	if h.first_freelist_page != 0 {
		trunk_pg := h.first_freelist_page
		trunk, terr := pager_get_write_page(p, trunk_pg)
		if terr != .None {
			return 0, terr
		}
		next_trunk := be32(trunk[0:4])
		count := be32(trunk[4:8])
		capacity := (p.usable_size - 8) / 4
		if count > capacity {
			return 0, .Corrupt_Database
		}
		if count > 0 {
			pos := 8 + (count - 1) * 4
			leaf := be32(trunk[pos:pos + 4])
			if leaf == 0 || leaf > p.total_pages || leaf == 1 {
				return 0, .Corrupt_Database
			}
			store_be32(trunk, 4, count - 1)
			if h.freelist_count > 0 {
				h.freelist_count -= 1
			}
			p.header = h
			if herr := pager_store_header(p); herr != .None {
				return 0, herr
			}
			page, perr := pager_get_write_page(p, leaf)
			if perr != .None {
				return 0, perr
			}
			for i in 0 ..< len(page) {
				page[i] = 0
			}
			return leaf, .None
		}
		h.first_freelist_page = next_trunk
		if h.freelist_count > 0 {
			h.freelist_count -= 1
		}
		p.header = h
		if herr := pager_store_header(p); herr != .None {
			return 0, herr
		}
		page, perr := pager_get_write_page(p, trunk_pg)
		if perr != .None {
			return 0, perr
		}
		for i in 0 ..< len(page) {
			page[i] = 0
		}
		return trunk_pg, .None
	}
	if p.total_pages == max(u32) {
		return 0, .Out_Of_Memory
	}
	p.total_pages += 1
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
	if h.first_freelist_page == 0 {
		page, perr := pager_get_write_page(p, pgno)
		if perr != .None {
			return perr
		}
		for i in 0 ..< len(page) {
			page[i] = 0
		}
		h.first_freelist_page = pgno
		if h.freelist_count < max(u32) {
			h.freelist_count += 1
		}
		p.header = h
		return pager_store_header(p)
	}
	trunk_pg := h.first_freelist_page
	trunk, terr := pager_get_write_page(p, trunk_pg)
	if terr != .None {
		return terr
	}
	count := be32(trunk[4:8])
	if int(count) < capacity {
		pos := 8 + int(count) * 4
		if pos + 4 > int(p.usable_size) {
			return .Corrupt_Database
		}
		store_be32(trunk, pos, pgno)
		store_be32(trunk, 4, count + 1)
		if h.freelist_count < max(u32) {
			h.freelist_count += 1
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
	h.first_freelist_page = pgno
	if h.freelist_count < max(u32) {
		h.freelist_count += 1
	}
	p.header = h
	return pager_store_header(p)
}

// pager_create_new formats a brand-new one-page SQLite 3 database.
@(require_results)
pager_create_new :: proc(
	p: ^Pager,
	vfs: VFS,
	page_size: u32,
	max_cached_pages := DEFAULT_CACHE_PAGES,
	allocator := context.allocator,
) -> Error {
	if p == nil {
		return .Invalid_Argument
	}
	if page_size != 512 && page_size != 1024 && page_size != 2048 &&
		page_size != 4096 && page_size != 8192 && page_size != 16384 &&
		page_size != 32768 && page_size != 65536 {
		return .Invalid_Argument
	}
	h := header_default_new(page_size)
	page, perr := make([]u8, int(page_size), allocator)
	if perr != nil {
		return .Out_Of_Memory
	}
	defer delete(page, allocator)
	for i in 0 ..< len(page) {
		page[i] = 0
	}
	if herr := header_encode(h, page[:HEADER_SIZE]); herr != .None {
		return herr
	}
	page[HEADER_SIZE] = PAGE_TYPE_TABLE_LEAF
	if page_size == 65536 {
		store_be16(page, HEADER_SIZE + 5, 0)
	} else {
		store_be16(page, HEADER_SIZE + 5, u16(page_size))
	}
	if werr := vfs_write_exact(vfs, 0, page); werr != .None {
		return werr
	}
	if serr := vfs_sync(vfs); serr != .None {
		return serr
	}
	p^ = {}
	if ierr := pager_init(p, vfs, max_cached_pages, allocator); ierr != .None {
		return ierr
	}
	if eerr := pager_enable_write(p); eerr != .None {
		pager_destroy(p)
		return eerr
	}
	return .None
}
