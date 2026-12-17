// Expression compiler: operators, scalar calls, column resolution and joins.
package sqlite

@(private, require_results)
expr_affinity :: proc(ctx: ^Compile_Ctx, id: Expr_Id) -> Affinity {
	expr := ast_expr(ctx.ast, id)
	if expr == nil {
		return .None
	}
	switch expr.kind {
	case .Column:
		col, ok := expr.data.(Column_Expr)
		if !ok {
			return .None
		}
		item_idx, col_idx, is_rowid, err := resolve_column(ctx, col)
		if err != .None {
			return .None
		}
		if is_rowid {
			return .Integer
		}
		table := ctx.from[item_idx].table
		if col_idx >= 0 && col_idx < len(table.columns) {
			return table.columns[col_idx].affinity
		}
		return .None
	case .Cast:
		cast_e, ok := expr.data.(Cast_Expr)
		if ok {
			return catalog_affinity(cast_e.type_name)
		}
		return .None
	case .Collate:
		coll, ok := expr.data.(Collate_Expr)
		if ok {
			return expr_affinity(ctx, coll.operand)
		}
		return .None
	case .Literal, .Param, .Unary, .Binary, .Is, .In, .Between, .Like,
		.Case, .Call, .Row, .Subquery, .Exists:
		return .None
	}
	return .None
}

@(private)
emit_affinity_cast :: proc(ctx: ^Compile_Ctx, reg: i32, affinity: Affinity) {
	if affinity == .None {
		return
	}
	name: string = "NUMERIC"
	if affinity == .Text {
		name = "TEXT"
	}
	emit(ctx, Instruction{
		op = .Cast,
		p1 = reg,
		p2 = reg,
		p4 = name,
		p5 = 1,
	})
}

@(private)
apply_compare_affinity :: proc(
	ctx: ^Compile_Ctx,
	left_id: Expr_Id,
	left_reg: i32,
	right_id: Expr_Id,
	right_reg: i32,
) {
	al := expr_affinity(ctx, left_id)
	ar := expr_affinity(ctx, right_id)
	left_num := al == .Numeric || al == .Integer || al == .Real
	right_num := ar == .Numeric || ar == .Integer || ar == .Real
	if left_num && (ar == .None || ar == .Text) {
		emit_affinity_cast(ctx, right_reg, .Numeric)
		return
	}
	if right_num && (al == .None || al == .Text) {
		emit_affinity_cast(ctx, left_reg, .Numeric)
		return
	}
	if al == .Text && ar == .None {
		emit_affinity_cast(ctx, right_reg, .Text)
		return
	}
	if ar == .Text && al == .None {
		emit_affinity_cast(ctx, left_reg, .Text)
	}
}

@(private, require_results)
find_from_item_by_name :: proc(ctx: ^Compile_Ctx, name: string) -> int {
	for i in 0 ..< len(ctx.from) {
		p := &ctx.from[i]
		if len(p.item.alias) > 0 && catalog_eq_fold(p.item.alias, name) {
			return i
		}
		if catalog_eq_fold(p.table.name, name) {
			return i
		}
	}
	return -1
}

@(private, require_results)
is_rowid_name :: proc(name: string) -> bool {
	return catalog_eq_fold(name, "rowid") ||
		catalog_eq_fold(name, "_rowid_") || catalog_eq_fold(name, "oid")
}

@(private, require_results)
resolve_column :: proc(
	ctx: ^Compile_Ctx,
	col: Column_Expr,
) -> (item_idx: int, col_idx: int, is_rowid: bool, err: Error) {
	if len(ctx.from) == 0 {
		return 0, -1, false, .No_Such_Column
	}
	if len(col.table) > 0 {
		found := find_from_item_by_name(ctx, col.table)
		if found < 0 {
			return 0, -1, false, .No_Such_Column
		}
		table := ctx.from[found].table
		for c in 0 ..< len(table.columns) {
			if catalog_eq_fold(table.columns[c].name, col.name) {
				return found, c, false, .None
			}
		}
		if is_rowid_name(col.name) {
			return found, -1, true, .None
		}
		return 0, -1, false, .No_Such_Column
	}
	first_item := -1
	first_col := -1
	matches := 0
	ambiguous := false
	for i in 0 ..< len(ctx.from) {
		table := ctx.from[i].table
		for c in 0 ..< len(table.columns) {
			if catalog_eq_fold(table.columns[c].name, col.name) {
				if matches == 0 {
					first_item = i
					first_col = c
				} else if !join_using_has(ctx, i, col.name) {
					ambiguous = true
				}
				matches += 1
				break
			}
		}
	}
	if matches > 0 {
		if ambiguous {
			return 0, -1, false, .Invalid_Argument
		}
		return first_item, first_col, false, .None
	}
	if is_rowid_name(col.name) {
		return 0, -1, true, .None
	}
	return 0, -1, false, .No_Such_Column
}

@(private, require_results)
expr_equivalent :: proc(ctx: ^Compile_Ctx, a_id, b_id: Expr_Id) -> bool {
	if a_id == b_id {
		return true
	}
	a := ast_expr(ctx.ast, a_id)
	b := ast_expr(ctx.ast, b_id)
	if a == nil || b == nil || a.kind != b.kind {
		return false
	}
	switch a.kind {
	case .Column:
		ac, aok := a.data.(Column_Expr)
		bc, bok := b.data.(Column_Expr)
		if !aok || !bok {
			return false
		}
		ai, acol, arow, aerr := resolve_column(ctx, ac)
		bi, bcol, brow, berr := resolve_column(ctx, bc)
		if aerr == .None && berr == .None {
			return ai == bi && acol == bcol && arow == brow
		}
		return catalog_eq_fold(ac.name, bc.name) && catalog_eq_fold(ac.table, bc.table)
	case .Literal:
		al, aok := a.data.(Literal_Expr)
		bl, bok := b.data.(Literal_Expr)
		if !aok || !bok || al.kind != bl.kind {
			return false
		}
		switch al.kind {
		case .Null:
			return true
		case .Bool:
			return al.bool_val == bl.bool_val
		case .Int:
			return al.int_val == bl.int_val
		case .Float:
			return transmute(u64)al.float_val == transmute(u64)bl.float_val
		case .String, .Blob:
			return al.text == bl.text
		}
		return false
	case .Unary:
		au, aok := a.data.(Unary_Expr)
		bu, bok := b.data.(Unary_Expr)
		return aok && bok && au.op == bu.op && expr_equivalent(ctx, au.operand, bu.operand)
	case .Binary:
		ab, aok := a.data.(Binary_Expr)
		bb, bok := b.data.(Binary_Expr)
		return aok && bok && ab.op == bb.op &&
			expr_equivalent(ctx, ab.left, bb.left) &&
			expr_equivalent(ctx, ab.right, bb.right)
	case .Cast:
		ac, aok := a.data.(Cast_Expr)
		bc, bok := b.data.(Cast_Expr)
		return aok && bok && catalog_eq_fold(ac.type_name, bc.type_name) &&
			expr_equivalent(ctx, ac.operand, bc.operand)
	case .Collate:
		ac, aok := a.data.(Collate_Expr)
		bc, bok := b.data.(Collate_Expr)
		return aok && bok && expr_equivalent(ctx, ac.operand, bc.operand)
	case .Call:
		ac, aok := a.data.(Call_Expr)
		bc, bok := b.data.(Call_Expr)
		if !aok || !bok || ac.arg_count != bc.arg_count || ac.star != bc.star ||
			!catalog_eq_fold(ac.name, bc.name) {
			return false
		}
		aa := ast_expr_ids(ctx.ast, ac.arg_start, ac.arg_count)
		ba := ast_expr_ids(ctx.ast, bc.arg_start, bc.arg_count)
		for i in 0 ..< len(aa) {
			if !expr_equivalent(ctx, aa[i], ba[i]) {
				return false
			}
		}
		return true
	case .Param, .Is, .In, .Between, .Like, .Case, .Row, .Subquery, .Exists:
		return false
	}
	return false
}

@(private, require_results)
try_group_match :: proc(ctx: ^Compile_Ctx, id: Expr_Id, dest: i32) -> bool {
	if !ctx.grouped_mode {
		return false
	}
	for i in 0 ..< len(ctx.group_exprs) {
		if expr_equivalent(ctx, ctx.group_exprs[i], id) {
			emit(ctx, Instruction{
				op = .Copy,
				p1 = dest,
				p2 = ctx.prev_key_start + i32(i),
			})
			return true
		}
	}
	return false
}

@(private, require_results)
try_group_match_column :: proc(
	ctx: ^Compile_Ctx,
	item_idx, col_idx: int,
	dest: i32,
) -> bool {
	if !ctx.grouped_mode {
		return false
	}
	for i in 0 ..< len(ctx.group_exprs) {
		ge := ast_expr(ctx.ast, ctx.group_exprs[i])
		if ge == nil || ge.kind != .Column {
			continue
		}
		gc, ok := ge.data.(Column_Expr)
		if !ok {
			continue
		}
		gi, gcol, grow, gerr := resolve_column(ctx, gc)
		if gerr == .None && !grow && gi == item_idx && gcol == col_idx {
			emit(ctx, Instruction{
				op = .Copy,
				p1 = dest,
				p2 = ctx.prev_key_start + i32(i),
			})
			return true
		}
	}
	return false
}

@(private, require_results)
compile_star_col :: proc(ctx: ^Compile_Ctx, item_idx, col_idx: int, dest: i32) -> Error {
	if try_group_match_column(ctx, item_idx, col_idx, dest) {
		return .None
	}
	if item_idx < 0 || item_idx >= len(ctx.from) {
		return .Invalid_Argument
	}
	plan := &ctx.from[item_idx]
	if col_idx < 0 || col_idx >= len(plan.table.columns) {
		return .Invalid_Argument
	}
	emit(ctx, Instruction{
		op = .Copy,
		p1 = dest,
		p2 = plan.col_base + i32(col_idx),
	})
	return .None
}

@(private, require_results)
decode_blob_literal :: proc(ctx: ^Compile_Ctx, text: string) -> ([]u8, Error) {
	if len(text) == 0 {
		return ([]u8)(nil), .None
	}
	if len(text) % 2 != 0 {
		return nil, .Syntax_Error
	}
	n := len(text) / 2
	data, aerr := make([]u8, n, ctx.allocator)
	if aerr != nil {
		return nil, .Out_Of_Memory
	}
	for i in 0 ..< n {
		hi, ok1 := hex_nibble(text[i * 2])
		lo, ok2 := hex_nibble(text[i * 2 + 1])
		if !ok1 || !ok2 {
			delete(data, ctx.allocator)
			return nil, .Syntax_Error
		}
		data[i] = (hi << 4) | lo
	}
	return program_own_bytes(ctx.prog, data)
}

@(private, require_results)
hex_nibble :: proc(c: u8) -> (u8, bool) {
	if c >= '0' && c <= '9' {
		return c - '0', true
	}
	if c >= 'a' && c <= 'f' {
		return c - 'a' + 10, true
	}
	if c >= 'A' && c <= 'F' {
		return c - 'A' + 10, true
	}
	return 0, false
}

@(private, require_results)
scalar_call_valid :: proc(name: string, arg_count: int, star: bool) -> bool {
	if star {
		return false
	}
	if catalog_eq_fold(name, "abs") || catalog_eq_fold(name, "length") ||
		catalog_eq_fold(name, "lower") || catalog_eq_fold(name, "upper") ||
		catalog_eq_fold(name, "typeof") || catalog_eq_fold(name, "hex") ||
		catalog_eq_fold(name, "quote") {
		return arg_count == 1
	}
	if catalog_eq_fold(name, "substr") || catalog_eq_fold(name, "substring") {
		return arg_count == 2 || arg_count == 3
	}
	if catalog_eq_fold(name, "coalesce") {
		return arg_count >= 1
	}
	if catalog_eq_fold(name, "ifnull") || catalog_eq_fold(name, "nullif") ||
		catalog_eq_fold(name, "instr") {
		return arg_count == 2
	}
	if catalog_eq_fold(name, "trim") || catalog_eq_fold(name, "ltrim") ||
		catalog_eq_fold(name, "rtrim") || catalog_eq_fold(name, "round") {
		return arg_count == 1 || arg_count == 2
	}
	if catalog_eq_fold(name, "replace") {
		return arg_count == 3
	}
	if catalog_eq_fold(name, "min") || catalog_eq_fold(name, "max") {
		return arg_count >= 2
	}
	return false
}

@(private, require_results)
compile_call_expr :: proc(ctx: ^Compile_Ctx, id: Expr_Id, dest: i32) -> Error {
	expr := ast_expr(ctx.ast, id)
	if expr == nil {
		return .Invalid_Argument
	}
	call, ok := expr.data.(Call_Expr)
	if !ok {
		return .Invalid_Argument
	}
	if ctx.grouped_mode && ctx.agg_by_expr != nil && int(id) < len(ctx.agg_by_expr) {
		agg_slot := ctx.agg_by_expr[int(id)]
		if agg_slot > 0 {
			emit(ctx, Instruction{
				op = .Copy,
				p1 = dest,
				p2 = ctx.aggs[agg_slot - 1].result_reg,
			})
			return .None
		}
	}
	if call.filter != EXPR_NONE || call.over_index >= 0 {
		return .Unsupported_Query
	}
	if len(call.schema) > 0 && !catalog_eq_fold(call.schema, "main") {
		return .Unsupported_Query
	}
	if !scalar_call_valid(call.name, call.arg_count, call.star) {
		return .Unsupported_Query
	}
	arg_start := alloc_regs(ctx, i32(call.arg_count))
	args := ast_expr_ids(ctx.ast, call.arg_start, call.arg_count)
	if call.arg_count > 0 && (len(args) != call.arg_count) {
		return .Invalid_Argument
	}
	for i in 0 ..< call.arg_count {
		if err := compile_expr(ctx, args[i], arg_start + i32(i)); err != .None {
			return err
		}
	}
	emit(ctx, Instruction{
		op = .Function,
		p1 = dest,
		p2 = arg_start,
		p3 = i32(call.arg_count),
		p4 = call.name,
	})
	return .None
}

@(private, require_results)
compile_case_expr :: proc(ctx: ^Compile_Ctx, id: Expr_Id, dest: i32) -> Error {
	expr := ast_expr(ctx.ast, id)
	if expr == nil {
		return .Invalid_Argument
	}
	ce, ok := expr.data.(Case_Expr)
	if !ok {
		return .Invalid_Argument
	}
	end_label := new_label(ctx)
	base_reg: i32 = -1
	if ce.base != EXPR_NONE {
		base_reg = alloc_reg(ctx)
		if err := compile_expr(ctx, ce.base, base_reg); err != .None {
			return err
		}
	}
	pairs := ast_expr_ids(ctx.ast, ce.when_start, ce.when_count * 2)
	if len(pairs) != ce.when_count * 2 {
		return .Invalid_Argument
	}
	for i in 0 ..< ce.when_count {
		when_id := pairs[i * 2]
		then_id := pairs[i * 2 + 1]
		next_when := new_label(ctx)
		if base_reg >= 0 {
			when_reg := alloc_reg(ctx)
			if err := compile_expr(ctx, when_id, when_reg); err != .None {
				return err
			}
			cond_reg := alloc_reg(ctx)
			emit(ctx, Instruction{
				op = .Eq,
				p1 = cond_reg,
				p2 = base_reg,
				p3 = when_reg,
			})
			emit_jump(ctx, .If_Not, cond_reg, next_when)
		} else {
			cond_reg := alloc_reg(ctx)
			if err := compile_expr(ctx, when_id, cond_reg); err != .None {
				return err
			}
			emit_jump(ctx, .If_Not, cond_reg, next_when)
		}
		if err := compile_expr(ctx, then_id, dest); err != .None {
			return err
		}
		emit_jump(ctx, .Goto, 0, end_label)
		define_label(ctx, next_when)
	}
	if ce.else_expr != EXPR_NONE {
		if err := compile_expr(ctx, ce.else_expr, dest); err != .None {
			return err
		}
	} else {
		emit(ctx, Instruction{op = .Null, p1 = dest})
	}
	define_label(ctx, end_label)
	return .None
}

@(private, require_results)
compile_column_expr :: proc(ctx: ^Compile_Ctx, col: Column_Expr, dest: i32) -> Error {
	item_idx, col_idx, is_rowid, err := resolve_column(ctx, col)
	if err != .None {
		return err
	}
	if !is_rowid && try_group_match_column(ctx, item_idx, col_idx, dest) {
		return .None
	}
	plan := &ctx.from[item_idx]
	if is_rowid {
		emit(ctx, Instruction{op = .Copy, p1 = dest, p2 = plan.rowid_reg})
		return .None
	}
	emit(ctx, Instruction{
		op = .Copy,
		p1 = dest,
		p2 = plan.col_base + i32(col_idx),
	})
	return .None
}

// compile_expr emits bytecode evaluating id into register dest.
@(private, require_results)
expr_to_opcode :: proc(op: Binary_Op, is_cmp: ^bool) -> (opcode: Opcode, ok: bool) {
	is_cmp^ = false
	#partial switch op {
	case .Add: return .Add, true
	case .Sub: return .Sub, true
	case .Mul: return .Mul, true
	case .Div: return .Div, true
	case .Mod: return .Mod, true
	case .Concat: return .Concat, true
	case .Bit_And: return .Bit_And, true
	case .Bit_Or: return .Bit_Or, true
	case .Shift_Left: return .Shift_Left, true
	case .Shift_Right: return .Shift_Right, true
	case .And: return .And, true
	case .Or: return .Or, true
	case .Eq: is_cmp^ = true; return .Eq, true
	case .Ne: is_cmp^ = true; return .Ne, true
	case .Lt: is_cmp^ = true; return .Lt, true
	case .Le: is_cmp^ = true; return .Le, true
	case .Gt: is_cmp^ = true; return .Gt, true
	case .Ge: is_cmp^ = true; return .Ge, true
	case .Arrow, .Arrow_Arrow: return .Add, false
	}
	return .Add, false
}

@(private, require_results)
compile_literal_expr :: proc(ctx: ^Compile_Ctx, expr: ^Expr, dest: i32) -> Error {
	lit, ok := expr.data.(Literal_Expr)
	if !ok {
		return .Invalid_Argument
	}
	#partial switch lit.kind {
	case .Null:
		emit(ctx, Instruction{op = .Null, p1 = dest})
	case .Bool:
		emit(ctx, Instruction{op = .Integer, p1 = dest, p4 = i64(1 if lit.bool_val else 0)})
	case .Int:
		emit(ctx, Instruction{op = .Integer, p1 = dest, p4 = lit.int_val})
	case .Float:
		emit(ctx, Instruction{op = .Real, p1 = dest, p4 = lit.float_val})
	case .String:
		emit(ctx, Instruction{op = .String, p1 = dest, p4 = lit.text})
	case .Blob:
		bytes, berr := decode_blob_literal(ctx, lit.text)
		if berr != .None {
			return berr
		}
		emit(ctx, Instruction{op = .Blob, p1 = dest, p4 = bytes})
	}
	return ctx.err
}

@(private, require_results)
compile_unary_expr :: proc(ctx: ^Compile_Ctx, expr: ^Expr, dest: i32) -> Error {
	un, ok := expr.data.(Unary_Expr)
	if !ok {
		return .Invalid_Argument
	}
	tmp := alloc_reg(ctx)
	if err := compile_expr(ctx, un.operand, tmp); err != .None {
		return err
	}
	if un.op == .Pos {
		emit(ctx, Instruction{op = .Copy, p1 = dest, p2 = tmp})
		return .None
	}
	op: Opcode = .Neg
	#partial switch un.op {
	case .Neg: op = .Neg
	case .Bit_Not: op = .Bit_Not
	case .Not: op = .Not
	}
	emit(ctx, Instruction{op = op, p1 = dest, p2 = tmp})
	return .None
}

@(private, require_results)
compile_binary_expr :: proc(ctx: ^Compile_Ctx, expr: ^Expr, dest: i32) -> Error {
	bin, ok := expr.data.(Binary_Expr)
	if !ok {
		return .Invalid_Argument
	}
	is_cmp := false
	op, valid := expr_to_opcode(bin.op, &is_cmp)
	if !valid {
		return .Unsupported_Query
	}
	left := alloc_reg(ctx)
	right := alloc_reg(ctx)
	if err := compile_expr(ctx, bin.left, left); err != .None {
		return err
	}
	if err := compile_expr(ctx, bin.right, right); err != .None {
		return err
	}
	if is_cmp {
		apply_compare_affinity(ctx, bin.left, left, bin.right, right)
	}
	emit(ctx, Instruction{op = op, p1 = dest, p2 = left, p3 = right})
	return ctx.err
}

@(private, require_results)
compile_expr :: proc(ctx: ^Compile_Ctx, id: Expr_Id, dest: i32) -> Error {
	if ctx.err != .None {
		return ctx.err
	}
	expr := ast_expr(ctx.ast, id)
	if expr == nil {
		return .Invalid_Argument
	}
	if try_group_match(ctx, id, dest) {
		return .None
	}
	switch expr.kind {
	case .Literal:
		return compile_literal_expr(ctx, expr, dest)
	case .Column:
		col, ok := expr.data.(Column_Expr)
		if !ok {
			return .Invalid_Argument
		}
		return compile_column_expr(ctx, col, dest)
	case .Param:
		if int(id) >= len(ctx.param_slots) || ctx.param_slots[int(id)] == 0 {
			return .Invalid_Argument
		}
		emit(ctx, Instruction{op = .Param, p1 = dest, p2 = ctx.param_slots[int(id)]})
		return ctx.err
	case .Unary:
		return compile_unary_expr(ctx, expr, dest)
	case .Binary:
		return compile_binary_expr(ctx, expr, dest)
	case .Is:
		return compile_is_expr(ctx, expr, dest)
	case .In:
		return compile_in_expr(ctx, expr, dest)
	case .Between:
		return compile_between_expr(ctx, expr, dest)
	case .Like:
		return compile_like_expr(ctx, expr, dest)
	case .Case:
		return compile_case_expr(ctx, id, dest)
	case .Cast:
		cast_e, ok := expr.data.(Cast_Expr)
		if !ok {
			return .Invalid_Argument
		}
		tmp := alloc_reg(ctx)
		if err := compile_expr(ctx, cast_e.operand, tmp); err != .None {
			return err
		}
		emit(ctx, Instruction{op = .Cast, p1 = dest, p2 = tmp, p4 = cast_e.type_name})
		return ctx.err
	case .Call:
		return compile_call_expr(ctx, id, dest)
	case .Collate:
		coll, ok := expr.data.(Collate_Expr)
		if !ok {
			return .Invalid_Argument
		}
		if len(coll.collation) > 0 && !catalog_eq_fold(coll.collation, "BINARY") {
			return .Unsupported_Query
		}
		return compile_expr(ctx, coll.operand, dest)
	case .Row, .Subquery, .Exists:
		return .Unsupported_Query
	}
	return ctx.err
}

