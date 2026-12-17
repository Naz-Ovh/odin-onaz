// CLI entry point and multi-loop HTTP server orchestration for examples/db_api.
package main

import "core:fmt"
import "core:net"
import "core:os"
import "core:strconv"
import "core:sync"
import "core:thread"
import "core:time"
import loop "onaz:net/loop"
import server "onaz:net/http/server"

CLI_Options :: struct {
	port:        int,
	loops:       int,
	sqlite_path: string,
	turso_path:  string,
	mock_net:    bool,
	stress:      bool,
	threads:     int,
	requests:    int,
	help:        bool,
	pg:          PG_Config,
	mysql:       MySQL_Config,
}

Server_Worker :: struct {
	srv:      server.Server,
	opts:     server.Server_Options,
	ep:       net.Endpoint,
	ready:    int,
	loop_err: loop.Error,
	lerr:     bool,
}

Server_Group :: struct {
	port:     int,
	router:   server.Router,
	workers:  []Server_Worker,
	threads:  []^thread.Thread,
	last_err: loop.Error,
}

@(private)
server_worker_main :: proc(data: rawptr) {
	w := (^Server_Worker)(data)
	w.loop_err = server.server_init(&w.srv, w.opts, context.allocator)
	if w.loop_err == .None {
		w.loop_err = server.server_listen(&w.srv, w.ep, w.opts.reuse_port)
	}
	w.lerr = w.loop_err != .None
	sync.atomic_store(&w.ready, 1)
	if !w.lerr {
		_ = server.server_run(&w.srv)
	}
	server.server_destroy(&w.srv)
}

start_api_server :: proc(sg: ^Server_Group, app: ^App_State, port, loops_n: int, allocator := context.allocator) -> bool {
	sg^ = {}
	bind_port := port
	if bind_port == 0 {
		probe, perr := net.listen_tcp(net.Endpoint{address = net.IP4_Loopback, port = 0})
		if perr != nil {
			return false
		}
		ep, berr := net.bound_endpoint(probe)
		net.close(probe)
		if berr != nil {
			return false
		}
		bind_port = ep.port
	}
	sg.port = bind_port
	build_api_router(&sg.router, app, allocator)
	n := max(loops_n, 1)
	when ODIN_OS != .Linux {
		n = 1
	}
	reuse := n > 1
	sg.workers = make([]Server_Worker, n, allocator)
	sg.threads = make([]^thread.Thread, n, allocator)
	for i in 0 ..< n {
		sg.workers[i].ep = net.Endpoint{address = net.IP4_Loopback, port = bind_port}
		sg.workers[i].opts = server.Server_Options{router = &sg.router, reuse_port = reuse}
		sg.threads[i] = thread.create_and_start_with_data(rawptr(&sg.workers[i]), server_worker_main)
	}
	for i in 0 ..< n {
		for sync.atomic_load(&sg.workers[i].ready) == 0 {
			time.sleep(time.Millisecond)
		}
		if sg.workers[i].lerr {
			err := sg.workers[i].loop_err
			stop_api_server(sg, allocator)
			sg.last_err = err
			return false
		}
	}
	return true
}

stop_api_server :: proc(sg: ^Server_Group, allocator := context.allocator) {
	for i in 0 ..< len(sg.workers) {
		if !sg.workers[i].lerr {
			_ = server.server_stop(&sg.workers[i].srv)
		}
		if sg.threads[i] != nil {
			thread.join(sg.threads[i])
			thread.destroy(sg.threads[i])
		}
	}
	delete(sg.workers, allocator)
	delete(sg.threads, allocator)
	server.router_destroy(&sg.router)
	sg^ = {}
}

@(private)
parse_cli :: proc(args: []string) -> CLI_Options {
	opts := CLI_Options{
		port = 8080,
		loops = 4 when ODIN_OS == .Linux else 1,
		sqlite_path = ":memory:",
		turso_path = ":memory:",
		threads = 8,
		requests = 2000,
		pg = PG_Config{host = "127.0.0.1", port = 5432, user = "postgres", database = "onaz"},
		mysql = MySQL_Config{host = "127.0.0.1", port = 3306, user = "root", database = "onaz"},
	}
	for i := 0; i < len(args); i += 1 {
		a := args[i]
		switch a {
		case "-h", "--help":
			opts.help = true
		case "--mock-net":
			opts.mock_net = true
		case "--stress":
			opts.stress = true
		case "--port":
			if i + 1 < len(args) {
				i += 1
				if v, ok := strconv.parse_int(args[i]); ok { opts.port = v }
			}
		case "--loops":
			if i + 1 < len(args) {
				i += 1
				if v, ok := strconv.parse_int(args[i]); ok { opts.loops = v }
			}
		case "--threads":
			if i + 1 < len(args) {
				i += 1
				if v, ok := strconv.parse_int(args[i]); ok { opts.threads = v }
			}
		case "--requests":
			if i + 1 < len(args) {
				i += 1
				if v, ok := strconv.parse_int(args[i]); ok { opts.requests = v }
			}
		case "--sqlite-path":
			if i + 1 < len(args) { i += 1; opts.sqlite_path = args[i] }
		case "--turso-path":
			if i + 1 < len(args) { i += 1; opts.turso_path = args[i] }
		case "--pg-host":
			if i + 1 < len(args) { i += 1; opts.pg.host = args[i]; opts.pg.enabled = true }
		case "--pg-port":
			if i + 1 < len(args) {
				i += 1
				if v, ok := strconv.parse_int(args[i]); ok { opts.pg.port = v; opts.pg.enabled = true }
			}
		case "--pg-user":
			if i + 1 < len(args) { i += 1; opts.pg.user = args[i]; opts.pg.enabled = true }
		case "--pg-pass":
			if i + 1 < len(args) { i += 1; opts.pg.password = args[i]; opts.pg.enabled = true }
		case "--pg-db":
			if i + 1 < len(args) { i += 1; opts.pg.database = args[i]; opts.pg.enabled = true }
		case "--mysql-host":
			if i + 1 < len(args) { i += 1; opts.mysql.host = args[i]; opts.mysql.enabled = true }
		case "--mysql-port":
			if i + 1 < len(args) {
				i += 1
				if v, ok := strconv.parse_int(args[i]); ok { opts.mysql.port = v; opts.mysql.enabled = true }
			}
		case "--mysql-user":
			if i + 1 < len(args) { i += 1; opts.mysql.user = args[i]; opts.mysql.enabled = true }
		case "--mysql-pass":
			if i + 1 < len(args) { i += 1; opts.mysql.password = args[i]; opts.mysql.enabled = true }
		case "--mysql-db":
			if i + 1 < len(args) { i += 1; opts.mysql.database = args[i]; opts.mysql.enabled = true }
		}
	}
	return opts
}

print_usage :: proc() {
	fmt.println("onaz db_api: multi-DB HTTP compatibility & stress server")
	fmt.println("  --port N          Listen port (default 8080; 0 ephemeral in --stress)")
	fmt.println("  --loops N         SO_REUSEPORT loop threads on Linux (default 4)")
	fmt.println("  --mock-net        Enable in-process loopback mock PG & MySQL wire servers")
	fmt.println("  --stress          Run self-bruteforce load test against all enabled drivers & exit")
	fmt.println("  --threads N       Stress client threads (default 8)")
	fmt.println("  --requests N      Total stress requests (default 2000)")
	fmt.println("  --sqlite-path P   SQLite DB path or :memory:")
	fmt.println("  --turso-path P    Turso DB path or :memory:")
	fmt.println("  --pg-host/port/user/pass/db       Connect to live PostgreSQL 18+")
	fmt.println("  --mysql-host/port/user/pass/db    Connect to live MySQL 8+ / MariaDB")
}

main :: proc() {
	opts := parse_cli(os.args[1:])
	if opts.help {
		print_usage()
		return
	}
	app: App_State
	bcfg := Backend_Config{
		sqlite_path = opts.sqlite_path,
		turso_path = opts.turso_path,
		mock_net = opts.mock_net,
		pg = opts.pg,
		mysql = opts.mysql,
	}
	ok, err_msg := app_init(&app, bcfg, context.allocator)
	if !ok {
		fmt.eprintfln("db_api init error: %s", err_msg)
		os.exit(1)
	}
	defer app_destroy(&app)

	all_ok, compat_json := app_run_compat(&app, context.allocator)
	defer delete(compat_json, context.allocator)
	if !all_ok {
		fmt.eprintfln("compat preflight failed: %s", compat_json)
		os.exit(1)
	}

	port := 0 if (opts.stress && opts.port == 8080) else opts.port
	sg: Server_Group
	if !start_api_server(&sg, &app, port, opts.loops, context.allocator) {
		fmt.eprintfln("failed to start http server on 127.0.0.1:%d (%v) -- port may be in use; try --port 8081", port, sg.last_err)
		os.exit(1)
	}
	defer stop_api_server(&sg, context.allocator)

	if opts.stress {
		sum := run_stress(&app, sg.port, opts.threads, opts.requests, context.allocator)
		fmt.printfln("compat: %s", compat_json)
		fmt.printfln(
			"stress: total=%d ok=%d errors=%d wall=%.2fms rps=%.1f p50=%dus p95=%dus p99=%dus VmHWM=%dKiB",
			sum.total_reqs, sum.ok_reqs, sum.err_reqs, sum.wall_ms, sum.rps, sum.p50_us, sum.p95_us, sum.p99_us, sum.vmhwm_kib,
		)
		if sum.err_reqs > 0 {
			os.exit(1)
		}
		return
	}

	fmt.printfln("db_api listening on http://127.0.0.1:%d (%d loops)", sg.port, len(sg.workers))
	for s in app.slots {
		fmt.printfln("  %-8s enabled=%-5v mode=%s", s.slug, s.enabled, s.mode)
	}
	fmt.printfln("compat check: %s", compat_json)
	fmt.printfln("try: curl http://127.0.0.1:%d/api/compat", sg.port)
	for {
		time.sleep(time.Second)
	}
}
