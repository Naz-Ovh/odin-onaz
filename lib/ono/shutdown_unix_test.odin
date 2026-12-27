#+build linux, darwin
package ono

import "core:c"
import "core:os"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:testing"
import "core:thread"
import "core:time"

@(private = "file")
LOOPS :: 2

@(private = "file")
Slow_State :: struct {
	entered: sync.Sema,
	path:    string,
	gone:    int, // Handlers that found the socket file already removed. Atomic.
}

// slow_handler works on the loop thread until the shutdown has removed the socket file, or gives up.
@(private = "file")
slow_handler :: proc(c: ^Ctx(Slow_State)) -> Res {
	sync.sema_post(&c.app.entered)
	for _ in 0 ..< 400 {
		time.sleep(5 * time.Millisecond)
		if !os.exists(c.app.path) {
			sync.atomic_add(&c.app.gone, 1)
			break
		}
	}
	return text(200, "done")
}

@(private = "file")
Unix_Job :: struct {
	path:   string,
	sent:   ^sync.Sema, // Posted when the request is on its way, or cannot be sent.
	data:   [1024]u8,
	used:   int,
	eof:    bool,
	thread: ^thread.Thread,
}

@(private = "file")
unix_job_run :: proc(data: rawptr) {
	j := cast(^Unix_Job)data
	sent := false
	defer if !sent {
		sync.sema_post(j.sent)
	}
	fd := posix.socket(.UNIX, .STREAM, .IP)
	addr: posix.sockaddr_un
	addr.sun_family = .UNIX
	copy(addr.sun_path[:], j.path)
	if fd < 0 || posix.connect(fd, cast(^posix.sockaddr)&addr, size_of(addr)) != .OK {
		if fd >= 0 {
			posix.close(fd)
		}
		return
	}
	defer posix.close(fd)
	limit := posix.timeval{tv_sec = 6}
	_ = posix.setsockopt(fd, posix.SOL_SOCKET, .RCVTIMEO, &limit, size_of(limit))
	request := "GET /slow HTTP/1.1\r\nHost: x\r\n\r\n"
	if int(posix.send(fd, raw_data(request), c.size_t(len(request)), {})) != len(request) {
		return
	}
	sent = true
	sync.sema_post(j.sent)
	for j.used < len(j.data) {
		n := posix.recv(fd, raw_data(j.data[j.used:]), c.size_t(len(j.data) - j.used), {})
		if n == 0 {
			j.eof = true
			return
		}
		if n < 0 {
			return
		}
		j.used += int(n)
	}
}

@(test)
test_shutdown_unix_removes_file_first :: proc(t: ^testing.T) {
	path := "build/.tmp/ono-shutdown.sock"
	err := os.make_directory_all("build/.tmp")
	testing.expect(t, err == nil || err == os.General_Error.Exist)
	_ = os.remove(path) // Absent on a clean run.
	app := app_init(Slow_State, Slow_State{path = path})
	defer app_destroy(&app)
	get(&app, "/slow", slow_handler)
	rs, serr := start_unix(&app, path, LOOPS)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	jobs: [LOOPS]Unix_Job
	sent: sync.Sema
	for &j in jobs {
		j.path, j.sent = path, &sent
		j.thread = thread.create_and_start_with_data(cast(rawptr)&j, unix_job_run)
		testing.expect(t, j.thread != nil)
	}
	defer for &j in jobs {
		if j.thread != nil {
			thread.join(j.thread)
			thread.destroy(j.thread)
			j.thread = nil
		}
	}
	for _ in jobs {
		testing.expect(t, sync.sema_wait_with_timeout(&sent, 5 * time.Second))
	}
	testing.expect(t, sync.sema_wait_with_timeout(&app.state.entered, 2 * time.Second))
	began := time.tick_now()
	testing.expect(t, shutdown(&rs, 5), "shutdown reports a cut")
	testing.expect(t, time.tick_since(began) < 3 * time.Second, "the shutdown waited for the limit")
	testing.expect(t, !os.exists(path), "the socket file is left")
	for &j in jobs {
		thread.join(j.thread)
		thread.destroy(j.thread)
		j.thread = nil
		reply := string(j.data[:j.used])
		testing.expect(t, strings.has_prefix(reply, "HTTP/1.1 200") && strings.has_suffix(reply, "done"), reply)
		testing.expect(t, j.eof, "the client saw no end of stream")
	}
	// Both handlers ended after the shutdown began, and found the file gone.
	testing.expect_value(t, sync.atomic_load(&app.state.gone), LOOPS)
}
