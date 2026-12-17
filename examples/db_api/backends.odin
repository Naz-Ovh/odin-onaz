// Multi-driver backend manager (SQLite, Turso, PostgreSQL, MySQL) over onaz:db.
package main

import "base:runtime"
import "core:fmt"
import "core:sync"
import db "onaz:db"
import mysql "onaz:db/mysql"
import postgres "onaz:db/postgres"
import sqlite "onaz:db/sqlite"
import turso "onaz:db/turso"

Driver_Id :: enum {
	Sqlite,
	Turso,
	Postgres,
	Mysql,
}

Item :: struct {
	id:    i64           `db:"id"`,
	name:  string        `db:"name"`,
	value: i64           `db:"value"`,
	note:  Maybe(string) `db:"note"`,
}

Item_Input :: struct {
	id:        i64,
	has_id:    bool,
	name:      string,
	has_name:  bool,
	value:     i64,
	has_value: bool,
	note:      Maybe(string),
}

PG_Config :: struct {
	enabled:  bool,
	host:     string,
	port:     int,
	user:     string,
	password: string,
	database: string,
}

MySQL_Config :: struct {
	enabled:  bool,
	host:     string,
	port:     int,
	user:     string,
	password: string,
	database: string,
}

Backend_Config :: struct {
	sqlite_path: string,
	turso_path:  string,
	mock_net:    bool,
	pg:          PG_Config,
	mysql:       MySQL_Config,
}

Backend_Slot :: struct {
	mu:         sync.Mutex,
	id:         Driver_Id,
	slug:       string,
	enabled:    bool,
	mode:       string,
	conn:       db.Conn,
	sqlite_db:  sqlite.DB,
	turso_conn: turso.Conn,
	pg_conn:    postgres.Conn,
	my_conn:    ^mysql.Conn,
	requests:   i64,
	errors:     i64,
}

App_State :: struct {
	allocator:    runtime.Allocator,
	slots:        [4]Backend_Slot,
	has_mock:     bool,
	mock_pg:      Mock_PG_Server,
	mock_my:      Mock_MySQL_Server,
	compat_seq:   i64,
	init_err_buf: [256]u8,
}

DDL_EMBEDDED :: "CREATE TABLE IF NOT EXISTS api_items (id INTEGER PRIMARY KEY, name TEXT NOT NULL, value INTEGER NOT NULL, note TEXT)"
DDL_WIRE :: "CREATE TABLE IF NOT EXISTS api_items (id BIGINT PRIMARY KEY, name TEXT NOT NULL, value BIGINT NOT NULL, note TEXT)"

INSERT_ITEM_SQL :: "INSERT INTO api_items (id, name, value, note) VALUES (?, ?, ?, ?)"
LIST_ITEMS_SQL :: "SELECT id, name, value, note FROM api_items ORDER BY id"
GET_ITEM_SQL :: "SELECT id, name, value, note FROM api_items WHERE id = ?"
UPDATE_ITEM_SQL :: "UPDATE api_items SET name = ?, value = ?, note = ? WHERE id = ?"
DELETE_ITEM_SQL :: "DELETE FROM api_items WHERE id = ?"

driver_slug :: proc(id: Driver_Id) -> string {
	switch id {
	case .Sqlite:
		return "sqlite"
	case .Turso:
		return "turso"
	case .Postgres:
		return "postgres"
	case .Mysql:
		return "mysql"
	}
	return "unknown"
}

driver_from_slug :: proc(slug: string) -> (Driver_Id, bool) {
	switch slug {
	case "sqlite":
		return .Sqlite, true
	case "turso":
		return .Turso, true
	case "postgres", "pgsql":
		return .Postgres, true
	case "mysql":
		return .Mysql, true
	}
	return .Sqlite, false
}

@(private)
init_sqlite_slot :: proc(app: ^App_State, path: string) -> (bool, string) {
	slot := &app.slots[Driver_Id.Sqlite]
	slot.id = .Sqlite
	slot.slug = "sqlite"
	err: sqlite.Error
	if len(path) == 0 || path == ":memory:" {
		err = sqlite.db_open_memory_rw(&slot.sqlite_db, app.allocator)
	} else {
		err = sqlite.db_open_file_rw(&slot.sqlite_db, path, app.allocator)
	}
	if err != .None {
		return false, fmt.bprintf(app.init_err_buf[:], "sqlite open failed: %v", err)
	}
	slot.conn = db.Conn(&slot.sqlite_db)
	slot.mode = (len(path) == 0 || path == ":memory:") ? "embedded-mem" : "embedded-file"
	slot.enabled = true
	if derr := db.exec(slot.conn, DDL_EMBEDDED, app.allocator); derr != .None {
		return false, fmt.bprintf(app.init_err_buf[:], "sqlite ddl failed: %v", derr)
	}
	return true, ""
}

@(private)
init_turso_slot :: proc(app: ^App_State, path: string) -> (bool, string) {
	slot := &app.slots[Driver_Id.Turso]
	slot.id = .Turso
	slot.slug = "turso"
	err: turso.Error
	if len(path) == 0 || path == ":memory:" {
		err = turso.open_memory_rw(&slot.turso_conn, app.allocator)
	} else {
		err = turso.open_file_rw(&slot.turso_conn, path, app.allocator)
	}
	if err != .None {
		return false, fmt.bprintf(app.init_err_buf[:], "turso open failed: %v", err)
	}
	slot.conn = db.Conn(&slot.turso_conn)
	slot.mode = (len(path) == 0 || path == ":memory:") ? "embedded-mem" : "embedded-wal"
	slot.enabled = true
	if derr := db.exec(slot.conn, DDL_EMBEDDED, app.allocator); derr != .None {
		return false, fmt.bprintf(app.init_err_buf[:], "turso ddl failed: %v", derr)
	}
	return true, ""
}

@(private)
init_pg_slot :: proc(app: ^App_State, cfg: PG_Config, mock_mode: bool) -> (bool, string) {
	slot := &app.slots[Driver_Id.Postgres]
	slot.id = .Postgres
	slot.slug = "postgres"
	if !cfg.enabled && !mock_mode {
		slot.mode = "disabled"
		return true, ""
	}
	port := cfg.port
	host := cfg.host
	user := cfg.user
	password := cfg.password
	database := cfg.database
	if mock_mode && !cfg.enabled {
		host = "127.0.0.1"
		port = app.mock_pg.port
		user = "postgres"
		password = ""
		database = "onaz"
	}
	pg_cfg := postgres.Conn_Config{
		host = host,
		port = port,
		user = user,
		password = password,
		database = database,
		ssl_mode = .Disable,
	}
	if cerr := postgres.connect(&slot.pg_conn, pg_cfg, app.allocator); cerr != .None {
		return false, fmt.bprintf(app.init_err_buf[:], "postgres connect(%s:%d) failed: %v", host, port, cerr)
	}
	slot.conn = db.Conn(&slot.pg_conn)
	slot.mode = (mock_mode && !cfg.enabled) ? "mock-wire" : "live"
	slot.enabled = true
	if derr := db.exec(slot.conn, DDL_WIRE, app.allocator); derr != .None {
		return false, fmt.bprintf(app.init_err_buf[:], "postgres ddl failed: %v", derr)
	}
	return true, ""
}

@(private)
init_mysql_slot :: proc(app: ^App_State, cfg: MySQL_Config, mock_mode: bool) -> (bool, string) {
	slot := &app.slots[Driver_Id.Mysql]
	slot.id = .Mysql
	slot.slug = "mysql"
	if !cfg.enabled && !mock_mode {
		slot.mode = "disabled"
		return true, ""
	}
	port := cfg.port
	host := cfg.host
	user := cfg.user
	password := cfg.password
	database := cfg.database
	if mock_mode && !cfg.enabled {
		host = "127.0.0.1"
		port = app.mock_my.port
		user = "root"
		password = ""
		database = "onaz"
	}
	my_cfg := mysql.Client_Config{
		user = user,
		password = password,
		database = database,
	}
	conn, cerr := mysql.connect(host, port, my_cfg, app.allocator)
	if cerr != .None || conn == nil {
		return false, fmt.bprintf(app.init_err_buf[:], "mysql connect(%s:%d) failed: %v", host, port, cerr)
	}
	slot.my_conn = conn
	slot.conn = db.Conn(conn)
	slot.mode = (mock_mode && !cfg.enabled) ? "mock-wire" : "live"
	slot.enabled = true
	if derr := db.exec(slot.conn, DDL_WIRE, app.allocator); derr != .None {
		return false, fmt.bprintf(app.init_err_buf[:], "mysql ddl failed: %v", derr)
	}
	return true, ""
}

@(require_results)
app_init :: proc(app: ^App_State, cfg: Backend_Config, allocator := context.allocator) -> (ok: bool, err_msg: string) {
	app^ = {}
	app.allocator = allocator
	if cfg.mock_net && (!cfg.pg.enabled || !cfg.mysql.enabled) {
		app.has_mock = true
		if !cfg.pg.enabled {
			if !mock_pg_start(&app.mock_pg) {
				app_destroy(app)
				return false, "mock postgres start failed"
			}
		}
		if !cfg.mysql.enabled {
			if !mock_my_start(&app.mock_my) {
				app_destroy(app)
				return false, "mock mysql start failed"
			}
		}
	}
	if ok1, msg1 := init_sqlite_slot(app, cfg.sqlite_path); !ok1 {
		app_destroy(app)
		return false, msg1
	}
	if ok2, msg2 := init_turso_slot(app, cfg.turso_path); !ok2 {
		app_destroy(app)
		return false, msg2
	}
	if ok3, msg3 := init_pg_slot(app, cfg.pg, cfg.mock_net); !ok3 {
		app_destroy(app)
		return false, msg3
	}
	if ok4, msg4 := init_mysql_slot(app, cfg.mysql, cfg.mock_net); !ok4 {
		app_destroy(app)
		return false, msg4
	}
	return true, ""
}

app_destroy :: proc(app: ^App_State) {
	if app == nil {
		return
	}
	for i in 0 ..< len(app.slots) {
		s := &app.slots[i]
		if !s.enabled {
			continue
		}
		_ = db.close(s.conn)
		s.my_conn = nil
		s.enabled = false
	}
	if app.has_mock {
		mock_pg_stop(&app.mock_pg)
		mock_my_stop(&app.mock_my)
		app.has_mock = false
	}
	app^ = {}
}

app_find_slot :: proc(app: ^App_State, slug: string) -> (^Backend_Slot, bool) {
	id, ok := driver_from_slug(slug)
	if !ok {
		return nil, false
	}
	return &app.slots[id], true
}

@(private)
note_param :: proc(n: Maybe(string)) -> db.Param {
	if v, ok := n.(string); ok {
		return db.Param(v)
	}
	return db.Param(nil)
}

backend_create_item :: proc(slot: ^Backend_Slot, item: Item_Input) -> db.Error {
	sync.mutex_lock(&slot.mu)
	defer sync.mutex_unlock(&slot.mu)
	slot.requests += 1
	_, err := db.exec_params(
		slot.conn,
		INSERT_ITEM_SQL,
		db.Param(item.id),
		db.Param(item.name),
		db.Param(item.value),
		note_param(item.note),
	)
	if err != .None {
		slot.errors += 1
	}
	return err
}

backend_list_items :: proc(slot: ^Backend_Slot, allocator: runtime.Allocator) -> ([]Item, db.Error) {
	sync.mutex_lock(&slot.mu)
	defer sync.mutex_unlock(&slot.mu)
	slot.requests += 1
	rows, err := db.query_all_struct(
		Item,
		slot.conn,
		LIST_ITEMS_SQL,
		nil,
		db.Scan_Options{strict_columns = true, validate_utf8 = true},
		allocator,
	)
	if err != .None {
		slot.errors += 1
	}
	return rows, err
}

backend_get_item :: proc(slot: ^Backend_Slot, id: i64, allocator: runtime.Allocator) -> (Item, db.Error) {
	sync.mutex_lock(&slot.mu)
	defer sync.mutex_unlock(&slot.mu)
	slot.requests += 1
	p := db.Param(id)
	row, err := db.query_one_struct(
		Item,
		slot.conn,
		GET_ITEM_SQL,
		[]db.Param{p},
		db.Scan_Options{strict_columns = true, validate_utf8 = true},
		allocator,
	)
	if err != .None && err != .No_Rows {
		slot.errors += 1
	}
	return row, err
}

backend_update_item :: proc(slot: ^Backend_Slot, id: i64, item: Item_Input) -> (found: bool, err: db.Error) {
	sync.mutex_lock(&slot.mu)
	defer sync.mutex_unlock(&slot.mu)
	slot.requests += 1
	res, e := db.exec_params(
		slot.conn,
		UPDATE_ITEM_SQL,
		db.Param(item.name),
		db.Param(item.value),
		note_param(item.note),
		db.Param(id),
	)
	if e != .None {
		slot.errors += 1
		return false, e
	}
	return res.rows_affected > 0, .None
}

backend_delete_item :: proc(slot: ^Backend_Slot, id: i64) -> (found: bool, err: db.Error) {
	sync.mutex_lock(&slot.mu)
	defer sync.mutex_unlock(&slot.mu)
	slot.requests += 1
	res, e := db.exec_params(slot.conn, DELETE_ITEM_SQL, db.Param(id))
	if e != .None {
		slot.errors += 1
		return false, e
	}
	return res.rows_affected > 0, .None
}
