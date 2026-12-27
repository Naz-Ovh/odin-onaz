#+build linux
package ws_server

import "core:fmt"
import "core:mem"
import "core:sys/linux"
import "core:testing"

MEMORY_TARGET :: 10_000

// raise_fd_limit lifts the soft limit of open files to the hard limit and returns the new soft limit.
raise_fd_limit :: proc() -> int {
	limit: linux.RLimit
	if linux.getrlimit(.NOFILE, &limit) != .NONE {
		return 0
	}
	limit.cur = limit.max
	if linux.setrlimit(.NOFILE, &limit) != .NONE {
		_ = linux.getrlimit(.NOFILE, &limit)
	}
	return int(limit.cur)
}

// Quiet adopted connections are measured: the heap bytes of the WebSocket server for each one,
// the slot of the loop, and what is left of the HTTP side (it must be nothing but the slot).
@(test)
test_adopt_memory_of_quiet_connections :: proc(t: ^testing.T) {
	fds := raise_fd_limit()
	// Each connection holds two descriptors in this process, and a few more are in use.
	count := min(MEMORY_TARGET, (fds - 64) / 2)
	if !testing.expectf(t, count >= 100, "descriptor limit %d is too low for the test", fds) {
		return
	}
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	m: Mix
	m.capacity = count + 64
	m.ws_allocator = mem.tracking_allocator(&track)
	if !start_mix(t, &m) {
		return
	}
	defer stop_mix(&m)
	// A first connection warms up one-time allocations: the hub, the first slices.
	first, head, ok := ws_open(t, m.port, "/ws/default")
	delete(head)
	if !ok {
		return
	}
	// The server thread is idle between connections, so a plain read of the counter is fine.
	base := track.current_memory_allocated
	clients := make([]Cli, count)
	defer delete(clients)
	opened := 0
	defer for i in 0 ..< opened {
		cli_close(&clients[i])
	}
	for opened < count {
		c, h, cok := ws_open(t, m.port, "/ws/default")
		delete(h)
		if !cok {
			break
		}
		clients[opened] = c
		opened += 1
	}
	defer cli_close(&first)
	testing.expect_value(t, opened, count)
	status, body := http_get(t, m.port, "/count")
	defer delete(body)
	testing.expect_value(t, status, 200)
	testing.expect_value(t, body, fmt.tprintf("http=1 ws=%d", count + 1))
	grown := track.current_memory_allocated - base
	slot_status, slot := http_get(t, m.port, "/slot")
	defer delete(slot)
	testing.expect_value(t, slot_status, 200)
	fmt.printfln("adopt memory: %d quiet connections", opened)
	fmt.printfln("  WebSocket heap for each connection: %.1f bytes (Conn is %d bytes, the clients list takes %d)",
		f64(grown) / f64(opened), size_of(Conn), size_of(^Conn))
	fmt.printfln("  loop slot stride and total bytes of the loop: %s (the slot is the same for HTTP)", slot)
	// A quiet connection keeps only its Conn and its entry in the list of the server.
	testing.expect(t, f64(grown) / f64(opened) < f64(size_of(Conn) + 2 * size_of(^Conn) + 64), "no extension is kept")
}
