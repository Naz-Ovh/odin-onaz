// SELECT execution: joins, filtering, grouping, ordering and result stepping.
package turso

import "base:runtime"

Output_Spec :: struct {
	expr_id: Expr_Id,
	slot:    int,
}

Source_Data :: struct {
	table: ^Table_Def,
	rows:  []Table_Row,
}

Temp_Row :: struct {
	values: []Mem,
	keys:    []Mem,
}

Query_Group :: struct {
	rows: [dynamic][]Mem,
	keys: []Mem,
}

@(private = "package", require_results)
_expr_default_name :: proc(ast: ^AST, id: Expr_Id, buf: []u8) -> string {
	expr := ast_expr(ast, id)
	if expr == nil {
		return "expr"
	}
	#partial switch expr.kind {
	case .Column:
		c, ok := expr.data.(Column_Expr)
		if ok { return c.name }
	case .Call:
		c, ok := expr.data.(Call_Expr)
		if ok {
			if c.star {
				if len(c.name) + 3 <= len(buf) {
					copy(buf[:], transmute([]u8)c.name)
					buf[len(c.name)] = '('
					buf[len(c.name) + 1] = '*'
					buf[len(c.name) + 2] = ')' 
					return string(buf[:len(c.name) + 3])
				}
			}
			return c.name
		}
	case .Literal:
		return "value"
	}
	return "expr"
}

// select_result_names computes result column names and count for metadata.
@(require_results)
select_result_names :: proc(
	c: ^Conn,
	ast: ^AST,
	sel: Select_Stmt,
	allocator: runtime.Allocator,
) -> (names: []string, err: Error) {
	scope, serr := build_select_scope(c, ast, sel, allocator)
	if serr != .None {
		return nil, serr
	}
	defer query_scope_destroy(&scope)
	out: [dynamic]string
	out.allocator = allocator
	ok := false
	defer if !ok {
		for s in out { delete(s, allocator) }
		delete(out)
	}
	if sel.result_start < 0 || sel.result_count < 0 ||
		sel.result_start + sel.result_count > len(ast.result_cols) {
		return nil, .Syntax_Error
	}
	for i in 0 ..< sel.result_count {
		rc := ast.result_cols[sel.result_start + i]
		if rc.star {
			found := false
			for src in scope.sources {
				if len(rc.table_star) > 0 &&
					!catalog_eq_fold(src.alias, rc.table_star) &&
					!catalog_eq_fold(src.table.name, rc.table_star) {
					continue
				}
				found = true
				for col in src.table.columns {
					cloned, cerr := catalog_clone_string(col.name, allocator)
					if cerr != .None { return nil, cerr }
					append(&out, cloned)
				}
			}
			if !found && len(rc.table_star) > 0 {
				return nil, .No_Such_Table
			}
			continue
		}
		if len(rc.alias) > 0 {
			cloned, cerr := catalog_clone_string(rc.alias, allocator)
			if cerr != .None { return nil, cerr }
			append(&out, cloned)
			continue
		}
		buf: [128]u8
		nm := _expr_default_name(ast, rc.expr, buf[:])
		cloned, cerr := catalog_clone_string(nm, allocator)
		if cerr != .None { return nil, cerr }
		append(&out, cloned)
	}
	ok = true
	return out[:], .None
}

@(private = "package", require_results)
_build_output_specs :: proc(
	ast: ^AST,
	sel: Select_Stmt,
	scope: ^Query_Scope,
	allocator: runtime.Allocator,
) -> (specs: []Output_Spec, err: Error) {
	out: [dynamic]Output_Spec
	out.allocator = allocator
	if sel.result_start < 0 || sel.result_count < 0 ||
		sel.result_start + sel.result_count > len(ast.result_cols) {
		return nil, .Syntax_Error
	}
	for i in 0 ..< sel.result_count {
		rc := ast.result_cols[sel.result_start + i]
		if rc.star {
			found := false
			for src in scope.sources {
				if len(rc.table_star) > 0 &&
					!catalog_eq_fold(src.alias, rc.table_star) &&
					!catalog_eq_fold(src.table.name, rc.table_star) {
					continue
				}
				found = true
				for ci in 0 ..< len(src.table.columns) {
					append(&out, Output_Spec{expr_id = EXPR_NONE, slot = src.slot_start + ci})
				}
			}
			if !found && len(rc.table_star) > 0 {
				delete(out)
				return nil, .No_Such_Table
			}
			continue
		}
		append(&out, Output_Spec{expr_id = rc.expr, slot = -1})
	}
	return out[:], .None
}

@(private = "package", require_results)
_load_source_data :: proc(
	c: ^Conn,
	ast: ^AST,
	sel: Select_Stmt,
	scope: ^Query_Scope,
	allocator: runtime.Allocator,
) -> (sources: []Source_Data, err: Error) {
	srcs, serr := make([]Source_Data, sel.from_count, allocator)
	if serr != nil {
		return nil, .Out_Of_Memory
	}
	ok := false
	defer if !ok {
		for i in 0 ..< len(srcs) {
			if srcs[i].rows != nil {
				table_rows_destroy(srcs[i].rows, allocator)
			}
		}
		delete(srcs, allocator)
	}
	for i in 0 ..< sel.from_count {
		item := ast.from_items[sel.from_start + i]
		table, found := catalog_lookup(&c.catalog, item.table)
		if !found {
			return nil, .No_Such_Table
		}
		rows, rerr := load_table_rows(c, table, allocator)
		if rerr != .None {
			return nil, rerr
		}
		srcs[i] = Source_Data{table = table, rows = rows}
	}
	_ = scope
	_ = ast
	ok = true
	return srcs, .None
}

@(private = "package")
_source_data_destroy :: proc(sources: []Source_Data, allocator: runtime.Allocator) {
	for i in 0 ..< len(sources) {
		if sources[i].rows != nil {
			table_rows_destroy(sources[i].rows, allocator)
		}
	}
	if sources != nil {
		delete(sources, allocator)
	}
}

@(private = "package", require_results)
_eval_bool :: proc(ctx: ^Eval_Ctx, id: Expr_Id) -> (bool, Error) {
	if id == EXPR_NONE {
		return true, .None
	}
	m, err := eval_expr(ctx, id)
	if err != .None {
		return false, err
	}
	return mem_truth(m) == 1, .None
}

@(private = "package", require_results)
_eval_join_on :: proc(
	ctx: ^Eval_Ctx,
	item: From_Item,
	rowbuf: []Mem,
) -> (bool, Error) {
	if item.on_expr == EXPR_NONE {
		if item.using_count > 0 {
			return _eval_using(ctx, item)
		}
		return true, .None
	}
	ctx.row = rowbuf
	return _eval_bool(ctx, item.on_expr)
}

@(private = "package", require_results)
_eval_using :: proc(ctx: ^Eval_Ctx, item: From_Item) -> (bool, Error) {
	if item.using_count <= 0 {
		return true, .None
	}
	if item.using_start < 0 || item.using_start + item.using_count > len(ctx.stmt.ast.names) {
		return false, .Syntax_Error
	}
	for name_id in item.using_start ..< item.using_start + item.using_count {
		name := ctx.stmt.ast.names[name_id]
		left := mem_null()
		right := mem_null()
		found_left := false
		found_right := false
		for c in ctx.scope.cols {
			if c.is_rowid || !catalog_eq_fold(c.column_name, name) {
				continue
			}
			if c.slot < len(ctx.row) {
				if !found_left {
					left = ctx.row[c.slot]
					found_left = true
				} else {
					right = ctx.row[c.slot]
					found_right = true
				}
			}
		}
		if !found_left || !found_right {
			return false, .No_Such_Column
		}
		if !mem_equal(left, right) {
			return false, .None
		}
	}
	return true, .None
}

@(private = "package", require_results)
_build_joined_rows :: proc(
	stmt: ^Stmt,
	ast: ^AST,
	sel: Select_Stmt,
	scope: ^Query_Scope,
	sources: []Source_Data,
	allocator: runtime.Allocator,
) -> (rows: [][]Mem, err: Error) {
	out: [dynamic][]Mem
	out.allocator = allocator
	ok := false
	defer if !ok {
		for r in out { delete(r, allocator) }
		delete(out)
	}
	if sel.from_count == 0 {
		empty, aerr := make([]Mem, 0, allocator)
		if aerr != nil { return nil, .Out_Of_Memory }
		append(&out, empty)
		ok = true
		return out[:], .None
	}
	for r in sources[0].rows {
		row, aerr := make([]Mem, scope.sources[0].width, allocator)
		if aerr != nil { return nil, .Out_Of_Memory }
		copy(row, r.mems)
		append(&out, row)
	}
	for si := 1; si < sel.from_count; si += 1 {
		item := ast.from_items[sel.from_start + si]
		if item.join == .Right || item.join == .Full {
			return nil, .Unsupported_Query
		}
		src := scope.sources[si]
		next: [dynamic][]Mem
		next.allocator = allocator
		rowbuf, berr := make([]Mem, scope.width, allocator)
		if berr != nil { return nil, .Out_Of_Memory }
		defer delete(rowbuf, allocator)
		for right in sources[si].rows {
			for left in out {
				for k in 0 ..< scope.width {
					rowbuf[k] = mem_null()
				}
				copy(rowbuf[:len(left)], left)
				copy(rowbuf[src.slot_start:src.slot_start + src.width], right.mems)
				ctx := Eval_Ctx{
					stmt = stmt, allocator = stmt.allocator, scope = scope, row = rowbuf,
				}
				matched, merr := _eval_join_on(&ctx, item, rowbuf)
				if merr != .None {
					for r in next { delete(r, allocator) }
					delete(next)
					return nil, merr
				}
				if matched {
					row, aerr := make([]Mem, scope.width, allocator)
					if aerr != nil {
						for r in next { delete(r, allocator) }
						delete(next)
						return nil, .Out_Of_Memory
					}
					copy(row, rowbuf)
					append(&next, row)
				}
			}
		}
		if item.join == .Left {
			for left in out {
				matched := false
				for right in sources[si].rows {
					for k in 0 ..< scope.width { rowbuf[k] = mem_null() }
					copy(rowbuf[:len(left)], left)
					copy(rowbuf[src.slot_start:src.slot_start + src.width], right.mems)
					ctx := Eval_Ctx{stmt = stmt, allocator = stmt.allocator, scope = scope, row = rowbuf}
					m, merr := _eval_join_on(&ctx, item, rowbuf)
					if merr != .None {
						for r in next { delete(r, allocator) }
						delete(next)
						return nil, merr
					}
					if m { matched = true; break }
				}
				if !matched {
					row, aerr := make([]Mem, scope.width, allocator)
					if aerr != nil {
						for r in next { delete(r, allocator) }
						delete(next)
						return nil, .Out_Of_Memory
					}
					for k in 0 ..< scope.width { row[k] = mem_null() }
					copy(row[:len(left)], left)
					append(&next, row)
				}
			}
		}
		for r in out { delete(r, allocator) }
		delete(out)
		out = next
	}
	ok = true
	return out[:], .None
}
