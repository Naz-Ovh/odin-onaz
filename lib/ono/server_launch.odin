package ono

import "core:mem"
import "core:net"
import "core:sync"
import "core:thread"
import "core:time"
import "onaz:net/http/server"
import "onaz:net/loop"
import ono_upload "onaz:ono/upload"

@(private)
probe_ephemeral_port :: proc(ep: net.Endpoint) -> (int, loop.Error) {
	probe, lerr := net.listen_tcp(ep)
	if lerr != nil {
		return 0, .System
	}
	bound, berr := net.bound_endpoint(probe)
	net.close(probe)
	if berr != nil {
		return 0, .System
	}
	return bound.port, .None
}

@(private)
resolve_launch_count :: proc(loops: int) -> (int, bool) {
	count := loops
	if count <= 0 {
		count = 1
	}
	reuse := false
	when ODIN_OS == .Linux {
		if count > 1 {
			reuse = true
		}
	} else {
		count = 1
	}
	return count, reuse
}

@(private)
init_workers :: proc(
	workers: []Loop_Worker($S),
	root: ^App(S),
	ep: net.Endpoint,
	reuse: bool,
	allocator: mem.Allocator,
) -> bool {
	for i in 0 ..< len(workers) {
		workers[i].app = root
		workers[i].allocator = allocator
		workers[i].endpoint = ep
		workers[i].reuse_port = reuse
	}
	return true
}

@(private)
spawn_workers :: proc(workers: []Loop_Worker($S), threads: []^thread.Thread) {
	for i in 0 ..< len(workers) {
		if i >= len(threads) {
			break
		}
		t := thread.create_and_start_with_data(cast(rawptr)&workers[i], proc(data: rawptr) {
			w := cast(^Loop_Worker(S))data
			worker_run(w)
		})
		threads[i] = t
		if t == nil {
			workers[i].err = .Allocation
			sync.atomic_store(&workers[i].ready, 1)
		}
	}
}

@(private)
wait_workers_ready :: proc(workers: []Loop_Worker($S)) -> (bool, loop.Error) {
	wait_start := time.tick_now()
	timed_out := false
	for i in 0 ..< len(workers) {
		for sync.atomic_load(&workers[i].ready) == 0 {
			if time.tick_since(wait_start) > 10 * time.Second {
				timed_out = true
				break
			}
			time.sleep(time.Millisecond)
		}
		if timed_out {
			break
		}
	}
	if timed_out {
		return true, .System
	}
	for i in 0 ..< len(workers) {
		if workers[i].err != .None {
			return true, workers[i].err
		}
	}
	return false, .None
}

@(private)
first_bound_port :: proc(workers: []Loop_Worker($S)) -> int {
	for i in 0 ..< len(workers) {
		if workers[i].bound_port != 0 {
			return workers[i].bound_port
		}
	}
	return 0
}

// launch_workers starts count loops, on unix when it is set and on ep otherwise, and returns
// once every loop is ready. On failure it releases everything, unix included.
@(private)
launch_workers :: proc(
	root: ^App($State),
	ep: net.Endpoint,
	unix: ^loop.Unix_Listener,
	count: int,
	reuse: bool,
	allocator: mem.Allocator,
) -> (Running_Server(State), loop.Error) {
	workers := make([]Loop_Worker(State), count, allocator)
	threads := make([]^thread.Thread, count, allocator)
	if !init_workers(workers, root, ep, reuse, allocator) {
		delete(workers, allocator)
		delete(threads, allocator)
		return {}, .Allocation
	}
	for &w in workers {
		w.unix = unix
	}
	rs := Running_Server(State){
		app = root,
		workers = workers,
		threads = threads,
		port = ep.port,
		loop_count = count,
		allocator = allocator,
		started = true,
		unix = unix,
		path = loop.unix_path(unix),
	}
	for &w in workers {
		w.ended = &workers[0].ended_sema
	}
	spawn_workers(workers, threads)
	failed, fail_err := wait_workers_ready(workers)
	if failed {
		stop(&rs)
		return rs, fail_err
	}
	if rs.port == 0 {
		rs.port = first_bound_port(workers)
	}
	return rs, .None
}

// start compiles the app and launches its loops, returning once every loop is ready. host is an IPv4 or IPv6 literal
// (brackets optional), "localhost", or empty for any IPv4. Port 0 picks a free port (rs.port). loops <= 0 means 1 loop.
// Fails: .Invalid for a nil app, a bad host or port, or app_error set; .System for a probe or ready timeout.
// Memory: rs owns its workers and threads in the app allocator. Free it with stop or shutdown.
// Thread: the thread that will own rs. Use: rs, err := ono.start(&app, "127.0.0.1", 8080); defer ono.stop(&rs)
start :: proc(a: ^App($State), host: string, port: int, loops := 0) -> (Running_Server(State), loop.Error) {
	rs: Running_Server(State)
	if a == nil {
		return rs, .Invalid
	}
	root := app_root(a)
	if root == nil {
		return rs, .Invalid
	}
	app_compile(root)
	if cerr := app_compile_error(root); cerr != .None {
		return rs, cerr
	}
	if aerr := async_runtime_start_for(root); aerr != .None {
		return rs, aerr
	}
	count, reuse := resolve_launch_count(loops)
	ep, ep_ok := endpoint_from_host(host, port)
	if !ep_ok {
		return rs, .Invalid
	}
	if ep.port == 0 && count > 1 {
		probed, perr := probe_ephemeral_port(ep)
		if perr != .None {
			return rs, perr
		}
		ep.port = probed
	}
	allocator := root.allocator
	if allocator.procedure == nil {
		allocator = context.allocator
	}
	mount_mark_started(root, 1)
	return launch_workers(root, ep, nil, count, reuse, allocator)
}

// server_error returns the first error with which a loop ended, in loop order, or .None.
// Fails: none. A nil or stopped server gives .None.
// Thread: call it from the thread that owns rs.
// See: start, stop, shutdown
@(require_results)
server_error :: proc(rs: ^Running_Server($State)) -> loop.Error {
	if rs == nil || !rs.started {
		return .None
	}
	for i in 0 ..< min(rs.loop_count, len(rs.workers)) {
		if err := sync.atomic_load(&rs.workers[i].end_err); err != .None {
			return err
		}
	}
	return .None
}

// stop ends every loop at once, cuts all connections, joins the threads and frees rs. Running requests hear
// on_aborted. A nil or never-started rs does nothing; a second stop on the freed handle does nothing.
// Thread: call it from the thread that owns rs. Use: defer ono.stop(&rs)
// See: shutdown, start, listen
stop :: proc(rs: ^Running_Server($State)) {
	_ = stop_and_report(rs)
}

// stop_and_report does what stop does and returns server_error, read after every loop has ended.
@(private, require_results)
stop_and_report :: proc(rs: ^Running_Server($State)) -> loop.Error {
	if rs == nil || !rs.started {
		return .None
	}
	// The file goes before the loops, so no new client queues on a closing server.
	// A file left behind is replaced by the next start.
	if rs.unix != nil {
		_ = loop.unix_unlink(rs.unix)
	}
	for i in 0 ..< rs.loop_count {
		if i >= len(rs.workers) {
			break
		}
		w := &rs.workers[i]
		if w.late_loop != nil {
			late_loop_mark_stopping(w.late_loop)
		}
		if sync.atomic_load(&w.running) != 0 {
			_ = server.server_stop(&w.server)
		}
	}
	for i in 0 ..< rs.loop_count {
		if i >= len(rs.threads) {
			break
		}
		t := rs.threads[i]
		if t != nil {
			thread.join(t)
			thread.destroy(t)
			rs.threads[i] = nil
		}
	}
	if rs.app != nil {
		ono_upload.tracker_handoff_cleanup_all(&rs.app._files_track)
		ono_upload.tracker_wait(&rs.app._files_track)
	}
	err := server_error(rs)
	if rs.unix != nil {
		_ = loop.unix_close(rs.unix) // Reports only the removal tried above.
		free(rs.unix, rs.allocator)
	}
	if rs.app != nil {
		mount_mark_started(rs.app, -1)
	}
	delete(rs.workers, rs.allocator)
	delete(rs.threads, rs.allocator)
	rs^ = {}
	return err
}

// listen starts the server as start does, then blocks until a loop ends, then stops the rest.
// Use it for a foreground program whose main would return right after start. There is no
// handle to stop from here; end the process (or a loop ending) to stop.
// Fails: the start error, or the error with which a loop ended. .None after a clean end.
// Thread: blocks the calling thread. See: start, stop, shutdown, listen_unix
listen :: proc(a: ^App($State), host: string, port: int, loops := 0) -> loop.Error {
	rs, err := start(a, host, port, loops)
	if err != .None {
		return err
	}
	return serve_until_exit(&rs)
}

// serve_until_exit waits for any loop to end, stops the rest and returns the first error.
@(private)
serve_until_exit :: proc(rs: ^Running_Server($State)) -> loop.Error {
	if len(rs.workers) > 0 {
		sync.sema_wait(&rs.workers[0].ended_sema)
	}
	return stop_and_report(rs)
}
