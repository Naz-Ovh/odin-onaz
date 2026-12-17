// Flat, index-addressed SQL AST owned by AST's contiguous dynamic pools.
package turso

import "base:runtime"
import "core:strings"

// Expr_Id and Stmt_Id index AST pools; zero is the absent sentinel.
Expr_Id :: distinct u32
Stmt_Id :: distinct u32
EXPR_NONE :: Expr_Id(0)
STMT_NONE :: Stmt_Id(0)

Literal_Kind :: enum u8 { Null, Bool, Int, Float, String, Blob }

// Literal_Expr keeps parsed scalar values; text borrows SQL or AST-owned bytes.
Literal_Expr :: struct {
	kind:      Literal_Kind,
	bool_val:  bool,
	int_val:   i64,
	float_val: f64,
	text:      string,
}

Column_Expr :: struct { schema: string, table: string, name: string }
Param_Expr :: struct { text: string }

Unary_Op :: enum u8 { Neg, Pos, Bit_Not, Not }
Unary_Expr :: struct { op: Unary_Op, operand: Expr_Id }

Binary_Op :: enum u8 {
	Add, Sub, Mul, Div, Mod, Concat,
	Eq, Ne, Lt, Le, Gt, Ge,
	Bit_And, Bit_Or, Shift_Left, Shift_Right,
	And, Or, Arrow, Arrow_Arrow,
}
Binary_Expr :: struct { op: Binary_Op, left: Expr_Id, right: Expr_Id }

// Is_Expr covers IS [NOT] NULL and IS [NOT] expr; rhs is EXPR_NONE for NULL.
Is_Expr :: struct { operand: Expr_Id, rhs: Expr_Id, negated: bool }

// In_Expr covers [NOT] IN (list), (subquery), or a table name.
In_Expr :: struct {
	operand:    Expr_Id,
	negated:    bool,
	list_start: int,
	list_count: int,
	subquery:   Stmt_Id,
	table_name: string,
	has_list:   bool,
}

Between_Expr :: struct { operand, low, high: Expr_Id, negated: bool }

Like_Op :: enum u8 { Like, Glob, Match, Regexp }
Like_Expr :: struct {
	operand: Expr_Id,
	pattern: Expr_Id,
	escape:  Expr_Id,
	negated: bool,
	op:      Like_Op,
}

// Case_Expr stores WHEN/THEN pairs in expr_lists as when_count * 2 entries.
Case_Expr :: struct {
	base:       Expr_Id,
	else_expr:  Expr_Id,
	when_start: int,
	when_count: int,
}

Cast_Expr :: struct { operand: Expr_Id, type_name: string }
Row_Expr :: struct { start: int, count: int }
Collate_Expr :: struct { operand: Expr_Id, collation: string }

// Call_Expr references ast.windows by over_index (-1 when absent).
Call_Expr :: struct {
	schema:     string,
	name:       string,
	arg_start:  int,
	arg_count:  int,
	distinct_mode:   bool,
	star:       bool,
	filter:     Expr_Id,
	over_index: int,
}

Subquery_Expr :: struct { stmt: Stmt_Id }
Exists_Expr :: struct { stmt: Stmt_Id }

Expr_Kind :: enum u8 {
	Literal, Column, Param, Unary, Binary, Is, In, Between,
	Like, Case, Cast, Call, Row, Collate, Subquery, Exists,
}

Expr_Data :: union {
	Literal_Expr, Column_Expr, Param_Expr, Unary_Expr, Binary_Expr,
	Is_Expr, In_Expr, Between_Expr, Like_Expr, Case_Expr, Cast_Expr,
	Call_Expr, Row_Expr, Collate_Expr, Subquery_Expr, Exists_Expr,
}

Expr :: struct { kind: Expr_Kind, data: Expr_Data }

Window_Frame_Kind :: enum u8 { None, Rows, Range, Groups }

Window_Bound_Kind :: enum u8 {
	Unbounded_Preceding, Preceding, Current_Row, Following, Unbounded_Following,
}
Window_Bound :: struct { kind: Window_Bound_Kind, expr: Expr_Id }

// Window_Spec describes one OVER clause. index ranges point into AST pools.
Window_Spec :: struct {
	name:            string,
	partition_start: int,
	partition_count: int,
	order_start:     int,
	order_count:     int,
	frame_kind:      Window_Frame_Kind,
	has_frame:       bool,
	frame_start:     Window_Bound,
	frame_end:       Window_Bound,
}

Distinct_Mode :: enum u8 { Default, All, Distinct }
Compound_Op :: enum u8 { None, Union, Intersect, Except }
Join_Kind :: enum u8 { First, Comma, Inner, Left, Right, Full, Cross }
Nulls_Order :: enum u8 { Default, First, Last }
Conflict_Action :: enum u8 {
	None, Rollback, Abort, Fail, Ignore, Replace,
	Set_Null, Set_Default, Cascade, Restrict, No_Action,
}
Materialized_Mode :: enum u8 { Default, Materialized, Not_Materialized }
Transaction_Mode :: enum u8 { Default, Deferred, Immediate, Exclusive }
Drop_Object_Kind :: enum u8 { Table, Index, View, Trigger }
Pragma_Value_Kind :: enum u8 { None, Name, String, Number }

Result_Column :: struct {
	expr:       Expr_Id,
	alias:      string,
	star:       bool,
	table_star: string,
}

From_Item :: struct {
	schema:      string,
	table:       string,
	alias:       string,
	subquery:    Stmt_Id,
	join:        Join_Kind,
	natural:     bool,
	on_expr:     Expr_Id,
	using_start: int,
	using_count: int,
}

Order_Term :: struct { expr: Expr_Id, desc: bool, nulls: Nulls_Order }
Assignment :: struct { column: string, expr: Expr_Id }

CTE :: struct {
	name:         string,
	column_start: int,
	column_count: int,
	select_stmt:  Stmt_Id,
	materialized: Materialized_Mode,
}

Column_Def :: struct {
	name:             string,
	type_name:        string,
	primary_key:      bool,
	auto_increment:   bool,
	not_null:         bool,
	unique:           bool,
	has_default:      bool,
	default_expr:     Expr_Id,
	has_check:        bool,
	check_expr:       Expr_Id,
	collation:        string,
	ref_table:        string,
	ref_col_start:    int,
	ref_col_count:    int,
	on_delete:        Conflict_Action,
	on_update:        Conflict_Action,
	generated:        bool,
	generated_stored: bool,
	generated_expr:   Expr_Id,
}

Table_Constraint_Kind :: enum u8 { Primary_Key, Unique, Check, Foreign_Key }
Table_Constraint :: struct {
	kind:          Table_Constraint_Kind,
	name:          string,
	col_start:     int,
	col_count:     int,
	check_expr:    Expr_Id,
	ref_table:     string,
	ref_col_start: int,
	ref_col_count: int,
	on_delete:     Conflict_Action,
	on_update:     Conflict_Action,
}

Index_Col :: struct { expr: Expr_Id, desc: bool, collation: string }
Row_Values :: struct { start: int, count: int }

Upsert_Clause :: struct {
	has_target:   bool,
	target_start: int,
	target_count: int,
	target_where: Expr_Id,
	do_update:    bool,
	assign_start: int,
	assign_count: int,
	where_expr:        Expr_Id,
}

Select_Stmt :: struct {
	cte_start:     int,
	cte_count:     int,
	cte_recursive: bool,
	distinct_mode:      Distinct_Mode,
	result_start:  int,
	result_count:  int,
	from_start:    int,
	from_count:    int,
	where_expr:         Expr_Id,
	group_start:   int,
	group_count:   int,
	having:        Expr_Id,
	compound_op:   Compound_Op,
	compound_all:  bool,
	next_compound: Stmt_Id,
	order_start:   int,
	order_count:   int,
	limit:         Expr_Id,
	offset:        Expr_Id,
}

Insert_Stmt :: struct {
	cte_start:       int,
	cte_count:       int,
	cte_recursive:   bool,
	conflict:        Conflict_Action,
	schema:          string,
	table:           string,
	alias:           string,
	col_start:       int,
	col_count:       int,
	has_values:      bool,
	row_start:       int,
	row_count:       int,
	select_stmt:     Stmt_Id,
	default_values:  bool,
	upsert_start:    int,
	upsert_count:    int,
	returning_start: int,
	returning_count: int,
}

Update_Stmt :: struct {
	cte_start:       int,
	cte_count:       int,
	cte_recursive:   bool,
	conflict:        Conflict_Action,
	schema:          string,
	table:           string,
	alias:           string,
	assign_start:    int,
	assign_count:    int,
	from_start:      int,
	from_count:      int,
	where_expr:           Expr_Id,
	order_start:     int,
	order_count:     int,
	limit:           Expr_Id,
	offset:          Expr_Id,
	returning_start: int,
	returning_count: int,
}

Delete_Stmt :: struct {
	cte_start:       int,
	cte_count:       int,
	cte_recursive:   bool,
	schema:          string,
	table:           string,
	alias:           string,
	where_expr:           Expr_Id,
	order_start:     int,
	order_count:     int,
	limit:           Expr_Id,
	offset:          Expr_Id,
	returning_start: int,
	returning_count: int,
}

Create_Table_Stmt :: struct {
	temporary:        bool,
	if_not_exists:    bool,
	schema:           string,
	name:             string,
	column_start:     int,
	column_count:     int,
	constraint_start: int,
	constraint_count: int,
	without_rowid:    bool,
	strict:           bool,
	as_select:        Stmt_Id,
}

Create_Index_Stmt :: struct {
	temporary:     bool,
	unique:        bool,
	if_not_exists: bool,
	schema:        string,
	name:          string,
	table:         string,
	col_start:     int,
	col_count:     int,
	where_expr:         Expr_Id,
}

Create_View_Stmt :: struct {
	temporary:     bool,
	if_not_exists: bool,
	schema:        string,
	name:          string,
	column_start:  int,
	column_count:  int,
	select_stmt:   Stmt_Id,
}

Drop_Stmt :: struct { kind: Drop_Object_Kind, if_exists: bool, schema: string, name: string }
Begin_Stmt :: struct { mode: Transaction_Mode }
Commit_Stmt :: struct { has_transaction: bool }
Rollback_Stmt :: struct { has_transaction: bool, savepoint: string }
Savepoint_Stmt :: struct { name: string }
Release_Stmt :: struct { has_savepoint: bool, name: string }
Explain_Stmt :: struct { query_plan: bool, stmt: Stmt_Id }

Pragma_Stmt :: struct {
	schema:        string,
	name:          string,
	has_value:     bool,
	parenthesized: bool,
	value_kind:    Pragma_Value_Kind,
	value:         string,
}

Ast_Stmt_Kind :: enum u8 {
	Select, Insert, Update, Delete, Create_Table, Create_Index,
	Create_View, Drop, Begin, Commit, Rollback, Savepoint,
	Release, Pragma, Explain,
}

Ast_Stmt_Data :: union {
	Select_Stmt, Insert_Stmt, Update_Stmt, Delete_Stmt,
	Create_Table_Stmt, Create_Index_Stmt, Create_View_Stmt, Drop_Stmt,
	Begin_Stmt, Commit_Stmt, Rollback_Stmt, Savepoint_Stmt,
	Release_Stmt, Pragma_Stmt, Explain_Stmt,
}

Ast_Stmt :: struct { kind: Ast_Stmt_Kind, data: Ast_Stmt_Data }

// AST owns every node pool. Pool index 0 is reserved for EXPR_NONE/STMT_NONE.
AST :: struct {
	exprs:             [dynamic]Expr,
	stmts:             [dynamic]Ast_Stmt,
	expr_lists:        [dynamic]Expr_Id,
	columns:           [dynamic]Column_Def,
	result_cols:       [dynamic]Result_Column,
	from_items:        [dynamic]From_Item,
	order_terms:       [dynamic]Order_Term,
	assignments:       [dynamic]Assignment,
	ctes:              [dynamic]CTE,
	names:             [dynamic]string,
	table_constraints: [dynamic]Table_Constraint,
	index_cols:        [dynamic]Index_Col,
	rows:              [dynamic]Row_Values,
	upserts:           [dynamic]Upsert_Clause,
	windows:           [dynamic]Window_Spec,
	owned_strings:     [dynamic]string,
	top_stmts:         [dynamic]Stmt_Id,
	allocator:         runtime.Allocator,
}

// ast_init prepares an empty AST for parsing; the allocator owns all pools.
@(require_results)
ast_init :: proc(ast: ^AST, allocator := context.allocator) -> Error {
	if ast == nil {
		return .Invalid_Argument
	}
	ast^ = {}
	ast.allocator = allocator
	err: runtime.Allocator_Error
	ast.exprs, err = make([dynamic]Expr, 0, 32, allocator)
	if err != nil { ast_destroy(ast); return .Out_Of_Memory }
	ast.stmts, err = make([dynamic]Ast_Stmt, 0, 8, allocator)
	if err != nil { ast_destroy(ast); return .Out_Of_Memory }
	ast.expr_lists, err = make([dynamic]Expr_Id, 0, 16, allocator)
	if err != nil { ast_destroy(ast); return .Out_Of_Memory }
	ast.columns, err = make([dynamic]Column_Def, 0, 8, allocator)
	if err != nil { ast_destroy(ast); return .Out_Of_Memory }
	ast.result_cols, err = make([dynamic]Result_Column, 0, 8, allocator)
	if err != nil { ast_destroy(ast); return .Out_Of_Memory }
	ast.from_items, err = make([dynamic]From_Item, 0, 4, allocator)
	if err != nil { ast_destroy(ast); return .Out_Of_Memory }
	ast.order_terms, err = make([dynamic]Order_Term, 0, 4, allocator)
	if err != nil { ast_destroy(ast); return .Out_Of_Memory }
	ast.assignments, err = make([dynamic]Assignment, 0, 4, allocator)
	if err != nil { ast_destroy(ast); return .Out_Of_Memory }
	ast.ctes, err = make([dynamic]CTE, 0, 4, allocator)
	if err != nil { ast_destroy(ast); return .Out_Of_Memory }
	ast.names, err = make([dynamic]string, 0, 8, allocator)
	if err != nil { ast_destroy(ast); return .Out_Of_Memory }
	ast.table_constraints, err = make([dynamic]Table_Constraint, 0, 4, allocator)
	if err != nil { ast_destroy(ast); return .Out_Of_Memory }
	ast.index_cols, err = make([dynamic]Index_Col, 0, 4, allocator)
	if err != nil { ast_destroy(ast); return .Out_Of_Memory }
	ast.rows, err = make([dynamic]Row_Values, 0, 4, allocator)
	if err != nil { ast_destroy(ast); return .Out_Of_Memory }
	ast.upserts, err = make([dynamic]Upsert_Clause, 0, 2, allocator)
	if err != nil { ast_destroy(ast); return .Out_Of_Memory }
	ast.windows, err = make([dynamic]Window_Spec, 0, 2, allocator)
	if err != nil { ast_destroy(ast); return .Out_Of_Memory }
	ast.owned_strings, err = make([dynamic]string, 0, 4, allocator)
	if err != nil { ast_destroy(ast); return .Out_Of_Memory }
	ast.top_stmts, err = make([dynamic]Stmt_Id, 0, 4, allocator)
	if err != nil { ast_destroy(ast); return .Out_Of_Memory }
	append(&ast.exprs, Expr{})
	append(&ast.stmts, Ast_Stmt{})
	return .None
}

@(private)
ast_free_owned_strings :: proc(ast: ^AST) {
	for s in ast.owned_strings {
		if raw_data(s) != nil {
			delete(s, ast.allocator)
		}
	}
	clear(&ast.owned_strings)
}

// ast_reset clears every pool for reuse while keeping capacity and allocator.
ast_reset :: proc(ast: ^AST) {
	if ast == nil || ast.allocator.procedure == nil {
		return
	}
	ast_free_owned_strings(ast)
	clear(&ast.exprs)
	clear(&ast.stmts)
	clear(&ast.expr_lists)
	clear(&ast.columns)
	clear(&ast.result_cols)
	clear(&ast.from_items)
	clear(&ast.order_terms)
	clear(&ast.assignments)
	clear(&ast.ctes)
	clear(&ast.names)
	clear(&ast.table_constraints)
	clear(&ast.index_cols)
	clear(&ast.rows)
	clear(&ast.upserts)
	clear(&ast.windows)
	clear(&ast.top_stmts)
	append(&ast.exprs, Expr{})
	append(&ast.stmts, Ast_Stmt{})
}

// ast_destroy frees every pool and owned string; safe on a destroyed AST.
ast_destroy :: proc(ast: ^AST) {
	if ast == nil {
		return
	}
	if ast.allocator.procedure == nil {
		ast^ = {}
		return
	}
	ast_free_owned_strings(ast)
	delete(ast.exprs)
	delete(ast.stmts)
	delete(ast.expr_lists)
	delete(ast.columns)
	delete(ast.result_cols)
	delete(ast.from_items)
	delete(ast.order_terms)
	delete(ast.assignments)
	delete(ast.ctes)
	delete(ast.names)
	delete(ast.table_constraints)
	delete(ast.index_cols)
	delete(ast.rows)
	delete(ast.upserts)
	delete(ast.windows)
	delete(ast.owned_strings)
	delete(ast.top_stmts)
	ast^ = {}
}

// ast_own_string copies s into allocator-owned storage tracked by the AST.
@(require_results)
ast_own_string :: proc(ast: ^AST, s: string) -> (owned: string, ok: bool) {
	if len(s) == 0 {
		return "", true
	}
	clone, err := strings.clone(s, ast.allocator)
	if err != nil {
		return "", false
	}
	append(&ast.owned_strings, clone)
	return clone, true
}

// ast_add_expr appends an expression node and returns its handle.
@(require_results)
ast_add_expr :: proc(ast: ^AST, expr: Expr) -> Expr_Id {
	id := Expr_Id(len(ast.exprs))
	append(&ast.exprs, expr)
	return id
}

// ast_add_stmt appends a statement node and returns its handle.
@(require_results)
ast_add_stmt :: proc(ast: ^AST, stmt: Ast_Stmt) -> Stmt_Id {
	id := Stmt_Id(len(ast.stmts))
	append(&ast.stmts, stmt)
	return id
}

// ast_expr returns the node for id, or nil for EXPR_NONE and bad handles.
@(require_results)
ast_expr :: proc(ast: ^AST, id: Expr_Id) -> ^Expr {
	if ast == nil || id == EXPR_NONE || int(id) >= len(ast.exprs) {
		return nil
	}
	return &ast.exprs[int(id)]
}

// ast_stmt returns the node for id, or nil for STMT_NONE and bad handles.
@(require_results)
ast_stmt :: proc(ast: ^AST, id: Stmt_Id) -> ^Ast_Stmt {
	if ast == nil || id == STMT_NONE || int(id) >= len(ast.stmts) {
		return nil
	}
	return &ast.stmts[int(id)]
}

// ast_expr_ids returns a checked slice of the flat expr_lists pool.
@(require_results)
ast_expr_ids :: proc(ast: ^AST, start, count: int) -> []Expr_Id {
	if ast == nil || start < 0 || count < 0 || start + count > len(ast.expr_lists) {
		return nil
	}
	return ast.expr_lists[start:start + count]
}
