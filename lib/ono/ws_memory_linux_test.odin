#+build linux
package ono

import "core:fmt"
import "core:mem"
import "core:net"
import "core:sys/linux"
import "core:testing"
import "core:time"

@(private)
WS_MEMORY_TARGET :: 1_000

@(private)
ws_memory_raise_fd_limit :: proc() -> int {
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

@(private)
WS_MEMORY_REQUEST :: "GET /quiet HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n"

@(private)
ws_memory_open :: proc(port: int) -> (net.TCP_Socket, bool) {
	conn, err := net.dial_tcp(net.Endpoint{address = net.IP4_Loopback, port = port})
	if err != nil {
		return {}, false
	}
	_ = net.set_option(conn, .Receive_Timeout, 10 * time.Second)
	_ = net.set_option(conn, .TCP_Nodelay, true)
	request := transmute([]u8)string(WS_MEMORY_REQUEST)
	sent := 0
	for sent < len(request) {
		n, serr := net.send_tcp(conn, request[sent:])
		if serr != nil || n <= 0 {
			net.close(conn)
			return {}, false
		}
		sent += n
	}
	buf: [512]u8
	used := 0
	for used < len(buf) {
		n, rerr := net.recv_tcp(conn, buf[used:])
		if rerr != nil || n <= 0 {
			net.close(conn)
			return {}, false
		}
		used += n
		if used >= 4 && string(buf[used - 4:used]) == "\r\n\r\n" {
			if string(buf[:12]) != "HTTP/1.1 101" {
				net.close(conn)
				return {}, false
			}
			return conn, true
		}
	}
	net.close(conn)
	return {}, false
}

// Quiet open connections are measured: the bytes that the ono layer and the WebSocket server
// keep for each connection.
@(test)
test_ws_memory_of_quiet_connections :: proc(t: ^testing.T) {
	fds := ws_memory_raise_fd_limit()
	count := min(WS_MEMORY_TARGET, (fds - 64) / 2)
	if !testing.expectf(t, count >= 100, "descriptor limit %d is too low for the test", fds) {
		return
	}
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	allocator := mem.tracking_allocator(&track)
	app := app_init(Ws_Basic_State, Ws_Basic_State{echo = true}, App_Options{capacity = count + 64}, allocator)
	defer app_destroy(&app)
	ws(&app, "/quiet", ws_basic_handlers())
	if !testing.expectf(t, app_error(&app) == "", "problem: %s", app_error(&app)) {
		return
	}
	rs, err := start(&app, "127.0.0.1", 0, 1)
	if !testing.expectf(t, err == .None, "start failed: %v", err) {
		return
	}
	defer stop(&rs)
	// One connection warms up the one-time allocations of the loop.
	warm, warm_ok := ws_memory_open(rs.port)
	if !testing.expect(t, warm_ok, "warmup connection") {
		return
	}
	socks := make([]net.TCP_Socket, count)
	defer delete(socks)
	opened := 0
	defer {
		for i in 0 ..< opened {
			net.close(socks[i])
		}
		net.close(warm)
	}
	time.sleep(20 * time.Millisecond)
	base := track.current_memory_allocated
	deadline := time.tick_now()
	for opened < count && time.tick_since(deadline) < 15 * time.Second {
		sock, ok := ws_memory_open(rs.port)
		if !ok {
			// Other test threads may hold descriptors for a moment; retry until they finish.
			time.sleep(5 * time.Millisecond)
			continue
		}
		socks[opened] = sock
		opened += 1
	}
	for app.state.opens < count + 1 && time.tick_since(deadline) < 15 * time.Second {
		time.sleep(time.Millisecond)
	}
	grown := track.current_memory_allocated - base
	per_conn := f64(grown) / f64(opened) if opened > 0 else 0
	testing.expect_value(t, opened, count)
	testing.expect_value(t, app.state.opens, count + 1)
	fmt.printfln("quiet WebSocket memory: %d connections", opened)
	fmt.printfln("  ono + ws/server heap for each connection: %.1f bytes (Ws is %d bytes)",
		per_conn, size_of(Ws(Ws_Basic_State)))
	fmt.printfln("  total heap of the %d quiet connections: %d bytes", opened, grown)
	testing.expect(t, per_conn < f64(size_of(Ws(Ws_Basic_State)) + 512), "each quiet connection stays small")
}
