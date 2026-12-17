// In-memory store with transactions, savepoints and PK validation for mock wire DBs.
package main

import "base:runtime"
import "core:strings"

Mock_Kind :: enum u8 {
	Null,
	Int,
	Text,
}

Mock_Param :: struct {
	kind: Mock_Kind,
	i:    i64,
	buf:  [256]u8,
	len:  int,
}

Mock_Row :: struct {
	id:       i64,
	name:     [128]u8,
	name_len: int,
	value:    i64,
	has_note: bool,
	note:     [128]u8,
	note_len: int,
}

Mock_Snapshot :: struct {
	name: [64]u8,
	len:  int,
	rows: []Mock_Row,
}

Mock_Store :: struct {
	allocator:  runtime.Allocator,
	rows:       [dynamic]Mock_Row,
	txn_active: bool,
	txn_rows:   []Mock_Row,
	snapshots:  [dynamic]Mock_Snapshot,
}

Mock_Reply :: struct {
	is_rows:   bool,
	is_err:    bool,
	err_msg:   string,
	affected:  i64,
	tag:       string,
	rows:      [dynamic]Mock_Row,
}

mock_store_init :: proc(st: ^Mock_Store, allocator := context.allocator) {
	st^ = {}
	st.allocator = allocator
	st.rows = make([dynamic]Mock_Row, 0, 16, allocator)
	st.snapshots = make([dynamic]Mock_Snapshot, 0, 4, allocator)
}

mock_store_destroy :: proc(st: ^Mock_Store) {
	if st == nil {
		return
	}
	a := st.allocator
	if st.rows != nil {
		delete(st.rows)
	}
	if st.txn_rows != nil {
		delete(st.txn_rows, a)
	}
	for s in st.snapshots {
		if s.rows != nil {
			delete(s.rows, a)
		}
	}
	if st.snapshots != nil {
		delete(st.snapshots)
	}
	st^ = {}
}

@(private)
mock_clone_rows :: proc(src: []Mock_Row, a: runtime.Allocator) -> []Mock_Row {
	if len(src) == 0 {
		return nil
	}
	dst := make([]Mock_Row, len(src), a)
	copy(dst, src)
	return dst
}

@(private)
mock_restore_rows :: proc(st: ^Mock_Store, snap: []Mock_Row) {
	clear(&st.rows)
	for r in snap {
		append(&st.rows, r)
	}
}

@(private)
mock_clear_snapshots :: proc(st: ^Mock_Store) {
	for s in st.snapshots {
		if s.rows != nil {
			delete(s.rows, st.allocator)
		}
	}
	clear(&st.snapshots)
}

@(private)
mock_starts_ci :: proc(s, pfx: string) -> bool {
	if len(s) < len(pfx) {
		return false
	}
	return strings.equal_fold(s[:len(pfx)], pfx)
}

@(private)
mock_contains_ci :: proc(s, needle: string) -> bool {
	if len(needle) == 0 {
		return true
	}
	if len(needle) > len(s) {
		return false
	}
	for i in 0 ..= len(s) - len(needle) {
		if strings.equal_fold(s[i:i + len(needle)], needle) {
			return true
		}
	}
	return false
}

@(private)
mock_find_row :: proc(st: ^Mock_Store, id: i64) -> int {
	for r, idx in st.rows {
		if r.id == id {
			return idx
		}
	}
	return -1
}

@(private)
mock_sort_rows :: proc(rows: []Mock_Row) {
	for i in 1 ..< len(rows) {
		k := rows[i]
		j := i - 1
		for j >= 0 && rows[j].id > k.id {
			rows[j + 1] = rows[j]
			j -= 1
		}
		rows[j + 1] = k
	}
}

@(private)
mock_exec_tx :: proc(st: ^Mock_Store, trimmed: string) -> (handled: bool, reply: Mock_Reply) {
	a := st.allocator
	if mock_starts_ci(trimmed, "BEGIN") {
		if !st.txn_active {
			if st.txn_rows != nil {
				delete(st.txn_rows, a)
			}
			st.txn_rows = mock_clone_rows(st.rows[:], a)
			st.txn_active = true
		}
		reply.tag = "BEGIN"
		return true, reply
	}
	if mock_starts_ci(trimmed, "COMMIT") {
		if st.txn_rows != nil {
			delete(st.txn_rows, a)
			st.txn_rows = nil
		}
		mock_clear_snapshots(st)
		st.txn_active = false
		reply.tag = "COMMIT"
		return true, reply
	}
	if mock_starts_ci(trimmed, "ROLLBACK TO ") {
		name := strings.trim_space(trimmed[len("ROLLBACK TO "):])
		if mock_starts_ci(name, "SAVEPOINT ") {
			name = strings.trim_space(name[len("SAVEPOINT "):])
		}
		for i := len(st.snapshots) - 1; i >= 0; i -= 1 {
			if string(st.snapshots[i].name[:st.snapshots[i].len]) == name {
				mock_restore_rows(st, st.snapshots[i].rows)
				for j := i + 1; j < len(st.snapshots); j += 1 {
					if st.snapshots[j].rows != nil {
						delete(st.snapshots[j].rows, a)
					}
				}
				resize(&st.snapshots, i + 1)
				reply.tag = "ROLLBACK"
				return true, reply
			}
		}
		reply.is_err = true
		reply.err_msg = "savepoint not found"
		return true, reply
	}
	if mock_starts_ci(trimmed, "ROLLBACK") {
		if st.txn_active {
			mock_restore_rows(st, st.txn_rows)
			if st.txn_rows != nil {
				delete(st.txn_rows, a)
				st.txn_rows = nil
			}
			mock_clear_snapshots(st)
			st.txn_active = false
		}
		reply.tag = "ROLLBACK"
		return true, reply
	}
	if mock_starts_ci(trimmed, "SAVEPOINT ") {
		name := strings.trim_space(trimmed[len("SAVEPOINT "):])
		snap: Mock_Snapshot
		snap.len = min(len(name), len(snap.name))
		copy(snap.name[:snap.len], transmute([]u8)name[:snap.len])
		snap.rows = mock_clone_rows(st.rows[:], a)
		append(&st.snapshots, snap)
		reply.tag = "SAVEPOINT"
		return true, reply
	}
	if mock_starts_ci(trimmed, "RELEASE ") {
		name := strings.trim_space(trimmed[len("RELEASE "):])
		if mock_starts_ci(name, "SAVEPOINT ") {
			name = strings.trim_space(name[len("SAVEPOINT "):])
		}
		for i := len(st.snapshots) - 1; i >= 0; i -= 1 {
			if string(st.snapshots[i].name[:st.snapshots[i].len]) == name {
				for j := i; j < len(st.snapshots); j += 1 {
					if st.snapshots[j].rows != nil {
						delete(st.snapshots[j].rows, a)
					}
				}
				resize(&st.snapshots, i)
				break
			}
		}
		reply.tag = "RELEASE"
		return true, reply
	}
	return false, reply
}

mock_store_exec :: proc(st: ^Mock_Store, sql: string, params: []Mock_Param, allocator: runtime.Allocator) -> Mock_Reply {
	trimmed := strings.trim_space(sql)
	reply := Mock_Reply{rows = make([dynamic]Mock_Row, 0, 8, allocator)}
	if handled, tx_rep := mock_exec_tx(st, trimmed); handled {
		delete(reply.rows)
		tx_rep.rows = nil
		return tx_rep
	}
	if mock_starts_ci(trimmed, "CREATE TABLE") || mock_starts_ci(trimmed, "SET ") {
		reply.tag = "CREATE TABLE"
		return reply
	}
	if mock_starts_ci(trimmed, "INSERT INTO") {
		if len(params) < 4 {
			reply.is_err = true
			reply.err_msg = "expected 4 params"
			return reply
		}
		if mock_find_row(st, params[0].i) >= 0 {
			reply.is_err = true
			reply.err_msg = "duplicate primary key"
			return reply
		}
		row: Mock_Row
		row.id = params[0].i
		row.name_len = min(params[1].len, len(row.name))
		copy(row.name[:row.name_len], params[1].buf[:row.name_len])
		row.value = params[2].i
		if params[3].kind != .Null {
			row.has_note = true
			row.note_len = min(params[3].len, len(row.note))
			copy(row.note[:row.note_len], params[3].buf[:row.note_len])
		}
		append(&st.rows, row)
		reply.affected = 1
		reply.tag = "INSERT 0 1"
		return reply
	}
	if mock_starts_ci(trimmed, "UPDATE") {
		if len(params) < 4 {
			reply.is_err = true
			reply.err_msg = "expected 4 params"
			return reply
		}
		idx := mock_find_row(st, params[3].i)
		if idx < 0 {
			reply.affected = 0
			reply.tag = "UPDATE 0"
			return reply
		}
		row := &st.rows[idx]
		row.name_len = min(params[0].len, len(row.name))
		copy(row.name[:row.name_len], params[0].buf[:row.name_len])
		row.value = params[1].i
		if params[2].kind != .Null {
			row.has_note = true
			row.note_len = min(params[2].len, len(row.note))
			copy(row.note[:row.note_len], params[2].buf[:row.note_len])
		} else {
			row.has_note = false
			row.note_len = 0
		}
		reply.affected = 1
		reply.tag = "UPDATE 1"
		return reply
	}
	if mock_starts_ci(trimmed, "DELETE FROM") {
		if len(params) < 1 {
			reply.is_err = true
			reply.err_msg = "expected 1 param"
			return reply
		}
		idx := mock_find_row(st, params[0].i)
		if idx < 0 {
			reply.affected = 0
			reply.tag = "DELETE 0"
			return reply
		}
		ordered_remove(&st.rows, idx)
		reply.affected = 1
		reply.tag = "DELETE 1"
		return reply
	}
	if mock_starts_ci(trimmed, "SELECT") {
		reply.is_rows = true
		if mock_contains_ci(trimmed, "WHERE ID =") {
			id := params[0].i if len(params) > 0 else i64(0)
			idx := mock_find_row(st, id)
			if idx >= 0 {
				append(&reply.rows, st.rows[idx])
			}
			reply.tag = "SELECT 1"
			return reply
		}
		for r in st.rows {
			append(&reply.rows, r)
		}
		mock_sort_rows(reply.rows[:])
		reply.tag = "SELECT"
		return reply
	}
	reply.tag = "OK"
	return reply
}

mock_reply_destroy :: proc(r: ^Mock_Reply) {
	if r.rows != nil {
		delete(r.rows)
	}
}
