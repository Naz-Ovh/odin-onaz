// Rowid seek planner: recognizes WHERE rowid/IPK constraints into Seek_Rowid.
package sqlite

@(private)
Rowid_Seek_Plan :: struct {
	found:           bool,
	has_exact:       bool,
	exact_expr:      Expr_Id,
	has_lower:       bool,
	lower_expr:      Expr_Id,
	lower_inclusive: bool,
	has_upper:       bool,
	upper_expr:      Expr_Id,
	upper_inclusive: bool,
	has_in:          bool,
	in_start:        int,
	in_count:        int,
}

@(private)
emit_with_label :: proc(ctx: ^Compile_Ctx, instr: Instruction, label: i32) {
	if ctx.err != .None {
		return
	}
	idx := len(ctx.prog.ops)
	if _, aerr := append(&ctx.prog.ops, instr); aerr != nil {
		ctx.err = .Out_Of_Memory
		return
	}
	if _, ferr := append(&ctx.fixups, Fixup{label = label, instr_idx = idx}); ferr != nil {
		ctx.err = .Out_Of_Memory
	}
}

@(private, require_results)
expr_is_rowid_ref :: proc(ctx: ^Compile_Ctx, id: Expr_Id) -> bool {
	expr := ast_expr(ctx.ast, id)
	if expr == nil || expr.kind != .Column {
		return false
	}
	col, ok := expr.data.(Column_Expr)
	if !ok {
		return false
	}
	item_idx, col_idx, is_rowid, err := resolve_column(ctx, col)
	if err != .None || item_idx != 0 {
		return false
	}
	if is_rowid {
		return true
	}
	if col_idx < 0 || col_idx >= len(ctx.from[0].table.columns) {
		return false
	}
	return int(ctx.from[0].table.rowid_alias) == col_idx
}

@(private, require_results)
expr_ids_have_column :: proc(ctx: ^Compile_Ctx, ids: []Expr_Id, depth: int) -> bool {
	for elem in ids {
		if expr_has_column(ctx, elem, depth + 1) {
			return true
		}
	}
	return false
}

@(private, require_results)
expr_has_column_multi :: proc(ctx: ^Compile_Ctx, expr: ^Expr, depth: int) -> bool {
	switch expr.kind {
	case .In:
		ie, ok := expr.data.(In_Expr)
		if !ok || ie.subquery != STMT_NONE {
			return true
		}
		if expr_has_column(ctx, ie.operand, depth + 1) {
			return true
		}
		ids := ast_expr_ids(ctx.ast, ie.list_start, ie.list_count)
		return len(ids) != ie.list_count || expr_ids_have_column(ctx, ids, depth)
	case .Between:
		be, ok := expr.data.(Between_Expr)
		if !ok {
			return true
		}
		return expr_has_column(ctx, be.operand, depth + 1) ||
			expr_has_column(ctx, be.low, depth + 1) ||
			expr_has_column(ctx, be.high, depth + 1)
	case .Like:
		le, ok := expr.data.(Like_Expr)
		if !ok {
			return true
		}
		if expr_has_column(ctx, le.operand, depth + 1) ||
			expr_has_column(ctx, le.pattern, depth + 1) {
			return true
		}
		return le.escape != EXPR_NONE && expr_has_column(ctx, le.escape, depth + 1)
	case .Case:
		ce, ok := expr.data.(Case_Expr)
		if !ok {
			return true
		}
		if ce.base != EXPR_NONE && expr_has_column(ctx, ce.base, depth + 1) {
			return true
		}
		if ce.else_expr != EXPR_NONE && expr_has_column(ctx, ce.else_expr, depth + 1) {
			return true
		}
		pairs := ast_expr_ids(ctx.ast, ce.when_start, ce.when_count * 2)
		return len(pairs) != ce.when_count * 2 || expr_ids_have_column(ctx, pairs, depth)
	case .Call:
		ce, ok := expr.data.(Call_Expr)
		if !ok || ce.over_index >= 0 || ce.filter != EXPR_NONE {
			return true
		}
		args := ast_expr_ids(ctx.ast, ce.arg_start, ce.arg_count)
		return len(args) != ce.arg_count || expr_ids_have_column(ctx, args, depth)
	case .Row:
		re, ok := expr.data.(Row_Expr)
		if !ok {
			return true
		}
		ids := ast_expr_ids(ctx.ast, re.start, re.count)
		return len(ids) != re.count || expr_ids_have_column(ctx, ids, depth)
	case .Literal, .Column, .Param, .Unary, .Binary, .Is, .Cast, .Collate,
		.Subquery, .Exists:
		return false
	}
	return false
}

@(private, require_results)
expr_has_column :: proc(ctx: ^Compile_Ctx, id: Expr_Id, depth := 0) -> bool {
	if depth > 128 {
		return true
	}
	expr := ast_expr(ctx.ast, id)
	if expr == nil {
		return false
	}
	switch expr.kind {
	case .Column, .Subquery, .Exists:
		return true
	case .Literal, .Param:
		return false
	case .Unary:
		un, ok := expr.data.(Unary_Expr)
		return !ok || expr_has_column(ctx, un.operand, depth + 1)
	case .Binary:
		bin, ok := expr.data.(Binary_Expr)
		return !ok || expr_has_column(ctx, bin.left, depth + 1) ||
			expr_has_column(ctx, bin.right, depth + 1)
	case .Is:
		ie, ok := expr.data.(Is_Expr)
		if !ok {
			return true
		}
		if expr_has_column(ctx, ie.operand, depth + 1) {
			return true
		}
		return ie.rhs != EXPR_NONE && expr_has_column(ctx, ie.rhs, depth + 1)
	case .Cast:
		ce, ok := expr.data.(Cast_Expr)
		return !ok || expr_has_column(ctx, ce.operand, depth + 1)
	case .Collate:
		ce, ok := expr.data.(Collate_Expr)
		return !ok || expr_has_column(ctx, ce.operand, depth + 1)
	case .In, .Between, .Like, .Case, .Call, .Row:
		return expr_has_column_multi(ctx, expr, depth)
	}
	return true
}

@(private, require_results)
analyze_rowid_and :: proc(
	ctx: ^Compile_Ctx,
	id: Expr_Id,
	plan: ^Rowid_Seek_Plan,
	depth: int,
) -> Error {
	if depth > 128 {
		return .None
	}
	expr := ast_expr(ctx.ast, id)
	if expr == nil {
		return .None
	}
	if expr.kind == .Binary {
		bin, ok := expr.data.(Binary_Expr)
		if ok && bin.op == .And {
			if err := analyze_rowid_and(ctx, bin.left, plan, depth + 1); err != .None {
				return err
			}
			return analyze_rowid_and(ctx, bin.right, plan, depth + 1)
		}
		if ok {
			return analyze_rowid_binary_term(ctx, bin, plan)
		}
	}
	if expr.kind == .Between {
		be, ok := expr.data.(Between_Expr)
		if !ok || be.negated || !expr_is_rowid_ref(ctx, be.operand) {
			return .None
		}
		if expr_has_column(ctx, be.low) || expr_has_column(ctx, be.high) {
			return .None
		}
		if !plan.has_lower {
			plan.has_lower = true
			plan.lower_expr = be.low
			plan.lower_inclusive = true
		}
		if !plan.has_upper {
			plan.has_upper = true
			plan.upper_expr = be.high
			plan.upper_inclusive = true
		}
		plan.found = true
		return .None
	}
	if expr.kind == .In {
		ie, ok := expr.data.(In_Expr)
		if !ok || ie.negated || ie.subquery != STMT_NONE ||
			len(ie.table_name) > 0 || !ie.has_list || ie.list_count <= 0 {
			return .None
		}
		if !expr_is_rowid_ref(ctx, ie.operand) {
			return .None
		}
		ids := ast_expr_ids(ctx.ast, ie.list_start, ie.list_count)
		if len(ids) != ie.list_count {
			return .None
		}
		for elem in ids {
			if expr_has_column(ctx, elem) {
				return .None
			}
		}
		if !plan.has_in && !plan.has_exact {
			plan.has_in = true
			plan.in_start = ie.list_start
			plan.in_count = ie.list_count
		}
		plan.found = true
	}
	return .None
}

@(private, require_results)
analyze_rowid_binary_term :: proc(
	ctx: ^Compile_Ctx,
	bin: Binary_Expr,
	plan: ^Rowid_Seek_Plan,
) -> Error {
	op := bin.op
	if op != .Eq && op != .Ge && op != .Gt && op != .Le && op != .Lt {
		return .None
	}
	left_row := expr_is_rowid_ref(ctx, bin.left)
	right_row := expr_is_rowid_ref(ctx, bin.right)
	if left_row == right_row {
		return .None
	}
	target := bin.right
	if right_row {
		target = bin.left
		#partial switch op {
		case .Ge:
			op = .Le
		case .Gt:
			op = .Lt
		case .Le:
			op = .Ge
		case .Lt:
			op = .Gt
		case .Eq:
		}
	}
	if expr_has_column(ctx, target) {
		return .None
	}
	if op == .Eq {
		if !plan.has_exact {
			plan.has_exact = true
			plan.exact_expr = target
		}
		plan.found = true
		return .None
	}
	if op == .Ge || op == .Gt {
		if !plan.has_lower {
			plan.has_lower = true
			plan.lower_expr = target
			plan.lower_inclusive = op == .Ge
		}
		plan.found = true
		return .None
	}
	if !plan.has_upper {
		plan.has_upper = true
		plan.upper_expr = target
		plan.upper_inclusive = op == .Le
	}
	plan.found = true
	return .None
}

@(private, require_results)
analyze_rowid_seek :: proc(ctx: ^Compile_Ctx) -> (plan: Rowid_Seek_Plan, ok: bool, err: Error) {
	if ctx.sel.where_expr == EXPR_NONE || len(ctx.from) != 1 {
		return plan, false, .None
	}
	if err2 := analyze_rowid_and(ctx, ctx.sel.where_expr, &plan, 0); err2 != .None {
		return plan, false, err2
	}
	if !plan.found {
		return plan, false, .None
	}
	if plan.has_exact || plan.has_in || plan.has_lower || plan.has_upper {
		return plan, true, .None
	}
	return plan, false, .None
}

@(private)
emit_rowid_target :: proc(ctx: ^Compile_Ctx, id: Expr_Id, dest: i32) -> Error {
	if err := compile_expr(ctx, id, dest); err != .None {
		return err
	}
	aff := expr_affinity(ctx, id)
	if aff == .None || aff == .Text {
		emit_affinity_cast(ctx, dest, .Numeric)
	}
	return ctx.err
}

@(private, require_results)
compile_rowid_in_scan :: proc(
	ctx: ^Compile_Ctx,
	from: ^From_Plan,
	rp: Rowid_Seek_Plan,
) -> Error {
	ids := ast_expr_ids(ctx.ast, rp.in_start, rp.in_count)
	if len(ids) != rp.in_count {
		return .Invalid_Argument
	}
	regs, aerr := make([]i32, rp.in_count, ctx.allocator)
	if aerr != nil {
		return .Out_Of_Memory
	}
	defer delete(regs, ctx.allocator)
	for i in 0 ..< rp.in_count {
		reg := alloc_reg(ctx)
		if err := emit_rowid_target(ctx, ids[i], reg); err != .None {
			return err
		}
		regs[i] = reg
	}
	for i in 0 ..< rp.in_count {
		skip_lbl := new_label(ctx)
		for j in 0 ..< i {
			tmp := alloc_reg(ctx)
			emit(ctx, Instruction{op = .Eq, p1 = tmp, p2 = regs[i], p3 = regs[j]})
			emit_jump(ctx, .If, tmp, skip_lbl)
		}
		emit_with_label(ctx, Instruction{
			op = .Seek_Rowid,
			p1 = from.cursor,
			p2 = 0,
			p3 = regs[i],
			p5 = 0,
		}, skip_lbl)
		emit_load_cursor(ctx, from)
		if err := compile_leaf(ctx, skip_lbl); err != .None {
			return err
		}
		define_label(ctx, skip_lbl)
	}
	return ctx.err
}

@(private, require_results)
compile_rowid_range_scan :: proc(
	ctx: ^Compile_Ctx,
	from: ^From_Plan,
	rp: Rowid_Seek_Plan,
) -> Error {
	end_lbl := new_label(ctx)
	if rp.has_lower {
		lower_reg := alloc_reg(ctx)
		if err := emit_rowid_target(ctx, rp.lower_expr, lower_reg); err != .None {
			return err
		}
		mode: u16 = 1
		if !rp.lower_inclusive {
			mode = 2
		}
		emit_with_label(ctx, Instruction{
			op = .Seek_Rowid,
			p1 = from.cursor,
			p2 = 0,
			p3 = lower_reg,
			p5 = mode,
		}, end_lbl)
	} else {
		min_reg := alloc_reg(ctx)
		emit(ctx, Instruction{op = .Integer, p1 = min_reg, p4 = i64(min(i64))})
		emit_with_label(ctx, Instruction{
			op = .Seek_Rowid,
			p1 = from.cursor,
			p2 = 0,
			p3 = min_reg,
			p5 = 1,
		}, end_lbl)
	}
	upper_reg: i32 = -1
	if rp.has_upper {
		upper_reg = alloc_reg(ctx)
		if err := emit_rowid_target(ctx, rp.upper_expr, upper_reg); err != .None {
			return err
		}
	}
	row_lbl := new_label(ctx)
	next_lbl := new_label(ctx)
	define_label(ctx, row_lbl)
	emit_load_cursor(ctx, from)
	if rp.has_upper {
		tmp := alloc_reg(ctx)
		op: Opcode = .Ge
		if rp.upper_inclusive {
			op = .Gt
		}
		emit(ctx, Instruction{op = op, p1 = tmp, p2 = from.rowid_reg, p3 = upper_reg})
		emit_jump(ctx, .If, tmp, end_lbl)
	}
	if err := compile_leaf(ctx, next_lbl); err != .None {
		return err
	}
	define_label(ctx, next_lbl)
	emit_jump(ctx, .Next, from.cursor, row_lbl)
	define_label(ctx, end_lbl)
	return ctx.err
}

@(private, require_results)
compile_rowid_seek_scan :: proc(
	ctx: ^Compile_Ctx,
	from: ^From_Plan,
	rp: Rowid_Seek_Plan,
) -> Error {
	if rp.has_exact {
		end_lbl := new_label(ctx)
		target := alloc_reg(ctx)
		if err := emit_rowid_target(ctx, rp.exact_expr, target); err != .None {
			return err
		}
		emit_with_label(ctx, Instruction{
			op = .Seek_Rowid,
			p1 = from.cursor,
			p2 = 0,
			p3 = target,
			p5 = 0,
		}, end_lbl)
		emit_load_cursor(ctx, from)
		if err := compile_leaf(ctx, end_lbl); err != .None {
			return err
		}
		define_label(ctx, end_lbl)
		return ctx.err
	}
	if rp.has_in {
		return compile_rowid_in_scan(ctx, from, rp)
	}
	return compile_rowid_range_scan(ctx, from, rp)
}

@(private, require_results)
expr_is_table_col :: proc(ctx: ^Compile_Ctx, id: Expr_Id, col_idx: int) -> bool {
	expr := ast_expr(ctx.ast, id)
	if expr == nil || expr.kind != .Column {
		return false
	}
	col, ok := expr.data.(Column_Expr)
	if !ok {
		return false
	}
	item_idx, cidx, is_rowid, err := resolve_column(ctx, col)
	if err != .None || item_idx != 0 || is_rowid {
		return false
	}
	return cidx == col_idx
}

@(private, require_results)
where_find_col_eq :: proc(
	ctx: ^Compile_Ctx,
	id: Expr_Id,
	col_idx: int,
	depth: int,
) -> (target: Expr_Id, found: bool, err: Error) {
	if depth > 128 || id == EXPR_NONE {
		return EXPR_NONE, false, .None
	}
	expr := ast_expr(ctx.ast, id)
	if expr == nil {
		return EXPR_NONE, false, .None
	}
	if expr.kind == .Binary {
		bin, ok := expr.data.(Binary_Expr)
		if !ok {
			return EXPR_NONE, false, .None
		}
		if bin.op == .And {
			tl, fl, el := where_find_col_eq(ctx, bin.left, col_idx, depth + 1)
			if el != .None || fl {
				return tl, fl, el
			}
			return where_find_col_eq(ctx, bin.right, col_idx, depth + 1)
		}
		if bin.op == .Eq {
			if expr_is_table_col(ctx, bin.left, col_idx) && !expr_has_column(ctx, bin.right) {
				return bin.right, true, .None
			}
			if expr_is_table_col(ctx, bin.right, col_idx) && !expr_has_column(ctx, bin.left) {
				return bin.left, true, .None
			}
		}
	}
	return EXPR_NONE, false, .None
}

@(private)
Index_Seek_Plan :: struct {
	index:       ^Index_Def,
	col_idx:     int,
	target_expr: Expr_Id,
}

@(private, require_results)
analyze_index_seek :: proc(ctx: ^Compile_Ctx) -> (plan: Index_Seek_Plan, ok: bool, err: Error) {
	if ctx.sel.where_expr == EXPR_NONE || len(ctx.from) != 1 {
		return plan, false, .None
	}
	table := ctx.from[0].table
	for i in 0 ..< len(ctx.db.catalog.indexes) {
		ix := &ctx.db.catalog.indexes[i]
		if !ix.plain || !catalog_eq_fold(ix.table, table.name) || len(ix.columns) == 0 {
			continue
		}
		col_idx, found := find_table_column(table, ix.columns[0])
		if !found || col_idx == int(table.rowid_alias) {
			continue
		}
		target, ok2, ferr := where_find_col_eq(ctx, ctx.sel.where_expr, col_idx, 0)
		if ferr != .None {
			return plan, false, ferr
		}
		if !ok2 {
			continue
		}
		ta := expr_affinity(ctx, target)
		cal := table.columns[col_idx].affinity
		if ta != .None && ta != cal {
			continue
		}
		plan = Index_Seek_Plan{index = ix, col_idx = col_idx, target_expr = target}
		return plan, true, .None
	}
	return plan, false, .None
}

@(private)
emit_index_target_cast :: proc(
	ctx: ^Compile_Ctx,
	dest: i32,
	cal: Affinity,
	ta: Affinity,
) {
	if ta == .None && cal == .Text {
		emit_affinity_cast(ctx, dest, .Text)
	} else if ta == .None && (cal == .Numeric || cal == .Integer || cal == .Real) {
		emit_affinity_cast(ctx, dest, .Numeric)
	}
}

@(private, require_results)
compile_index_seek_scan :: proc(
	ctx: ^Compile_Ctx,
	from: ^From_Plan,
	ip: Index_Seek_Plan,
) -> Error {
	ix := ip.index
	if u64(ix.root_page) > u64(max(i32)) {
		return .Unsupported_Query
	}
	idx_cursor := i32(len(ctx.from))
	ctx.extra_cursor = idx_cursor
	if int(idx_cursor) + 1 > ctx.prog.cursor_count {
		ctx.prog.cursor_count = int(idx_cursor) + 1
	}
	emit(ctx, Instruction{
		op = .Open_Read,
		p1 = idx_cursor,
		p2 = i32(ix.root_page),
		p5 = u16(len(ix.columns) + 1),
	})
	target := alloc_reg(ctx)
	if err := compile_expr(ctx, ip.target_expr, target); err != .None {
		return err
	}
	cal := from.table.columns[ip.col_idx].affinity
	ta := expr_affinity(ctx, ip.target_expr)
	emit_index_target_cast(ctx, target, cal, ta)
	end_lbl := new_label(ctx)
	emit_with_label(ctx, Instruction{
		op = .Seek_Index,
		p1 = idx_cursor,
		p2 = 0,
		p3 = target,
	}, end_lbl)
	loop_lbl := new_label(ctx)
	define_label(ctx, loop_lbl)
	key_reg := alloc_reg(ctx)
	emit(ctx, Instruction{op = .Column, p1 = key_reg, p2 = idx_cursor, p3 = 0})
	eq_reg := alloc_reg(ctx)
	emit(ctx, Instruction{op = .Eq, p1 = eq_reg, p2 = key_reg, p3 = target})
	emit_jump(ctx, .If_Not, eq_reg, end_lbl)
	emit(ctx, Instruction{
		op = .Column,
		p1 = from.rowid_reg,
		p2 = idx_cursor,
		p3 = i32(len(ix.columns)),
	})
	skip_lbl := new_label(ctx)
	emit_with_label(ctx, Instruction{
		op = .Seek_Rowid,
		p1 = from.cursor,
		p2 = 0,
		p3 = from.rowid_reg,
		p5 = 0,
	}, skip_lbl)
	emit_load_cursor(ctx, from)
	if err := compile_leaf(ctx, skip_lbl); err != .None {
		return err
	}
	define_label(ctx, skip_lbl)
	emit_jump(ctx, .Next, idx_cursor, loop_lbl)
	define_label(ctx, end_lbl)
	return ctx.err
}
