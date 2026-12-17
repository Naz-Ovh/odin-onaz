// Owned raw row containers and batch query_all helpers across drivers.
package db

import "onaz:db/postgres"
import "onaz:db/mysql"
import "onaz:db/sqlite"
import "onaz:db/turso"

// query_all runs a simple SQL query and returns the driver's owned row container.
@(require_results)
query_all :: proc(c: Conn, sql: string, allocator := context.allocator) -> (rows: Rows, err: Error) {
	a := _effective_allocator(allocator)
	switch x in c {
	case ^postgres.Conn:
		if x == nil {
			return nil, .Invalid_Argument
		}
		res, e := postgres.query_all(x, sql, a)
		if e != .None {
			return nil, _map_postgres_err(e)
		}
		ptr := new(postgres.Result, a)
		if ptr == nil {
			postgres.result_destroy(&res)
			return nil, .Out_Of_Memory
		}
		ptr^ = res
		rows = ptr
		return rows, .None
	case ^mysql.Conn:
		if x == nil {
			return nil, .Invalid_Argument
		}
		res, e := mysql.query_all(x, sql, a)
		if e != .None {
			return nil, _map_mysql_err(e)
		}
		ptr := new(mysql.Query_Result, a)
		if ptr == nil {
			mysql.query_result_destroy(&res)
			return nil, .Out_Of_Memory
		}
		ptr^ = res
		rows = ptr
		return rows, .None
	case ^sqlite.DB:
		if x == nil {
			return nil, .Invalid_Argument
		}
		rs, e := sqlite.query_all(x, sql, a)
		if e != .None {
			return nil, _map_sqlite_err(e)
		}
		rows = rs
		return rows, .None
	case ^turso.Conn:
		if x == nil {
			return nil, .Invalid_Argument
		}
		rs, e := turso.query_all(x, sql, a)
		if e != .None {
			return nil, _map_turso_err(e)
		}
		rows = rs
		return rows, .None
	}
	return nil, .Invalid_Argument
}

// rows_count returns the number of rows in a container returned by query_all.
@(require_results)
rows_count :: proc(rows: Rows) -> int {
	switch x in rows {
	case ^postgres.Result:
		if x == nil {
			return 0
		}
		return len(x.rows)
	case ^mysql.Query_Result:
		if x == nil {
			return 0
		}
		return len(x.rows)
	case []sqlite.Row_Owned:
		return len(x)
	case []turso.Row_Owned:
		return len(x)
	}
	return 0
}

// rows_destroy releases a query_all result and every owned value.
rows_destroy :: proc(rows: Rows, allocator := context.allocator) {
	a := _effective_allocator(allocator)
	switch x in rows {
	case ^postgres.Result:
		if x != nil {
			postgres.result_destroy(x)
			free(x, a)
		}
	case ^mysql.Query_Result:
		if x != nil {
			mysql.query_result_destroy(x)
			free(x, a)
		}
	case []sqlite.Row_Owned:
		sqlite.rows_destroy(x, a)
	case []turso.Row_Owned:
		turso.rows_destroy(x, a)
	}
}
