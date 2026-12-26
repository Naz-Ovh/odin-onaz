package main

import "core:fmt"
import "core:net"
import "core:sync"
import "core:thread"
import "core:time"
import nloop "onaz:net/loop"
import server "onaz:net/http/server"

RAW_MAX_LOOPS :: 4

Raw_Shared :: struct {
	port:       int,
	port_ready: int,
}

Raw_Worker :: struct {
	srv:    server.Server,
	opts:   server.Server_Options,
	index:  int,
	shared: ^Raw_Shared,
	ready:  int,
	err:    nloop.Error,
}

// Raw_Cluster runs one raw server per loop; it lives until the server process exits.
Raw_Cluster :: struct {
	shared:  Raw_Shared,
	workers: [RAW_MAX_LOOPS]Raw_Worker,
	port:    int,
}

@(private)
raw_listen :: proc(w: ^Raw_Worker) -> nloop.Error {
	server.server_init(&w.srv, w.opts, context.allocator) or_return
	bind_port := 0
	if w.index > 0 {
		// Seq_cst acquire: pairs with worker 0 publishing shared.port.
		for sync.atomic_load(&w.shared.port_ready) == 0 {
			time.sleep(100 * time.Microsecond)
		}
		bind_port = w.shared.port
		if bind_port <= 0 {
			return .Invalid
		}
	}
	ep := net.Endpoint{address = net.IP4_Loopback, port = bind_port}
	server.server_listen(&w.srv, ep, w.opts.reuse_port) or_return
	port := server.server_local_port(&w.srv) or_return
	if w.index == 0 {
		w.shared.port = port
	}
	return .None
}

@(private)
raw_worker_run :: proc(data: rawptr) {
	w := cast(^Raw_Worker)data
	w.err = raw_listen(w)
	if w.index == 0 {
		if w.err != .None {
			w.shared.port = -1
		}
		// Seq_cst release: shared.port is visible once port_ready == 1.
		sync.atomic_store(&w.shared.port_ready, 1)
	}
	ok := w.err == .None
	// Seq_cst release: w.err is visible once ready == 1.
	sync.atomic_store(&w.ready, 1)
	if ok {
		if err := server.server_run(&w.srv); err != .None {
			fmt.eprintln("raw server", w.index, "run failed:", err)
			// The clients see the lost loop as missing answers.
		}
	}
}

// start_raw_cluster starts `loops` raw servers on one port and waits until all listen.
@(require_results)
start_raw_cluster :: proc(c: ^Raw_Cluster, opts: server.Server_Options, loops: int) -> bool {
	if loops < 1 || loops > RAW_MAX_LOOPS {
		return false
	}
	server_opts := opts
	server_opts.reuse_port = loops > 1
	for i in 0 ..< loops {
		c.workers[i].opts = server_opts
		c.workers[i].index = i
		c.workers[i].shared = &c.shared
		if thread.create_and_start_with_data(cast(rawptr)&c.workers[i], raw_worker_run) == nil {
			fmt.eprintln("raw server thread failed")
			return false
		}
	}
	wait_start := time.tick_now()
	for i in 0 ..< loops {
		// Seq_cst acquire: pairs with the worker's ready store.
		for sync.atomic_load(&c.workers[i].ready) == 0 {
			if time.tick_since(wait_start) > 5 * time.Second {
				fmt.eprintln("raw server did not start")
				return false
			}
			time.sleep(time.Millisecond)
		}
		if c.workers[i].err != .None {
			fmt.eprintln("raw server", i, "failed:", c.workers[i].err)
			return false
		}
	}
	c.port = c.shared.port
	return true
}
