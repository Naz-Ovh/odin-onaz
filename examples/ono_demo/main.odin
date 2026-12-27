// Idiomatic REST + SSE demo built on onaz:ono and onaz:db.
package main

import "onaz:ono/middleware"

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:sync"
import "core:thread"
import db "onaz:db"
import sqlite "onaz:db/sqlite"
import "onaz:ono"

// Ctx binds the demo app state into ono's typed request context.
Ctx :: ono.Ctx(Demo_App)

// Demo_App owns the mutex-guarded SQLite connection and API key.
Demo_App :: struct {
	mu:        sync.Mutex,
	sqlite_db: sqlite.DB,
	conn:      db.Conn,
	api_key:   string,
}

CLI_Config :: struct {
	port:    int,
	loops:   int,
	api_key: string,
	help:    bool,
}

Note :: struct {
	id:    i64    `db:"id"`,
	title: string `db:"title"`,
	body:  string `db:"body"`,
}

Note_Input :: struct {
	title: string `json:"title"`,
	body:  string `json:"body"`,
}

Error_Response :: struct {
	message: string `json:"error"`,
	status:  u16    `json:"status"`,
}

SCHEMA_SQL :: "CREATE TABLE IF NOT EXISTS notes (id INTEGER PRIMARY KEY, title TEXT NOT NULL, body TEXT NOT NULL)"
LIST_SQL :: "SELECT id, title, body FROM notes ORDER BY id"
GET_SQL :: "SELECT id, title, body FROM notes WHERE id = ?"
INSERT_SQL :: "INSERT INTO notes (title, body) VALUES (?, ?)"
UPDATE_SQL :: "UPDATE notes SET title = ?, body = ? WHERE id = ?"
DELETE_SQL :: "DELETE FROM notes WHERE id = ?"
SCAN_OPTIONS :: db.Scan_Options{strict_columns = true, validate_utf8 = true}

SSE_CHUNKS :: [3]string{
	"event: note\ndata: {\"message\":\"hello\",\"n\":1}\n\n",
	"event: note\ndata: {\"message\":\"streamed\",\"n\":2}\n\n",
	"event: done\ndata: {\"ok\":true}\n\n",
}

// init_demo_app opens an in-memory SQLite database, creates the schema and routes.
init_demo_app :: proc(app: ^ono.App(Demo_App), api_key: string, allocator := context.allocator) -> bool {
	app^ = ono.app_init(Demo_App, Demo_App{api_key = api_key}, allocator = allocator)
	if err := sqlite.db_open_memory_rw(&app.state.sqlite_db, allocator); err != .None {
		ono.app_destroy(app)
		return false
	}
	app.state.conn = db.Conn(&app.state.sqlite_db)
	if err := db.exec(app.state.conn, SCHEMA_SQL, allocator); err != .None {
		destroy_demo_app(app)
		return false
	}
	register_routes(app)
	return true
}

// destroy_demo_app closes the database before releasing app routes.
destroy_demo_app :: proc(app: ^ono.App(Demo_App)) {
	if app == nil {
		return
	}
	if app.state.conn != nil {
		_ = db.close(app.state.conn)
		app.state.conn = nil
	}
	ono.app_destroy(app)
}

// register_routes wires global middleware, fallbacks and the CRUD API group.
register_routes :: proc(app: ^ono.App(Demo_App)) {
	ono.use(app, middleware.timing, middleware.cors, middleware.zstd)
	ono.on_error(app, error_handler)
	ono.on_not_found(app, not_found_handler)
	ono.get(app, "/health", health_handler)
	ono.get(app, "/events", events_handler)
	api := ono.group(app, "/api/v1", auth_mw)
	ono.get(&api, "/notes", list_notes)
	ono.get(&api, "/notes/:id", get_note)
	ono.post(&api, "/notes", create_note)
	ono.put(&api, "/notes/:id", update_note)
	ono.del(&api, "/notes/:id", delete_note)
}

// error_handler renders every Http_Error as a clean JSON body.
error_handler :: proc(c: ^Ctx, e: ono.Http_Error) -> ono.Res {
	status := e.status
	if status == 0 {
		status = 500
	}
	msg := e.message
	if len(msg) == 0 {
		msg = "error"
	}
	return ono.json(c, status, Error_Response{message = msg, status = status})
}

// not_found_handler renders unmatched routes as JSON instead of plain text.
not_found_handler :: proc(c: ^Ctx) -> ono.Res {
	return ono.json(c, 404, Error_Response{message = "not found", status = 404})
}

// health_handler returns a tiny static JSON readiness probe.
health_handler :: proc(c: ^Ctx) -> ono.Res {
	_ = c
	return ono.json_raw(200, `{"status":"ok","service":"ono_demo"}`)
}

// events_handler streams three Server-Sent Events directly over the socket.
events_handler :: proc(c: ^Ctx) -> ono.Res {
	_ = ono.header(c, "Cache-Control", "no-cache")
	if !ono.stream_begin(c, 200, "text/event-stream") {
		return ono.err(500, "failed to begin stream")
	}
	for chunk in SSE_CHUNKS {
		if _, werr := ono.write_str(c, chunk); werr != .None {
			break
		}
	}
	_ = ono.end(c)
	return ono.streamed()
}

// auth_mw requires the configured X-API-Key header for protected routes.
auth_mw :: proc(c: ^Ctx) -> ono.Res {
	client_key := ono.req_header(c, "X-API-Key")
	ono.guard(client_key == c.app.api_key, 401, "unauthorized") or_return
	return ono.next(c)
}

// list_notes returns every note as a JSON array.
list_notes :: proc(c: ^Ctx) -> ono.Res {
	sync.mutex_lock(&c.app.mu)
	defer sync.mutex_unlock(&c.app.mu)
	notes, err := db.query_all_struct(Note, c.app.conn, LIST_SQL, nil, SCAN_OPTIONS, c.arena)
	ono.guard(err == .None, 500, "database error") or_return
	return ono.json(c, 200, notes)
}

// get_note returns one note by id or a JSON 404.
get_note :: proc(c: ^Ctx) -> ono.Res {
	id := ono.param_i64(c, "id") or_return
	sync.mutex_lock(&c.app.mu)
	defer sync.mutex_unlock(&c.app.mu)
	note, err := db.query_one_struct(Note, c.app.conn, GET_SQL, []db.Param{db.Param(id)}, SCAN_OPTIONS, c.arena)
	ono.guard(err == .None || err == .No_Rows, 500, "database error") or_return
	ono.guard(err != .No_Rows, 404, "note not found") or_return
	return ono.json(c, 200, note)
}

// create_note validates JSON input, inserts a row and returns it with 201.
create_note :: proc(c: ^Ctx) -> ono.Res {
	inp := ono.bind_json(c, Note_Input) or_return
	ono.guard(len(inp.title) > 0, 400, "title is required") or_return
	sync.mutex_lock(&c.app.mu)
	defer sync.mutex_unlock(&c.app.mu)
	_, err := db.exec_params(c.app.conn, INSERT_SQL, db.Param(inp.title), db.Param(inp.body))
	ono.guard(err == .None, 500, "database error") or_return
	new_id := db.last_insert_rowid(c.app.conn)
	note, qerr := db.query_one_struct(Note, c.app.conn, GET_SQL, []db.Param{db.Param(new_id)}, SCAN_OPTIONS, c.arena)
	ono.guard(qerr == .None, 500, "database error") or_return
	return ono.json(c, 201, note)
}

// update_note replaces a note's title and body and returns the updated row.
update_note :: proc(c: ^Ctx) -> ono.Res {
	id := ono.param_i64(c, "id") or_return
	inp := ono.bind_json(c, Note_Input) or_return
	ono.guard(len(inp.title) > 0, 400, "title is required") or_return
	sync.mutex_lock(&c.app.mu)
	defer sync.mutex_unlock(&c.app.mu)
	res, err := db.exec_params(
		c.app.conn,
		UPDATE_SQL,
		db.Param(inp.title),
		db.Param(inp.body),
		db.Param(id),
	)
	ono.guard(err == .None, 500, "database error") or_return
	ono.guard(res.rows_affected > 0, 404, "note not found") or_return
	note, qerr := db.query_one_struct(Note, c.app.conn, GET_SQL, []db.Param{db.Param(id)}, SCAN_OPTIONS, c.arena)
	ono.guard(qerr == .None, 500, "database error") or_return
	return ono.json(c, 200, note)
}

// delete_note deletes a note by id and returns 204 No Content.
delete_note :: proc(c: ^Ctx) -> ono.Res {
	id := ono.param_i64(c, "id") or_return
	sync.mutex_lock(&c.app.mu)
	defer sync.mutex_unlock(&c.app.mu)
	res, err := db.exec_params(c.app.conn, DELETE_SQL, db.Param(id))
	ono.guard(err == .None, 500, "database error") or_return
	ono.guard(res.rows_affected > 0, 404, "note not found") or_return
	return ono.empty(204)
}

// parse_cli parses --port, --loops, --api-key and --help flags.
parse_cli :: proc(args: []string) -> CLI_Config {
	cfg := CLI_Config{
		port = 8081,
		loops = 4 when ODIN_OS == .Linux else 1,
		api_key = "secret",
	}
	for i := 0; i < len(args); i += 1 {
		arg := args[i]
		switch arg {
		case "-h", "--help":
			cfg.help = true
		case "--port":
			if i + 1 < len(args) {
				i += 1
				if v, ok := strconv.parse_int(args[i]); ok {
					cfg.port = v
				}
			}
		case "--loops":
			if i + 1 < len(args) {
				i += 1
				if v, ok := strconv.parse_int(args[i]); ok {
					cfg.loops = v
				}
			}
		case "--api-key":
			if i + 1 < len(args) {
				i += 1
				cfg.api_key = args[i]
			}
		}
	}
	return cfg
}

// print_usage prints the command line flags and example endpoints.
print_usage :: proc() {
	fmt.println("ono_demo: onaz:ono + onaz:db SQLite REST and SSE demo")
	fmt.println("  --port N       Listen port (default 8081; 0 picks an ephemeral port)")
	fmt.println("  --loops N      Worker loops (default 4 on Linux, 1 elsewhere)")
	fmt.println("  --api-key KEY  X-API-Key value (default secret)")
	fmt.println("  -h, --help     Show this help")
	fmt.println("  Routes: GET /health, GET /events, GET|POST /api/v1/notes, GET|PUT|DELETE /api/v1/notes/:id")
}

main :: proc() {
	cfg := parse_cli(os.args[1:])
	if cfg.help {
		print_usage()
		return
	}
	app: ono.App(Demo_App)
	if !init_demo_app(&app, cfg.api_key) {
		fmt.eprintln("ono_demo: failed to initialize SQLite database")
		os.exit(1)
	}
	defer destroy_demo_app(&app)
	rs, err := ono.start(&app, "127.0.0.1", cfg.port, cfg.loops)
	if err != .None {
		fmt.eprintfln("ono_demo: failed to start on 127.0.0.1:%d (%v)", cfg.port, err)
		os.exit(1)
	}
	defer ono.stop(&rs)
	fmt.printfln("ono_demo listening on http://127.0.0.1:%d (%d loops)", rs.port, rs.loop_count)
	if len(rs.threads) > 0 && rs.threads[0] != nil {
		t0 := rs.threads[0]
		thread.join(t0)
		thread.destroy(t0)
		rs.threads[0] = nil
	}
}
