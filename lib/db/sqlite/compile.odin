// SELECT bytecode compiler: planning, joins, grouping and output pipeline.
package sqlite

import "base:runtime"

// Program is the immutable compiled bytecode and metadata of a statement.
Program :: struct {
	ops:          [dynamic]Instruction,
	result_names: [dynamic]string,
	param_names:  [dynamic]string,
	sort_specs:   [dynamic]Sort_Spec,
	agg_specs:    [dynamic]Agg_Spec,
	owned_bytes:  [dynamic][]u8,
	max_regs:     int,
	cursor_count: int,
	sorter_count: int,
	agg_count:    int,
	result_count: int,
	allocator:    runtime.Allocator,
}

@(private, require_results)
program_init :: proc(prog: ^Program, allocator: runtime.Allocator) -> Error {
	if prog == nil {
		return .Invalid_Argument
	}
	prog^ = {}
	prog.allocator = allocator
	ok := true
	ops, e1 := make([dynamic]Instruction, 0, 32, allocator)
	if e1 != nil { ok = false }
	names, e2 := make([dynamic]string, 0, 8, allocator)
	if e2 != nil { ok = false }
	params, e3 := make([dynamic]string, 0, 4, allocator)
	if e3 != nil { ok = false }
	sorts, e4 := make([dynamic]Sort_Spec, 0, 4, allocator)
	if e4 != nil { ok = false }
	aggs, e5 := make([dynamic]Agg_Spec, 0, 4, allocator)
	if e5 != nil { ok = false }
	owned, e6 := make([dynamic][]u8, 0, 4, allocator)
	if e6 != nil { ok = false }
	if !ok {
		if e1 == nil { delete(ops) }
		if e2 == nil { delete(names) }
		if e3 == nil { delete(params) }
		if e4 == nil { delete(sorts) }
		if e5 == nil { delete(aggs) }
		if e6 == nil { delete(owned) }
		prog^ = {}
		return .Out_Of_Memory
	}
	prog.ops = ops
	prog.result_names = names
	prog.param_names = params
	prog.sort_specs = sorts
	prog.agg_specs = aggs
	prog.owned_bytes = owned
	if _, aerr := append(&prog.param_names, ""); aerr != nil {
		program_destroy(prog)
		return .Out_Of_Memory
	}
	return .None
}

@(private)
program_destroy :: proc(prog: ^Program) {
	if prog == nil {
		return
	}
	allocator := prog.allocator
	for i in 0 ..< len(prog.owned_bytes) {
		b := prog.owned_bytes[i]
		if raw_data(b) != nil {
			delete(b, allocator)
		}
	}
	if raw_data(prog.owned_bytes) != nil { delete(prog.owned_bytes) }
	if raw_data(prog.sort_specs) != nil { delete(prog.sort_specs) }
	if raw_data(prog.agg_specs) != nil { delete(prog.agg_specs) }
	if raw_data(prog.param_names) != nil { delete(prog.param_names) }
	if raw_data(prog.result_names) != nil { delete(prog.result_names) }
	if raw_data(prog.ops) != nil { delete(prog.ops) }
	prog^ = {}
}

@(private, require_results)
program_own_bytes :: proc(prog: ^Program, data: []u8) -> ([]u8, Error) {
	if raw_data(data) == nil {
		return data, .None
	}
	if _, aerr := append(&prog.owned_bytes, data); aerr != nil {
		delete(data, prog.allocator)
		return nil, .Out_Of_Memory
	}
	return data, .None
}

@(private, require_results)
program_alloc_bytes :: proc(prog: ^Program, n: int, zeroed: bool) -> ([]u8, Error) {
	if n <= 0 {
		return nil, .None
	}
	data, aerr := make([]u8, n, prog.allocator)
	if aerr != nil {
		return nil, .Out_Of_Memory
	}
	if !zeroed {
		// make already zero-initializes; kept for call-site clarity.
	}
	return program_own_bytes(prog, data)
}

@(private, require_results)
program_add_sort_spec :: proc(prog: ^Program, spec: Sort_Spec) -> (i32, Error) {
	idx := i32(len(prog.sort_specs))
	if _, aerr := append(&prog.sort_specs, spec); aerr != nil {
		return 0, .Out_Of_Memory
	}
	return idx, .None
}

@(private, require_results)
program_add_agg_spec :: proc(prog: ^Program, spec: Agg_Spec) -> (i32, Error) {
	idx := i32(len(prog.agg_specs))
	if _, aerr := append(&prog.agg_specs, spec); aerr != nil {
		return 0, .Out_Of_Memory
	}
	return idx, .None
}

@(private)
Fixup :: struct {
	label:     i32,
	instr_idx: int,
}

Leaf_Mode :: enum u8 {
	Plain,
	Group,
}

Output_Mode :: enum u8 {
	Direct,
	Sort,
	Distinct,
	Distinct_Then_Sort,
}

Output_Plan :: struct {
	mode:     Output_Mode,
	sorter_a: i32,
	sorter_b: i32,
	spec_a:   i32,
	spec_b:   i32,
}

From_Plan :: struct {
	table:         ^Table_Def,
	item:          ^From_Item,
	cursor:        i32,
	col_base:      i32,
	rowid_reg:     i32,
	found_reg:     i32,
	cond_reg:      i32,
	join_kind:     Join_Kind,
	is_left:       bool,
	on_expr:       Expr_Id,
}

Result_Item :: struct {
	is_star_col: bool,
	star_item:   i32,
	star_col:    i32,
	expr:        Expr_Id,
	alias:       string,
	name:        string,
}

Agg_Info :: struct {
	expr:       Expr_Id,
	kind:       Agg_Kind,
	dedup:      bool,
	arg_expr:   Expr_Id,
	arg_reg:    i32,
	result_reg: i32,
}

@(private)
Compile_Ctx :: struct {
	prog:             ^Program,
	ast:              ^AST,
	db:               ^DB,
	sel:              ^Select_Stmt,
	allocator:        runtime.Allocator,
	err:              Error,
	labels:           [dynamic]i32,
	fixups:           [dynamic]Fixup,
	next_reg:         i32,
	max_reg:          i32,
	param_slots:      []i32,
	from:             [dynamic]From_Plan,
	result_items:     [dynamic]Result_Item,
	aggs:             [dynamic]Agg_Info,
	agg_by_expr:      []i32,
	group_exprs:      []Expr_Id,
	grouped_mode:     bool,
	group_key_start:  i32,
	agg_arg_start:    i32,
	agg_result_start: i32,
	result_reg_start: i32,
	result_count:     i32,
	order_reg_start:  i32,
	order_count:      i32,
	limit_reg:        i32,
	offset_reg:       i32,
	zero_reg:         i32,
	one_reg:          i32,
	prev_key_start:   i32,
	output_plan:      Output_Plan,
	next_sorter:      i32,
	input_sorter:     i32,
	input_sort_spec:  i32,
	leaf_mode:        Leaf_Mode,
	end_label:        i32,
	extra_cursor:     i32,
}

@(private, require_results)
compile_ctx_init :: proc(ctx: ^Compile_Ctx, prog: ^Program, ast: ^AST, db: ^DB) -> Error {
	ctx^ = {}
	ctx.prog = prog
	ctx.ast = ast
	ctx.db = db
	ctx.allocator = prog.allocator
	ctx.group_key_start = 0
	ctx.agg_arg_start = 0
	ctx.agg_result_start = 0
	ctx.extra_cursor = -1
	labels, e1 := make([dynamic]i32, 0, 64, ctx.allocator)
	fixups, e2 := make([dynamic]Fixup, 0, 64, ctx.allocator)
	from, e3 := make([dynamic]From_Plan, 0, 4, ctx.allocator)
	results, e4 := make([dynamic]Result_Item, 0, 8, ctx.allocator)
	aggs, e5 := make([dynamic]Agg_Info, 0, 4, ctx.allocator)
	if e1 != nil || e2 != nil || e3 != nil || e4 != nil || e5 != nil {
		if e1 == nil { delete(labels) }
		if e2 == nil { delete(fixups) }
		if e3 == nil { delete(from) }
		if e4 == nil { delete(results) }
		if e5 == nil { delete(aggs) }
		ctx^ = {}
		return .Out_Of_Memory
	}
	ctx.labels = labels
	ctx.fixups = fixups
	ctx.from = from
	ctx.result_items = results
	ctx.aggs = aggs
	return .None
}

@(private)
compile_ctx_destroy :: proc(ctx: ^Compile_Ctx) {
	if ctx == nil {
		return
	}
	if raw_data(ctx.labels) != nil { delete(ctx.labels) }
	if raw_data(ctx.fixups) != nil { delete(ctx.fixups) }
	if raw_data(ctx.from) != nil { delete(ctx.from) }
	if raw_data(ctx.result_items) != nil { delete(ctx.result_items) }
	if raw_data(ctx.aggs) != nil { delete(ctx.aggs) }
	if raw_data(ctx.param_slots) != nil { delete(ctx.param_slots, ctx.allocator) }
	if raw_data(ctx.agg_by_expr) != nil { delete(ctx.agg_by_expr, ctx.allocator) }
	ctx^ = {}
}

@(private)
emit :: proc(ctx: ^Compile_Ctx, instr: Instruction) {
	if ctx.err != .None {
		return
	}
	if _, aerr := append(&ctx.prog.ops, instr); aerr != nil {
		ctx.err = .Out_Of_Memory
	}
}

@(private)
emit_jump :: proc(ctx: ^Compile_Ctx, op: Opcode, p1: i32, label: i32) {
	if ctx.err != .None {
		return
	}
	idx := len(ctx.prog.ops)
	if _, aerr := append(&ctx.prog.ops, Instruction{op = op, p1 = p1, p2 = 0}); aerr != nil {
		ctx.err = .Out_Of_Memory
		return
	}
	if _, ferr := append(&ctx.fixups, Fixup{label = label, instr_idx = idx}); ferr != nil {
		ctx.err = .Out_Of_Memory
	}
}

@(private, require_results)
new_label :: proc(ctx: ^Compile_Ctx) -> i32 {
	idx := i32(len(ctx.labels))
	if _, aerr := append(&ctx.labels, i32(-1)); aerr != nil {
		ctx.err = .Out_Of_Memory
	}
	return idx
}

@(private)
define_label :: proc(ctx: ^Compile_Ctx, label: i32) {
	if label >= 0 && int(label) < len(ctx.labels) {
		ctx.labels[int(label)] = i32(len(ctx.prog.ops))
	}
}

@(private, require_results)
alloc_regs :: proc(ctx: ^Compile_Ctx, count: i32) -> i32 {
	start := ctx.next_reg
	if count > 0 {
		ctx.next_reg += count
		if ctx.next_reg > ctx.max_reg {
			ctx.max_reg = ctx.next_reg
		}
	}
	return start
}

@(private, require_results)
alloc_reg :: proc(ctx: ^Compile_Ctx) -> i32 {
	return alloc_regs(ctx, 1)
}

@(private, require_results)
resolve_parameter_slot :: proc(ctx: ^Compile_Ctx, expr_id: Expr_Id, text: string) -> (slot: i32, err: Error) {
	if len(text) == 0 {
		return 0, .Syntax_Error
	}
	max_slot := i32(len(ctx.prog.param_names) - 1)
	if text[0] == '?' {
		if len(text) > 1 {
			n: i32 = 0
			for i in 1 ..< len(text) {
				c := text[i]
				if c < '0' || c > '9' {
					return 0, .Syntax_Error
				}
				n = n * 10 + i32(c - '0')
				if n > 32766 {
					return 0, .Parameter_Out_Of_Range
				}
			}
			if n <= 0 {
				return 0, .Parameter_Out_Of_Range
			}
			slot = n
		} else {
			slot = max_slot + 1
		}
	} else {
		for i := 1; i <= int(max_slot); i += 1 {
			if ctx.prog.param_names[i] == text {
				slot = i32(i)
				break
			}
		}
		if slot == 0 {
			slot = max_slot + 1
		}
	}
	if slot > 32766 {
		return 0, .Parameter_Out_Of_Range
	}
	for len(ctx.prog.param_names) <= int(slot) {
		if _, aerr := append(&ctx.prog.param_names, ""); aerr != nil {
			return 0, .Out_Of_Memory
		}
	}
	if text[0] == '?' && len(text) == 1 {
		// Anonymous parameters have no name for bind_parameter_index.
	} else if len(ctx.prog.param_names[int(slot)]) == 0 {
		ctx.prog.param_names[int(slot)] = text
	}
	ctx.param_slots[int(expr_id)] = slot
	return slot, .None
}

@(private, require_results)
assign_parameters :: proc(ctx: ^Compile_Ctx) -> Error {
	count := len(ctx.ast.exprs)
	slots, aerr := make([]i32, count, ctx.allocator)
	if aerr != nil {
		return .Out_Of_Memory
	}
	ctx.param_slots = slots
	for i in 1 ..< count {
		expr := &ctx.ast.exprs[i]
		if expr.kind != .Param {
			continue
		}
		d, ok := expr.data.(Param_Expr)
		if !ok {
			continue
		}
		_, err := resolve_parameter_slot(ctx, Expr_Id(i), d.text)
		if err != .None {
			return err
		}
	}
	return .None
}

@(private, require_results)
expr_name_default :: proc(ast: ^AST, id: Expr_Id) -> string {
	expr := ast_expr(ast, id)
	if expr == nil {
		return ""
	}
	if col, ok := expr.data.(Column_Expr); ok {
		return col.name
	}
	if call, ok := expr.data.(Call_Expr); ok {
		return call.name
	}
	return ""
}

@(private, require_results)
join_using_has :: proc(ctx: ^Compile_Ctx, level: int, name: string) -> bool {
	if level <= 0 || level >= len(ctx.from) {
		return false
	}
	plan := &ctx.from[level]
	if plan.item.using_count > 0 {
		for i in 0 ..< plan.item.using_count {
			idx := plan.item.using_start + i
			if idx >= 0 && idx < len(ctx.ast.names) &&
				catalog_eq_fold(ctx.ast.names[idx], name) {
				return true
			}
		}
	}
	if plan.item.natural {
		for i in 0 ..< level {
			table := ctx.from[i].table
			for col in table.columns {
				if catalog_eq_fold(col.name, name) {
					return true
				}
			}
		}
	}
	return false
}

@(private, require_results)
expand_result_items :: proc(ctx: ^Compile_Ctx) -> Error {
	sel := ctx.sel
	for idx in 0 ..< sel.result_count {
		rc := ctx.ast.result_cols[sel.result_start + idx]
		if rc.star {
			if rc.table_star != "" {
				found := -1
				for i in 0 ..< len(ctx.from) {
					p := &ctx.from[i]
					name := p.item.alias
					if len(name) == 0 {
						name = p.table.name
					}
					if catalog_eq_fold(name, rc.table_star) ||
						catalog_eq_fold(p.table.name, rc.table_star) {
						found = i
						break
					}
				}
				if found < 0 {
					return .No_Such_Table
				}
				table := ctx.from[found].table
				for c in 0 ..< len(table.columns) {
					item := Result_Item{
						is_star_col = true,
						star_item = i32(found),
						star_col = i32(c),
						name = table.columns[c].name,
					}
					if _, aerr := append(&ctx.result_items, item); aerr != nil {
						return .Out_Of_Memory
					}
					if _, nerr := append(&ctx.prog.result_names, item.name); nerr != nil {
						return .Out_Of_Memory
					}
				}
			} else {
				if len(ctx.from) == 0 {
					return .Syntax_Error
				}
				for fi in 0 ..< len(ctx.from) {
					table := ctx.from[fi].table
					for c in 0 ..< len(table.columns) {
						if fi > 0 && join_using_has(ctx, fi, table.columns[c].name) {
							continue
						}
						item := Result_Item{
							is_star_col = true,
							star_item = i32(fi),
							star_col = i32(c),
							name = table.columns[c].name,
						}
						if _, aerr := append(&ctx.result_items, item); aerr != nil {
							return .Out_Of_Memory
						}
						if _, nerr := append(&ctx.prog.result_names, item.name); nerr != nil {
							return .Out_Of_Memory
						}
					}
				}
			}
		} else {
			item := Result_Item{expr = rc.expr, alias = rc.alias}
			name := rc.alias
			if len(name) == 0 {
				name = expr_name_default(ctx.ast, rc.expr)
			}
			item.name = name
			if _, aerr := append(&ctx.result_items, item); aerr != nil {
				return .Out_Of_Memory
			}
			if _, nerr := append(&ctx.prog.result_names, name); nerr != nil {
				return .Out_Of_Memory
			}
		}
	}
	ctx.result_count = i32(len(ctx.result_items))
	ctx.result_reg_start = alloc_regs(ctx, ctx.result_count)
	ctx.order_count = i32(sel.order_count)
	if ctx.order_count > 0 {
		ctx.order_reg_start = alloc_regs(ctx, ctx.order_count)
	} else {
		ctx.order_reg_start = ctx.next_reg
	}
	return .None
}

@(private, require_results)
plan_from :: proc(ctx: ^Compile_Ctx) -> Error {
	sel := ctx.sel
	for i in 0 ..< sel.from_count {
		item := &ctx.ast.from_items[sel.from_start + i]
		if item.subquery != STMT_NONE {
			return .Unsupported_Query
		}
		table, ok := catalog_lookup(&ctx.db.catalog, item.table)
		if !ok {
			return .No_Such_Table
		}
		if table.without_rowid {
			return .Unsupported_Query
		}
		join_kind := item.join
		if i == 0 {
			join_kind = .First
		}
		if join_kind == .Right || join_kind == .Full {
			return .Unsupported_Query
		}
		col_base := alloc_regs(ctx, i32(len(table.columns)))
		rowid_reg := alloc_reg(ctx)
		found_reg := alloc_reg(ctx)
		cond_reg := alloc_reg(ctx)
		plan := From_Plan{
			table = table,
			item = item,
			cursor = i32(i),
			col_base = col_base,
			rowid_reg = rowid_reg,
			found_reg = found_reg,
			cond_reg = cond_reg,
			join_kind = join_kind,
			is_left = join_kind == .Left,
			on_expr = item.on_expr,
		}
		if _, aerr := append(&ctx.from, plan); aerr != nil {
			return .Out_Of_Memory
		}
	}
	ctx.prog.cursor_count = len(ctx.from)
	return .None
}

