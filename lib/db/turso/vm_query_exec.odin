// SELECT stepping helpers: filtering, grouping, distinct, sort and limit.
package turso

import "base:runtime"

@(private = "package", require_results)
_expr_has_agg :: proc(ast: ^AST, id: Expr_Id) -> bool {
	expr := ast_expr(ast, id)
	if expr == nil {
		return false
	}
	#partial switch expr.kind {
	case .Unary:
		v, ok := expr.data.(Unary_Expr)
		return ok && _expr_has_agg(ast, v.operand)
	case .Binary:
		v, ok := expr.data.(Binary_Expr)
		return ok && (_expr_has_agg(ast, v.left) || _expr_has_agg(ast, v.right))
	case .Is:
		v, ok := expr.data.(Is_Expr)
		return ok && (_expr_has_agg(ast, v.operand) || _expr_has_agg(ast, v.rhs))
	case .In:
		v, ok := expr.data.(In_Expr)
		if !ok { return false }
		if _expr_has_agg(ast, v.operand) { return true }
		for x in ast_expr_ids(ast, v.list_start, v.list_count) {
			if _expr_has_agg(ast, x) { return true }
		}
	case .Between:
		v, ok := expr.data.(Between_Expr)
		return ok && (_expr_has_agg(ast, v.operand) ||
			_expr_has_agg(ast, v.low) || _expr_has_agg(ast, v.high))
	case .Like:
		v, ok := expr.data.(Like_Expr)
		return ok && (_expr_has_agg(ast, v.operand) ||
			_expr_has_agg(ast, v.pattern) || _expr_has_agg(ast, v.escape))
	case .Case:
		v, ok := expr.data.(Case_Expr)
		if !ok { return false }
		if _expr_has_agg(ast, v.base) || _expr_has_agg(ast, v.else_expr) { return true }
		for x in ast_expr_ids(ast, v.when_start, v.when_count * 2) {
			if _expr_has_agg(ast, x) { return true }
		}
	case .Cast:
		v, ok := expr.data.(Cast_Expr)
		return ok && _expr_has_agg(ast, v.operand)
	case .Call:
		v, ok := expr.data.(Call_Expr)
		if !ok { return false }
		if _is_agg_name(v.name) { return true }
		for x in ast_expr_ids(ast, v.arg_start, v.arg_count) {
			if _expr_has_agg(ast, x) { return true }
		}
		if _expr_has_agg(ast, v.filter) { return true }
	case .Row:
		v, ok := expr.data.(Row_Expr)
		if ok {
			for x in ast_expr_ids(ast, v.start, v.count) {
				if _expr_has_agg(ast, x) { return true }
			}
		}
	case .Collate:
		v, ok := expr.data.(Collate_Expr)
		return ok && _expr_has_agg(ast, v.operand)
	}
	return false
}

@(private = "package", require_results)
_select_has_agg :: proc(ast: ^AST, sel: Select_Stmt) -> bool {
	for i in 0 ..< sel.result_count {
		if _expr_has_agg(ast, ast.result_cols[sel.result_start + i].expr) {
			return true
		}
	}
	if _expr_has_agg(ast, sel.having) {
		return true
	}
	for i in 0 ..< sel.order_count {
		if _expr_has_agg(ast, ast.order_terms[sel.order_start + i].expr) {
			return true
		}
	}
	return false
}

@(private = "package", require_results)
_eval_order_keys :: proc(
	ctx: ^Eval_Ctx,
	ast: ^AST,
	sel: Select_Stmt,
	out_values: []Mem,
	allocator: runtime.Allocator,
) -> (keys: []Mem, err: Error) {
	if sel.order_count <= 0 {
		return nil, .None
	}
	if sel.order_start < 0 || sel.order_start + sel.order_count > len(ast.order_terms) {
		return nil, .Syntax_Error
	}
	keys_out, aerr := make([]Mem, sel.order_count, allocator)
	if aerr != nil {
		return nil, .Out_Of_Memory
	}
	ctx.alias_names = ctx.stmt.result_names
	ctx.alias_vals = out_values
	for i in 0 ..< sel.order_count {
		term := ast.order_terms[sel.order_start + i]
		expr := ast_expr(ast, term.expr)
		if expr != nil && expr.kind == .Literal {
			lit, ok := expr.data.(Literal_Expr)
			if ok && lit.kind == .Int && lit.int_val >= 1 && int(lit.int_val) <= len(out_values) {
				keys_out[i] = out_values[int(lit.int_val) - 1]
				continue
			}
		}
		m, verr := eval_expr(ctx, term.expr)
		if verr != .None {
			delete(keys_out, allocator)
			return nil, verr
		}
		keys_out[i] = m
	}
	return keys_out, .None
}

@(private = "package")
_temp_row_destroy :: proc(row: ^Temp_Row, allocator: runtime.Allocator) {
	if row.values != nil {
		delete(row.values, allocator)
	}
	if row.keys != nil {
		delete(row.keys, allocator)
	}
	row^ = {}
}

@(private = "package")
_temp_rows_destroy :: proc(rows: ^[dynamic]Temp_Row, allocator: runtime.Allocator) {
	for i in 0 ..< len(rows) {
		_temp_row_destroy(&rows[i], allocator)
	}
	clear(rows)
}

@(private = "package", require_results)
_project_specs :: proc(
	ctx: ^Eval_Ctx,
	specs: []Output_Spec,
	allocator: runtime.Allocator,
) -> ([]Mem, Error) {
	out, aerr := make([]Mem, len(specs), allocator)
	if aerr != nil {
		return nil, .Out_Of_Memory
	}
	for i in 0 ..< len(specs) {
		spec := specs[i]
		if spec.slot >= 0 {
			if spec.slot >= len(ctx.row) {
				delete(out, allocator)
				return nil, .Corrupt_Record
			}
			out[i] = ctx.row[spec.slot]
		} else {
			m, err := eval_expr(ctx, spec.expr_id)
			if err != .None {
				delete(out, allocator)
				return nil, err
			}
			out[i] = m
		}
	}
	return out, .None
}

@(private = "package", require_results)
_order_rows_less :: proc(a, b: Temp_Row, terms: []Order_Term) -> bool {
	for i in 0 ..< len(terms) {
		term := terms[i]
		ka := a.keys[i]
		kb := b.keys[i]
		nulls_first := !term.desc
		if term.nulls == .First {
			nulls_first = true
		} else if term.nulls == .Last {
			nulls_first = false
		}
		if ka.kind == .Null && kb.kind == .Null {
			continue
		}
		if ka.kind == .Null {
			return nulls_first
		}
		if kb.kind == .Null {
			return !nulls_first
		}
		cmp := mem_compare(ka, kb)
		if cmp == 0 {
			continue
		}
		if term.desc {
			return cmp > 0
		}
		return cmp < 0
	}
	return false
}

@(private = "package", require_results)
_sort_temp_rows :: proc(
	rows: ^[dynamic]Temp_Row,
	terms: []Order_Term,
) -> Error {
	if len(rows) < 2 || len(terms) == 0 {
		return .None
	}
	// Shell sort keeps the implementation compact and avoids recursion state.
	gap := len(rows) / 2
	for gap > 0 {
		for i := gap; i < len(rows); i += 1 {
			tmp := rows[i]
			j := i
			for j >= gap && _order_rows_less(tmp, rows[j - gap], terms) {
				rows[j] = rows[j - gap]
				j -= gap
			}
			rows[j] = tmp
		}
		gap /= 2
	}
	return .None
}

@(private = "package")
_dedup_temp_rows :: proc(rows: ^[dynamic]Temp_Row, allocator: runtime.Allocator) {
	write := 0
	for i in 0 ..< len(rows) {
		dup := false
		for j in 0 ..< write {
			if len(rows[i].values) != len(rows[j].values) {
				continue
			}
			same := true
			for k in 0 ..< len(rows[i].values) {
				if !mem_equal(rows[i].values[k], rows[j].values[k]) {
					same = false
					break
				}
			}
			if same {
				dup = true
				break
			}
		}
		if dup {
			_temp_row_destroy(&rows[i], allocator)
		} else {
			rows[write] = rows[i]
			write += 1
		}
	}
	if write < len(rows) {
		for i in write ..< len(rows) {
			rows[i] = {}
		}
		resize(rows, write)
	}
}

@(private = "package", require_results)
_eval_limit_offset :: proc(stmt: ^Stmt, sel: Select_Stmt) -> (limit: int, has_limit: bool, offset: int, err: Error) {
	ctx := Eval_Ctx{stmt = stmt, allocator = stmt.allocator}
	if sel.limit != EXPR_NONE {
		m, lerr := eval_expr(&ctx, sel.limit)
		if lerr != .None { return 0, false, 0, lerr }
		if m.kind != .Null && m.kind == .Int {
			v := m.i
			if v >= 0 {
				limit = int(v) if v <= i64(max(int)) else max(int)
				has_limit = true
			}
		} else if m.kind != .Null {
			v := mem_to_i64(m)
			if v >= 0 {
				limit = int(v) if v <= i64(max(int)) else max(int)
				has_limit = true
			}
		}
	}
	if sel.offset != EXPR_NONE {
		m, oerr := eval_expr(&ctx, sel.offset)
		if oerr != .None { return 0, false, 0, oerr }
		if m.kind != .Null {
			v := mem_to_i64(m)
			if v > 0 {
				offset = int(v) if v <= i64(max(int)) else max(int)
			}
		}
	}
	return limit, has_limit, offset, .None
}

@(private = "package")
_apply_limit_offset :: proc(
	rows: ^[dynamic]Temp_Row,
	limit: int,
	has_limit: bool,
	offset: int,
	allocator: runtime.Allocator,
) {
	write := 0
	for i in 0 ..< len(rows) {
		keep := i >= offset && (!has_limit || write < limit)
		if keep {
			if write != i {
				rows[write] = rows[i]
				rows[i] = {}
			}
			write += 1
		} else {
			_temp_row_destroy(&rows[i], allocator)
		}
	}
	if write < len(rows) {
		resize(rows, write)
	}
}

@(private = "package", require_results)
_clone_output_bytes :: proc(stmt: ^Stmt, m: ^Mem) -> Error {
	if m.kind != .Text && m.kind != .Blob {
		return .None
	}
	if len(m.bytes) == 0 {
		m.bytes = nil
		return .None
	}
	copied, aerr := make([]u8, len(m.bytes), stmt.allocator)
	if aerr != nil {
		return .Out_Of_Memory
	}
	copy(copied, m.bytes)
	if _, perr := append(&stmt.temps, copied); perr != nil {
		delete(copied, stmt.allocator)
		return .Out_Of_Memory
	}
	m.bytes = copied
	return .None
}

@(private = "package", require_results)
_temp_rows_to_owned :: proc(
	stmt: ^Stmt,
	rows: ^[dynamic]Temp_Row,
	allocator: runtime.Allocator,
) -> ([]Row_Owned, Error) {
	out, aerr := make([]Row_Owned, len(rows), allocator)
	if aerr != nil {
		return nil, .Out_Of_Memory
	}
	for i in 0 ..< len(rows) {
		out[i].values = rows[i].values
		rows[i].values = nil
		if rows[i].keys != nil {
			delete(rows[i].keys, allocator)
			rows[i].keys = nil
		}
		for j in 0 ..< len(out[i].values) {
			if cerr := _clone_output_bytes(stmt, &out[i].values[j]); cerr != .None {
				for k in 0 ..= i { out[k].values = nil }
				return nil, cerr
			}
		}
	}
	delete(rows^)
	rows^ = {}
	return out, .None
}

@(private = "package", require_results)
_eval_selected_row :: proc(
	ctx: ^Eval_Ctx,
	ast: ^AST,
	sel: Select_Stmt,
	specs: []Output_Spec,
	allocator: runtime.Allocator,
) -> (Temp_Row, Error) {
	values, perr := _project_specs(ctx, specs, allocator)
	if perr != .None {
		return {}, perr
	}
	keys, kerr := _eval_order_keys(ctx, ast, sel, values, allocator)
	if kerr != .None {
		delete(values, allocator)
		return {}, kerr
	}
	return Temp_Row{values = values, keys = keys}, .None
}

@(private = "package", require_results)
_select_build_temp_rows :: proc(
	stmt: ^Stmt,
	ast: ^AST,
	sel: Select_Stmt,
	scope: ^Query_Scope,
	filtered: [][]Mem,
	specs: []Output_Spec,
	allocator: runtime.Allocator,
) -> (rows: [dynamic]Temp_Row, err: Error) {
	rows.allocator = allocator
	grouped := sel.group_count > 0 || _select_has_agg(ast, sel)
	if !grouped {
		for row in filtered {
			ctx := Eval_Ctx{
				stmt = stmt, allocator = stmt.allocator, scope = scope, row = row,
			}
			tr, terr := _eval_selected_row(&ctx, ast, sel, specs, allocator)
			if terr != .None {
				_temp_rows_destroy(&rows, allocator)
				return rows, terr
			}
			append(&rows, tr)
		}
		return rows, .None
	}
	return _select_build_grouped(stmt, ast, sel, scope, filtered, specs, allocator)
}

@(private = "package", require_results)
_select_build_grouped :: proc(
	stmt: ^Stmt,
	ast: ^AST,
	sel: Select_Stmt,
	scope: ^Query_Scope,
	filtered: [][]Mem,
	specs: []Output_Spec,
	allocator: runtime.Allocator,
) -> (rows: [dynamic]Temp_Row, err: Error) {
	rows.allocator = allocator
	groups: [dynamic]Query_Group
	groups.allocator = allocator
	defer {
		for i in 0 ..< len(groups) {
			delete(groups[i].rows)
			if groups[i].keys != nil { delete(groups[i].keys, allocator) }
		}
		delete(groups)
	}
	ok := false
	defer if !ok {
		_temp_rows_destroy(&rows, allocator)
	}
	if sel.group_count == 0 {
		g: Query_Group
		g.rows.allocator = allocator
		for row in filtered { append(&g.rows, row) }
		append(&groups, g)
	} else {
		for row in filtered {
			ctx := Eval_Ctx{stmt = stmt, allocator = stmt.allocator, scope = scope, row = row}
			keys, kerr := make([]Mem, sel.group_count, allocator)
			if kerr != nil { return rows, .Out_Of_Memory }
			if sel.group_start < 0 || sel.group_start + sel.group_count > len(ast.expr_lists) {
				delete(keys, allocator)
				return rows, .Syntax_Error
			}
			for gi in 0 ..< sel.group_count {
				gid := ast.expr_lists[sel.group_start + gi]
				m, merr := eval_expr(&ctx, gid)
				if merr != .None {
					delete(keys, allocator)
					return rows, merr
				}
				keys[gi] = m
			}
			found := -1
			for li in 0 ..< len(groups) {
				if len(groups[li].keys) != len(keys) { continue }
				same := true
				for k in 0 ..< len(keys) {
					if !mem_equal(groups[li].keys[k], keys[k]) { same = false; break }
				}
				if same { found = li; break }
			}
			if found >= 0 {
				delete(keys, allocator)
				append(&groups[found].rows, row)
			} else {
				g: Query_Group
				g.rows.allocator = allocator
				append(&g.rows, row)
				g.keys = keys
				append(&groups, g)
			}
		}
	}
	zero_row, zerr := make([]Mem, scope.width, allocator)
	if zerr != nil { return rows, .Out_Of_Memory }
	defer delete(zero_row, allocator)
	for i := 0; i < len(groups); i += 1 {
		g := &groups[i]
		rep := zero_row
		if len(g.rows) > 0 {
			rep = g.rows[0]
		}
		ctx := Eval_Ctx{
			stmt = stmt, allocator = stmt.allocator, scope = scope, row = rep,
			group_rows = g.rows[:], group_active = true,
		}
		having_ok := true
		if sel.having != EXPR_NONE {
			hv, herr := eval_expr(&ctx, sel.having)
			if herr != .None { return rows, herr }
			having_ok = mem_truth(hv) == 1
		}
		if !having_ok { continue }
		tr, terr := _eval_selected_row(&ctx, ast, sel, specs, allocator)
		if terr != .None { return rows, terr }
		append(&rows, tr)
	}
	ok = true
	return rows, .None
}

@(private = "package", require_results)
_finish_select_rows :: proc(
	stmt: ^Stmt,
	ast: ^AST,
	sel: Select_Stmt,
	rows: ^[dynamic]Temp_Row,
	allocator: runtime.Allocator,
) -> ([]Row_Owned, Error) {
	if sel.distinct_mode == .Distinct {
		_dedup_temp_rows(rows, allocator)
	}
	if sel.order_count > 0 {
		terms := ast.order_terms[sel.order_start:sel.order_start + sel.order_count]
		if serr := _sort_temp_rows(rows, terms); serr != .None {
			_temp_rows_destroy(rows, allocator)
			return nil, serr
		}
	}
	limit, has_limit, offset, lerr := _eval_limit_offset(stmt, sel)
	if lerr != .None {
		_temp_rows_destroy(rows, allocator)
		return nil, lerr
	}
	_apply_limit_offset(rows, limit, has_limit, offset, allocator)
	out, oerr := _temp_rows_to_owned(stmt, rows, allocator)
	if oerr != .None {
		_temp_rows_destroy(rows, allocator)
		return nil, oerr
	}
	return out, .None
}

// execute_select runs one parsed SELECT into owned result rows.
@(require_results)
execute_select :: proc(
	stmt: ^Stmt,
	sel: Select_Stmt,
	allocator: runtime.Allocator,
) -> (out_rows: []Row_Owned, err: Error) {
	c := stmt.c
	ast := &stmt.ast
	scope, serr := build_select_scope(c, ast, sel, allocator)
	if serr != .None {
		return nil, serr
	}
	defer query_scope_destroy(&scope)
	lookup := _select_point_lookup(stmt, ast, sel, &scope)
	sources: []Source_Data
	lerr: Error = .None
	if lookup.active {
		sources, lerr = _load_point_sources(c, sel, &scope, lookup, allocator)
	} else {
		sources, lerr = _load_source_data(c, ast, sel, &scope, allocator)
	}
	if lerr != .None {
		return nil, lerr
	}
	defer _source_data_destroy(sources, allocator)
	joined, jerr := _build_joined_rows(stmt, ast, sel, &scope, sources, allocator)
	if jerr != .None {
		return nil, jerr
	}
	defer {
		for r in joined { delete(r, allocator) }
		delete(joined, allocator)
	}
	specs, sperr := _build_output_specs(ast, sel, &scope, allocator)
	if sperr != .None {
		return nil, sperr
	}
	defer delete(specs, allocator)
	filtered: [dynamic][]Mem
	filtered.allocator = allocator
	defer delete(filtered)
	for row in joined {
		ctx := Eval_Ctx{stmt = stmt, allocator = stmt.allocator, scope = &scope, row = row}
		ok, ferr := _eval_bool(&ctx, sel.where_expr)
		if ferr != .None {
			return nil, ferr
		}
		if ok {
			append(&filtered, row)
		}
	}
	temp_rows, terr := _select_build_temp_rows(stmt, ast, sel, &scope, filtered[:], specs, allocator)
	if terr != .None {
		return nil, terr
	}
	return _finish_select_rows(stmt, ast, sel, &temp_rows, allocator)
}
