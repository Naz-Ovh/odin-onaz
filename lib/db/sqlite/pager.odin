// Fixed-capacity LRU page cache over a VFS. Pager parses the database header
// once at init and owns all page buffers.
package sqlite

import "base:runtime"

DEFAULT_CACHE_PAGES :: 16
MEMORY_DEFAULT_CACHE_PAGES :: 256

Page_Slot :: struct {
	pgno:      u32,
	valid:     bool,
	last_used: u64,
	data:      []u8,
}

// Pager caches decoded pages and guards every page number against the file.
// In writable mode it also owns uncommitted dirty pages and the rollback
// journal state.
Pager :: struct {
	vfs:                 VFS,
	header:              Header,
	page_size:           u32,
	usable_size:         u32,
	total_pages:         u32,
	slots:               []Page_Slot,
	cache:               []u8,
	allocator:           runtime.Allocator,
	clock:               u64,
	writable:            bool,
	dirty_pages:         [dynamic]Dirty_Page,
	txn_active:          bool,
	txn_original_pages:  u32,
	txn_header:          Header,
	journal:             Journal_Handle,
	journal_open:        bool,
	savepoints:          [dynamic]Savepoint_State,
	last_slot:           int,
	last_dirty:          int,
}

// pager_init reads and validates the header, then allocates the fixed cache.
@(require_results)
pager_init :: proc(p: ^Pager, vfs: VFS, max_cached_pages: int, allocator := context.allocator) -> Error {
	if p == nil {
		return .Invalid_Argument
	}
	p^ = {}
	if max_cached_pages <= 0 {
		return .Cache_Full
	}
	sz, serr := vfs_size(vfs)
	if serr != .None {
		return serr
	}
	if sz < HEADER_SIZE {
		return .Invalid_Header
	}
	header_bytes: [HEADER_SIZE]u8
	if rerr := vfs_read_exact(vfs, 0, header_bytes[:]); rerr != .None {
		return rerr
	}
	header, herr := parse_header(header_bytes[:])
	if herr != .None {
		return herr
	}
	page_size := header.page_size
	if sz < i64(page_size) {
		return .Invalid_Header
	}
	if sz % i64(page_size) != 0 {
		return .Corrupt_Database
	}
	file_pages := u64(sz) / u64(page_size)
	if file_pages > u64(max(u32)) {
		return .Unsupported_Format
	}
	total_pages := u32(file_pages)
	if header.db_size_pages > 0 && header.change_counter == header.version_valid_for {
		if header.db_size_pages <= total_pages {
			total_pages = header.db_size_pages
		}
	}
	if total_pages == 0 {
		return .Invalid_Header
	}
	if max_cached_pages > max(int) / int(page_size) {
		return .Out_Of_Memory
	}
	slots, slot_err := make([]Page_Slot, max_cached_pages, allocator)
	if slot_err != nil {
		return .Out_Of_Memory
	}
	cache, cache_err := make([]u8, max_cached_pages * int(page_size), allocator)
	if cache_err != nil {
		delete(slots, allocator)
		return .Out_Of_Memory
	}
	for i in 0 ..< max_cached_pages {
		slots[i].data = cache[i * int(page_size):(i + 1) * int(page_size)]
	}
	p.vfs = vfs
	p.header = header
	p.page_size = page_size
	p.usable_size = header_usable_size(header)
	p.total_pages = total_pages
	p.slots = slots
	p.cache = cache
	p.allocator = allocator
	p.clock = 0
	p.last_slot = -1
	p.last_dirty = -1
	return .None
}

// pager_destroy releases the cache. It is safe on a zero or destroyed pager.
pager_destroy :: proc(p: ^Pager) {
	if p == nil {
		return
	}
	pager_release_write_state(p)
	if raw_data(p.slots) != nil {
		delete(p.slots, p.allocator)
	}
	if raw_data(p.cache) != nil {
		delete(p.cache, p.allocator)
	}
	p^ = {}
}

// pager_header returns a copy of the parsed database header.
@(require_results)
pager_header :: proc(p: ^Pager) -> Header {
	if p == nil {
		return {}
	}
	return p.header
}

// pager_get_page returns a borrowed page slice valid until a later cache miss
// evicts its slot. Page numbers are 1-based and range checked.
@(require_results)
pager_get_page :: proc(p: ^Pager, pgno: u32) -> ([]u8, Error) {
	if p == nil {
		return nil, .Invalid_Argument
	}
	if pgno == 0 || pgno > p.total_pages {
		return nil, .Page_Out_Of_Range
	}
	if len(p.slots) == 0 {
		return nil, .Cache_Full
	}
	if p.writable {
		if p.last_dirty >= 0 && p.last_dirty < len(p.dirty_pages) &&
			p.dirty_pages[p.last_dirty].pgno == pgno {
			p.clock += 1
			return p.dirty_pages[p.last_dirty].data, .None
		}
		for i in 0 ..< len(p.dirty_pages) {
			if p.dirty_pages[i].pgno == pgno {
				p.clock += 1
				p.last_dirty = i
				return p.dirty_pages[i].data, .None
			}
		}
	}
	if p.last_slot >= 0 && p.last_slot < len(p.slots) {
		s := &p.slots[p.last_slot]
		if s.valid && s.pgno == pgno {
			p.clock += 1
			s.last_used = p.clock
			return s.data, .None
		}
	}
	for i in 0 ..< len(p.slots) {
		if p.slots[i].valid && p.slots[i].pgno == pgno {
			p.clock += 1
			p.slots[i].last_used = p.clock
			p.last_slot = i
			return p.slots[i].data, .None
		}
	}
	victim := -1
	oldest := max(u64)
	for i in 0 ..< len(p.slots) {
		if !p.slots[i].valid {
			victim = i
			break
		}
		if p.slots[i].last_used < oldest {
			oldest = p.slots[i].last_used
			victim = i
		}
	}
	if victim < 0 {
		return nil, .Cache_Full
	}
	offset_u64 := u64(pgno - 1) * u64(p.page_size)
	if offset_u64 > u64(max(i64)) {
		return nil, .Page_Out_Of_Range
	}
	dst := p.slots[victim].data
	rerr := vfs_read_exact(p.vfs, i64(offset_u64), dst)
	if rerr != .None {
		p.slots[victim].valid = false
		p.slots[victim].pgno = 0
		return nil, rerr
	}
	p.clock += 1
	p.slots[victim].pgno = pgno
	p.slots[victim].valid = true
	p.slots[victim].last_used = p.clock
	p.last_slot = victim
	return dst, .None
}
