// Nested savepoint snapshots, transaction helpers and SQL savepoint dispatch.
package sqlite

// Savepoint_State snapshots dirty pages and header at one SAVEPOINT.
Savepoint_State :: struct {
	name:        []u8,
	header:      Header,
	total_pages: u32,
	dirty_count: int,
	pages:       [][]u8,
}

@(private)
_savepoint_destroy :: proc(p: ^Pager, sp: ^Savepoint_State) {
	if sp == nil {
		return
	}
	if raw_data(sp.name) != nil {
		delete(sp.name, p.allocator)
	}
	for pg in sp.pages {
		if raw_data(pg) != nil {
			delete(pg, p.allocator)
		}
	}
	if raw_data(sp.pages) != nil {
		delete(sp.pages, p.allocator)
	}
	sp^ = {}
}

// pager_savepoints_reset frees saved snapshots but keeps the stack storage.
pager_savepoints_reset :: proc(p: ^Pager) {
	if p == nil {
		return
	}
	for &sp in p.savepoints {
		_savepoint_destroy(p, &sp)
	}
	clear(&p.savepoints)
}

// pager_savepoints_release_all frees snapshots and the stack storage.
pager_savepoints_release_all :: proc(p: ^Pager) {
	if p == nil {
		return
	}
	pager_savepoints_reset(p)
	if raw_data(p.savepoints) != nil {
		delete(p.savepoints)
	}
	p.savepoints = {}
}

@(private, require_results)
_savepoint_find :: proc(p: ^Pager, name: string) -> (index: int, found: bool) {
	for i := len(p.savepoints) - 1; i >= 0; i -= 1 {
		if bytes_as_string(p.savepoints[i].name) == name {
			return i, true
		}
	}
	return 0, false
}

// pager_savepoint_push snapshots current dirty pages under a savepoint name.
@(require_results)
pager_savepoint_push :: proc(p: ^Pager, name: string) -> Error {
	if p == nil || !p.writable {
		return .Read_Only
	}
	if !p.txn_active {
		return .Tx_Not_Active
	}
	if len(name) == 0 {
		return .Invalid_Identifier
	}
	for i in 0 ..< len(name) {
		if name[i] == 0 {
			return .Null_Byte_In_SQL
		}
	}
	name_copy, nerr := make([]u8, len(name), p.allocator)
	if nerr != nil {
		return .Out_Of_Memory
	}
	copy(name_copy, name)
	count := len(p.dirty_pages)
	pages: [][]u8 = nil
	if count > 0 {
		arr, aerr := make([][]u8, count, p.allocator)
		if aerr != nil {
			delete(name_copy, p.allocator)
			return .Out_Of_Memory
		}
		pages = arr
		for i in 0 ..< count {
			buf, berr := make([]u8, len(p.dirty_pages[i].data), p.allocator)
			if berr != nil {
				for j in 0 ..< i {
					delete(pages[j], p.allocator)
				}
				delete(pages, p.allocator)
				delete(name_copy, p.allocator)
				return .Out_Of_Memory
			}
			copy(buf, p.dirty_pages[i].data)
			pages[i] = buf
		}
	}
	sp := Savepoint_State{
		name = name_copy,
		header = p.header,
		total_pages = p.total_pages,
		dirty_count = count,
		pages = pages,
	}
	if _, e := append(&p.savepoints, sp); e != nil {
		_savepoint_destroy(p, &sp)
		return .Out_Of_Memory
	}
	return .None
}

// pager_savepoint_release drops a savepoint and every newer savepoint.
@(require_results)
pager_savepoint_release :: proc(p: ^Pager, name: string) -> Error {
	if p == nil || !p.writable {
		return .Read_Only
	}
	idx, found := _savepoint_find(p, name)
	if !found {
		return .Unknown_Savepoint
	}
	for len(p.savepoints) > idx {
		last := &p.savepoints[len(p.savepoints) - 1]
		_savepoint_destroy(p, last)
		pop(&p.savepoints)
	}
	return .None
}

// pager_savepoint_rollback restores dirty state to the named savepoint.
@(require_results)
pager_savepoint_rollback :: proc(p: ^Pager, name: string) -> Error {
	if p == nil || !p.writable {
		return .Read_Only
	}
	if !p.txn_active {
		return .Tx_Not_Active
	}
	idx, found := _savepoint_find(p, name)
	if !found {
		return .Unknown_Savepoint
	}
	for len(p.savepoints) > idx + 1 {
		last := &p.savepoints[len(p.savepoints) - 1]
		_savepoint_destroy(p, last)
		pop(&p.savepoints)
	}
	sp := &p.savepoints[idx]
	if sp.dirty_count < 0 || sp.dirty_count > len(p.dirty_pages) ||
		len(sp.pages) != sp.dirty_count {
		return .Corrupt_Database
	}
	for len(p.dirty_pages) > sp.dirty_count {
		d := &p.dirty_pages[len(p.dirty_pages) - 1]
		if raw_data(d.data) != nil {
			delete(d.data, p.allocator)
		}
		if raw_data(d.original) != nil {
			delete(d.original, p.allocator)
		}
		d^ = {}
		pop(&p.dirty_pages)
	}
	for i in 0 ..< sp.dirty_count {
		if len(p.dirty_pages[i].data) != len(sp.pages[i]) {
			return .Corrupt_Database
		}
		copy(p.dirty_pages[i].data, sp.pages[i])
	}
	p.header = sp.header
	p.total_pages = sp.total_pages
	pager_invalidate_cache(p)
	return .None
}

// tx_begin starts an explicit transaction.
@(require_results)
tx_begin :: proc(db: ^DB) -> Error {
	if db == nil {
		return .Invalid_Argument
	}
	if !db.writable {
		return .Read_Only
	}
	if db.explicit_txn || db.reader.pager.txn_active {
		return .Tx_Already_Active
	}
	if err := pager_begin(&db.reader.pager); err != .None {
		return err
	}
	db.explicit_txn = true
	db.txn_from_begin = true
	return .None
}

// tx_commit commits an explicit transaction.
@(require_results)
tx_commit :: proc(db: ^DB) -> Error {
	if db == nil {
		return .Invalid_Argument
	}
	if !db.writable {
		return .Read_Only
	}
	if !db.explicit_txn {
		return .Tx_Not_Active
	}
	err := pager_commit(&db.reader.pager)
	db.explicit_txn = false
	db.txn_from_begin = false
	db.reader.header = pager_header(&db.reader.pager)
	return err
}

// tx_rollback rolls back an explicit transaction.
@(require_results)
tx_rollback :: proc(db: ^DB) -> Error {
	if db == nil {
		return .Invalid_Argument
	}
	if !db.writable {
		return .Read_Only
	}
	if !db.explicit_txn {
		return .Tx_Not_Active
	}
	err := pager_rollback(&db.reader.pager)
	db.explicit_txn = false
	db.txn_from_begin = false
	db.reader.header = pager_header(&db.reader.pager)
	if err != .None {
		return err
	}
	return db_refresh_catalog(db)
}

// tx_savepoint creates a named savepoint inside an active transaction.
@(require_results)
tx_savepoint :: proc(db: ^DB, name: string) -> Error {
	if db == nil {
		return .Invalid_Argument
	}
	if !db.writable {
		return .Read_Only
	}
	if !db.explicit_txn {
		return .Tx_Not_Active
	}
	return pager_savepoint_push(&db.reader.pager, name)
}

// tx_release releases a named savepoint and all newer savepoints.
@(require_results)
tx_release :: proc(db: ^DB, name: string) -> Error {
	if db == nil {
		return .Invalid_Argument
	}
	if !db.writable {
		return .Read_Only
	}
	if !db.explicit_txn {
		return .Tx_Not_Active
	}
	if err := pager_savepoint_release(&db.reader.pager, name); err != .None {
		return err
	}
	return _tx_finish_implicit(db)
}

// tx_rollback_to rolls back changes to a named savepoint, keeping it active.
@(require_results)
tx_rollback_to :: proc(db: ^DB, name: string) -> Error {
	if db == nil {
		return .Invalid_Argument
	}
	if !db.writable {
		return .Read_Only
	}
	if !db.explicit_txn {
		return .Tx_Not_Active
	}
	if err := pager_savepoint_rollback(&db.reader.pager, name); err != .None {
		return err
	}
	db.reader.header = pager_header(&db.reader.pager)
	return db_refresh_catalog(db)
}

@(private, require_results)
_tx_finish_implicit :: proc(db: ^DB) -> Error {
	if len(db.reader.pager.savepoints) > 0 || db.txn_from_begin {
		return .None
	}
	if err := pager_commit(&db.reader.pager); err != .None {
		return err
	}
	db.explicit_txn = false
	db.txn_from_begin = false
	db.reader.header = pager_header(&db.reader.pager)
	return .None
}

// sql_savepoint executes SAVEPOINT, starting an implicit transaction if needed.
@(require_results)
sql_savepoint :: proc(db: ^DB, name: string) -> Error {
	if db == nil {
		return .Invalid_Argument
	}
	if !db.writable {
		return .Read_Only
	}
	started := false
	if !db.explicit_txn {
		if err := pager_begin(&db.reader.pager); err != .None {
			return err
		}
		db.explicit_txn = true
		db.txn_from_begin = false
		started = true
	}
	if err := pager_savepoint_push(&db.reader.pager, name); err != .None {
		if started {
			_ = pager_rollback(&db.reader.pager)
			db.explicit_txn = false
			db.txn_from_begin = false
		}
		return err
	}
	return .None
}

// sql_release executes RELEASE, committing an implicit outermost savepoint txn.
@(require_results)
sql_release :: proc(db: ^DB, name: string) -> Error {
	if db == nil {
		return .Invalid_Argument
	}
	if !db.writable {
		return .Read_Only
	}
	if !db.explicit_txn {
		return .Unknown_Savepoint
	}
	if err := pager_savepoint_release(&db.reader.pager, name); err != .None {
		return err
	}
	return _tx_finish_implicit(db)
}

// sql_rollback_to executes ROLLBACK TO savepoint and refreshes the schema.
@(require_results)
sql_rollback_to :: proc(db: ^DB, name: string) -> Error {
	if db == nil {
		return .Invalid_Argument
	}
	if !db.writable {
		return .Read_Only
	}
	if err := pager_savepoint_rollback(&db.reader.pager, name); err != .None {
		return err
	}
	db.reader.header = pager_header(&db.reader.pager)
	return db_refresh_catalog(db)
}
