// Table B-tree row materialization and query scope construction.
package turso

import "base:runtime"

// Table_Row is one materialized table row with a hidden trailing rowid value.
Table_Row :: struct {
	rowid:   i64,
	mems:    []Mem,
	payload: []u8,
}

// table_rows_destroy frees a materialized table row slice.
table_rows_destroy :: proc(rows: []Table_Row, allocator: runtime.Allocator) {
	for row in rows {
		if row.mems != nil {
			delete(row.mems, allocator)
		}
		if row.payload != nil {
			delete(row.payload, allocator)
		}
	}
	if rows != nil {
		delete(rows, allocator)
	}
}

// load_table_rows reads every committed or dirty row of table via a cursor.
@(require_results)
load_table_rows :: proc(
	c: ^Conn,
	table: ^Table_Def,
	allocator: runtime.Allocator,
) -> (rows: []Table_Row, err: Error) {
	cursor: BTree_Cursor
	if cerr := table_cursor(c, &cursor, table.root_page); cerr != .None {
		return nil, cerr
	}
	out: [dynamic]Table_Row
	out.allocator = allocator
	ok := false
	defer if !ok {
		table_rows_destroy(out[:], allocator)
		delete(out)
	}
	scratch: []u8
	defer if scratch != nil { delete(scratch, allocator) }
	vals: []Value
	defer if vals != nil { delete(vals, allocator) }
	if len(table.columns) > 0 {
		fresh_vals, verr := make([]Value, len(table.columns), allocator)
		if verr != nil {
			return nil, .Out_Of_Memory
		}
		vals = fresh_vals
	}
	step := cursor_first(&cursor)
	for step == .None {
		rid, rerr := cursor_rowid(&cursor)
		if rerr != .None {
			return nil, rerr
		}
		psize, perr := cursor_payload_size(&cursor)
		if perr != .None {
			return nil, perr
		}
		if psize > u64(max(int)) {
			return nil, .Corrupt_Record
		}
		need := int(psize)
		if need > len(scratch) {
			if scratch != nil {
				delete(scratch, allocator)
			}
			fresh, aerr := make([]u8, need, allocator)
			if aerr != nil {
				return nil, .Out_Of_Memory
			}
			scratch = fresh
		}
		payload_view, plerr := cursor_payload(&cursor, scratch)
		if plerr != .None {
			return nil, plerr
		}
		row_payload: []u8 = nil
		if len(payload_view) > 0 {
			fresh_payload, paerr := make([]u8, len(payload_view), allocator)
			if paerr != nil {
				return nil, .Out_Of_Memory
			}
			copy(fresh_payload, payload_view)
			row_payload = fresh_payload
		}
		mems, merr := make([]Mem, len(table.columns) + 1, allocator)
		if merr != nil {
			if row_payload != nil { delete(row_payload, allocator) }
			return nil, .Out_Of_Memory
		}
		if len(table.columns) > 0 {
			count, rerr2 := record_parse(row_payload, vals)
			if rerr2 != .None {
				delete(mems, allocator)
				if row_payload != nil { delete(row_payload, allocator) }
				return nil, rerr2
			}
			for i in 0 ..< len(table.columns) {
				if i < count {
					mems[i] = mem_from_value(vals[i])
				} else {
					mems[i] = mem_null()
				}
			}
		}
		ipk := int(table.rowid_alias)
		if ipk >= 0 && ipk < len(table.columns) && mems[ipk].kind == .Null {
			mems[ipk] = mem_int(rid)
		}
		mems[len(table.columns)] = mem_int(rid)
		if _, aerr := append(&out, Table_Row{rowid = rid, mems = mems, payload = row_payload}); aerr != nil {
			delete(mems, allocator)
			if row_payload != nil { delete(row_payload, allocator) }
			return nil, .Out_Of_Memory
		}
		step = cursor_next(&cursor)
	}
	if step != .Not_Found {
		return nil, step
	}
	ok = true
	return out[:], .None
}

// table_seek_rowid seeks one rowid in O(log N) and materializes that row.
@(require_results)
table_seek_rowid :: proc(
	c: ^Conn,
	table: ^Table_Def,
	rowid: i64,
	allocator: runtime.Allocator,
) -> (row: Table_Row, found: bool, err: Error) {
	if c == nil || table == nil {
		return {}, false, .Invalid_Argument
	}
	cursor: BTree_Cursor
	if cerr := table_cursor(c, &cursor, table.root_page); cerr != .None {
		return {}, false, cerr
	}
	serr := cursor_seek_rowid(&cursor, rowid)
	if serr == .Not_Found {
		return {}, false, .None
	}
	if serr != .None {
		return {}, false, serr
	}
	rid, rerr := cursor_rowid(&cursor)
	if rerr != .None {
		return {}, false, rerr
	}
	psize, perr := cursor_payload_size(&cursor)
	if perr != .None {
		return {}, false, perr
	}
	if psize > u64(max(int)) {
		return {}, false, .Corrupt_Record
	}
	need := int(psize)
	scratch: []u8 = nil
	if need > 0 {
		fresh, aerr := make([]u8, need, allocator)
		if aerr != nil {
			return {}, false, .Out_Of_Memory
		}
		scratch = fresh
	}
	defer if scratch != nil {
		delete(scratch, allocator)
	}
	payload_view, plerr := cursor_payload(&cursor, scratch)
	if plerr != .None {
		return {}, false, plerr
	}
	row_payload: []u8 = nil
	if len(payload_view) > 0 {
		fresh_payload, paerr := make([]u8, len(payload_view), allocator)
		if paerr != nil {
			return {}, false, .Out_Of_Memory
		}
		copy(fresh_payload, payload_view)
		row_payload = fresh_payload
	}
	mems, merr := make([]Mem, len(table.columns) + 1, allocator)
	if merr != nil {
		if row_payload != nil { delete(row_payload, allocator) }
		return {}, false, .Out_Of_Memory
	}
	if len(table.columns) > 0 {
		vals, verr := make([]Value, len(table.columns), allocator)
		if verr != nil {
			delete(mems, allocator)
			if row_payload != nil { delete(row_payload, allocator) }
			return {}, false, .Out_Of_Memory
		}
		count, rerr2 := record_parse(row_payload, vals)
		if rerr2 != .None {
			delete(vals, allocator)
			delete(mems, allocator)
			if row_payload != nil { delete(row_payload, allocator) }
			return {}, false, rerr2
		}
		for i in 0 ..< len(table.columns) {
			if i < count {
				mems[i] = mem_from_value(vals[i])
			} else {
				mems[i] = mem_null()
			}
		}
		delete(vals, allocator)
	}
	ipk := int(table.rowid_alias)
	if ipk >= 0 && ipk < len(table.columns) && mems[ipk].kind == .Null {
		mems[ipk] = mem_int(rid)
	}
	mems[len(table.columns)] = mem_int(rid)
	return Table_Row{rowid = rid, mems = mems, payload = row_payload}, true, .None
}

// scope_add_table appends one table source's columns and hidden rowid to scope.
_scope_add_table :: proc(
	scope: ^Query_Scope,
	table: ^Table_Def,
	alias: string,
	source_index: int,
) {
	slot_start := scope.width
	for i in 0 ..< len(table.columns) {
		append(&scope.cols, Scope_Col{
			table_alias = alias,
			column_name = table.columns[i].name,
			affinity = table.columns[i].affinity,
			slot = slot_start + i,
			source_index = source_index,
			is_rowid = false,
		})
	}
	append(&scope.cols, Scope_Col{
		table_alias = alias,
		column_name = "rowid",
		affinity = .Integer,
		slot = slot_start + len(table.columns),
		source_index = source_index,
		is_rowid = true,
	})
	append(&scope.sources, Scope_Source{
		alias = alias,
		table = table,
		slot_start = slot_start,
		width = len(table.columns) + 1,
	})
	scope.width += len(table.columns) + 1
}

// build_select_scope resolves FROM tables into a column resolution scope.
@(require_results)
build_select_scope :: proc(
	c: ^Conn,
	ast: ^AST,
	sel: Select_Stmt,
	allocator: runtime.Allocator,
) -> (scope: Query_Scope, err: Error) {
	scope.allocator = allocator
	scope.cols.allocator = allocator
	scope.sources.allocator = allocator
	if sel.cte_count > 0 {
		return scope, .Unsupported_Query
	}
	if sel.from_count < 0 || sel.from_start < 0 ||
		sel.from_start + sel.from_count > len(ast.from_items) {
		return scope, .Syntax_Error
	}
	for i in 0 ..< sel.from_count {
		item := ast.from_items[sel.from_start + i]
		if item.subquery != STMT_NONE {
			return scope, .Unsupported_Query
		}
		table, ok := catalog_lookup(&c.catalog, item.table)
		if !ok {
			return scope, .No_Such_Table
		}
		alias := item.alias
		if len(alias) == 0 {
			alias = item.table
		}
		_scope_add_table(&scope, table, alias, i)
	}
	return scope, .None
}

// build_table_scope creates a single-table scope for DML or SELECT.
@(require_results)
build_table_scope :: proc(
	table: ^Table_Def,
	alias: string,
	allocator: runtime.Allocator,
) -> (scope: Query_Scope, err: Error) {
	if table == nil {
		return {}, .Invalid_Argument
	}
	scope.allocator = allocator
	scope.cols.allocator = allocator
	scope.sources.allocator = allocator
	use_alias := alias
	if len(use_alias) == 0 {
		use_alias = table.name
	}
	_scope_add_table(&scope, table, use_alias, 0)
	return scope, .None
}

// query_scope_destroy frees scope dynamic arrays.
query_scope_destroy :: proc(scope: ^Query_Scope) {
	if scope == nil {
		return
	}
	delete(scope.cols)
	delete(scope.sources)
	scope^ = {}
}
