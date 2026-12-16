// Expression helpers: IS, IN, BETWEEN, LIKE, joins, results and ORDER BY.
package sqlite

@(private, require_results)
compile_is_expr :: proc(ctx: ^Compile_Ctx, expr: ^Expr, dest: i32) -> Error {
	ie, ok := expr.data.(Is_Expr)
	if !ok {
		return .Invalid_Argument
	}
	tmp := alloc_reg(ctx)
	if err := compile_expr(ctx, ie.operand, tmp); err != .None {
		return err
	}
	if ie.rhs == EXPR_NONE {
		op: Opcode = .Is_Null
		if ie.negated {
			op = .Not_Null
		}
		emit(ctx, Instruction{op = op, p1 = dest, p2 = tmp})
		return .None
	}
	right := alloc_reg(ctx)
	if err := compile_expr(ctx, ie.rhs, right); err != .None {
		return err
	}
	apply_compare_affinity(ctx, ie.operand, tmp, ie.rhs, right)
	left_null := alloc_reg(ctx)
	right_null := alloc_reg(ctx)
	both_null := alloc_reg(ctx)
	left_nn := alloc_reg(ctx)
	right_nn := alloc_reg(ctx)
	both_nn := alloc_reg(ctx)
	eq_reg := alloc_reg(ctx)
	eq_and := alloc_reg(ctx)
	result := alloc_reg(ctx)
	emit(ctx, Instruction{op = .Is_Null, p1 = left_null, p2 = tmp})
	emit(ctx, Instruction{op = .Is_Null, p1 = right_null, p2 = right})
	emit(ctx, Instruction{op = .And, p1 = both_null, p2 = left_null, p3 = right_null})
	emit(ctx, Instruction{op = .Not_Null, p1 = left_nn, p2 = tmp})
	emit(ctx, Instruction{op = .Not_Null, p1 = right_nn, p2 = right})
	emit(ctx, Instruction{op = .And, p1 = both_nn, p2 = left_nn, p3 = right_nn})
	emit(ctx, Instruction{op = .Eq, p1 = eq_reg, p2 = tmp, p3 = right})
	emit(ctx, Instruction{op = .And, p1 = eq_and, p2 = both_nn, p3 = eq_reg})
	emit(ctx, Instruction{op = .Or, p1 = result, p2 = both_null, p3 = eq_and})
	if ie.negated {
		emit(ctx, Instruction{op = .Not, p1 = result, p2 = result})
	}
	emit(ctx, Instruction{op = .Copy, p1 = dest, p2 = result})
	return .None
}

@(private, require_results)
compile_in_expr :: proc(ctx: ^Compile_Ctx, expr: ^Expr, dest: i32) -> Error {
	ie, ok := expr.data.(In_Expr)
	if !ok {
		return .Invalid_Argument
	}
	if ie.subquery != STMT_NONE || len(ie.table_name) > 0 {
		return .Unsupported_Query
	}
	if !ie.has_list || ie.list_count == 0 {
		emit(ctx, Instruction{op = .Integer, p1 = dest, p4 = i64(0)})
		if ie.negated {
			emit(ctx, Instruction{op = .Not, p1 = dest, p2 = dest})
		}
		return .None
	}
	operand := alloc_reg(ctx)
	if err := compile_expr(ctx, ie.operand, operand); err != .None {
		return err
	}
	result := alloc_reg(ctx)
	emit(ctx, Instruction{op = .Integer, p1 = result, p4 = i64(0)})
	ids := ast_expr_ids(ctx.ast, ie.list_start, ie.list_count)
	if len(ids) != ie.list_count {
		return .Invalid_Argument
	}
	for i in 0 ..< ie.list_count {
		elem := alloc_reg(ctx)
		if err := compile_expr(ctx, ids[i], elem); err != .None {
			return err
		}
		apply_compare_affinity(ctx, ie.operand, operand, ids[i], elem)
		target := alloc_reg(ctx)
		emit(ctx, Instruction{op = .Eq, p1 = target, p2 = operand, p3 = elem})
		emit(ctx, Instruction{op = .Or, p1 = result, p2 = result, p3 = target})
	}
	if ie.negated {
		emit(ctx, Instruction{op = .Not, p1 = result, p2 = result})
	}
	emit(ctx, Instruction{op = .Copy, p1 = dest, p2 = result})
	return .None
}

@(private, require_results)
compile_between_expr :: proc(ctx: ^Compile_Ctx, expr: ^Expr, dest: i32) -> Error {
	be, ok := expr.data.(Between_Expr)
	if !ok {
		return .Invalid_Argument
	}
	operand := alloc_reg(ctx)
	low := alloc_reg(ctx)
	high := alloc_reg(ctx)
	if err := compile_expr(ctx, be.operand, operand); err != .None {
		return err
	}
	if err := compile_expr(ctx, be.low, low); err != .None {
		return err
	}
	if err := compile_expr(ctx, be.high, high); err != .None {
		return err
	}
	apply_compare_affinity(ctx, be.operand, operand, be.low, low)
	apply_compare_affinity(ctx, be.operand, operand, be.high, high)
	ge := alloc_reg(ctx)
	le := alloc_reg(ctx)
	emit(ctx, Instruction{op = .Ge, p1 = ge, p2 = operand, p3 = low})
	emit(ctx, Instruction{op = .Le, p1 = le, p2 = operand, p3 = high})
	emit(ctx, Instruction{op = .And, p1 = dest, p2 = ge, p3 = le})
	if be.negated {
		emit(ctx, Instruction{op = .Not, p1 = dest, p2 = dest})
	}
	return .None
}

@(private, require_results)
compile_like_expr :: proc(ctx: ^Compile_Ctx, expr: ^Expr, dest: i32) -> Error {
	le, ok := expr.data.(Like_Expr)
	if !ok {
		return .Invalid_Argument
	}
	if le.op != .Like && le.op != .Glob {
		return .Unsupported_Query
	}
	operand := alloc_reg(ctx)
	pattern := alloc_reg(ctx)
	if err := compile_expr(ctx, le.operand, operand); err != .None {
		return err
	}
	if err := compile_expr(ctx, le.pattern, pattern); err != .None {
		return err
	}
	escape_reg: i32 = -1
	if le.escape != EXPR_NONE {
		escape_reg = alloc_reg(ctx)
		if err := compile_expr(ctx, le.escape, escape_reg); err != .None {
			return err
		}
	}
	op: Opcode = .Like
	if le.op == .Glob {
		op = .Glob
	}
	p5: u16 = 0
	if escape_reg >= 0 {
		p5 = u16(escape_reg + 1)
	}
	emit(ctx, Instruction{
		op = op,
		p1 = dest,
		p2 = operand,
		p3 = pattern,
		p5 = p5,
	})
	if le.negated {
		emit(ctx, Instruction{op = .Not, p1 = dest, p2 = dest})
	}
	return .None
}

@(private, require_results)
emit_using_pair :: proc(
	ctx: ^Compile_Ctx,
	level: int,
	name: string,
	acc: i32,
	have_acc: ^bool,
) -> Error {
	left_item := -1
	left_col := -1
	for i in 0 ..< level {
		table := ctx.from[i].table
		for c in 0 ..< len(table.columns) {
			if catalog_eq_fold(table.columns[c].name, name) {
				left_item = i
				left_col = c
				break
			}
		}
		if left_item >= 0 {
			break
		}
	}
	right_col := -1
	right_table := ctx.from[level].table
	for c in 0 ..< len(right_table.columns) {
		if catalog_eq_fold(right_table.columns[c].name, name) {
			right_col = c
			break
		}
	}
	if left_item < 0 || right_col < 0 {
		return .No_Such_Column
	}
	temp := alloc_reg(ctx)
	emit(ctx, Instruction{
		op = .Eq,
		p1 = temp,
		p2 = ctx.from[left_item].col_base + i32(left_col),
		p3 = ctx.from[level].col_base + i32(right_col),
	})
	if !have_acc^ {
		emit(ctx, Instruction{op = .Copy, p1 = acc, p2 = temp})
		have_acc^ = true
	} else {
		emit(ctx, Instruction{op = .And, p1 = acc, p2 = acc, p3 = temp})
	}
	return .None
}

@(private, require_results)
compile_join_condition :: proc(ctx: ^Compile_Ctx, level: int, dest: i32) -> Error {
	plan := &ctx.from[level]
	item := plan.item
	if item.on_expr != EXPR_NONE {
		return compile_expr(ctx, item.on_expr, dest)
	}
	have := false
	if item.using_count > 0 {
		for i in 0 ..< item.using_count {
			idx := item.using_start + i
			if idx < 0 || idx >= len(ctx.ast.names) {
				return .Invalid_Argument
			}
			if err := emit_using_pair(ctx, level, ctx.ast.names[idx], dest, &have); err != .None {
				return err
			}
		}
	}
	if item.natural {
		table := ctx.from[level].table
		for col in table.columns {
			if join_using_has(ctx, level, col.name) {
				if err := emit_using_pair(ctx, level, col.name, dest, &have); err != .None {
					return err
				}
			}
		}
	}
	if !have {
		emit(ctx, Instruction{op = .Integer, p1 = dest, p4 = i64(1)})
	}
	return .None
}

@(private, require_results)
compile_result_row :: proc(ctx: ^Compile_Ctx) -> Error {
	for i in 0 ..< len(ctx.result_items) {
		dest := ctx.result_reg_start + i32(i)
		item := &ctx.result_items[i]
		if item.is_star_col {
			if err := compile_star_col(ctx, int(item.star_item), int(item.star_col), dest); err != .None {
				return err
			}
		} else {
			if err := compile_expr(ctx, item.expr, dest); err != .None {
				return err
			}
		}
	}
	return .None
}

@(private, require_results)
resolve_order_result_index :: proc(ctx: ^Compile_Ctx, id: Expr_Id) -> int {
	expr := ast_expr(ctx.ast, id)
	if expr == nil {
		return -1
	}
	if expr.kind == .Literal {
		lit, ok := expr.data.(Literal_Expr)
		if ok && lit.kind == .Int && lit.int_val >= 1 &&
			lit.int_val <= i64(len(ctx.result_items)) {
			return int(lit.int_val - 1)
		}
	}
	if expr.kind == .Column {
		col, ok := expr.data.(Column_Expr)
		if ok && len(col.table) == 0 {
			for i in 0 ..< len(ctx.result_items) {
				alias := ctx.result_items[i].alias
				if len(alias) > 0 && catalog_eq_fold(alias, col.name) {
					return i
				}
			}
		}
	}
	return -1
}

@(private, require_results)
compile_order_keys :: proc(ctx: ^Compile_Ctx) -> Error {
	sel := ctx.sel
	for j in 0 ..< sel.order_count {
		term := ctx.ast.order_terms[sel.order_start + j]
		dest := ctx.order_reg_start + i32(j)
		result_idx := resolve_order_result_index(ctx, term.expr)
		if result_idx >= 0 {
			emit(ctx, Instruction{
				op = .Copy,
				p1 = dest,
				p2 = ctx.result_reg_start + i32(result_idx),
			})
			continue
		}
		if err := compile_expr(ctx, term.expr, dest); err != .None {
			return err
		}
	}
	return .None
}
