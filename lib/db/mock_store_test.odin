// Minimal in-memory SQL engine shared by the PostgreSQL and MySQL mock servers.
package db

Mock_Param_Kind :: enum u8 {
	Null,
	Int,
	Float,
	Bool,
	Text,
	Blob,
}

Mock_Param :: struct {
	kind: Mock_Param_Kind,
	i:    i64,
	f:    f64,
	b:    bool,
	buf:  [512]u8,
	len:  int,
}

Mock_Cell :: struct {
	kind: Mock_Param_Kind,
	i:    i64,
	f:    f64,
	b:    bool,
	buf:  [256]u8,
	len:  int,
}

Mock_Col :: struct {
	name: string,
	kind: Mock_Param_Kind,
}

Mock_Row :: struct {
	cells: [8]Mock_Cell,
	count: int,
}

Mock_Reply :: struct {
	is_rows:   bool,
	affected:  i64,
	last_id:   i64,
	tag:       string,
	cols:      [8]Mock_Col,
	col_count: int,
	rows:      [dynamic]Mock_Row,
}

Mock_Item :: struct {
	id:        i64,
	name:      [128]u8,
	name_len:  int,
	score:     f64,
	active:    bool,
	has_note:  bool,
	note:      [128]u8,
	note_len:  int,
	data:      [64]u8,
	data_len:  int,
}

Mock_Snapshot :: struct {
	name: [64]u8,
	len:  int,
	rows: []Mock_Item,
}

Mock_Store :: struct {
	rows:       [dynamic]Mock_Item,
	txn_active: bool,
	txn_rows:   []Mock_Item,
	snapshots:  [dynamic]Mock_Snapshot,
}

mock_reply_destroy :: proc(r: ^Mock_Reply) {
	if r.rows != nil {
		delete(r.rows)
	}
	r^ = {}
}

mock_param_text :: proc(p: ^Mock_Param) -> string {
	return string(p.buf[:p.len])
}

mock_cell_text :: proc(c: ^Mock_Cell) -> string {
	return string(c.buf[:c.len])
}

mock_store_destroy :: proc(st: ^Mock_Store) {
	delete(st.rows)
	if st.txn_rows != nil {
		delete(st.txn_rows)
	}
	for s in st.snapshots {
		if s.rows != nil {
			delete(s.rows)
		}
	}
	delete(st.snapshots)
	st^ = {}
}

@(private)
_mock_clone_rows :: proc(rows: []Mock_Item) -> []Mock_Item {
	out := make([]Mock_Item, len(rows), context.allocator)
	copy(out, rows)
	return out
}

@(private)
_mock_restore_rows :: proc(st: ^Mock_Store, rows: []Mock_Item) {
	clear(&st.rows)
	for r in rows {
		append(&st.rows, r)
	}
}

@(private)
_mock_begin :: proc(st: ^Mock_Store) {
	if st.txn_active {
		return
	}
	st.txn_active = true
	if st.txn_rows != nil {
		delete(st.txn_rows)
	}
	st.txn_rows = _mock_clone_rows(st.rows[:])
}

@(private)
_mock_clear_nested :: proc(st: ^Mock_Store) {
	for &s in st.snapshots {
		if s.rows != nil {
			delete(s.rows)
		}
	}
	clear(&st.snapshots)
}

@(private)
_mock_commit :: proc(st: ^Mock_Store) {
	if st.txn_rows != nil {
		delete(st.txn_rows)
		st.txn_rows = nil
	}
	_mock_clear_nested(st)
	st.txn_active = false
}

@(private)
_mock_rollback :: proc(st: ^Mock_Store) {
	if st.txn_rows != nil {
		_mock_restore_rows(st, st.txn_rows)
		delete(st.txn_rows)
		st.txn_rows = nil
	}
	_mock_clear_nested(st)
	st.txn_active = false
}

@(private)
_mock_push_snapshot :: proc(st: ^Mock_Store, name: string) {
	s := Mock_Snapshot{rows = _mock_clone_rows(st.rows[:])}
	n := min(len(name), len(s.name))
	copy(s.name[:n], transmute([]u8)name[:n])
	s.len = n
	append(&st.snapshots, s)
}

@(private)
_mock_find_snapshot :: proc(st: ^Mock_Store, name: string) -> int {
	for i := len(st.snapshots) - 1; i >= 0; i -= 1 {
		if string(st.snapshots[i].name[:st.snapshots[i].len]) == name {
			return i
		}
	}
	return -1
}

@(private)
_mock_rollback_to :: proc(st: ^Mock_Store, name: string) {
	idx := _mock_find_snapshot(st, name)
	if idx < 0 {
		return
	}
	_mock_restore_rows(st, st.snapshots[idx].rows)
	for i := len(st.snapshots) - 1; i > idx; i -= 1 {
		if st.snapshots[i].rows != nil {
			delete(st.snapshots[i].rows)
		}
		pop(&st.snapshots)
	}
}

@(private)
_mock_release :: proc(st: ^Mock_Store, name: string) {
	idx := _mock_find_snapshot(st, name)
	if idx < 0 {
		return
	}
	for i := len(st.snapshots) - 1; i >= idx; i -= 1 {
		if st.snapshots[i].rows != nil {
			delete(st.snapshots[i].rows)
		}
		pop(&st.snapshots)
	}
}

@(private)
_mock_trim :: proc(s: string) -> string {
	i := 0
	for i < len(s) && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n' || s[i] == '\r') {
		i += 1
	}
	j := len(s)
	for j > i && (s[j - 1] == ' ' || s[j - 1] == '\t' || s[j - 1] == '\n' ||
		s[j - 1] == '\r' || s[j - 1] == ';') {
		j -= 1
	}
	return s[i:j]
}

@(private)
_mock_ci :: proc(c: u8) -> u8 {
	if c >= 'a' && c <= 'z' {
		return c - 32
	}
	return c
}

@(private)
_mock_starts_ci :: proc(s, prefix: string) -> bool {
	if len(s) < len(prefix) {
		return false
	}
	for i in 0 ..< len(prefix) {
		if _mock_ci(s[i]) != _mock_ci(prefix[i]) {
			return false
		}
	}
	return true
}

@(private)
_mock_contains_ci :: proc(s, needle: string) -> bool {
	if len(needle) == 0 {
		return true
	}
	if len(needle) > len(s) {
		return false
	}
	for i in 0 ..= len(s) - len(needle) {
		ok := true
		for j in 0 ..< len(needle) {
			if _mock_ci(s[i + j]) != _mock_ci(needle[j]) {
				ok = false
				break
			}
		}
		if ok {
			return true
		}
	}
	return false
}

@(private)
_mock_name_after :: proc(sql: string, prefix_len: int) -> string {
	s := _mock_trim(sql[prefix_len:])
	if len(s) == 0 {
		return ""
	}
	if s[0] == '"' || s[0] == '`' {
		q := s[0]
		j := 1
		for j < len(s) {
			if s[j] == q {
				return s[1:j]
			}
			j += 1
		}
		return s[1:]
	}
	end := 0
	for end < len(s) && s[end] != ' ' && s[end] != '\t' {
		end += 1
	}
	return s[:end]
}

@(private)
_mock_copy_bytes :: proc(dst: []u8, src: []u8) -> int {
	n := min(len(dst), len(src))
	copy(dst[:n], src[:n])
	return n
}

@(private)
_mock_add_item :: proc(st: ^Mock_Store, params: []Mock_Param) -> i64 {
	if len(params) < 6 {
		return 0
	}
	it: Mock_Item
	it.id = params[0].i
	if params[1].kind == .Text || params[1].kind == .Blob {
		it.name_len = _mock_copy_bytes(it.name[:], params[1].buf[:params[1].len])
	}
	it.score = params[2].f
	switch params[3].kind {
	case .Bool: it.active = params[3].b
	case .Int: it.active = params[3].i != 0
	case .Null, .Float, .Text, .Blob:
	}
	if params[4].kind == .Text || params[4].kind == .Blob {
		it.has_note = true
		it.note_len = _mock_copy_bytes(it.note[:], params[4].buf[:params[4].len])
	}
	if params[5].kind == .Text || params[5].kind == .Blob {
		it.data_len = _mock_copy_bytes(it.data[:], params[5].buf[:params[5].len])
	}
	append(&st.rows, it)
	return it.id
}

@(private)
_mock_append_item_row :: proc(reply: ^Mock_Reply, it: ^Mock_Item) {
	row: Mock_Row
	row.cells[0] = Mock_Cell{kind = .Int, i = it.id}
	row.cells[1] = Mock_Cell{kind = .Text, len = it.name_len}
	copy(row.cells[1].buf[:it.name_len], it.name[:it.name_len])
	row.cells[2] = Mock_Cell{kind = .Float, f = it.score}
	row.cells[3] = Mock_Cell{kind = .Bool, b = it.active}
	if it.has_note {
		row.cells[4] = Mock_Cell{kind = .Text, len = it.note_len}
		copy(row.cells[4].buf[:it.note_len], it.note[:it.note_len])
	} else {
		row.cells[4] = Mock_Cell{kind = .Null}
	}
	row.cells[5] = Mock_Cell{kind = .Blob, len = it.data_len}
	copy(row.cells[5].buf[:it.data_len], it.data[:it.data_len])
	row.count = 6
	append(&reply.rows, row)
}

@(private)
_mock_set_item_cols :: proc(reply: ^Mock_Reply) {
	reply.cols[0] = Mock_Col{name = "id", kind = .Int}
	reply.cols[1] = Mock_Col{name = "name", kind = .Text}
	reply.cols[2] = Mock_Col{name = "score", kind = .Float}
	reply.cols[3] = Mock_Col{name = "active", kind = .Bool}
	reply.cols[4] = Mock_Col{name = "note", kind = .Text}
	reply.cols[5] = Mock_Col{name = "data", kind = .Blob}
	reply.col_count = 6
	reply.is_rows = true
}

@(private)
_mock_run_tx_sql :: proc(st: ^Mock_Store, sql: string) -> (Mock_Reply, bool) {
	reply: Mock_Reply
	reply.rows.allocator = context.allocator
	if _mock_starts_ci(sql, "BEGIN") || _mock_starts_ci(sql, "START TRANSACTION") {
		_mock_begin(st)
		reply.tag = "BEGIN"
		return reply, true
	}
	if _mock_starts_ci(sql, "SET TRANSACTION") {
		reply.tag = "SET"
		return reply, true
	}
	if _mock_starts_ci(sql, "COMMIT") {
		_mock_commit(st)
		reply.tag = "COMMIT"
		return reply, true
	}
	if _mock_starts_ci(sql, "ROLLBACK TO SAVEPOINT ") {
		name := _mock_name_after(sql, len("ROLLBACK TO SAVEPOINT "))
		_mock_rollback_to(st, name)
		reply.tag = "ROLLBACK"
		return reply, true
	}
	if _mock_starts_ci(sql, "ROLLBACK") {
		_mock_rollback(st)
		reply.tag = "ROLLBACK"
		return reply, true
	}
	if _mock_starts_ci(sql, "SAVEPOINT ") {
		name := _mock_name_after(sql, len("SAVEPOINT "))
		_mock_push_snapshot(st, name)
		reply.tag = "SAVEPOINT"
		return reply, true
	}
	if _mock_starts_ci(sql, "RELEASE SAVEPOINT ") {
		name := _mock_name_after(sql, len("RELEASE SAVEPOINT "))
		_mock_release(st, name)
		reply.tag = "RELEASE"
		return reply, true
	}
	if _mock_starts_ci(sql, "RELEASE ") {
		name := _mock_name_after(sql, len("RELEASE "))
		_mock_release(st, name)
		reply.tag = "RELEASE"
		return reply, true
	}
	return reply, false
}

@(private)
_mock_run_special_select :: proc(sql: string, params: []Mock_Param) -> (Mock_Reply, bool) {
	reply: Mock_Reply
	reply.rows.allocator = context.allocator
	if _mock_contains_ci(sql, "'?' AS LIT") {
		reply.is_rows = true
		reply.col_count = 2
		reply.cols[0] = Mock_Col{name = "lit", kind = .Text}
		reply.cols[1] = Mock_Col{name = "v", kind = .Text}
		row: Mock_Row
		row.count = 2
		row.cells[0] = Mock_Cell{kind = .Text, len = 1}
		row.cells[0].buf[0] = '?'
		if len(params) > 0 {
			row.cells[1] = Mock_Cell{kind = .Text, len = params[0].len}
			copy(row.cells[1].buf[:params[0].len], params[0].buf[:params[0].len])
		} else {
			row.cells[1] = Mock_Cell{kind = .Null}
		}
		append(&reply.rows, row)
		reply.tag = "SELECT 1"
		return reply, true
	}
	if _mock_starts_ci(sql, "SELECT NULL AS NAME") {
		reply.is_rows = true
		reply.col_count = 1
		reply.cols[0] = Mock_Col{name = "name", kind = .Text}
		row: Mock_Row
		row.count = 1
		row.cells[0] = Mock_Cell{kind = .Null}
		append(&reply.rows, row)
		reply.tag = "SELECT 1"
		return reply, true
	}
	if _mock_starts_ci(sql, "SELECT 300 AS V") {
		reply.is_rows = true
		reply.col_count = 1
		reply.cols[0] = Mock_Col{name = "v", kind = .Int}
		row: Mock_Row
		row.count = 1
		row.cells[0] = Mock_Cell{kind = .Int, i = 300}
		append(&reply.rows, row)
		reply.tag = "SELECT 1"
		return reply, true
	}
	if _mock_contains_ci(sql, "'ABC' AS V") {
		reply.is_rows = true
		reply.col_count = 1
		reply.cols[0] = Mock_Col{name = "v", kind = .Text}
		row: Mock_Row
		row.count = 1
		row.cells[0] = Mock_Cell{kind = .Text, len = 3}
		row.cells[0].buf[0] = 'a'
		row.cells[0].buf[1] = 'b'
		row.cells[0].buf[2] = 'c'
		append(&reply.rows, row)
		reply.tag = "SELECT 1"
		return reply, true
	}
	if _mock_starts_ci(sql, "SELECT 1") {
		reply.is_rows = true
		reply.col_count = 1
		reply.cols[0] = Mock_Col{name = "v", kind = .Int}
		row: Mock_Row
		row.count = 1
		row.cells[0] = Mock_Cell{kind = .Int, i = 1}
		append(&reply.rows, row)
		reply.tag = "SELECT 1"
		return reply, true
	}
	return reply, false
}

@(private)
_mock_run_items_select :: proc(
	st: ^Mock_Store,
	sql: string,
	params: []Mock_Param,
) -> (Mock_Reply, bool) {
	reply: Mock_Reply
	reply.rows.allocator = context.allocator
	if !_mock_starts_ci(sql, "SELECT ID, NAME, SCORE, ACTIVE, NOTE, DATA FROM ITEMS") {
		return reply, false
	}
	_mock_set_item_cols(&reply)
	if _mock_contains_ci(sql, "WHERE ID =") {
		id: i64 = 0
		if len(params) > 0 {
			id = params[0].i
		}
		for i in 0 ..< len(st.rows) {
			if st.rows[i].id == id {
				_mock_append_item_row(&reply, &st.rows[i])
				break
			}
		}
	} else {
		for i in 0 ..< len(st.rows) {
			_mock_append_item_row(&reply, &st.rows[i])
		}
	}
	reply.tag = "SELECT 1"
	return reply, true
}

// mock_store_run executes the shared suite's small SQL subset on the mock store.
mock_store_run :: proc(st: ^Mock_Store, sql_in: string, params: []Mock_Param) -> Mock_Reply {
	sql := _mock_trim(sql_in)
	if _mock_starts_ci(sql, "CREATE TABLE") {
		clear(&st.rows)
		return Mock_Reply{tag = "CREATE TABLE"}
	}
	if _mock_starts_ci(sql, "INSERT INTO ITEMS") {
		id := _mock_add_item(st, params)
		reply: Mock_Reply
		reply.affected = 1
		reply.last_id = id
		reply.tag = "INSERT 0 1"
		return reply
	}
	if reply, matched := _mock_run_tx_sql(st, sql); matched {
		return reply
	}
	if reply, matched := _mock_run_special_select(sql, params); matched {
		return reply
	}
	if reply, matched := _mock_run_items_select(st, sql, params); matched {
		return reply
	}
	return Mock_Reply{tag = "OK"}
}
