// Reader combines VFS, pager, low-tier cursors and the allocating schema
// helper. The schema helper sits only on public low-tier calls.
package sqlite

import "base:runtime"
import "core:strings"

// Reader owns one open database and its pager.
Reader :: struct {
	header:    Header,
	vfs:       VFS,
	memory:    Memory_VFS,
	file:      File_VFS,
	pager:     Pager,
	allocator: runtime.Allocator,
}

// reader_open_memory opens a database backed by caller-owned bytes.
@(require_results)
reader_open_memory :: proc(
	r: ^Reader,
	data: []u8,
	max_cached_pages := DEFAULT_CACHE_PAGES,
	allocator := context.allocator,
) -> Error {
	if r == nil {
		return .Invalid_Argument
	}
	r^ = {}
	if err := memory_vfs_init(&r.memory, data); err != .None {
		r^ = {}
		return err
	}
	r.allocator = allocator
	r.vfs = &r.memory
	if err := pager_init(&r.pager, r.vfs, max_cached_pages, allocator); err != .None {
		r^ = {}
		return err
	}
	r.header = pager_header(&r.pager)
	return .None
}

// reader_open_file opens a database from path using portable core:os.
@(require_results)
reader_open_file :: proc(
	r: ^Reader,
	path: string,
	max_cached_pages := DEFAULT_CACHE_PAGES,
	allocator := context.allocator,
) -> Error {
	if r == nil {
		return .Invalid_Argument
	}
	r^ = {}
	if err := file_vfs_open(&r.file, path); err != .None {
		r^ = {}
		return err
	}
	r.allocator = allocator
	r.vfs = &r.file
	if err := pager_init(&r.pager, r.vfs, max_cached_pages, allocator); err != .None {
		_ = file_vfs_close(&r.file)
		r^ = {}
		return err
	}
	r.header = pager_header(&r.pager)
	return .None
}

// reader_close releases the pager and closes any file handle.
@(require_results)
reader_close :: proc(r: ^Reader) -> Error {
	if r == nil {
		return .Invalid_Argument
	}
	pager_destroy(&r.pager)
	cerr := file_vfs_close(&r.file)
	memory_vfs_destroy(&r.memory)
	r^ = {}
	return cerr
}

// reader_header returns the parsed database header.
@(require_results)
reader_header :: proc(r: ^Reader) -> Header {
	if r == nil {
		return {}
	}
	return r.header
}

// reader_table_cursor creates a cursor rooted at root_page.
@(require_results)
reader_table_cursor :: proc(r: ^Reader, root_page: u32) -> (cursor: BTree_Cursor, err: Error) {
	if r == nil {
		return cursor, .Invalid_Argument
	}
	err = cursor_init(&cursor, &r.pager, root_page, r.allocator)
	return cursor, err
}

// Schema_Entry is one owned row of sqlite_schema.
Schema_Entry :: struct {
	kind:      string,
	name:      string,
	tbl_name:  string,
	sql:       string,
	root_page: u32,
}

@(private, require_results)
clone_string :: proc(s: string, allocator: runtime.Allocator) -> (string, Error) {
	if len(s) == 0 {
		return "", .None
	}
	cloned, cerr := strings.clone(s, allocator)
	if cerr != nil {
		return "", .Out_Of_Memory
	}
	return cloned, .None
}

@(private)
schema_entry_destroy :: proc(entry: ^Schema_Entry, allocator: runtime.Allocator) {
	if entry == nil {
		return
	}
	if raw_data(entry.kind) != nil {
		delete(entry.kind, allocator)
	}
	if raw_data(entry.name) != nil {
		delete(entry.name, allocator)
	}
	if raw_data(entry.tbl_name) != nil {
		delete(entry.tbl_name, allocator)
	}
	if raw_data(entry.sql) != nil {
		delete(entry.sql, allocator)
	}
	entry^ = {}
}

// schema_entries_destroy frees every string and the entry slice.
schema_entries_destroy :: proc(entries: []Schema_Entry, allocator := context.allocator) {
	for &entry in entries {
		schema_entry_destroy(&entry, allocator)
	}
	if raw_data(entries) != nil {
		delete(entries, allocator)
	}
}

@(private, require_results)
value_as_text :: proc(v: Value) -> (string, Error) {
	switch x in v {
	case nil:
		return "", .Corrupt_Record
	case string:
		return x, .None
	case i64, f64, []u8:
		return "", .Corrupt_Record
	}
	return "", .Corrupt_Record
}

@(private, require_results)
value_as_root_page :: proc(v: Value) -> (u32, Error) {
	switch x in v {
	case nil:
		return 0, .None
	case i64:
		if x < 0 || u64(x) > u64(max(u32)) {
			return 0, .Corrupt_Database
		}
		return u32(x), .None
	case string, f64, []u8:
		return 0, .Corrupt_Record
	}
	return 0, .Corrupt_Record
}

@(private, require_results)
read_schema_row :: proc(payload: []u8, allocator: runtime.Allocator) -> (entry: Schema_Entry, err: Error) {
	cols: [5]Value
	count, rerr := record_parse(payload, cols[:])
	if rerr != .None {
		return entry, rerr
	}
	if count < 5 {
		return entry, .Corrupt_Record
	}
	kind_text, kerr := value_as_text(cols[0])
	if kerr != .None {
		return entry, kerr
	}
	name_text, nerr := value_as_text(cols[1])
	if nerr != .None {
		return entry, nerr
	}
	table_text, terr := value_as_text(cols[2])
	if terr != .None {
		return entry, terr
	}
	root_page, perr := value_as_root_page(cols[3])
	if perr != .None {
		return entry, perr
	}
	sql_text := ""
	if cols[4] != nil {
		text, serr := value_as_text(cols[4])
		if serr != .None {
			return entry, serr
		}
		sql_text = text
	}
	entry.kind, err = clone_string(kind_text, allocator)
	if err != .None {
		return entry, err
	}
	entry.name, err = clone_string(name_text, allocator)
	if err != .None {
		schema_entry_destroy(&entry, allocator)
		return entry, err
	}
	entry.tbl_name, err = clone_string(table_text, allocator)
	if err != .None {
		schema_entry_destroy(&entry, allocator)
		return entry, err
	}
	entry.sql, err = clone_string(sql_text, allocator)
	if err != .None {
		schema_entry_destroy(&entry, allocator)
		return entry, err
	}
	entry.root_page = root_page
	return entry, .None
}

// read_schema reads sqlite_schema from page 1 into owned entries.
@(require_results)
read_schema :: proc(r: ^Reader, allocator := context.allocator) -> ([]Schema_Entry, Error) {
	if r == nil {
		return nil, .Invalid_Argument
	}
	cursor, cerr := reader_table_cursor(r, 1)
	if cerr != .None {
		return nil, cerr
	}
	defer cursor_destroy(&cursor)
	entries_dyn, derr := make([dynamic]Schema_Entry, 0, 16, allocator)
	if derr != nil {
		return nil, .Out_Of_Memory
	}
	defer delete(entries_dyn)
	step := cursor_first(&cursor)
	for step == .None {
		if !cursor_valid(&cursor) {
			break
		}
		payload, perr := cursor_payload(&cursor)
		if perr != .None {
			for &partial in entries_dyn {
				schema_entry_destroy(&partial, allocator)
			}
			return nil, perr
		}
		entry, eerr := read_schema_row(payload, allocator)
		if eerr != .None {
			for &partial in entries_dyn {
				schema_entry_destroy(&partial, allocator)
			}
			return nil, eerr
		}
		if _, aerr := append(&entries_dyn, entry); aerr != nil {
			schema_entry_destroy(&entry, allocator)
			for &partial in entries_dyn {
				schema_entry_destroy(&partial, allocator)
			}
			return nil, .Out_Of_Memory
		}
		step = cursor_next(&cursor)
	}
	if step != .Not_Found && step != .None {
		for &partial in entries_dyn {
			schema_entry_destroy(&partial, allocator)
		}
		return nil, step
	}
	result, rerr := make([]Schema_Entry, len(entries_dyn), allocator)
	if rerr != nil {
		for &partial in entries_dyn {
			schema_entry_destroy(&partial, allocator)
		}
		return nil, .Out_Of_Memory
	}
	copy(result, entries_dyn[:])
	return result, .None
}
