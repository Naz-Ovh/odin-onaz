// Expression evaluator over the flat SQL AST.
package turso

import "base:runtime"

Scope_Col :: struct {
	table_alias: string,
	column_name: string,
	affinity:    Affinity,
	slot:        int,
	source_index: int,
	is_rowid:    bool,
}

Scope_Source :: struct {
	alias:      string,
	table:      ^Table_Def,
	slot_start: int,
	width:      int,
}

Query_Scope :: struct {
	cols:     [dynamic]Scope_Col,
	sources:  [dynamic]Scope_Source,
	width:    int,
	allocator: runtime.Allocator,
}

Eval_Ctx :: struct {
	stmt:         ^Stmt,
	allocator:    runtime.Allocator,
	scope:        ^Query_Scope,
	row:          []Mem,
	group_rows:   [][]Mem,
	group_active: bool,
	alias_names:  []string,
	alias_vals:   []Mem,
}

ctx_alloc_bytes :: proc(ctx: ^Eval_Ctx, data: []u8) -> ([]u8, Error) {
	if len(data) == 0 {
		return nil, .None
	}
	out, aerr := make([]u8, len(data), ctx.stmt.allocator)
	if aerr != nil {
		return nil, .Out_Of_Memory
	}
	copy(out, data)
	if _, perr := append(&ctx.stmt.temps, out); perr != nil {
		delete(out, ctx.stmt.allocator)
		return nil, .Out_Of_Memory
	}
	return out, .None
}

ctx_alloc_string :: proc(ctx: ^Eval_Ctx, s: string) -> (string, Error) {
	b, err := ctx_alloc_bytes(ctx, transmute([]u8)s)
	if err != .None {
		return "", err
	}
	return string(b), .None
}

@(private = "package", require_results)
_scope_resolve_col :: proc(
	ctx: ^Eval_Ctx,
	col: Column_Expr,
) -> (slot: int, err: Error) {
	if ctx.scope == nil || ctx.row == nil {
		return -1, .No_Such_Column
	}
	scope := ctx.scope
	is_rowid := catalog_eq_fold(col.name, "rowid") ||
		catalog_eq_fold(col.name, "_rowid_") || catalog_eq_fold(col.name, "oid")
	for c in scope.cols {
		if is_rowid {
			if !c.is_rowid {
				continue
			}
		} else {
			if c.is_rowid || !catalog_eq_fold(c.column_name, col.name) {
				continue
			}
		}
		if len(col.table) > 0 {
			if !catalog_eq_fold(c.table_alias, col.table) {
				continue
			}
		}
		if c.slot >= 0 && c.slot < len(ctx.row) {
			return c.slot, .None
		}
	}
	return -1, .No_Such_Column
}

@(require_results)
eval_expr :: proc(ctx: ^Eval_Ctx, id: Expr_Id) -> (Mem, Error) {
	if id == EXPR_NONE {
		return mem_null(), .None
	}
	expr := ast_expr(&ctx.stmt.ast, id)
	if expr == nil {
		return mem_null(), .Syntax_Error
	}
	switch expr.kind {
	case .Literal:
		lit, ok := expr.data.(Literal_Expr)
		if !ok { return mem_null(), .Syntax_Error }
		return eval_literal(ctx, lit)
	case .Column:
		col, ok := expr.data.(Column_Expr)
		if !ok { return mem_null(), .Syntax_Error }
		if slot, err := _scope_resolve_col(ctx, col); err == .None {
			m := ctx.row[slot]
			if len(col.table) == 0 && len(col.name) > 0 {
				for i in 0 ..< len(ctx.alias_names) {
					if catalog_eq_fold(ctx.alias_names[i], col.name) {
						return ctx.alias_vals[i], .None
					}
				}
			}
			return m, .None
		}
		for i in 0 ..< len(ctx.alias_names) {
			if catalog_eq_fold(ctx.alias_names[i], col.name) {
				if len(col.table) == 0 || catalog_eq_fold(ctx.alias_names[i], col.name) {
					return ctx.alias_vals[i], .None
				}
			}
		}
		return mem_null(), .No_Such_Column
	case .Param:
		slot := 0
		if int(id) >= 0 && int(id) < len(ctx.stmt.param_slots) {
			slot = ctx.stmt.param_slots[int(id)]
		}
		if slot < 1 || slot > len(ctx.stmt.bindings) {
			return mem_null(), .None
		}
		return ctx.stmt.bindings[slot - 1], .None
	case .Unary:
		u, ok := expr.data.(Unary_Expr)
		if !ok { return mem_null(), .Syntax_Error }
		return eval_unary(ctx, u)
	case .Binary:
		b, ok := expr.data.(Binary_Expr)
		if !ok { return mem_null(), .Syntax_Error }
		return eval_binary(ctx, b)
	case .Is:
		v, ok := expr.data.(Is_Expr)
		if !ok { return mem_null(), .Syntax_Error }
		return eval_is(ctx, v)
	case .In:
		v, ok := expr.data.(In_Expr)
		if !ok { return mem_null(), .Syntax_Error }
		return eval_in(ctx, v)
	case .Between:
		v, ok := expr.data.(Between_Expr)
		if !ok { return mem_null(), .Syntax_Error }
		return eval_between(ctx, v)
	case .Like:
		v, ok := expr.data.(Like_Expr)
		if !ok { return mem_null(), .Syntax_Error }
		return eval_like(ctx, v)
	case .Case:
		v, ok := expr.data.(Case_Expr)
		if !ok { return mem_null(), .Syntax_Error }
		return eval_case(ctx, v)
	case .Cast:
		v, ok := expr.data.(Cast_Expr)
		if !ok { return mem_null(), .Syntax_Error }
		m, err := eval_expr(ctx, v.operand)
		if err != .None { return mem_null(), err }
		return eval_cast(ctx, m, v.type_name)
	case .Call:
		v, ok := expr.data.(Call_Expr)
		if !ok { return mem_null(), .Syntax_Error }
		return eval_call(ctx, v)
	case .Row:
		v, ok := expr.data.(Row_Expr)
		if !ok { return mem_null(), .Syntax_Error }
		if v.count <= 0 { return mem_null(), .Syntax_Error }
		ids := ast_expr_ids(&ctx.stmt.ast, v.start, v.count)
		if len(ids) == 0 { return mem_null(), .Syntax_Error }
		return eval_expr(ctx, ids[0])
	case .Collate:
		v, ok := expr.data.(Collate_Expr)
		if !ok { return mem_null(), .Syntax_Error }
		return eval_expr(ctx, v.operand)
	case .Subquery, .Exists:
		return mem_null(), .Unsupported_Query
	}
	return mem_null(), .Syntax_Error
}

@(private = "package", require_results)
eval_literal :: proc(ctx: ^Eval_Ctx, lit: Literal_Expr) -> (Mem, Error) {
	switch lit.kind {
	case .Null:
		return mem_null(), .None
	case .Bool:
		return mem_int(1 if lit.bool_val else 0), .None
	case .Int:
		return mem_int(lit.int_val), .None
	case .Float:
		return mem_real(lit.float_val), .None
	case .String:
		b, err := ctx_alloc_bytes(ctx, transmute([]u8)lit.text)
		if err != .None { return mem_null(), err }
		return mem_text(b), .None
	case .Blob:
		out_len := len(lit.text) / 2
		out, aerr := make([]u8, out_len, ctx.stmt.allocator)
		if aerr != nil { return mem_null(), .Out_Of_Memory }
		for i in 0 ..< out_len {
			hi := _hex_val(lit.text[i * 2])
			lo := _hex_val(lit.text[i * 2 + 1])
			if hi < 0 || lo < 0 {
				delete(out, ctx.stmt.allocator)
				return mem_null(), .Syntax_Error
			}
			out[i] = u8((hi << 4) | lo)
		}
		if _, perr := append(&ctx.stmt.temps, out); perr != nil {
			delete(out, ctx.stmt.allocator)
			return mem_null(), .Out_Of_Memory
		}
		return mem_blob(out), .None
	}
	return mem_null(), .None
}

@(private = "package", require_results)
eval_unary :: proc(ctx: ^Eval_Ctx, u: Unary_Expr) -> (Mem, Error) {
	m, err := eval_expr(ctx, u.operand)
	if err != .None { return mem_null(), err }
	switch u.op {
	case .Neg:
		if m.kind == .Null { return mem_null(), .None }
		n, _ := _mem_try_numeric(m)
		if n.kind == .Int {
			if n.i == min(i64) { return mem_real(-f64(n.i)), .None }
			return mem_int(-n.i), .None
		}
		return mem_real(-mem_to_f64(n)), .None
	case .Pos:
		return m, .None
	case .Bit_Not:
		if m.kind == .Null { return mem_null(), .None }
		return mem_int(~mem_to_i64(m)), .None
	case .Not:
		t := mem_truth(m)
		if t < 0 { return mem_null(), .None }
		return mem_int(0 if t == 1 else 1), .None
	}
	return mem_null(), .Invalid_Argument
}

@(private = "package", require_results)
_comparison_mem :: proc(a, b: Mem, op: Binary_Op) -> (Mem, Error) {
	if a.kind == .Null || b.kind == .Null {
		return mem_null(), .None
	}
	cmp := mem_compare(a, b)
	ok := false
	#partial switch op {
	case .Eq: ok = cmp == 0
	case .Ne: ok = cmp != 0
	case .Lt: ok = cmp < 0
	case .Le: ok = cmp <= 0
	case .Gt: ok = cmp > 0
	case .Ge: ok = cmp >= 0
	}
	return mem_int(1 if ok else 0), .None
}

@(private = "package", require_results)
eval_binary :: proc(ctx: ^Eval_Ctx, b: Binary_Expr) -> (Mem, Error) {
	if b.op == .And || b.op == .Or {
		a, aerr := eval_expr(ctx, b.left)
		if aerr != .None { return mem_null(), aerr }
		at := mem_truth(a)
		if b.op == .And && at == 0 { return mem_int(0), .None }
		if b.op == .Or && at == 1 { return mem_int(1), .None }
		right, rerr := eval_expr(ctx, b.right)
		if rerr != .None { return mem_null(), rerr }
		rt := mem_truth(right)
		if b.op == .And {
			if rt == 0 { return mem_int(0), .None }
			if at == 1 && rt == 1 { return mem_int(1), .None }
			return mem_null(), .None
		}
		if rt == 1 { return mem_int(1), .None }
		if at == 0 && rt == 0 { return mem_int(0), .None }
		return mem_null(), .None
	}
	a, aerr := eval_expr(ctx, b.left)
	if aerr != .None { return mem_null(), aerr }
	r, rerr := eval_expr(ctx, b.right)
	if rerr != .None { return mem_null(), rerr }
	switch b.op {
	case .Eq, .Ne, .Lt, .Le, .Gt, .Ge:
		return _comparison_mem(a, r, b.op)
	case .Add:
		return mem_add(a, r)
	case .Sub:
		return mem_sub(a, r)
	case .Mul:
		return mem_mul(a, r)
	case .Div:
		return mem_div(a, r)
	case .Mod:
		return mem_mod(a, r)
	case .Concat:
		if a.kind == .Null || r.kind == .Null { return mem_null(), .None }
		ba, ba_err := _mem_to_text_bytes(ctx, a)
		if ba_err != .None { return mem_null(), ba_err }
		bb, bb_err := _mem_to_text_bytes(ctx, r)
		if bb_err != .None { return mem_null(), bb_err }
		joined := make([]u8, len(ba) + len(bb), ctx.stmt.allocator)
		if joined == nil { return mem_null(), .Out_Of_Memory }
		copy(joined, ba)
		copy(joined[len(ba):], bb)
		if _, perr := append(&ctx.stmt.temps, joined); perr != nil {
			delete(joined, ctx.stmt.allocator)
			return mem_null(), .Out_Of_Memory
		}
		return mem_text(joined), .None
	case .Bit_And:
		if a.kind == .Null || r.kind == .Null { return mem_null(), .None }
		return mem_int(mem_to_i64(a) & mem_to_i64(r)), .None
	case .Bit_Or:
		if a.kind == .Null || r.kind == .Null { return mem_null(), .None }
		return mem_int(mem_to_i64(a) | mem_to_i64(r)), .None
	case .Shift_Left:
		if a.kind == .Null || r.kind == .Null { return mem_null(), .None }
		sh := mem_to_i64(r)
		if sh >= 64 { return mem_int(0), .None }
		if sh < 0 { return mem_int(mem_to_i64(a) >> uint(-sh)), .None }
		return mem_int(mem_to_i64(a) << uint(sh)), .None
	case .Shift_Right:
		if a.kind == .Null || r.kind == .Null { return mem_null(), .None }
		sh := mem_to_i64(r)
		if sh >= 64 { return mem_int(0), .None }
		if sh < 0 { return mem_int(mem_to_i64(a) << uint(-sh)), .None }
		return mem_int(mem_to_i64(a) >> uint(sh)), .None
	case .And, .Or, .Arrow, .Arrow_Arrow:
		return mem_null(), .None
	}
	return mem_null(), .Invalid_Argument
}

@(private = "package", require_results)
_mem_to_text_bytes :: proc(ctx: ^Eval_Ctx, m: Mem) -> ([]u8, Error) {
	if m.kind == .Text || m.kind == .Blob {
		return m.bytes, .None
	}
	if m.kind == .Null {
		return nil, .None
	}
	buf: [64]u8
	s, _ := mem_text_buffer(m, buf[:])
	return ctx_alloc_bytes(ctx, transmute([]u8)s)
}

@(private = "package", require_results)
eval_is :: proc(ctx: ^Eval_Ctx, v: Is_Expr) -> (Mem, Error) {
	a, aerr := eval_expr(ctx, v.operand)
	if aerr != .None { return mem_null(), aerr }
	eq := false
	if v.rhs == EXPR_NONE {
		eq = a.kind == .Null
	} else {
		b, berr := eval_expr(ctx, v.rhs)
		if berr != .None { return mem_null(), berr }
		if a.kind == .Null || b.kind == .Null {
			eq = a.kind == .Null && b.kind == .Null
		} else {
			eq = mem_compare(a, b) == 0
		}
	}
	if v.negated { eq = !eq }
	return mem_int(1 if eq else 0), .None
}

@(private = "package", require_results)
eval_in :: proc(ctx: ^Eval_Ctx, v: In_Expr) -> (Mem, Error) {
	a, aerr := eval_expr(ctx, v.operand)
	if aerr != .None { return mem_null(), aerr }
	if !v.has_list {
		return mem_null(), .Unsupported_Query
	}
	ids := ast_expr_ids(&ctx.stmt.ast, v.list_start, v.list_count)
	if len(ids) == 0 {
		return mem_int(1 if v.negated else 0), .None
	}
	if a.kind == .Null {
		return mem_null(), .None
	}
	saw_null := false
	for id in ids {
		m, err := eval_expr(ctx, id)
		if err != .None { return mem_null(), err }
		if m.kind == .Null {
			saw_null = true
			continue
		}
		if mem_compare(a, m) == 0 {
			return mem_int(0 if v.negated else 1), .None
		}
	}
	if saw_null {
		return mem_null(), .None
	}
	return mem_int(1 if v.negated else 0), .None
}

@(private = "package", require_results)
eval_between :: proc(ctx: ^Eval_Ctx, v: Between_Expr) -> (Mem, Error) {
	a, aerr := eval_expr(ctx, v.operand)
	if aerr != .None { return mem_null(), aerr }
	lo, lerr := eval_expr(ctx, v.low)
	if lerr != .None { return mem_null(), lerr }
	hi, herr := eval_expr(ctx, v.high)
	if herr != .None { return mem_null(), herr }
	if a.kind == .Null || lo.kind == .Null || hi.kind == .Null {
		return mem_null(), .None
	}
	ok := mem_compare(a, lo) >= 0 && mem_compare(a, hi) <= 0
	if v.negated { ok = !ok }
	return mem_int(1 if ok else 0), .None
}

@(private = "package", require_results)
eval_like :: proc(ctx: ^Eval_Ctx, v: Like_Expr) -> (Mem, Error) {
	a, aerr := eval_expr(ctx, v.operand)
	if aerr != .None { return mem_null(), aerr }
	p, perr := eval_expr(ctx, v.pattern)
	if perr != .None { return mem_null(), perr }
	if a.kind == .Null || p.kind == .Null {
		return mem_null(), .None
	}
	esc: u8 = 0
	has_esc := false
	if v.escape != EXPR_NONE {
		e, eerr := eval_expr(ctx, v.escape)
		if eerr != .None { return mem_null(), eerr }
		b := e.bytes
		if len(b) > 0 {
			esc = b[0]
			has_esc = true
		}
	}
	value, verr := _mem_to_text_bytes(ctx, a)
	if verr != .None { return mem_null(), verr }
	pat, p2err := _mem_to_text_bytes(ctx, p)
	if p2err != .None { return mem_null(), p2err }
	ok := false
	if v.op == .Glob {
		ok = _glob_match(value, pat)
	} else {
		ok = _like_match(value, pat, esc, has_esc)
	}
	if v.negated { ok = !ok }
	return mem_int(1 if ok else 0), .None
}

@(private = "package", require_results)
eval_case :: proc(ctx: ^Eval_Ctx, v: Case_Expr) -> (Mem, Error) {
	base := mem_null()
	if v.base != EXPR_NONE {
		b, berr := eval_expr(ctx, v.base)
		if berr != .None { return mem_null(), berr }
		base = b
	}
	ids := ast_expr_ids(&ctx.stmt.ast, v.when_start, v.when_count * 2)
	for i := 0; i + 1 < len(ids); i += 2 {
		cond, cerr := eval_expr(ctx, ids[i])
		if cerr != .None { return mem_null(), cerr }
		match := false
		if v.base != EXPR_NONE {
			if base.kind != .Null && cond.kind != .Null && mem_compare(base, cond) == 0 {
				match = true
			}
		} else {
			match = mem_truth(cond) == 1
		}
		if match {
			return eval_expr(ctx, ids[i + 1])
		}
	}
	if v.else_expr != EXPR_NONE {
		return eval_expr(ctx, v.else_expr)
	}
	return mem_null(), .None
}
