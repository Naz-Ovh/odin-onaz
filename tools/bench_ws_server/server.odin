#+build linux
package main

// The server side of the benchmarks: one loop on its own thread.

import "core:fmt"
import "core:mem"
import "core:net"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:sys/linux"
import "core:thread"
import "core:time"
import loop "onaz:net/loop"
import wsx "onaz:net/ws/server"

SERVER_CPU :: 2
CLIENT_CPU :: 3
TOPIC :: "bench"

Server_Mode :: enum {
	Echo,
	Publish,
	Quiet,
}

Bench_Server :: struct {
	mode:      Server_Mode,
	subscribe: bool,
	deflate:   bool,
	shared:    bool, // one compressor for all connections
	message:   []u8, // published message
	port:      int,
	tid:       linux.Pid,
	heap:      ^mem.Tracking_Allocator,
	ready:     sync.Sema,
	stop:      bool, // atomic: set by the client thread
	failed:    bool,
	worker:    ^thread.Thread,
	l:         loop.Loop,
	srv:       ^wsx.Server,
}

on_message :: proc(ud: rawptr, c: ^wsx.Conn, kind: wsx.Message_Kind, data: []u8) {
	s := cast(^Bench_Server)ud
	switch s.mode {
	case .Echo, .Quiet:
		switch kind {
		case .Text:
			_, _ = wsx.send_text(c, string(data))
		case .Binary:
			_, _ = wsx.send_binary(c, data)
		}
	case .Publish:
		_ = wsx.server_publish(s.srv, TOPIC, string(s.message))
	}
}

on_open :: proc(ud: rawptr, c: ^wsx.Conn) {
	s := cast(^Bench_Server)ud
	if s.subscribe {
		if wsx.subscribe(c, TOPIC) != .None {
			s.failed = true
		}
	}
}

server_thread :: proc(t: ^thread.Thread) {
	s := cast(^Bench_Server)t.data
	pin(SERVER_CPU)
	s.tid = linux.gettid()
	allocator := context.allocator
	if s.heap != nil {
		allocator = mem.tracking_allocator(s.heap)
	}
	context.allocator = allocator
	if loop.loop_init(&s.l, MEM_CONNS + 100, size_of(rawptr), allocator) != .None {
		s.failed = true
		sync.sema_post(&s.ready)
		return
	}
	opts := wsx.Server_Options{
		handlers = wsx.Handlers{on_open = on_open, on_message = on_message, user_data = s},
		permessage_deflate = s.deflate,
		shared_compressor = s.shared,
	}
	if s.mode == .Echo {
		// Deep pipelines of large messages must queue, not drop.
		opts.max_backpressure = 64 * 1024 * 1024
	}
	srv, err := wsx.listen(&s.l, net.Endpoint{address = net.IP4_Loopback}, opts, allocator)
	if err != .None {
		s.failed = true
		sync.sema_post(&s.ready)
		return
	}
	s.srv = srv
	port, perr := wsx.server_local_port(srv)
	s.port = port
	s.failed = perr != .None
	sync.sema_post(&s.ready)
	for !sync.atomic_load_explicit(&s.stop, .Acquire) {
		if loop.loop_run_once(&s.l, 20) != .None {
			s.failed = true
			break
		}
	}
	wsx.server_destroy(srv)
	loop.loop_destroy(&s.l)
}

// peak_heap makes each server count its heap, set by a "peak:" case.
peak_heap: bool
peak_track: mem.Tracking_Allocator

@(require_results)
server_start :: proc(s: ^Bench_Server) -> bool {
	if peak_heap && s.heap == nil {
		mem.tracking_allocator_init(&peak_track, context.allocator, context.allocator)
		s.heap = &peak_track
	}
	s.worker = thread.create(server_thread)
	if s.worker == nil {
		return false
	}
	s.worker.data = s
	thread.start(s.worker)
	sync.sema_wait(&s.ready)
	pin(CLIENT_CPU)
	return !s.failed
}

server_stop :: proc(s: ^Bench_Server) {
	// Release pairs with the acquire load of the server thread.
	sync.atomic_store_explicit(&s.stop, true, .Release)
	thread.join(s.worker)
	thread.destroy(s.worker)
	if peak_heap && s.heap == &peak_track {
		// The server's own memory only: the load generator is not counted.
		fmt.printfln("heap_peak_kb=%d", peak_track.peak_memory_allocated / 1024)
		mem.tracking_allocator_destroy(&peak_track)
	}
}

// server_cpu_ns returns the CPU time the server thread has used.
@(require_results)
server_cpu_ns :: proc(s: ^Bench_Server) -> (i64, bool) {
	buf: [64]u8
	path := fmt.bprintf(buf[:], "/proc/self/task/%d/schedstat", int(s.tid))
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		return 0, false
	}
	defer delete(data)
	text := string(data)
	first := strings.index_byte(text, ' ')
	if first < 0 {
		return 0, false
	}
	return strconv.parse_i64(text[:first])
}

now_ms :: proc(start: time.Tick) -> f64 {
	return time.duration_milliseconds(time.tick_since(start))
}
