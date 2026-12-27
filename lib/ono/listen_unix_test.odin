#+build linux, darwin
package ono

import "core:c"
import "core:log"
import "core:os"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:testing"
import "core:time"
import "onaz:net/http/server"
import "onaz:net/loop"

@(private = "file")
LOOPS :: 4

// Gate_State holds requests inside their handler, so that a busy loop cannot take the next one.
// Atomics are sequentially consistent: the test thread and the loops only count and flag.
@(private = "file")
Gate_State :: struct {
	entered: int,
	release: bool,
	threads: [LOOPS]int,
}

@(private = "file")
gate_handler :: proc(c: ^Ctx(Gate_State)) -> Res {
	i := sync.atomic_add(&c.app.entered, 1)
	if i < LOOPS {
		sync.atomic_store(&c.app.threads[i], sync.current_thread_id())
	}
	start_tick := time.tick_now()
	for !sync.atomic_load(&c.app.release) && time.tick_since(start_tick) < 10 * time.Second {
		time.sleep(time.Millisecond)
	}
	return text(200, "pong")
}

@(private = "file")
pong_handler :: proc(c: ^Ctx(Empty)) -> Res {
	return text(200, "pong")
}

// scratch_path is relative, to stay under the socket path limit, and starts out absent.
@(private = "file")
scratch_path :: proc(t: ^testing.T, path: string) -> string {
	err := os.make_directory_all("build/.tmp")
	testing.expect(t, err == nil || err == os.General_Error.Exist)
	_ = os.remove(path) // Absent on a clean run.
	return path
}

@(private = "file")
unix_address :: proc(path: string) -> (addr: posix.sockaddr_un) {
	addr.sun_family = .UNIX
	copy(addr.sun_path[:], path)
	return
}

@(private = "file")
send_request :: proc(t: ^testing.T, path, target: string, loc := #caller_location) -> (posix.FD, bool) {
	fd := posix.socket(.UNIX, .STREAM, .IP)
	addr := unix_address(path)
	if fd < 0 || posix.connect(fd, cast(^posix.sockaddr)&addr, size_of(addr)) != .OK {
		testing.expectf(t, false, "connect %s: %v", path, posix.errno(), loc = loc)
		if fd >= 0 {
			posix.close(fd)
		}
		return -1, false
	}
	limit := posix.timeval{tv_sec = 15}
	testing.expect(t, posix.setsockopt(fd, posix.SOL_SOCKET, .RCVTIMEO, &limit, size_of(limit)) == .OK)
	request := strings.concatenate({"GET ", target, " HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n"})
	defer delete(request)
	sent := posix.send(fd, raw_data(request), c.size_t(len(request)), {})
	testing.expect_value(t, int(sent), len(request), loc = loc)
	return fd, true
}

@(private = "file")
expect_reply :: proc(t: ^testing.T, fd: posix.FD, loc := #caller_location) {
	defer posix.close(fd)
	buf: [1024]u8
	used := 0
	for used < len(buf) {
		n := posix.recv(fd, raw_data(buf[used:]), c.size_t(len(buf) - used), {})
		if n <= 0 {
			break
		}
		used += int(n)
	}
	reply := string(buf[:used])
	testing.expect(t, strings.has_prefix(reply, "HTTP/1.1 200") && strings.has_suffix(reply, "pong"), reply, loc = loc)
}

@(private = "file")
expect_pong :: proc(t: ^testing.T, path: string, loc := #caller_location) {
	if fd, ok := send_request(t, path, "/ping", loc); ok {
		expect_reply(t, fd, loc)
	}
}

// leftover_socket makes the file a crashed server leaves: bound, never removed.
@(private = "file")
leftover_socket :: proc(t: ^testing.T, path: string) {
	fd := posix.socket(.UNIX, .STREAM, .IP)
	addr := unix_address(path)
	testing.expect(t, posix.bind(fd, cast(^posix.sockaddr)&addr, size_of(addr)) == .OK)
	testing.expect(t, posix.listen(fd, 1) == .OK)
	posix.close(fd)
}

@(private = "file")
ping_app :: proc() -> App(Empty) {
	return app_init(Empty, Empty{})
}

@(test)
listen_unix_request_mode_and_removal :: proc(t: ^testing.T) {
	path := scratch_path(t, "build/.tmp/ono-basic.sock")
	app := ping_app()
	defer app_destroy(&app)
	get(&app, "/ping", pong_handler)
	for mode in ([]os.Permissions{UNIX_MODE_DEFAULT, os.perm(0o600), os.perm(0o666)}) {
		rs, err := start_unix(&app, path, mode = mode)
		if !testing.expect_value(t, err, .None) {
			return
		}
		testing.expect_value(t, rs.port, 0)
		testing.expect_value(t, rs.path, path)
		_, perr := server.server_local_port(&rs.workers[0].server)
		testing.expect_value(t, perr, loop.Error.Invalid)
		info, serr := os.lstat(path, context.allocator)
		testing.expect(t, serr == nil)
		testing.expect_value(t, info.type, os.File_Type.Socket)
		testing.expect_value(t, info.mode, mode)
		os.file_info_delete(info, context.allocator)
		expect_pong(t, path)
		stop(&rs)
		testing.expect(t, !os.exists(path), "socket file left after stop")
	}
}

@(test)
listen_unix_every_loop_answers :: proc(t: ^testing.T) {
	path := scratch_path(t, "build/.tmp/ono-loops.sock")
	app := app_init(Gate_State, Gate_State{})
	defer app_destroy(&app)
	get(&app, "/gate", gate_handler)
	rs, err := start_unix(&app, path, LOOPS)
	if !testing.expect_value(t, err, .None) {
		return
	}
	defer stop(&rs)
	want := LOOPS if loop.UNIX_SHARED else 1
	testing.expect_value(t, rs.loop_count, want)
	fds: [LOOPS]posix.FD
	sent := 0
	for sent < want {
		fd, ok := send_request(t, path, "/gate")
		if !ok {
			break
		}
		fds[sent] = fd
		sent += 1
		start_tick := time.tick_now()
		for sync.atomic_load(&app.state.entered) < sent && time.tick_since(start_tick) < 5 * time.Second {
			time.sleep(time.Millisecond)
		}
		testing.expectf(t, sync.atomic_load(&app.state.entered) == sent, "no free loop took request %d", sent)
	}
	sync.atomic_store(&app.state.release, true)
	for fd in fds[:sent] {
		expect_reply(t, fd)
	}
	for i in 0 ..< sent {
		for j in 0 ..< i {
			a, b := sync.atomic_load(&app.state.threads[i]), sync.atomic_load(&app.state.threads[j])
			testing.expect(t, a != b, "two requests ran on one loop")
		}
	}
}

@(test)
listen_unix_replaces_leftover :: proc(t: ^testing.T) {
	path := scratch_path(t, "build/.tmp/ono-leftover.sock")
	leftover_socket(t, path)
	testing.expect(t, os.exists(path))
	app := ping_app()
	defer app_destroy(&app)
	get(&app, "/ping", pong_handler)
	rs, err := start_unix(&app, path)
	if !testing.expect_value(t, err, .None) {
		return
	}
	expect_pong(t, path)
	stop(&rs)
	testing.expect(t, !os.exists(path))
}

@(test)
listen_unix_refuses_a_served_socket :: proc(t: ^testing.T) {
	path := scratch_path(t, "build/.tmp/ono-live.sock")
	app := ping_app()
	defer app_destroy(&app)
	get(&app, "/ping", pong_handler)
	first, err := start_unix(&app, path, 2)
	if !testing.expect_value(t, err, .None) {
		return
	}
	defer stop(&first)
	before, berr := os.lstat(path, context.allocator)
	defer os.file_info_delete(before, context.allocator)
	second, second_err := start_unix(&app, path, 2, os.perm(0o600))
	testing.expect_value(t, second_err, loop.Error.System)
	stop(&second)
	after, aerr := os.lstat(path, context.allocator)
	defer os.file_info_delete(after, context.allocator)
	testing.expect(t, berr == nil && aerr == nil)
	testing.expect_value(t, after.inode, before.inode)
	testing.expect_value(t, after.mode, before.mode)
	expect_pong(t, path)
}

@(test)
listen_unix_keeps_an_ordinary_file :: proc(t: ^testing.T) {
	path := scratch_path(t, "build/.tmp/ono-plain.sock")
	testing.expect(t, os.write_entire_file(path, "keep me") == nil)
	defer _ = os.remove(path)
	app := ping_app()
	defer app_destroy(&app)
	rs, err := start_unix(&app, path)
	testing.expect_value(t, err, loop.Error.Invalid)
	stop(&rs)
	data, rerr := os.read_entire_file(path, context.allocator)
	defer delete(data)
	testing.expect(t, rerr == nil)
	testing.expect_value(t, string(data), "keep me")
}

@(test)
listen_unix_stop_keeps_a_replaced_file :: proc(t: ^testing.T) {
	path := scratch_path(t, "build/.tmp/ono-replaced.sock")
	defer _ = os.remove(path)
	app := ping_app()
	defer app_destroy(&app)
	rs, err := start_unix(&app, path)
	if !testing.expect_value(t, err, .None) {
		return
	}
	testing.expect(t, os.remove(path) == nil)
	leftover_socket(t, path) // Another process's socket at the same path.
	stop(&rs)
	testing.expect(t, os.exists(path), "stop removed a socket it did not make")

	testing.expect(t, os.remove(path) == nil)
	rs, err = start_unix(&app, path)
	testing.expect_value(t, err, .None)
	testing.expect(t, os.remove(path) == nil)
	testing.expect(t, os.write_entire_file(path, "not ours") == nil)
	stop(&rs)
	testing.expect(t, os.exists(path), "stop removed a file it did not make")
}

@(test)
listen_unix_failed_start_leaves_nothing :: proc(t: ^testing.T) {
	path := scratch_path(t, "build/.tmp/ono-failed.sock")
	app := app_init(Empty, Empty{}, opts = App_Options{max_backpressure = -1})
	defer app_destroy(&app)
	rs, err := start_unix(&app, path, LOOPS)
	testing.expect_value(t, err, loop.Error.Invalid)
	testing.expect(t, rs.unix == nil && !rs.started)
	testing.expect(t, !os.exists(path), "socket file left by a failed start")
}

@(test)
listen_unix_bad_paths :: proc(t: ^testing.T) {
	app := ping_app()
	defer app_destroy(&app)
	long: [200]u8
	for &b in long {
		b = 'a'
	}
	for path in ([]string{"", "a\x00b", string(long[:])}) {
		rs, err := start_unix(&app, path)
		testing.expect_value(t, err, loop.Error.Invalid)
		stop(&rs)
	}
	rs, err := start_unix(&app, "build/.tmp/no-such-directory/x.sock")
	testing.expect_value(t, err, loop.Error.System)
	stop(&rs)
}

// Spread_State counts requests per loop thread; atomics are sequentially consistent counters.
@(private = "file")
Spread_State :: struct {
	threads: [LOOPS]int,
	served:  [LOOPS]int,
}

@(private = "file")
spread_handler :: proc(c: ^Ctx(Spread_State)) -> Res {
	id := sync.current_thread_id()
	for i in 0 ..< LOOPS {
		old, ok := sync.atomic_compare_exchange_strong(&c.app.threads[i], 0, id)
		if ok || old == id {
			sync.atomic_add(&c.app.served[i], 1)
			break
		}
	}
	return text(200, "pong")
}

@(private = "file")
take_served :: proc(st: ^Spread_State) -> (served: [LOOPS]int) {
	for i in 0 ..< LOOPS {
		served[i] = sync.atomic_exchange(&st.served[i], 0)
	}
	return
}

// The spread is logged, not asserted: the kernel picks which waiting loop to wake.
@(test)
listen_unix_spread_report :: proc(t: ^testing.T) {
	path := scratch_path(t, "build/.tmp/ono-spread.sock")
	app := app_init(Spread_State, Spread_State{})
	defer app_destroy(&app)
	get(&app, "/ping", spread_handler)
	rs, err := start_unix(&app, path, LOOPS)
	if !testing.expect_value(t, err, .None) {
		return
	}
	defer stop(&rs)
	for _ in 0 ..< 200 {
		expect_pong(t, path)
	}
	log.infof("200 requests one at a time, per loop: %v", take_served(&app.state))
	for _ in 0 ..< 50 {
		fds: [32]posix.FD
		sent := 0
		for sent < len(fds) {
			fd, ok := send_request(t, path, "/ping")
			if !ok {
				break
			}
			fds[sent] = fd
			sent += 1
		}
		for fd in fds[:sent] {
			expect_reply(t, fd)
		}
	}
	log.infof("1600 requests in bursts of 32, per loop: %v", take_served(&app.state))
}
