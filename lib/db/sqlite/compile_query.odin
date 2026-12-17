// SELECT compiler orchestration: grouping, sorting, LIMIT and bytecode emit.
package sqlite

@(private, require_results)
make_order_dirs :: proc(ctx: ^Compile_Ctx, count: int) -> ([]u8, Error) {
	dirs, err := program_alloc_bytes(ctx.prog, count, true)
	if err != .None {
		return nil, err
	}
	sel := ctx.sel
	for j in 0 ..< count {
		term := ctx.ast.order_terms[sel.order_start + j]
		flags: u8 = 0
		if term.desc {
			flags |= 1
		}
		if term.nulls == .First {
			flags |= 2
		} else if term.nulls == .Last {
			flags |= 4
		}
		dirs[j] = flags
	}
	return dirs, .None
}

@(private, require_results)
build_output_plan :: proc(ctx: ^Compile_Ctx) -> Error {
	sel := ctx.sel
	has_order := ctx.order_count > 0
	has_distinct := sel.distinct_mode == .Distinct
	if !has_order && !has_distinct {
		ctx.output_plan.mode = .Direct
		return .None
	}
	if has_distinct && !has_order {
		dirs, derr := program_alloc_bytes(ctx.prog, int(ctx.result_count), true)
		if derr != .None { return derr }
		spec := Sort_Spec{
			key_start = ctx.result_reg_start,
			key_count = ctx.result_count,
			data_start = ctx.result_reg_start,
			data_count = ctx.result_count,
			dedup = true,
			dirs = dirs,
		}
		spec_idx, serr := program_add_sort_spec(ctx.prog, spec)
		if serr != .None { return serr }
		ctx.output_plan = Output_Plan{
			mode = .Distinct,
			sorter_a = ctx.next_sorter,
			spec_a = spec_idx,
		}
		ctx.next_sorter += 1
		return .None
	}
	order_dirs, oerr := make_order_dirs(ctx, int(ctx.order_count))
	if oerr != .None { return oerr }
	if !has_distinct {
		spec := Sort_Spec{
			key_start = ctx.order_reg_start,
			key_count = ctx.order_count,
			data_start = ctx.result_reg_start,
			data_count = ctx.result_count,
			dirs = order_dirs,
		}
		spec_idx, serr := program_add_sort_spec(ctx.prog, spec)
		if serr != .None { return serr }
		ctx.output_plan = Output_Plan{
			mode = .Sort,
			sorter_a = ctx.next_sorter,
			spec_a = spec_idx,
		}
		ctx.next_sorter += 1
		return .None
	}
	distinct_dirs, derr := program_alloc_bytes(ctx.prog, int(ctx.result_count), true)
	if derr != .None { return derr }
	spec_a := Sort_Spec{
		key_start = ctx.result_reg_start,
		key_count = ctx.result_count,
		data_start = ctx.result_reg_start,
		data_count = ctx.result_count + ctx.order_count,
		dedup = true,
		dirs = distinct_dirs,
	}
	spec_b := Sort_Spec{
		key_start = ctx.order_reg_start,
		key_count = ctx.order_count,
		data_start = ctx.result_reg_start,
		data_count = ctx.result_count,
		dirs = order_dirs,
	}
	idx_a, err_a := program_add_sort_spec(ctx.prog, spec_a)
	if err_a != .None { return err_a }
	idx_b, err_b := program_add_sort_spec(ctx.prog, spec_b)
	if err_b != .None { return err_b }
	ctx.output_plan = Output_Plan{
		mode = .Distinct_Then_Sort,
		sorter_a = ctx.next_sorter,
		sorter_b = ctx.next_sorter + 1,
		spec_a = idx_a,
		spec_b = idx_b,
	}
	ctx.next_sorter += 2
	return .None
}

@(private, require_results)
build_group_sorter :: proc(ctx: ^Compile_Ctx) -> Error {
	sel := ctx.sel
	dirs, derr := program_alloc_bytes(ctx.prog, sel.group_count, true)
	if derr != .None { return derr }
	spec := Sort_Spec{
		key_start = ctx.group_key_start,
		key_count = i32(sel.group_count),
		data_start = ctx.group_key_start,
		data_count = i32(sel.group_count + len(ctx.aggs)),
		dirs = dirs,
	}
	spec_idx, serr := program_add_sort_spec(ctx.prog, spec)
	if serr != .None { return serr }
	ctx.input_sorter = ctx.next_sorter
	ctx.input_sort_spec = spec_idx
	ctx.next_sorter += 1
	return .None
}

@(private)
emit_open_sorter :: proc(ctx: ^Compile_Ctx, slot: i32, spec_idx: i32) {
	emit(ctx, Instruction{
		op = .Sorter_Open,
		p1 = slot,
		p4 = i64(spec_idx),
	})
}

@(private)
emit_load_cursor :: proc(ctx: ^Compile_Ctx, plan: ^From_Plan) {
	for c in 0 ..< len(plan.table.columns) {
		if plan.table.columns[c].ipk {
			emit(ctx, Instruction{
				op = .Rowid,
				p1 = plan.col_base + i32(c),
				p2 = plan.cursor,
			})
		} else {
			emit(ctx, Instruction{
				op = .Column,
				p1 = plan.col_base + i32(c),
				p2 = plan.cursor,
				p3 = i32(c),
				p5 = u16(plan.table.columns[c].affinity),
			})
		}
	}
	emit(ctx, Instruction{op = .Rowid, p1 = plan.rowid_reg, p2 = plan.cursor})
}

@(private)
emit_null_cursor :: proc(ctx: ^Compile_Ctx, plan: ^From_Plan) {
	for c in 0 ..< len(plan.table.columns) {
		emit(ctx, Instruction{op = .Null, p1 = plan.col_base + i32(c)})
	}
	emit(ctx, Instruction{op = .Null, p1 = plan.rowid_reg})
}

@(private)
emit_limit_result :: proc(ctx: ^Compile_Ctx, skip_label: i32) {
	off_cmp := alloc_reg(ctx)
	emit(ctx, Instruction{op = .Gt, p1 = off_cmp, p2 = ctx.offset_reg, p3 = ctx.zero_reg})
	no_off := new_label(ctx)
	emit_jump(ctx, .If_Not, off_cmp, no_off)
	emit(ctx, Instruction{op = .Sub, p1 = ctx.offset_reg, p2 = ctx.offset_reg, p3 = ctx.one_reg})
	emit_jump(ctx, .Goto, 0, skip_label)
	define_label(ctx, no_off)
	lim_lt := alloc_reg(ctx)
	emit(ctx, Instruction{op = .Lt, p1 = lim_lt, p2 = ctx.limit_reg, p3 = ctx.zero_reg})
	do_emit := new_label(ctx)
	emit_jump(ctx, .If, lim_lt, do_emit)
	lim_eq := alloc_reg(ctx)
	emit(ctx, Instruction{op = .Eq, p1 = lim_eq, p2 = ctx.limit_reg, p3 = ctx.zero_reg})
	emit_jump(ctx, .If, lim_eq, ctx.end_label)
	emit(ctx, Instruction{op = .Sub, p1 = ctx.limit_reg, p2 = ctx.limit_reg, p3 = ctx.one_reg})
	define_label(ctx, do_emit)
	emit(ctx, Instruction{
		op = .Result_Row,
		p1 = ctx.result_reg_start,
		p2 = ctx.result_count,
	})
}

@(private)
emit_output_or_store :: proc(ctx: ^Compile_Ctx, skip_label: i32) {
	plan := ctx.output_plan
	switch plan.mode {
	case .Direct:
		emit_limit_result(ctx, skip_label)
	case .Sort, .Distinct, .Distinct_Then_Sort:
		emit(ctx, Instruction{op = .Sorter_Insert, p1 = plan.sorter_a})
	}
}

@(private, require_results)
compile_emit_group :: proc(ctx: ^Compile_Ctx) -> Error {
	for i in 0 ..< len(ctx.aggs) {
		emit(ctx, Instruction{
			op = .Agg_Final,
			p1 = i32(i),
			p2 = ctx.aggs[i].result_reg,
			p3 = i32(i),
		})
	}
	skip := new_label(ctx)
	if ctx.sel.having != EXPR_NONE {
		cond := alloc_reg(ctx)
		if err := compile_expr(ctx, ctx.sel.having, cond); err != .None {
			return err
		}
		emit_jump(ctx, .If_Not, cond, skip)
	}
	if err := compile_result_row(ctx); err != .None {
		return err
	}
	if ctx.order_count > 0 {
		if err := compile_order_keys(ctx); err != .None {
			return err
		}
	}
	emit_output_or_store(ctx, skip)
	define_label(ctx, skip)
	return ctx.err
}

@(private, require_results)
compile_leaf :: proc(ctx: ^Compile_Ctx, skip_label: i32) -> Error {
	sel := ctx.sel
	if sel.where_expr != EXPR_NONE {
		cond := alloc_reg(ctx)
		if err := compile_expr(ctx, sel.where_expr, cond); err != .None {
			return err
		}
		emit_jump(ctx, .If_Not, cond, skip_label)
	}
	if ctx.leaf_mode == .Group {
		for g in 0 ..< sel.group_count {
			if err := compile_expr(ctx, ctx.group_exprs[g], ctx.group_key_start + i32(g)); err != .None {
				return err
			}
		}
		for i in 0 ..< len(ctx.aggs) {
			if ctx.aggs[i].kind == .Count_Star {
				emit(ctx, Instruction{op = .Null, p1 = ctx.aggs[i].arg_reg})
			} else {
				if err := compile_expr(ctx, ctx.aggs[i].arg_expr, ctx.aggs[i].arg_reg); err != .None {
					return err
				}
			}
		}
		emit(ctx, Instruction{op = .Sorter_Insert, p1 = ctx.input_sorter})
		return ctx.err
	}
	if err := compile_result_row(ctx); err != .None {
		return err
	}
	if ctx.order_count > 0 {
		if err := compile_order_keys(ctx); err != .None {
			return err
		}
	}
	emit_output_or_store(ctx, skip_label)
	return ctx.err
}

@(private, require_results)
compile_scan_level :: proc(ctx: ^Compile_Ctx, level: int) -> Error {
	plan := &ctx.from[level]
	if level == 0 && len(ctx.from) == 1 && !plan.is_left {
		if rp, ok, rerr := analyze_rowid_seek(ctx); rerr != .None {
			return rerr
		} else if ok {
			return compile_rowid_seek_scan(ctx, plan, rp)
		}
		if ip, iok, ierr := analyze_index_seek(ctx); ierr != .None {
			return ierr
		} else if iok {
			return compile_index_seek_scan(ctx, plan, ip)
		}
	}
	row_lbl := new_label(ctx)
	next_lbl := new_label(ctx)
	empty_lbl := new_label(ctx)
	if plan.is_left {
		emit(ctx, Instruction{op = .Integer, p1 = plan.found_reg, p4 = i64(0)})
	}
	emit_jump(ctx, .Rewind, plan.cursor, empty_lbl)
	define_label(ctx, row_lbl)
	emit_load_cursor(ctx, plan)
	if level > 0 && (plan.item.on_expr != EXPR_NONE || plan.item.using_count > 0 || plan.item.natural) {
		if err := compile_join_condition(ctx, level, plan.cond_reg); err != .None {
			return err
		}
		emit_jump(ctx, .If_Not, plan.cond_reg, next_lbl)
	}
	if plan.is_left && level > 0 {
		emit(ctx, Instruction{op = .Integer, p1 = plan.found_reg, p4 = i64(1)})
	}
	if level == len(ctx.from) - 1 {
		if err := compile_leaf(ctx, next_lbl); err != .None {
			return err
		}
	} else {
		if err := compile_scan_level(ctx, level + 1); err != .None {
			return err
		}
	}
	define_label(ctx, next_lbl)
	emit_jump(ctx, .Next, plan.cursor, row_lbl)
	define_label(ctx, empty_lbl)
	if plan.is_left {
		skip_null := new_label(ctx)
		emit_jump(ctx, .If, plan.found_reg, skip_null)
		emit_null_cursor(ctx, plan)
		if level == len(ctx.from) - 1 {
			null_skip := new_label(ctx)
			if err := compile_leaf(ctx, null_skip); err != .None {
				return err
			}
			define_label(ctx, null_skip)
		} else {
			if err := compile_scan_level(ctx, level + 1); err != .None {
				return err
			}
		}
		define_label(ctx, skip_null)
	}
	return ctx.err
}

@(private)
emit_sorter_drain :: proc(ctx: ^Compile_Ctx, sorter: i32, load_count: i32) {
	loop_lbl := new_label(ctx)
	define_label(ctx, loop_lbl)
	emit_jump(ctx, .Sorter_Next, sorter, ctx.end_label)
	emit(ctx, Instruction{
		op = .Sorter_Data,
		p1 = sorter,
		p2 = ctx.result_reg_start,
		p3 = load_count,
	})
	skip := new_label(ctx)
	emit_limit_result(ctx, skip)
	define_label(ctx, skip)
	emit_jump(ctx, .Goto, 0, loop_lbl)
}

@(private)
emit_flush_output :: proc(ctx: ^Compile_Ctx) {
	plan := ctx.output_plan
	switch plan.mode {
	case .Direct:
		return
	case .Sort, .Distinct:
		emit(ctx, Instruction{op = .Sorter_Sort, p1 = plan.sorter_a})
		emit_sorter_drain(ctx, plan.sorter_a, ctx.result_count)
	case .Distinct_Then_Sort:
		emit(ctx, Instruction{op = .Sorter_Sort, p1 = plan.sorter_a})
		loop_a := new_label(ctx)
		define_label(ctx, loop_a)
		done_a := new_label(ctx)
		emit_jump(ctx, .Sorter_Next, plan.sorter_a, done_a)
		emit(ctx, Instruction{
			op = .Sorter_Data,
			p1 = plan.sorter_a,
			p2 = ctx.result_reg_start,
			p3 = ctx.result_count + ctx.order_count,
		})
		emit(ctx, Instruction{op = .Sorter_Insert, p1 = plan.sorter_b})
		emit_jump(ctx, .Goto, 0, loop_a)
		define_label(ctx, done_a)
		emit(ctx, Instruction{op = .Sorter_Sort, p1 = plan.sorter_b})
		emit_sorter_drain(ctx, plan.sorter_b, ctx.result_count)
	}
}

@(private, require_results)
compile_phase2_groups :: proc(ctx: ^Compile_Ctx) -> Error {
	sel := ctx.sel
	emit(ctx, Instruction{op = .Sorter_Sort, p1 = ctx.input_sorter})
	active := alloc_reg(ctx)
	emit(ctx, Instruction{op = .Integer, p1 = active, p4 = i64(0)})
	l_no_more := new_label(ctx)
	l_loop := new_label(ctx)
	l_begin := new_label(ctx)
	l_acc := new_label(ctx)
	l_empty := new_label(ctx)
	l_done := new_label(ctx)
	emit_jump(ctx, .Sorter_Next, ctx.input_sorter, l_no_more)
	define_label(ctx, l_loop)
	emit(ctx, Instruction{
		op = .Sorter_Data,
		p1 = ctx.input_sorter,
		p2 = ctx.group_key_start,
		p3 = i32(sel.group_count + len(ctx.aggs)),
	})
	emit_jump(ctx, .If_Not, active, l_begin)
	if sel.group_count > 0 {
		same := alloc_reg(ctx)
		for g in 0 ..< sel.group_count {
			target := same
			if g > 0 {
				target = alloc_reg(ctx)
			}
			emit(ctx, Instruction{
				op = .Eq,
				p1 = target,
				p2 = ctx.group_key_start + i32(g),
				p3 = ctx.prev_key_start + i32(g),
			})
			if g > 0 {
				emit(ctx, Instruction{op = .And, p1 = same, p2 = same, p3 = target})
			}
		}
		emit_jump(ctx, .If, same, l_acc)
	} else {
		emit_jump(ctx, .Goto, 0, l_acc)
	}
	if err := compile_emit_group(ctx); err != .None {
		return err
	}
	define_label(ctx, l_begin)
	for g in 0 ..< sel.group_count {
		emit(ctx, Instruction{
			op = .Copy,
			p1 = ctx.prev_key_start + i32(g),
			p2 = ctx.group_key_start + i32(g),
		})
	}
	emit(ctx, Instruction{op = .Integer, p1 = active, p4 = i64(1)})
	define_label(ctx, l_acc)
	for i in 0 ..< len(ctx.aggs) {
		emit(ctx, Instruction{
			op = .Agg_Step,
			p1 = i32(i),
			p2 = ctx.aggs[i].arg_reg,
			p3 = i32(i),
		})
	}
	emit_jump(ctx, .Sorter_Next, ctx.input_sorter, l_no_more)
	emit_jump(ctx, .Goto, 0, l_loop)
	define_label(ctx, l_no_more)
	emit_jump(ctx, .If_Not, active, l_empty)
	if err := compile_emit_group(ctx); err != .None {
		return err
	}
	emit_jump(ctx, .Goto, 0, l_done)
	define_label(ctx, l_empty)
	if sel.group_count == 0 {
		if err := compile_emit_group(ctx); err != .None {
			return err
		}
	}
	define_label(ctx, l_done)
	return ctx.err
}

@(private, require_results)
compile_select_plan :: proc(ctx: ^Compile_Ctx, sel: ^Select_Stmt) -> (is_agg: bool, err: Error) {
	if err2 := assign_parameters(ctx); err2 != .None {
		return false, err2
	}
	if err2 := plan_from(ctx); err2 != .None {
		return false, err2
	}
	if err2 := expand_result_items(ctx); err2 != .None {
		return false, err2
	}
	if err2 := analyze_select(ctx); err2 != .None {
		return false, err2
	}
	is_agg = len(ctx.aggs) > 0 || sel.group_count > 0
	if is_agg {
		ctx.group_key_start = alloc_regs(ctx, i32(sel.group_count))
		ctx.agg_arg_start = alloc_regs(ctx, i32(len(ctx.aggs)))
		ctx.agg_result_start = alloc_regs(ctx, i32(len(ctx.aggs)))
		for i in 0 ..< len(ctx.aggs) {
			ctx.aggs[i].arg_reg = ctx.agg_arg_start + i32(i)
			ctx.aggs[i].result_reg = ctx.agg_result_start + i32(i)
		}
		if sel.group_count > 0 {
			ctx.prev_key_start = alloc_regs(ctx, i32(sel.group_count))
		}
	}
	ctx.limit_reg = alloc_reg(ctx)
	ctx.offset_reg = alloc_reg(ctx)
	ctx.zero_reg = alloc_reg(ctx)
	ctx.one_reg = alloc_reg(ctx)
	if err2 := build_output_plan(ctx); err2 != .None {
		return false, err2
	}
	if is_agg {
		if err2 := build_group_sorter(ctx); err2 != .None {
			return false, err2
		}
	}
	ctx.prog.sorter_count = int(ctx.next_sorter)
	return is_agg, ctx.err
}

@(private, require_results)
emit_limit_offset_init :: proc(ctx: ^Compile_Ctx, sel: ^Select_Stmt) -> Error {
	if sel.limit != EXPR_NONE {
		tmp := alloc_reg(ctx)
		if err := compile_expr(ctx, sel.limit, tmp); err != .None {
			return err
		}
		emit(ctx, Instruction{op = .Function, p1 = ctx.limit_reg, p2 = tmp, p3 = 1, p4 = "__limit"})
	} else {
		emit(ctx, Instruction{op = .Integer, p1 = ctx.limit_reg, p4 = i64(-1)})
	}
	if sel.offset != EXPR_NONE {
		tmp := alloc_reg(ctx)
		if err := compile_expr(ctx, sel.offset, tmp); err != .None {
			return err
		}
		emit(ctx, Instruction{op = .Function, p1 = ctx.offset_reg, p2 = tmp, p3 = 1, p4 = "__offset"})
	} else {
		emit(ctx, Instruction{op = .Integer, p1 = ctx.offset_reg, p4 = i64(0)})
	}
	return ctx.err
}

@(private, require_results)
emit_query_prologue :: proc(ctx: ^Compile_Ctx, sel: ^Select_Stmt, is_agg: bool) -> Error {
	emit(ctx, Instruction{op = .Init, p1 = 1})
	for i in 0 ..< len(ctx.from) {
		plan := &ctx.from[i]
		if u64(plan.table.root_page) > u64(max(i32)) {
			return .Unsupported_Query
		}
		emit(ctx, Instruction{
			op = .Open_Read,
			p1 = plan.cursor,
			p2 = i32(plan.table.root_page),
			p5 = u16(len(plan.table.columns)),
		})
	}
	plan := ctx.output_plan
	if plan.mode == .Sort || plan.mode == .Distinct || plan.mode == .Distinct_Then_Sort {
		emit_open_sorter(ctx, plan.sorter_a, plan.spec_a)
	}
	if plan.mode == .Distinct_Then_Sort {
		emit_open_sorter(ctx, plan.sorter_b, plan.spec_b)
	}
	if is_agg {
		emit_open_sorter(ctx, ctx.input_sorter, ctx.input_sort_spec)
	}
	emit(ctx, Instruction{op = .Integer, p1 = ctx.zero_reg, p4 = i64(0)})
	emit(ctx, Instruction{op = .Integer, p1 = ctx.one_reg, p4 = i64(1)})
	ctx.grouped_mode = false
	return emit_limit_offset_init(ctx, sel)
}

@(private, require_results)
emit_query_body :: proc(ctx: ^Compile_Ctx, sel: ^Select_Stmt, is_agg: bool) -> Error {
	ctx.end_label = new_label(ctx)
	ctx.leaf_mode = .Plain
	if is_agg {
		ctx.leaf_mode = .Group
	}
	if len(ctx.from) > 0 {
		if err := compile_scan_level(ctx, 0); err != .None {
			return err
		}
	} else {
		skip := new_label(ctx)
		if err := compile_leaf(ctx, skip); err != .None {
			return err
		}
		define_label(ctx, skip)
	}
	if is_agg {
		ctx.grouped_mode = true
		if err := compile_phase2_groups(ctx); err != .None {
			return err
		}
		ctx.grouped_mode = false
	}
	emit_flush_output(ctx)
	define_label(ctx, ctx.end_label)
	for i in 0 ..< len(ctx.from) {
		emit(ctx, Instruction{op = .Close, p1 = ctx.from[i].cursor})
	}
	if ctx.extra_cursor >= 0 {
		emit(ctx, Instruction{op = .Close, p1 = ctx.extra_cursor})
	}
	emit(ctx, Instruction{op = .Halt})
	_ = sel
	return ctx.err
}

@(private, require_results)
finish_select_fixups :: proc(ctx: ^Compile_Ctx, prog: ^Program) -> Error {
	for f in ctx.fixups {
		if f.label < 0 || int(f.label) >= len(ctx.labels) || ctx.labels[int(f.label)] < 0 {
			return .Invalid_Argument
		}
		if f.instr_idx < 0 || f.instr_idx >= len(prog.ops) {
			return .Invalid_Argument
		}
		prog.ops[f.instr_idx].p2 = ctx.labels[int(f.label)]
	}
	prog.max_regs = int(ctx.max_reg)
	prog.result_count = int(ctx.result_count)
	prog.agg_count = len(prog.agg_specs)
	return .None
}

// compile_select compiles one SELECT statement into prog.
@(private, require_results)
compile_select :: proc(
	prog: ^Program,
	ast: ^AST,
	db: ^DB,
	sel: ^Select_Stmt,
) -> Error {
	if sel.cte_count > 0 || sel.compound_op != .None || sel.next_compound != STMT_NONE {
		return .Unsupported_Query
	}
	ctx: Compile_Ctx
	if err := compile_ctx_init(&ctx, prog, ast, db); err != .None {
		return err
	}
	defer compile_ctx_destroy(&ctx)
	ctx.sel = sel
	is_agg, perr := compile_select_plan(&ctx, sel)
	if perr != .None {
		return perr
	}
	if err := emit_query_prologue(&ctx, sel, is_agg); err != .None {
		return err
	}
	if err := emit_query_body(&ctx, sel, is_agg); err != .None {
		return err
	}
	if ctx.err != .None {
		return ctx.err
	}
	return finish_select_fixups(&ctx, prog)
}
