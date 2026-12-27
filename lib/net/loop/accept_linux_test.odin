#+build linux
package loop

import "core:net"
import "core:os"
import "core:sys/linux"
import "core:testing"
import "core:time"

// unix_dial connects a blocking Unix client. The kernel queue takes it, whether or not the loop accepts.
@(private)
unix_dial :: proc(t: ^testing.T, path: string) -> (fd: linux.Fd, ok: bool) {
	addr := linux.Sock_Addr_Un{sun_family = .UNIX}
	copy(addr.sun_path[:], path)
	sock, e := linux.socket(.UNIX, .STREAM, {.CLOEXEC}, .UNSPECIFIED)
	if !testing.expect_value(t, e, linux.Errno.NONE) {
		return 0, false
	}
	if !testing.expect_value(t, linux.connect(sock, &addr), linux.Errno.NONE) {
		backend_close(sock)
		return 0, false
	}
	return sock, true
}

// More clients than slots on a shared Unix listener, which must come back exclusive.
@(test)
accept_shared_unix_pauses_at_capacity :: proc(t: ^testing.T) {
	err := os.make_directory_all("build/.tmp")
	testing.expect(t, err == nil || err == os.General_Error.Exist)
	path := "build/.tmp/loop-accept.sock"
	_ = os.remove(path) // Absent on a clean run.
	l: Loop
	if !testing.expect_value(t, loop_init(&l, 3, 0), Error.None) {
		return
	}
	defer loop_destroy(&l)
	u, uerr := unix_open(path, os.perm(0o600))
	if !testing.expect_value(t, uerr, Error.None) {
		return
	}
	defer testing.expect_value(t, unix_close(&u), Error.None)
	st: Serve_Stats
	l.user_data = &st
	ctx := Context{on_open = serve_open, on_data = serve_data}
	listener, serr := listen_shared(&l, &ctx, &u)
	if !testing.expect_value(t, serr, Error.None) {
		return
	}
	clients: [6]linux.Fd
	count := 0
	defer for i in 0 ..< count {
		backend_close(clients[i])
	}
	for count < len(clients) {
		clients[count] = unix_dial(t, path) or_else 0
		if clients[count] == 0 {
			return
		}
		count += 1
	}
	// Clients 2 to 5 speak at once. Clients 0 and 1 are silent and hold the two free slots.
	ping := [1]u8{'x'}
	for i in 2 ..< count {
		_, e := linux.send(clients[i], ping[:], {})
		testing.expect_value(t, e, linux.Errno.NONE)
	}
	if !accept_wait(t, &l, &st.opened, 2) {
		return
	}
	accept_settle(t, &l)
	testing.expect_value(t, st.opened, 2)
	testing.expect(t, is_paused(&l, listener), "the shared listener is paused at capacity")
	for i in 0 ..< 2 {
		_, e := linux.send(clients[i], ping[:], {})
		testing.expect_value(t, e, linux.Errno.NONE)
	}
	if !accept_wait(t, &l, &st.answered, count) {
		return
	}
	testing.expect_value(t, st.opened, count)
	for i in 0 ..< count {
		buf: [4]u8
		n, e := linux.recv(clients[i], buf[:], {.DONTWAIT})
		testing.expect(t, e == .NONE && n == 1 && buf[0] == 'k', "every client is answered")
	}
}

// A paused listener comes back at the sweep, with no connection closing.
@(test)
accept_sweep_resumes_paused_listener :: proc(t: ^testing.T) {
	l: Loop
	if !testing.expect_value(t, loop_init(&l, 4, 0), Error.None) {
		return
	}
	defer loop_destroy(&l)
	st: Serve_Stats
	l.user_data = &st
	ctx := Context{on_open = serve_open, on_data = serve_data}
	ep: net.Endpoint
	listener, ok := accept_listener(t, &l, &ctx, &ep)
	if !ok {
		return
	}
	// This is the state a shortage of handles leaves behind.
	if !testing.expect_value(t, pause_listener(&l, listener, lookup(&l, listener)), Error.None) {
		return
	}
	c: Clients
	defer clients_close(&c)
	if !clients_dial(t, &c, ep) {
		return
	}
	clients_ping(t, &c, 0)
	// A paused listener sleeps: the wait ends only at its timeout.
	start := time.tick_now()
	testing.expect_value(t, loop_run_once(&l, 100), Error.None)
	testing.expect(t, time.tick_since(start) >= 90 * time.Millisecond, "the paused listener woke the loop")
	testing.expect_value(t, st.opened, 0)
	testing.expect_value(t, sweep(&l, 1), Error.None)
	testing.expect(t, !is_paused(&l, listener), "the sweep resumes the listener")
	if !accept_wait(t, &l, &st.answered, 1) {
		return
	}
	testing.expect(t, clients_answered(&c), "the waiting client is answered")
	testing.expect_value(t, l.paused_top, u32(0))
}

// A listener that breaks for good still ends the loop with an error.
@(test)
accept_listener_fault_ends_loop :: proc(t: ^testing.T) {
	l: Loop
	if !testing.expect_value(t, loop_init(&l, 4, 0), Error.None) {
		return
	}
	defer loop_destroy(&l)
	ctx := Context{}
	ep: net.Endpoint
	listener, ok := accept_listener(t, &l, &ctx, &ep)
	if !ok {
		return
	}
	// Shutting down a listening socket reports hang-up on it.
	testing.expect_value(t, linux.shutdown(lookup(&l, listener).fd, .RDWR), linux.Errno.NONE)
	testing.expect_value(t, loop_run_once(&l, 1000), Error.System)
}
