// Schema catalog built from sqlite_schema DDL via the Phase 2 parser.
package sqlite

import "base:runtime"
import "core:strings"

// Affinity is SQLite column type affinity used by comparisons and casts.
Affinity :: enum u8 {
	None,
	Text,
	Numeric,
	Integer,
	Real,
}

// Table_Column is one catalog column definition.
Table_Column :: struct {
	name:      string,
	type_name: string,
	affinity:  Affinity,
	ipk:       bool,
}

// Table_Def caches one table's root page and column layout.
Table_Def :: struct {
	name:          string,
	root_page:     u32,
	columns:       []Table_Column,
	rowid_alias:   i32,
	without_rowid: bool,
}

// Index_Def caches one index entry from sqlite_schema.
Index_Def :: struct {
	name:      string,
	table:     string,
	root_page: u32,
	unique:    bool,
	plain:     bool,
	columns:   []string,
}

// Catalog owns table and index definitions loaded from sqlite_schema.
Catalog :: struct {
	tables:        [dynamic]Table_Def,
	indexes:       [dynamic]Index_Def,
	schema_cols:   []Table_Column,
	schema_table:  Table_Def,
	allocator:     runtime.Allocator,
	loaded:        bool,
}

@(private, require_results)
catalog_eq_fold :: proc(a, b: string) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		ca := a[i]
		cb := b[i]
		if ca >= 'A' && ca <= 'Z' {
			ca += 32
		}
		if cb >= 'A' && cb <= 'Z' {
			cb += 32
		}
		if ca != cb {
			return false
		}
	}
	return true
}

@(private, require_results)
catalog_contains_fold :: proc(text: string, lower: string) -> bool {
	if len(lower) == 0 {
		return true
	}
	if len(text) < len(lower) {
		return false
	}
	for start := 0; start + len(lower) <= len(text); start += 1 {
		if catalog_eq_fold(text[start:start + len(lower)], lower) {
			return true
		}
	}
	return false
}

@(private, require_results)
catalog_affinity :: proc(type_name: string) -> Affinity {
	if len(type_name) == 0 {
		return .None
	}
	if catalog_contains_fold(type_name, "int") {
		return .Integer
	}
	if catalog_contains_fold(type_name, "char") ||
		catalog_contains_fold(type_name, "clob") ||
		catalog_contains_fold(type_name, "text") {
		return .Text
	}
	if catalog_contains_fold(type_name, "blob") {
		return .None
	}
	if catalog_contains_fold(type_name, "real") ||
		catalog_contains_fold(type_name, "floa") ||
		catalog_contains_fold(type_name, "doub") {
		return .Real
	}
	return .Numeric
}

@(private, require_results)
catalog_clone_string :: proc(
	s: string,
	allocator: runtime.Allocator,
) -> (cloned: string, err: Error) {
	if len(s) == 0 {
		return "", .None
	}
	out, cerr := strings.clone(s, allocator)
	if cerr != nil {
		return "", .Out_Of_Memory
	}
	return out, .None
}

@(private)
catalog_free_string :: proc(s: string, allocator: runtime.Allocator) {
	if len(s) > 0 && raw_data(s) != nil {
		delete(s, allocator)
	}
}

@(private)
catalog_destroy_entry :: proc(t: ^Table_Def, allocator: runtime.Allocator) {
	if t == nil {
		return
	}
	catalog_free_string(t.name, allocator)
	for col in t.columns {
		catalog_free_string(col.name, allocator)
		catalog_free_string(col.type_name, allocator)
	}
	if raw_data(t.columns) != nil {
		delete(t.columns, allocator)
	}
	t^ = {}
}

@(private)
catalog_destroy_index :: proc(ix: ^Index_Def, allocator: runtime.Allocator) {
	if ix == nil {
		return
	}
	catalog_free_string(ix.name, allocator)
	catalog_free_string(ix.table, allocator)
	for col in ix.columns {
		catalog_free_string(col, allocator)
	}
	if raw_data(ix.columns) != nil {
		delete(ix.columns, allocator)
	}
	ix^ = {}
}

// catalog_init prepares an empty catalog for loading.
@(require_results)
catalog_init :: proc(cat: ^Catalog, allocator := context.allocator) -> Error {
	if cat == nil {
		return .Invalid_Argument
	}
	cat^ = {}
	cat.allocator = allocator
	tables, terr := make([dynamic]Table_Def, 0, 8, allocator)
	if terr != nil {
		return .Out_Of_Memory
	}
	indices, ierr := make([dynamic]Index_Def, 0, 8, allocator)
	if ierr != nil {
		delete(tables)
		cat^ = {}
		return .Out_Of_Memory
	}
	cat.tables = tables
	cat.indexes = indices
	cols, cerr := make([]Table_Column, 5, allocator)
	if cerr != nil {
		delete(cat.tables)
		delete(cat.indexes)
		cat^ = {}
		return .Out_Of_Memory
	}
	cat.schema_cols = cols
	starters := [5]string{"type", "name", "tbl_name", "rootpage", "sql"}
	types := [5]string{"TEXT", "TEXT", "TEXT", "INT", "TEXT"}
	for i in 0 ..< 5 {
		cat.schema_cols[i] = Table_Column{
			name = starters[i],
			type_name = types[i],
			affinity = catalog_affinity(types[i]),
		}
	}
	cat.schema_table = Table_Def{
		name = "sqlite_schema",
		root_page = 1,
		columns = cat.schema_cols,
		rowid_alias = -1,
	}
	return .None
}

@(private, require_results)
catalog_build_table :: proc(
	cat: ^Catalog,
	entry: Schema_Entry,
	stmt: ^Create_Table_Stmt,
	ast: ^AST,
) -> (def: Table_Def, err: Error) {
	def.root_page = entry.root_page
	def.rowid_alias = -1
	def.without_rowid = stmt.without_rowid
	source_name := stmt.name
	if len(source_name) == 0 {
		source_name = entry.name
	}
	def.name, err = catalog_clone_string(source_name, cat.allocator)
	if err != .None {
		return def, err
	}
	cols, cerr := make([]Table_Column, stmt.column_count, cat.allocator)
	if cerr != nil {
		catalog_destroy_entry(&def, cat.allocator)
		return {}, .Out_Of_Memory
	}
	def.columns = cols
	for i in 0 ..< stmt.column_count {
		col_ast := ast.columns[stmt.column_start + i]
		column := &def.columns[i]
		column.name, err = catalog_clone_string(col_ast.name, cat.allocator)
		if err != .None {
			catalog_destroy_entry(&def, cat.allocator)
			return {}, err
		}
		column.type_name, err = catalog_clone_string(col_ast.type_name, cat.allocator)
		if err != .None {
			catalog_destroy_entry(&def, cat.allocator)
			return {}, err
		}
		column.affinity = catalog_affinity(column.type_name)
		column.ipk = !stmt.without_rowid && col_ast.primary_key &&
			catalog_eq_fold(strings.trim_space(column.type_name), "INTEGER")
	}
	if !stmt.without_rowid && stmt.constraint_count > 0 {
		for i in 0 ..< stmt.constraint_count {
			tc := ast.table_constraints[stmt.constraint_start + i]
			if tc.kind != .Primary_Key || tc.col_count != 1 || tc.col_start < 0 ||
				tc.col_start >= len(ast.names) {
				continue
			}
			pk_name := ast.names[tc.col_start]
			for j in 0 ..< len(def.columns) {
				column := &def.columns[j]
				if catalog_eq_fold(column.name, pk_name) &&
					catalog_eq_fold(strings.trim_space(column.type_name), "INTEGER") {
					column.ipk = true
					def.rowid_alias = i32(j)
				}
			}
			break
		}
	}
	for i in 0 ..< len(def.columns) {
		if def.columns[i].ipk && def.rowid_alias < 0 {
			def.rowid_alias = i32(i)
		}
	}
	return def, .None
}

@(private, require_results)
catalog_parse_table :: proc(
	cat: ^Catalog,
	entry: Schema_Entry,
) -> (def: Table_Def, err: Error) {
	ast: AST
	if aerr := ast_init(&ast, cat.allocator); aerr != .None {
		return {}, aerr
	}
	defer ast_destroy(&ast)
	stmts, perr := parse_sql(entry.sql, &ast)
	if perr.err != .None {
		return {}, perr.err
	}
	if len(stmts) == 0 {
		return {}, .None
	}
	stmt := ast_stmt(&ast, stmts[0])
	if stmt == nil || stmt.kind != .Create_Table {
		return {}, .None
	}
	ct: Create_Table_Stmt
	#partial switch value in stmt.data {
	case Create_Table_Stmt:
		ct = value
	case:
		return {}, .None
	}
	if ct.column_count <= 0 {
		// CREATE TABLE ... AS SELECT has no stored DDL columns here.
		return {}, .None
	}
	return catalog_build_table(cat, entry, &ct, &ast)
}

@(private, require_results)
catalog_parse_index :: proc(cat: ^Catalog, entry: Schema_Entry) -> (ix: Index_Def, err: Error) {
	ix.root_page = entry.root_page
	ix.name, err = catalog_clone_string(entry.name, cat.allocator)
	if err != .None {
		return ix, err
	}
	ix.table, err = catalog_clone_string(entry.tbl_name, cat.allocator)
	if err != .None {
		catalog_destroy_index(&ix, cat.allocator)
		return {}, err
	}
	if len(entry.sql) == 0 {
		return ix, .None
	}
	ast: AST
	if aerr := ast_init(&ast, cat.allocator); aerr != .None {
		catalog_destroy_index(&ix, cat.allocator)
		return {}, aerr
	}
	defer ast_destroy(&ast)
	stmts, perr := parse_sql(entry.sql, &ast)
	if perr.err != .None || len(stmts) == 0 {
		return ix, .None
	}
	stmt := ast_stmt(&ast, stmts[0])
	if stmt == nil || stmt.kind != .Create_Index {
		return ix, .None
	}
	ci: Create_Index_Stmt
	#partial switch value in stmt.data {
	case Create_Index_Stmt:
		ci = value
	case:
		return ix, .None
	}
	ix.unique = ci.unique
	if ci.where_expr != EXPR_NONE || ci.col_count <= 0 || ci.col_count > MAX_INDEX_COLS {
		return ix, .None
	}
	cols, cerr := make([]string, ci.col_count, cat.allocator)
	if cerr != nil {
		catalog_destroy_index(&ix, cat.allocator)
		return {}, .Out_Of_Memory
	}
	ix.columns = cols
	plain := true
	for i in 0 ..< ci.col_count {
		ic := ast.index_cols[ci.col_start + i]
		if ic.desc || (len(ic.collation) > 0 && !catalog_eq_fold(ic.collation, "BINARY")) {
			plain = false
			break
		}
		e := ast_expr(&ast, ic.expr)
		if e == nil || e.kind != .Column {
			plain = false
			break
		}
		ce, cok := e.data.(Column_Expr)
		if !cok {
			plain = false
			break
		}
		name, nerr := catalog_clone_string(ce.name, cat.allocator)
		if nerr != .None {
			catalog_destroy_index(&ix, cat.allocator)
			return {}, nerr
		}
		ix.columns[i] = name
	}
	ix.plain = plain
	if !plain {
		for i in 0 ..< len(ix.columns) {
			catalog_free_string(ix.columns[i], cat.allocator)
			ix.columns[i] = ""
		}
		delete(ix.columns, cat.allocator)
		ix.columns = nil
	}
	return ix, .None
}

// catalog_load reads sqlite_schema and caches all table/index definitions.
@(require_results)
catalog_load :: proc(cat: ^Catalog, reader: ^Reader) -> Error {
	if cat == nil || reader == nil {
		return .Invalid_Argument
	}
	entries, serr := read_schema(reader, cat.allocator)
	if serr != .None {
		return serr
	}
	defer schema_entries_destroy(entries, cat.allocator)
	for entry in entries {
		if entry.kind == "table" {
			if len(entry.sql) == 0 {
				continue
			}
			def, derr := catalog_parse_table(cat, entry)
			if derr != .None {
				return derr
			}
			if len(def.name) == 0 {
				continue
			}
			if _, aerr := append(&cat.tables, def); aerr != nil {
				catalog_destroy_entry(&def, cat.allocator)
				return .Out_Of_Memory
			}
		} else if entry.kind == "index" {
			ix, xerr := catalog_parse_index(cat, entry)
			if xerr != .None {
				return xerr
			}
			if _, aerr := append(&cat.indexes, ix); aerr != nil {
				catalog_destroy_index(&ix, cat.allocator)
				return .Out_Of_Memory
			}
		}
	}
	cat.loaded = true
	return .None
}

// catalog_lookup finds a table by name, including sqlite_schema aliases.
@(require_results)
catalog_lookup :: proc(cat: ^Catalog, name: string) -> (^Table_Def, bool) {
	if cat == nil {
		return nil, false
	}
	if catalog_eq_fold(name, "sqlite_schema") || catalog_eq_fold(name, "sqlite_master") {
		return &cat.schema_table, true
	}
	for i in 0 ..< len(cat.tables) {
		if catalog_eq_fold(cat.tables[i].name, name) {
			return &cat.tables[i], true
		}
	}
	return nil, false
}

// catalog_lookup_index finds an index by name.
@(require_results)
catalog_lookup_index :: proc(cat: ^Catalog, name: string) -> (^Index_Def, bool) {
	if cat == nil {
		return nil, false
	}
	for i in 0 ..< len(cat.indexes) {
		if catalog_eq_fold(cat.indexes[i].name, name) {
			return &cat.indexes[i], true
		}
	}
	return nil, false
}

// catalog_destroy frees all owned table and index definitions.
catalog_destroy :: proc(cat: ^Catalog) {
	if cat == nil {
		return
	}
	allocator := cat.allocator
	if allocator.procedure != nil {
		for i in 0 ..< len(cat.tables) {
			catalog_destroy_entry(&cat.tables[i], allocator)
		}
		if raw_data(cat.tables) != nil {
			delete(cat.tables)
		}
		for i in 0 ..< len(cat.indexes) {
			catalog_destroy_index(&cat.indexes[i], allocator)
		}
		if raw_data(cat.indexes) != nil {
			delete(cat.indexes)
		}
		if raw_data(cat.schema_cols) != nil {
			delete(cat.schema_cols, allocator)
		}
	}
	cat^ = {}
}
