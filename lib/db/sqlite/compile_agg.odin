// Aggregate analysis for SELECT result, HAVING and ORDER BY expressions.
package sqlite

@(private, require_results)
agg_call_info :: proc(
	ctx: ^Compile_Ctx,
	id: Expr_Id,
	call: Call_Expr,
) -> (kind: Agg_Kind, arg_expr: Expr_Id, is_agg: bool, err: Error) {
	if call.filter != EXPR_NONE || call.over_index >= 0 {
		return .Count, EXPR_NONE, false, .Unsupported_Query
	}
	if call.star {
		if catalog_eq_fold(call.name, "count") && !call.distinct_mode {
			return .Count_Star, EXPR_NONE, true, .None
		}
		return .Count, EXPR_NONE, false, .Unsupported_Query
	}
	args := ast_expr_ids(ctx.ast, call.arg_start, call.arg_count)
	is_count := catalog_eq_fold(call.name, "count")
	is_sum := catalog_eq_fold(call.name, "sum")
	is_total := catalog_eq_fold(call.name, "total")
	is_avg := catalog_eq_fold(call.name, "avg")
	is_min := catalog_eq_fold(call.name, "min")
	is_max := catalog_eq_fold(call.name, "max")
	if is_min || is_max {
		if call.arg_count == 0 {
			return .Min, EXPR_NONE, false, .Unsupported_Query
		}
		if call.arg_count >= 2 {
			return .Min, EXPR_NONE, false, .None
		}
	}
	if !is_count && !is_sum && !is_total && !is_avg && !is_min && !is_max {
		return .Count, EXPR_NONE, false, .None
	}
	if call.arg_count != 1 || len(args) != 1 {
		return .Count, EXPR_NONE, false, .Unsupported_Query
	}
	if is_count {
		return .Count, args[0], true, .None
	}
	if is_sum {
		return .Sum, args[0], true, .None
	}
	if is_total {
		return .Total, args[0], true, .None
	}
	if is_avg {
		return .Avg, args[0], true, .None
	}
	if is_min {
		return .Min, args[0], true, .None
	}
	return .Max, args[0], true, .None
}

@(private, require_results)
collect_aggs_call :: proc(ctx: ^Compile_Ctx, id: Expr_Id, expr: ^Expr, in_arg: bool) -> Error {
	call, ok := expr.data.(Call_Expr)
	if !ok {
		return .Invalid_Argument
	}
	kind, arg_expr, is_agg, ierr := agg_call_info(ctx, id, call)
	if ierr != .None {
		return ierr
	}
	if is_agg {
		if in_arg {
			return .Unsupported_Query
		}
		if ctx.agg_by_expr[int(id)] > 0 {
			return .None
		}
		info := Agg_Info{
			expr = id,
			kind = kind,
			dedup = call.distinct_mode,
			arg_expr = arg_expr,
		}
		if _, aerr := append(&ctx.aggs, info); aerr != nil {
			return .Out_Of_Memory
		}
		ctx.agg_by_expr[int(id)] = i32(len(ctx.aggs))
		if _, serr := program_add_agg_spec(ctx.prog, Agg_Spec{kind = kind, dedup = call.distinct_mode}); serr != .None {
			return serr
		}
		return collect_aggs_expr(ctx, arg_expr, true)
	}
	for a in ast_expr_ids(ctx.ast, call.arg_start, call.arg_count) {
		if err := collect_aggs_expr(ctx, a, in_arg); err != .None {
			return err
		}
	}
	return .None
}

@(private, require_results)
collect_aggs_expr :: proc(ctx: ^Compile_Ctx, id: Expr_Id, in_arg: bool) -> Error {
	if id == EXPR_NONE {
		return .None
	}
	expr := ast_expr(ctx.ast, id)
	if expr == nil {
		return .Invalid_Argument
	}
	switch expr.kind {
	case .Literal, .Column, .Param:
		return .None
	case .Unary:
		u, ok := expr.data.(Unary_Expr)
		if !ok { return .Invalid_Argument }
		return collect_aggs_expr(ctx, u.operand, in_arg)
	case .Binary:
		b, ok := expr.data.(Binary_Expr)
		if !ok { return .Invalid_Argument }
		if err := collect_aggs_expr(ctx, b.left, in_arg); err != .None { return err }
		return collect_aggs_expr(ctx, b.right, in_arg)
	case .Is:
		i, ok := expr.data.(Is_Expr)
		if !ok { return .Invalid_Argument }
		if err := collect_aggs_expr(ctx, i.operand, in_arg); err != .None { return err }
		return collect_aggs_expr(ctx, i.rhs, in_arg)
	case .In:
		i, ok := expr.data.(In_Expr)
		if !ok { return .Invalid_Argument }
		if i.subquery != STMT_NONE || len(i.table_name) > 0 {
			return .Unsupported_Query
		}
		if err := collect_aggs_expr(ctx, i.operand, in_arg); err != .None { return err }
		ids := ast_expr_ids(ctx.ast, i.list_start, i.list_count)
		for e in ids {
			if err := collect_aggs_expr(ctx, e, in_arg); err != .None { return err }
		}
		return .None
	case .Between:
		b, ok := expr.data.(Between_Expr)
		if !ok { return .Invalid_Argument }
		if err := collect_aggs_expr(ctx, b.operand, in_arg); err != .None { return err }
		if err := collect_aggs_expr(ctx, b.low, in_arg); err != .None { return err }
		return collect_aggs_expr(ctx, b.high, in_arg)
	case .Like:
		l, ok := expr.data.(Like_Expr)
		if !ok { return .Invalid_Argument }
		if err := collect_aggs_expr(ctx, l.operand, in_arg); err != .None { return err }
		if err := collect_aggs_expr(ctx, l.pattern, in_arg); err != .None { return err }
		return collect_aggs_expr(ctx, l.escape, in_arg)
	case .Case:
		ce, ok := expr.data.(Case_Expr)
		if !ok { return .Invalid_Argument }
		if err := collect_aggs_expr(ctx, ce.base, in_arg); err != .None { return err }
		pairs := ast_expr_ids(ctx.ast, ce.when_start, ce.when_count * 2)
		for p in pairs {
			if err := collect_aggs_expr(ctx, p, in_arg); err != .None { return err }
		}
		return collect_aggs_expr(ctx, ce.else_expr, in_arg)
	case .Cast:
		ce, ok := expr.data.(Cast_Expr)
		if !ok { return .Invalid_Argument }
		return collect_aggs_expr(ctx, ce.operand, in_arg)
	case .Collate:
		ce, ok := expr.data.(Collate_Expr)
		if !ok { return .Invalid_Argument }
		return collect_aggs_expr(ctx, ce.operand, in_arg)
	case .Row:
		row, ok := expr.data.(Row_Expr)
		if !ok { return .Invalid_Argument }
		ids := ast_expr_ids(ctx.ast, row.start, row.count)
		for e in ids {
			if err := collect_aggs_expr(ctx, e, in_arg); err != .None { return err }
		}
		return .None
	case .Call:
		return collect_aggs_call(ctx, id, expr, in_arg)
	case .Subquery, .Exists:
		return .Unsupported_Query
	}
	return .None
}

@(private, require_results)
reject_agg_expr :: proc(ctx: ^Compile_Ctx, id: Expr_Id) -> Error {
	if id == EXPR_NONE {
		return .None
	}
	expr := ast_expr(ctx.ast, id)
	if expr == nil {
		return .Invalid_Argument
	}
	switch expr.kind {
	case .Literal, .Column, .Param:
		return .None
	case .Unary:
		u, ok := expr.data.(Unary_Expr)
		if !ok { return .Invalid_Argument }
		return reject_agg_expr(ctx, u.operand)
	case .Binary:
		b, ok := expr.data.(Binary_Expr)
		if !ok { return .Invalid_Argument }
		if err := reject_agg_expr(ctx, b.left); err != .None { return err }
		return reject_agg_expr(ctx, b.right)
	case .Is:
		i, ok := expr.data.(Is_Expr)
		if !ok { return .Invalid_Argument }
		if err := reject_agg_expr(ctx, i.operand); err != .None { return err }
		return reject_agg_expr(ctx, i.rhs)
	case .In:
		i, ok := expr.data.(In_Expr)
		if !ok { return .Invalid_Argument }
		if i.subquery != STMT_NONE || len(i.table_name) > 0 {
			return .Unsupported_Query
		}
		if err := reject_agg_expr(ctx, i.operand); err != .None { return err }
		for e in ast_expr_ids(ctx.ast, i.list_start, i.list_count) {
			if err := reject_agg_expr(ctx, e); err != .None { return err }
		}
		return .None
	case .Between:
		b, ok := expr.data.(Between_Expr)
		if !ok { return .Invalid_Argument }
		if err := reject_agg_expr(ctx, b.operand); err != .None { return err }
		if err := reject_agg_expr(ctx, b.low); err != .None { return err }
		return reject_agg_expr(ctx, b.high)
	case .Like:
		l, ok := expr.data.(Like_Expr)
		if !ok { return .Invalid_Argument }
		if err := reject_agg_expr(ctx, l.operand); err != .None { return err }
		if err := reject_agg_expr(ctx, l.pattern); err != .None { return err }
		return reject_agg_expr(ctx, l.escape)
	case .Case:
		ce, ok := expr.data.(Case_Expr)
		if !ok { return .Invalid_Argument }
		if err := reject_agg_expr(ctx, ce.base); err != .None { return err }
		for p in ast_expr_ids(ctx.ast, ce.when_start, ce.when_count * 2) {
			if err := reject_agg_expr(ctx, p); err != .None { return err }
		}
		return reject_agg_expr(ctx, ce.else_expr)
	case .Cast:
		ce, ok := expr.data.(Cast_Expr)
		if !ok { return .Invalid_Argument }
		return reject_agg_expr(ctx, ce.operand)
	case .Collate:
		ce, ok := expr.data.(Collate_Expr)
		if !ok { return .Invalid_Argument }
		return reject_agg_expr(ctx, ce.operand)
	case .Row:
		row, ok := expr.data.(Row_Expr)
		if !ok { return .Invalid_Argument }
		for e in ast_expr_ids(ctx.ast, row.start, row.count) {
			if err := reject_agg_expr(ctx, e); err != .None { return err }
		}
		return .None
	case .Call:
		call, ok := expr.data.(Call_Expr)
		if !ok { return .Invalid_Argument }
		_, _, is_agg, ierr := agg_call_info(ctx, id, call)
		if ierr != .None { return ierr }
		if is_agg {
			return .Unsupported_Query
		}
		for a in ast_expr_ids(ctx.ast, call.arg_start, call.arg_count) {
			if err := reject_agg_expr(ctx, a); err != .None { return err }
		}
		return .None
	case .Subquery, .Exists:
		return .Unsupported_Query
	}
	return .None
}

@(private, require_results)
analyze_select :: proc(ctx: ^Compile_Ctx) -> Error {
	sel := ctx.sel
	slots, aerr := make([]i32, len(ctx.ast.exprs), ctx.allocator)
	if aerr != nil {
		return .Out_Of_Memory
	}
	ctx.agg_by_expr = slots
	for &item in ctx.result_items {
		if !item.is_star_col {
			if err := collect_aggs_expr(ctx, item.expr, false); err != .None {
				return err
			}
		}
	}
	if err := collect_aggs_expr(ctx, sel.having, false); err != .None {
		return err
	}
	for j in 0 ..< sel.order_count {
		term := ctx.ast.order_terms[sel.order_start + j]
		if err := collect_aggs_expr(ctx, term.expr, false); err != .None {
			return err
		}
	}
	if err := reject_agg_expr(ctx, sel.where_expr); err != .None {
		return err
	}
	groups := ast_expr_ids(ctx.ast, sel.group_start, sel.group_count)
	if len(groups) != sel.group_count {
		return .Invalid_Argument
	}
	for g in groups {
		if err := reject_agg_expr(ctx, g); err != .None {
			return err
		}
	}
	for i in 0 ..< len(ctx.from) {
		if ctx.from[i].on_expr != EXPR_NONE {
			if err := reject_agg_expr(ctx, ctx.from[i].on_expr); err != .None {
				return err
			}
		}
	}
	ctx.group_exprs = groups
	ctx.prog.agg_count = len(ctx.prog.agg_specs)
	return .None
}

