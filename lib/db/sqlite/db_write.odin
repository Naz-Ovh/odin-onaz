// Writable database open helpers and schema catalog refresh.
package sqlite

@(private)
db_refresh_catalog :: proc(db: ^DB) -> Error {
	if db == nil {
		return .Invalid_Argument
	}
	catalog_destroy(&db.catalog)
	if err := catalog_init(&db.catalog, db.allocator); err != .None {
		return err
	}
	if lerr := catalog_load(&db.catalog, &db.reader); lerr != .None {
		catalog_destroy(&db.catalog)
		return lerr
	}
	db.reader.header = pager_header(&db.reader.pager)
	return .None
}

// db_open_memory_rw opens a brand-new writable in-memory SQLite database.
@(require_results)
db_open_memory_rw :: proc(db: ^DB, allocator := context.allocator) -> Error {
	if db == nil {
		return .Invalid_Argument
	}
	db^ = {}
	db.allocator = allocator
	if err := memory_vfs_init_rw(&db.reader.memory, allocator); err != .None {
		db^ = {}
		return err
	}
	db.reader.allocator = allocator
	db.reader.vfs = &db.reader.memory
	if perr := pager_create_new(
		&db.reader.pager, db.reader.vfs, 4096, MEMORY_DEFAULT_CACHE_PAGES, allocator); perr != .None {
		memory_vfs_destroy(&db.reader.memory)
		db^ = {}
		return perr
	}
	db.reader.header = pager_header(&db.reader.pager)
	if cerr := catalog_init(&db.catalog, allocator); cerr != .None {
		pager_destroy(&db.reader.pager)
		memory_vfs_destroy(&db.reader.memory)
		db^ = {}
		return cerr
	}
	if lerr := catalog_load(&db.catalog, &db.reader); lerr != .None {
		catalog_destroy(&db.catalog)
		pager_destroy(&db.reader.pager)
		memory_vfs_destroy(&db.reader.memory)
		db^ = {}
		return lerr
	}
	db.writable = true
	return .None
}

// db_open_file_rw opens an existing database file or creates a new one.
@(require_results)
db_open_file_rw :: proc(
	db: ^DB,
	path: string,
	allocator := context.allocator,
) -> Error {
	if db == nil {
		return .Invalid_Argument
	}
	db^ = {}
	db.allocator = allocator
	if err := file_vfs_open_rw(&db.reader.file, path, allocator); err != .None {
		db^ = {}
		return err
	}
	db.reader.allocator = allocator
	db.reader.vfs = &db.reader.file
	sz, serr := vfs_size(db.reader.vfs)
	if serr != .None {
		_ = file_vfs_close(&db.reader.file)
		db^ = {}
		return serr
	}
	if sz == 0 {
		if perr := pager_create_new(
			&db.reader.pager, db.reader.vfs, 4096, DEFAULT_CACHE_PAGES, allocator); perr != .None {
			_ = file_vfs_close(&db.reader.file)
			db^ = {}
			return perr
		}
	} else {
		if perr := pager_init(
			&db.reader.pager, db.reader.vfs, DEFAULT_CACHE_PAGES, allocator); perr != .None {
			_ = file_vfs_close(&db.reader.file)
			db^ = {}
			return perr
		}
		if eerr := pager_enable_write(&db.reader.pager); eerr != .None {
			pager_destroy(&db.reader.pager)
			_ = file_vfs_close(&db.reader.file)
			db^ = {}
			return eerr
		}
	}
	db.reader.header = pager_header(&db.reader.pager)
	if cerr := catalog_init(&db.catalog, allocator); cerr != .None {
		pager_destroy(&db.reader.pager)
		_ = file_vfs_close(&db.reader.file)
		db^ = {}
		return cerr
	}
	if lerr := catalog_load(&db.catalog, &db.reader); lerr != .None {
		catalog_destroy(&db.catalog)
		pager_destroy(&db.reader.pager)
		_ = file_vfs_close(&db.reader.file)
		db^ = {}
		return lerr
	}
	db.writable = true
	return .None
}

// db_memory_bytes borrows the bytes of a memory-backed writable database.
@(require_results)
db_memory_bytes :: proc(db: ^DB) -> ([]u8, Error) {
	if db == nil {
		return nil, .Invalid_Argument
	}
	mem, ok := db.reader.vfs.(^Memory_VFS)
	if !ok || mem == nil {
		return nil, .Invalid_Argument
	}
	return mem.data, .None
}

