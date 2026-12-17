// Nested savepoint stack over the pager dirty overlay and catalog state.
package turso

import "base:runtime"

// Pager_Savepoint snapshots dirty pages and pager size/header at one depth.
Pager_Savepoint :: struct {
	dirty_pages: [dynamic]Dirty_Page,
	header:      Header,
	total_pages: u32,
}

// Conn_Savepoint tracks the SQL-visible savepoint name and implicit txn owner.
Conn_Savepoint :: struct {
	name:        string,
	started_txn: bool,
}

@(private = "package")
_pager_dirty_clone :: proc(
	src: []Dirty_Page,
	allocator: runtime.Allocator,
) -> (out: [dynamic]Dirty_Page, err: Error) {
	out.allocator = allocator
	ok := false
	defer if !ok {
		for i in 0 ..< len(out) {
			if out[i].data != nil {
				delete(out[i].data, allocator)
			}
		}
		delete(out)
	}
	for d in src {
		buf, aerr := make([]u8, len(d.data), allocator)
		if aerr != nil {
			return out, .Out_Of_Memory
		}
		copy(buf, d.data)
		if _, ap_err := append(&out, Dirty_Page{pgno = d.pgno, data = buf}); ap_err != nil {
			delete(buf, allocator)
			return out, .Out_Of_Memory
		}
	}
	ok = true
	return out, .None
}

@(private = "package")
_pager_savepoint_destroy_one :: proc(sp: ^Pager_Savepoint, allocator: runtime.Allocator) {
	for i in 0 ..< len(sp.dirty_pages) {
		d := &sp.dirty_pages[i]
		if d.data != nil {
			delete(d.data, allocator)
		}
		d^ = {}
	}
	if sp.dirty_pages != nil {
		delete(sp.dirty_pages)
	}
	sp^ = {}
}

// pager_savepoint_create snapshots current dirty state at a new depth.
@(require_results)
pager_savepoint_create :: proc(p: ^Pager) -> Error {
	if p == nil || !p.writable {
		return .Read_Only
	}
	if !p.txn_active {
		if berr := pager_begin(p); berr != .None {
			return berr
		}
	}
	if p.savepoints.allocator.procedure == nil {
		p.savepoints.allocator = p.allocator
	}
	clone, cerr := _pager_dirty_clone(p.dirty_pages[:], p.allocator)
	if cerr != .None {
		return cerr
	}
	sp := Pager_Savepoint{
		dirty_pages = clone,
		header      = p.header,
		total_pages = p.total_pages,
	}
	if _, aerr := append(&p.savepoints, sp); aerr != nil {
		_pager_savepoint_destroy_one(&sp, p.allocator)
		return .Out_Of_Memory
	}
	return .None
}

// pager_savepoint_release discards the snapshot at depth and all deeper ones.
pager_savepoint_release :: proc(p: ^Pager, depth: int) {
	if p == nil || depth < 0 || depth >= len(p.savepoints) {
		return
	}
	for i := depth; i < len(p.savepoints); i += 1 {
		_pager_savepoint_destroy_one(&p.savepoints[i], p.allocator)
	}
	_ = resize(&p.savepoints, depth)
}

// pager_savepoint_rollback restores dirty state to depth while keeping it.
@(require_results)
pager_savepoint_rollback :: proc(p: ^Pager, depth: int) -> Error {
	if p == nil || !p.writable {
		return .Read_Only
	}
	if depth < 0 || depth >= len(p.savepoints) {
		return .Invalid_Argument
	}
	sp := &p.savepoints[depth]
	clone, cerr := _pager_dirty_clone(sp.dirty_pages[:], p.allocator)
	if cerr != .None {
		return cerr
	}
	pager_free_dirty(p)
	if p.dirty_pages != nil {
		delete(p.dirty_pages)
	}
	p.dirty_pages = clone
	p.header = sp.header
	p.total_pages = sp.total_pages
	p.page_count = sp.total_pages
	for i := depth + 1; i < len(p.savepoints); i += 1 {
		_pager_savepoint_destroy_one(&p.savepoints[i], p.allocator)
	}
	_ = resize(&p.savepoints, depth + 1)
	pager_invalidate_cache(p)
	return .None
}

@(private = "package")
pager_savepoints_destroy :: proc(p: ^Pager) {
	if p == nil {
		return
	}
	for i in 0 ..< len(p.savepoints) {
		_pager_savepoint_destroy_one(&p.savepoints[i], p.allocator)
	}
	if p.savepoints != nil {
		delete(p.savepoints)
	}
	p.savepoints = {}
}

@(private = "package")
_conn_savepoints_clear :: proc(c: ^Conn) {
	if c == nil {
		return
	}
	for i in 0 ..< len(c.savepoints) {
		if len(c.savepoints[i].name) > 0 {
			delete(c.savepoints[i].name, c.allocator)
		}
		c.savepoints[i] = {}
	}
	if c.savepoints != nil {
		delete(c.savepoints)
	}
	c.savepoints = {}
}

@(private = "package", require_results)
_conn_savepoint_find :: proc(c: ^Conn, name: string) -> int {
	for i := len(c.savepoints) - 1; i >= 0; i -= 1 {
		if catalog_eq_fold(c.savepoints[i].name, name) {
			return i
		}
	}
	return -1
}

// tx_savepoint creates a named savepoint, starting a txn when needed.
@(require_results)
tx_savepoint :: proc(c: ^Conn, name: string) -> Error {
	if c == nil || !c.is_open {
		return .Invalid_Argument
	}
	if !c.writable {
		return .Read_Only
	}
	if len(name) == 0 {
		return .Invalid_Argument
	}
	started := false
	if !c.explicit_txn {
		if berr := pager_begin(&c.pager); berr != .None {
			return berr
		}
		c.explicit_txn = true
		started = true
	}
	copied, cerr := catalog_clone_string(name, c.allocator)
	if cerr != .None {
		if started {
			_ = pager_rollback(&c.pager)
			wal_rollback_txn(c)
			c.explicit_txn = false
		}
		return cerr
	}
	depth := len(c.savepoints)
	if serr := pager_savepoint_create(&c.pager); serr != .None {
		delete(copied, c.allocator)
		if started {
			_ = pager_rollback(&c.pager)
			wal_rollback_txn(c)
			c.explicit_txn = false
		}
		return serr
	}
	if c.savepoints.allocator.procedure == nil {
		c.savepoints.allocator = c.allocator
	}
	if _, aerr := append(&c.savepoints, Conn_Savepoint{name = copied, started_txn = started}); aerr != nil {
		delete(copied, c.allocator)
		pager_savepoint_release(&c.pager, depth)
		if started {
			_ = pager_rollback(&c.pager)
			wal_rollback_txn(c)
			c.explicit_txn = false
		}
		return .Out_Of_Memory
	}
	return .None
}

// tx_rollback_to reverts dirty pages and catalog to the named savepoint.
@(require_results)
tx_rollback_to :: proc(c: ^Conn, name: string) -> Error {
	if c == nil || !c.is_open {
		return .Invalid_Argument
	}
	if !c.writable {
		return .Read_Only
	}
	idx := _conn_savepoint_find(c, name)
	if idx < 0 {
		return .No_Such_Savepoint
	}
	if rerr := pager_savepoint_rollback(&c.pager, idx); rerr != .None {
		return rerr
	}
	for i := idx + 1; i < len(c.savepoints); i += 1 {
		if len(c.savepoints[i].name) > 0 {
			delete(c.savepoints[i].name, c.allocator)
		}
		c.savepoints[i] = {}
	}
	_ = resize(&c.savepoints, idx + 1)
	return refresh_catalog(c)
}

// tx_release commits or drops the named savepoint and all newer savepoints.
@(require_results)
tx_release :: proc(c: ^Conn, name: string) -> Error {
	if c == nil || !c.is_open {
		return .Invalid_Argument
	}
	if !c.writable {
		return .Read_Only
	}
	idx := _conn_savepoint_find(c, name)
	if idx < 0 {
		return .No_Such_Savepoint
	}
	commit_implicit := c.savepoints[idx].started_txn
	for i := idx; i < len(c.savepoints); i += 1 {
		if len(c.savepoints[i].name) > 0 {
			delete(c.savepoints[i].name, c.allocator)
		}
		c.savepoints[i] = {}
	}
	_ = resize(&c.savepoints, idx)
	pager_savepoint_release(&c.pager, idx)
	if commit_implicit {
		cerr := pager_commit(&c.pager)
		c.explicit_txn = false
		if cerr != .None {
			_ = pager_rollback(&c.pager)
			wal_rollback_txn(c)
			return cerr
		}
	}
	return .None
}
