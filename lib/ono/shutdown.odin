package ono

import "core:sync"
import "core:thread"
import "core:time"
import "onaz:net/http/server"
import "onaz:net/loop"

// SHUTDOWN_MAX_SECONDS keeps the limit far from overflow; a year is the same as for ever.
@(private)
SHUTDOWN_MAX_SECONDS :: 365 * 24 * 60 * 60

// shutdown ends the server gently. The loops take no new client, close the connections that have
// no request in progress, and finish the running requests. After at most seconds, what is left is
// closed and its requests hear on_aborted. It joins the threads and releases everything as stop
// does, and returns true when every loop ended before the limit.
// Live streams end at once. Upgraded connections stay open until the limit. Call it from the thread that owns rs.
// A second call, or a call after the loops ended by themselves, does nothing more.
shutdown :: proc(rs: ^Running_Server($State), seconds := 10) -> bool {
	if rs == nil || !rs.started {
		return true
	}
	start := time.tick_now()
	limit := time.Duration(clamp(seconds, 0, SHUTDOWN_MAX_SECONDS)) * time.Second
	// The file goes before the loops, so no new client queues on a closing server.
	if rs.unix != nil {
		_ = loop.unix_unlink(rs.unix)
	}
	clean := true
	for i in 0 ..< min(rs.loop_count, len(rs.workers)) {
		w := &rs.workers[i]
		if sync.atomic_load(&w.running) == 0 {
			continue
		}
		live_loop_shutdown(w.live_loop) // Ends the live streams, so that they do not hold the drain up.
		// Invalid means the loop ended while this ran, which is as good as drained.
		if err := call_loop(&w.server, &w.running, server.server_drain, start, limit); err != .None && err != .Invalid {
			clean = false
		}
		ws_worker_close_all(w, 1001, "going away")
		if !queue_drain(w, start, limit) {
			clean = false
		}
	}
	clean = wait_loops_end(rs, start, limit) && clean
	// What is left is stopped here; a stop after a drain closes the connections one by one.
	_ = stop_and_report(rs)
	return clean
}

// call_loop runs a thread-safe server call for a loop. A full job queue of the loop is not an
// error to give up on: the call is tried again until the limit, or until the loop ends.
// running is the flag of the worker that owns the server.
@(private)
call_loop :: proc(
	s: ^server.Server,
	running: ^int,
	call: proc(s: ^server.Server) -> loop.Error,
	start: time.Tick,
	limit: time.Duration,
) -> loop.Error {
	for {
		err := call(s)
		if err != .Capacity || sync.atomic_load(running) == 0 || time.tick_since(start) >= limit {
			return err
		}
		thread.yield()
	}
}

// mw_drain_job runs the drain hook of middleware loop parts on their loop thread.
@(private)
mw_drain_job :: proc(l: ^loop.Loop, data: rawptr) {
	_ = l
	mw_loop_run_drain(cast(^Loop_Run)data)
}

// queue_drain asks the loop thread to run mw_loop_run_drain, retrying a full job queue.
@(private, require_results)
queue_drain :: proc(w: ^Loop_Worker($S), start: time.Tick, limit: time.Duration) -> bool {
	for {
		err := loop.loop_defer(&w.server.lp, mw_drain_job, rawptr(&w.loop_run))
		if err == .None || err == .Invalid || err == .Closed {
			return true
		}
		if err != .Capacity || sync.atomic_load(&w.running) == 0 || time.tick_since(start) >= limit {
			return false
		}
		thread.yield()
	}
}

@(private)
running_loops :: proc(rs: ^Running_Server($State)) -> (count: int) {
	for i in 0 ..< min(rs.loop_count, len(rs.workers)) {
		if sync.atomic_load(&rs.workers[i].running) != 0 {
			count += 1
		}
	}
	return count
}

// wait_loops_end blocks until every loop has ended or the limit has passed, and tells which.
// Each ending loop posts the semaphore of worker 0, so nothing polls. A post left from a loop
// that ended earlier only wakes this once too often, and the count is read again.
@(private)
wait_loops_end :: proc(rs: ^Running_Server($State), start: time.Tick, limit: time.Duration) -> bool {
	for running_loops(rs) > 0 {
		left := limit - time.tick_since(start)
		if left <= 0 || !sync.sema_wait_with_timeout(&rs.workers[0].ended_sema, left) {
			return running_loops(rs) == 0
		}
	}
	return true
}
