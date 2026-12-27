#+build linux
package realtime

import "core:fmt"
import "core:mem"
import "core:net"
import "core:sys/linux"
import "core:testing"
import "core:time"
import "onaz:ono"

// RT_MEMORY_TARGET is how many quiet connections the memory test opens per phase.
@(private)
RT_MEMORY_TARGET :: 1_000

// RT_MEMORY_REQUEST_PLAIN is the upgrade request of one quiet plain connection.
@(private)
RT_MEMORY_REQUEST_PLAIN :: "GET /quiet HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n"

// RT_MEMORY_REQUEST_RT is the upgrade request of one quiet realtime connection.
@(private)
RT_MEMORY_REQUEST_RT :: "GET /live/7 HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n"

// rt_mem_raise_fd_limit raises the descriptor limit to its hard maximum for the memory test.
@(private)
rt_mem_raise_fd_limit :: proc() -> int {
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

// rt_mem_open makes one quiet upgraded connection with request and returns its socket.
@(private)
rt_mem_open :: proc(port: int, request: string) -> (net.TCP_Socket, bool) {
	conn, err := net.dial_tcp(net.Endpoint{address = net.IP4_Loopback, port = port})
	if err != nil {
		return {}, false
	}
	_ = net.set_option(conn, .Receive_Timeout, 10 * time.Second)
	_ = net.set_option(conn, .TCP_Nodelay, true)
	raw := transmute([]u8)request
	sent := 0
	for sent < len(raw) {
		n, serr := net.send_tcp(conn, raw[sent:])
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

// rt_mem_open_count counts opens for the memory test and keeps nothing else.
rt_mem_open_count :: proc(ws: ^ono.Ws(Rt_State)) {
	st_bump(ws.app, .Opens)
}

// rt_mem_measure measures the tracked heap growth of count quiet connections of one phase.
rt_mem_measure :: proc(t: ^testing.T, plain: bool, count: int) -> (per_conn: f64, total_bytes: int, opened_n: int) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	app := ono.app_init(Rt_State, Rt_State{}, ono.App_Options{capacity = count + 64}, alloc)
	defer ono.app_destroy(&app)
	if plain {
		ono.ws(&app, "/quiet", ono.Ws_Handlers(Rt_State){open = rt_mem_open_count})
	} else {
		events(&app, "/live/:id", Events(Rt_State) {
			on = {on("move", rt_on_move)},
			open = rt_mem_open_count,
		})
	}
	if !testing.expectf(t, ono.app_error(&app) == "", "problem: %s", ono.app_error(&app)) {
		return 0, 0, 0
	}
	rs, err := ono.start(&app, "127.0.0.1", 0, 1)
	if !testing.expectf(t, err == .None, "start failed: %v", err) {
		return 0, 0, 0
	}
	defer ono.stop(&rs)
	request := RT_MEMORY_REQUEST_RT
	if plain {
		request = RT_MEMORY_REQUEST_PLAIN
	}
	warm, warm_ok := rt_mem_open(rs.port, request)
	if !testing.expect(t, warm_ok, "warmup connection") {
		return 0, 0, 0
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
		sock, ok := rt_mem_open(rs.port, request)
		if !ok {
			time.sleep(5 * time.Millisecond)
			continue
		}
		socks[opened] = sock
		opened += 1
	}
	for st_count(&app.state, .Opens) < count + 1 && time.tick_since(deadline) < 15 * time.Second {
		time.sleep(time.Millisecond)
	}
	grown := track.current_memory_allocated - base
	per_conn = f64(grown) / f64(opened) if opened > 0 else 0
	testing.expect_value(t, opened, count)
	testing.expect_value(t, st_count(&app.state, .Opens), count + 1)
	return per_conn, int(grown), opened
}

@(test)
test_realtime_memory_of_quiet_connections :: proc(t: ^testing.T) {
	fds := rt_mem_raise_fd_limit()
	count := min(RT_MEMORY_TARGET, (fds - 64) / 2)
	if !testing.expectf(t, count >= 100, "descriptor limit %d is too low for the test", fds) {
		return
	}
	plain_per, plain_total, plain_opened := rt_mem_measure(t, true, count)
	rt_per, rt_total, rt_opened := rt_mem_measure(t, false, count)
	fmt.printfln("quiet plain ono.ws memory: %d connections, %d heap bytes, %.1f bytes each", plain_opened, plain_total, plain_per)
	fmt.printfln("quiet realtime memory: %d connections, %d heap bytes, %.1f bytes each", rt_opened, rt_total, rt_per)
	fmt.printfln("realtime extra over plain ono.ws: %.1f bytes each", rt_per - plain_per)
	testing.expect_value(t, plain_opened, count)
	testing.expect_value(t, rt_opened, count)
	testing.expectf(t, rt_per - plain_per <= 160, "realtime adds %.1f bytes each", rt_per - plain_per)
}
