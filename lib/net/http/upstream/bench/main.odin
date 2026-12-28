// Speed and memory of onaz:net/http/upstream against the engine of onaz:net/http/server.
//
//   odin run lib/net/http/upstream/bench -collection:onaz=lib -o:speed            (speed)
//   odin run lib/net/http/upstream/bench -collection:onaz=lib -o:speed -- mem     (memory)
package main

import "core:fmt"
import "core:mem"
import "core:net"
import "core:os"
import "core:sync"
import "core:thread"
import "core:time"
import server "onaz:net/http/server"
import "onaz:net/http/upstream"
import "onaz:net/loop"

BODY :: "hello from the engine"

Target :: struct {
	srv:     server.Server,
	port:    int,
	ready:   int,
	cpu_ns:  i64,
	err:     loop.Error,
	thread:  ^thread.Thread,
}

answer :: proc(srv: ^server.Server, req: ^server.Request) {
	_ = server.response_send(req.resp, 200, transmute([]u8)string(BODY))
}

target_main :: proc(data: rawptr) {
	t := cast(^Target)data
	options := server.Server_Options {
		handler = {on_request = answer},
	}
	t.err = server.server_init(&t.srv, options)
	if t.err == .None {
		t.err = server.server_listen(&t.srv, net.Endpoint{address = net.IP4_Loopback})
	}
	if t.err == .None {
		port, perr := server.server_local_port(&t.srv)
		t.port, t.err = port, perr
	}
	sync.atomic_store(&t.ready, 1)
	if t.err == .None {
		t.err = server.server_run(&t.srv)
	}
	t.cpu_ns = thread_cpu_ns()
	server.server_destroy(&t.srv)
}

target_start :: proc(t: ^Target) -> bool {
	t.thread = thread.create_and_start_with_data(t, target_main)
	for sync.atomic_load(&t.ready) == 0 {
		time.sleep(time.Millisecond)
	}
	return t.err == .None
}

target_stop :: proc(t: ^Target) {
	_ = server.server_stop(&t.srv)
	thread.join(t.thread)
	thread.destroy(t.thread)
}

Lane :: struct {
	x:    upstream.Exchange,
	run:  ^Run,
	body: int,
}

Run :: struct {
	c:       upstream.Client,
	done:    int,
	bad:     int,
	stop:    bool,
	active:  int,
}

lane_body :: proc(x: ^upstream.Exchange, data: []u8) {
	(cast(^Lane)x.data).body += len(data)
}

lane_end :: proc(x: ^upstream.Exchange, err: upstream.Error) {
	lane := cast(^Lane)x.data
	r := lane.run
	if err != .None || lane.body != len(BODY) {
		r.bad += 1
	}
	r.done += 1
	lane.body = 0
	if r.stop {
		r.active -= 1
		return
	}
	if upstream.start(&r.c, x) != .None {
		r.bad += 1
		r.active -= 1
	}
}

Result :: struct {
	n, total, bad, connections: int,
	wall, client_ns:            f64,
}

// phase runs `inflight` exchanges at a time for some seconds and prints the result.
phase :: proc(inflight: int, seconds: f64) -> bool {
	target: Target
	if !target_start(&target) {
		fmt.eprintln("the engine did not start")
		return false
	}
	res, ok := measure(&target, inflight, seconds)
	target_stop(&target)
	if !ok {
		return false
	}
	fmt.printfln(
		"%2d open: %8.0f exchanges/s | CPU per exchange: client %5.0f ns, engine %5.0f ns | bad %d, connections %d",
		inflight,
		f64(res.n) / res.wall,
		res.client_ns,
		f64(target.cpu_ns) / f64(max(res.total, 1)),
		res.bad,
		res.connections,
	)
	return true
}

measure :: proc(target: ^Target, inflight: int, seconds: f64) -> (res: Result, ok: bool) {
	l: loop.Loop
	if err := loop.loop_init(&l, 4096); err != .None {
		return {}, false
	}
	defer loop.loop_destroy(&l)
	r := new(Run)
	defer free(r)
	address := fmt.aprintf("http://127.0.0.1:%d", target.port)
	defer delete(address)
	if err := upstream.client_init(&r.c, &l, {address}, {max_connections = inflight, max_idle = inflight}); err != .None {
		fmt.eprintln("client_init:", err)
		return {}, false
	}
	defer upstream.client_destroy(&r.c)
	lanes := make([]Lane, inflight)
	defer delete(lanes)
	for &lane in lanes {
		lane.run = r
		lane.x = {
			method  = "GET",
			path    = "/bench",
			on_body = lane_body,
			on_end  = lane_end,
			data    = &lane,
		}
	}
	for &lane in lanes {
		if upstream.start(&r.c, &lane.x) != .None {
			return {}, false
		}
		r.active += 1
	}
	// Warm up: connections open, buffers are allocated.
	warm := time.tick_now()
	for time.duration_seconds(time.tick_since(warm)) < 0.5 {
		_ = loop.loop_run_once(&l, 5)
	}
	done0, cpu0 := r.done, thread_cpu_ns()
	began := time.tick_now()
	for time.duration_seconds(time.tick_since(began)) < seconds {
		_ = loop.loop_run_once(&l, 5)
	}
	wall := time.duration_seconds(time.tick_since(began))
	done1, cpu1 := r.done, thread_cpu_ns()
	r.stop = true
	for r.active > 0 {
		_ = loop.loop_run_once(&l, 5)
	}
	n := done1 - done0
	res = Result {
		n           = n,
		total       = r.done,
		bad         = r.bad,
		connections = upstream.client_stats(&r.c).connections,
		wall        = wall,
		client_ns   = f64(cpu1 - cpu0) / f64(max(n, 1)),
	}
	return res, true
}

// memory holds many quiet connections and reports what the client keeps for them.
memory :: proc(count: int) -> bool {
	target: Target
	if !target_start(&target) {
		return false
	}
	defer target_stop(&target)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	l: loop.Loop
	if loop.loop_init(&l, count * 2 + 16, upstream.CONN_EXT_BYTES) != .None {
		return false
	}
	defer loop.loop_destroy(&l)
	r := new(Run)
	defer free(r)
	address := fmt.aprintf("http://127.0.0.1:%d", target.port)
	defer delete(address)
	before := track.current_memory_allocated
	if upstream.client_init(&r.c, &l, {address}, {max_connections = count, max_idle = count, max_waiting = 1}, mem.tracking_allocator(&track)) != .None {
		return false
	}
	defer upstream.client_destroy(&r.c)
	lanes := make([]Lane, count)
	defer delete(lanes)
	for &lane in lanes {
		lane.run = r
		lane.x = {
			method  = "GET",
			path    = "/mem",
			on_body = lane_body,
			on_end  = lane_end,
			data    = &lane,
		}
	}
	r.stop = true
	for &lane in lanes {
		if upstream.start(&r.c, &lane.x) != .None {
			return false
		}
		r.active += 1
	}
	for r.active > 0 {
		_ = loop.loop_run_once(&l, 5)
	}
	stats := upstream.client_stats(&r.c)
	_, stride, total := loop.storage_bytes(&l)
	fmt.printfln("%d quiet kept connections (client reports %d idle of %d open)", count, stats.idle, stats.connections)
	heap := track.current_memory_allocated - before
	fmt.printfln("  client heap in use: %d bytes in total, %.1f bytes per connection", heap, f64(heap) / f64(count))
	fmt.printfln("  loop slot: %d bytes per connection (the Conn record takes %d of them); loop total %d bytes", stride, upstream.CONN_EXT_BYTES, total)
	return true
}

main :: proc() {
	if len(os.args) > 1 && os.args[1] == "mem" {
		if !memory(2000) {
			os.exit(1)
		}
		return
	}
	for inflight in ([]int{1, 64}) {
		if !phase(inflight, 3) {
			os.exit(1)
		}
	}
}
