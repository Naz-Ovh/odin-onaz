// WAL-aware read pager with a fixed-capacity page cache.
package turso

import "base:runtime"

// Number of fixed page slots in the pager cache.
PAGE_CACHE_SLOTS :: 32

// Dirty page buffer owned by a writable transaction.
Dirty_Page :: struct {
	pgno: u32,
	data: []u8,
}

// Pager over an IO driver and optional WAL index with a fixed page cache.
Pager :: struct {
	io:                  IO,
	header:              Header,
	page_size:           u32,
	usable_size:         u32,
	wal_index:           ^WAL_Index,
	cache_data:          []u8,
	cache_pages:         []u32,
	cache_valid:         []bool,
	cache_slots:         int,
	cache_next:          int,
	main_page_count:     u32,
	page_count:          u32,
	total_pages:         u32,
	pending:             Completion,
	pending_active:      bool,
	pending_page:        u32,
	pending_slot:        int,
	allocator:           runtime.Allocator,
	writable:            bool,
	dirty_pages:         [dynamic]Dirty_Page,
	txn_active:          bool,
	txn_original_pages:  u32,
	txn_header:          Header,
	savepoints:          [dynamic]Pager_Savepoint,
	owner:               ^Conn,
}

// Initializes p over io, header and optional wal_index; pager_destroy frees cache.
@(require_results)
pager_init :: proc(
	p: ^Pager,
	io: IO,
	header: Header,
	wal_index: ^WAL_Index,
	main_size: i64,
	allocator := context.allocator,
) -> Error {
	if p == nil {
		return .Invalid_Argument
	}
	if header.page_size < MIN_PAGE_SIZE || header.page_size > MAX_PAGE_SIZE {
		return .Invalid_Header
	}
	usable := u32(header.page_size) - u32(header.reserved_space)
	if usable < 480 {
		return .Invalid_Header
	}
	if wal_index != nil && wal_index.has_header && wal_index.header.page_size != header.page_size {
		return .Invalid_WAL
	}
	p^ = Pager{
		io          = io,
		header      = header,
		page_size   = header.page_size,
		usable_size = usable,
		wal_index   = wal_index,
		cache_slots = PAGE_CACHE_SLOTS,
		allocator   = allocator,
	}
	total := PAGE_CACHE_SLOTS * int(header.page_size)
	cache_data, aerr := make([]u8, total, allocator)
	if aerr != nil {
		p^ = {}
		return .Out_Of_Memory
	}
	cache_pages, perr := make([]u32, PAGE_CACHE_SLOTS, allocator)
	if perr != nil {
		delete(cache_data, allocator)
		p^ = {}
		return .Out_Of_Memory
	}
	cache_valid, verr := make([]bool, PAGE_CACHE_SLOTS, allocator)
	if verr != nil {
		delete(cache_data, allocator)
		delete(cache_pages, allocator)
		p^ = {}
		return .Out_Of_Memory
	}
	p.cache_data = cache_data
	p.cache_pages = cache_pages
	p.cache_valid = cache_valid
	main_pages := u32(0)
	if main_size > 0 {
		pages := u64(main_size) / u64(header.page_size)
		if pages > u64(~u32(0)) {
			pager_destroy(p)
			return .Page_Out_Of_Range
		}
		main_pages = u32(pages)
	}
	p.main_page_count = main_pages
	page_count := header.database_size
	if page_count == 0 {
		page_count = main_pages
	}
	if wal_index != nil && wal_index.has_header && wal_index.db_size > 0 {
		page_count = wal_index.db_size
	}
	p.page_count = page_count
	p.total_pages = page_count
	return .None
}

// Releases the pager cache; nil-safe and resets p.
pager_destroy :: proc(p: ^Pager) {
	if p == nil {
		return
	}
	pager_release_write_state(p)
	if p.cache_data != nil {
		delete(p.cache_data, p.allocator)
	}
	if p.cache_pages != nil {
		delete(p.cache_pages, p.allocator)
	}
	if p.cache_valid != nil {
		delete(p.cache_valid, p.allocator)
	}
	p^ = {}
}

@(private = "package")
_cache_find :: proc(p: ^Pager, page_no: u32) -> int {
	for i in 0 ..< p.cache_slots {
		if p.cache_valid[i] && p.cache_pages[i] == page_no {
			return i
		}
	}
	return -1
}

@(private = "package")
_cache_reserve_slot :: proc(p: ^Pager) -> int {
	for i in 0 ..< p.cache_slots {
		if !p.cache_valid[i] {
			return i
		}
	}
	slot := p.cache_next
	p.cache_next = (p.cache_next + 1) % p.cache_slots
	p.cache_valid[slot] = false
	return slot
}

@(private = "package")
_page_read_plan :: proc(p: ^Pager, page_no: u32) -> (file_id: u32, offset: i64, err: Error) {
	if p.wal_index != nil {
		if entry, found := wal_index_lookup(p.wal_index, page_no); found {
			if entry.frame_offset < 0 {
				return 0, 0, .Invalid_WAL
			}
			return FILE_WAL, entry.frame_offset + i64(WAL_FRAME_HEADER_SIZE), .None
		}
	}
	off := (i64(page_no) - 1) * i64(p.page_size)
	return FILE_MAIN, off, .None
}

// Returns a borrowed page slice, or .IO_Pending while a deferred read is in flight.
@(require_results)
pager_read_page :: proc(p: ^Pager, page_no: u32) -> (page: []u8, err: Error) {
	if p == nil || p.cache_slots <= 0 {
		return nil, .Invalid_Argument
	}
	if page_no == 0 || page_no > p.page_count {
		return nil, .Page_Out_Of_Range
	}
	for i in 0 ..< len(p.dirty_pages) {
		if p.dirty_pages[i].pgno == page_no {
			return p.dirty_pages[i].data, .None
		}
	}
	if slot := _cache_find(p, page_no); slot >= 0 {
		start := slot * int(p.page_size)
		return p.cache_data[start:start + int(p.page_size)], .None
	}
	if p.pending_active {
		if p.pending_page != page_no {
			return nil, .IO_Pending
		}
		switch p.pending.state {
		case .Pending:
			return nil, .IO_Pending
		case .Failed:
			perr := p.pending.err
			p.pending_active = false
			if perr == .None {
				perr = .IO_Error
			}
			return nil, perr
		case .Done:
			if p.pending.bytes_done != int(p.page_size) {
				p.pending_active = false
				return nil, .IO_Error
			}
			slot := p.pending_slot
			if slot < 0 || slot >= p.cache_slots {
				p.pending_active = false
				return nil, .Invalid_Argument
			}
			p.cache_pages[slot] = p.pending_page
			p.cache_valid[slot] = true
			p.pending_active = false
			start := slot * int(p.page_size)
			return p.cache_data[start:start + int(p.page_size)], .None
		}
	}
	slot := _cache_reserve_slot(p)
	file_id, offset, plan_err := _page_read_plan(p, page_no)
	if plan_err != .None {
		return nil, plan_err
	}
	start := slot * int(p.page_size)
	buf := p.cache_data[start:start + int(p.page_size)]
	p.pending = Completion{
		op     = .Read,
		file_id = file_id,
		offset = offset,
		buf    = buf,
		state  = .Pending,
	}
	p.pending_page = page_no
	p.pending_slot = slot
	p.pending_active = true
	submit_err := io_submit(p.io, &p.pending)
	switch p.pending.state {
	case .Pending:
		return nil, .IO_Pending
	case .Done:
		if p.pending.bytes_done != int(p.page_size) {
			p.pending_active = false
			return nil, .IO_Error
		}
		p.cache_pages[slot] = page_no
		p.cache_valid[slot] = true
		p.pending_active = false
		return p.cache_data[start:start + int(p.page_size)], .None
	case .Failed:
		perr := p.pending.err
		p.pending_active = false
		if perr == .None {
			perr = submit_err
		}
		if perr == .None {
			perr = .IO_Error
		}
		return nil, perr
	}
	p.pending_active = false
	return nil, .IO_Error
}

// Drives deferred completions until pager_read_page finishes or cannot progress.
@(require_results)
pager_read_page_sync :: proc(p: ^Pager, page_no: u32) -> ([]u8, Error) {
	for {
		found_page, read_err := pager_read_page(p, page_no)
		if read_err != .IO_Pending {
			return found_page, read_err
		}
		completed, _ := io_step(p.io)
		if completed == 0 {
			return nil, .IO_Pending
		}
	}
}
