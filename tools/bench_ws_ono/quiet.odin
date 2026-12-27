#+build linux
package main

// Quiet case: 10,000 open connections that send nothing. It prints the heap bytes and the
// resident bytes that each connection keeps, as the difference before and after they open.

import "core:fmt"
import "core:mem"
import "core:net"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:time"
import "onaz:ono"

@(private)
QUIET_CONNS :: 10_000

@(private)
QUIET_PAGE_BYTES :: 4096

@(private)
QUIET_REQUEST :: "GET /quiet HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n"

@(private)
Quiet_Ono_State :: struct {
	opens: int,
}

// quiet_open counts one finished handshake on the loop thread.
@(private)
quiet_open :: proc(ws: ^ono.Ws(Quiet_Ono_State)) {
	sync.atomic_add(&ws.app.opens, 1)
}

// quiet_rss_bytes returns the resident bytes of this process from /proc/self/statm.
@(private)
quiet_rss_bytes :: proc() -> (int, bool) {
	data, err := os.read_entire_file("/proc/self/statm", context.allocator)
	if err != nil {
		return 0, false
	}
	defer delete(data)
	rest := string(data)
	_, _ = strings.split_iterator(&rest, " ")
	field, ok := strings.split_iterator(&rest, " ")
	if !ok {
		return 0, false
	}
	pages, pok := strconv.parse_int(field)
	return pages * QUIET_PAGE_BYTES, pok
}

// quiet_heap_bytes returns the live tracked heap bytes of the app allocator.
@(private)
quiet_heap_bytes :: proc(track: ^mem.Tracking_Allocator) -> int {
	sync.lock(&track.mutex)
	defer sync.unlock(&track.mutex)
	return int(track.current_memory_allocated)
}

// quiet_open_socket opens one raw socket and reads its 101 head.
@(private)
quiet_open_socket :: proc(port: int) -> (net.TCP_Socket, bool) {
	conn, err := net.dial_tcp(net.Endpoint{address = net.IP4_Loopback, port = port})
	if err != nil {
		return {}, false
	}
	_ = net.set_option(conn, .Receive_Timeout, 10 * time.Second)
	_ = net.set_option(conn, .TCP_Nodelay, true)
	request := transmute([]u8)string(QUIET_REQUEST)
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

// run_quiet_sample opens QUIET_CONNS quiet connections and prints heap and resident bytes per one.
@(private)
run_quiet_sample :: proc() {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	allocator := mem.tracking_allocator(&track)
	app := ono.app_init(Quiet_Ono_State, Quiet_Ono_State{}, ono.App_Options{capacity = QUIET_CONNS + 64}, allocator)
	defer ono.app_destroy(&app)
	ono.ws(&app, "/quiet", ono.Ws_Handlers(Quiet_Ono_State){open = quiet_open})
	rs, err := ono.start(&app, "127.0.0.1", 0, 1)
	if err != .None {
		fmt.printfln("quiet connections=0 start failed (%v)", err)
		return
	}
	defer ono.stop(&rs)
	// One warm-up connection allocates what the loop allocates once.
	warm, warm_ok := quiet_open_socket(rs.port)
	if !warm_ok {
		fmt.printfln("quiet connections=0 warmup failed")
		return
	}
	socks := make([]net.TCP_Socket, QUIET_CONNS)
	defer delete(socks)
	opened := 0
	defer {
		for i in 0 ..< opened {
			net.close(socks[i])
		}
		net.close(warm)
	}
	warm_start := time.tick_now()
	for sync.atomic_load(&app.state.opens) < 1 && time.tick_since(warm_start) < 10 * time.Second {
		time.sleep(time.Millisecond)
	}
	time.sleep(20 * time.Millisecond)
	base_heap := quiet_heap_bytes(&track)
	base_rss, rss_ok := quiet_rss_bytes()
	open_start := time.tick_now()
	for opened < QUIET_CONNS && time.tick_since(open_start) < 30 * time.Second {
		sock, ok := quiet_open_socket(rs.port)
		if !ok {
			time.sleep(5 * time.Millisecond)
			continue
		}
		socks[opened] = sock
		opened += 1
	}
	for sync.atomic_load(&app.state.opens) < opened + 1 && time.tick_since(open_start) < 30 * time.Second {
		time.sleep(time.Millisecond)
	}
	time.sleep(100 * time.Millisecond)
	heap_grown := quiet_heap_bytes(&track) - base_heap
	rss_grown := 0
	if rss_ok {
		after_rss, after_ok := quiet_rss_bytes()
		if after_ok {
			rss_grown = after_rss - base_rss
		}
	}
	fmt.printfln("quiet connections=%d heap_per_conn=%.1f rss_per_conn=%.1f heap_bytes=%d rss_bytes=%d",
		opened,
		f64(heap_grown) / f64(opened) if opened > 0 else 0,
		f64(rss_grown) / f64(opened) if opened > 0 else 0,
		heap_grown, rss_grown)
}
