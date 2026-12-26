#+build linux
package loop

import "core:os"
import "core:sys/linux"
import "core:testing"
import "core:time"

// A closed shared listener must stop waking its loop while the socket itself stays open.
@(test)
shared_close_ends_events :: proc(t: ^testing.T) {
	err := os.make_directory_all("build/.tmp")
	testing.expect(t, err == nil || err == os.General_Error.Exist)
	path := "build/.tmp/loop-shared.sock"
	_ = os.remove(path) // Absent on a clean run.
	l: Loop
	testing.expect_value(t, loop_init(&l, 8), Error.None)
	defer loop_destroy(&l)
	u, uerr := unix_open(path, os.perm(0o600))
	if !testing.expect_value(t, uerr, Error.None) {
		return
	}
	testing.expect_value(t, unix_path(&u), path)
	ctx := Context{}
	s, serr := listen_shared(&l, &ctx, &u)
	testing.expect_value(t, serr, Error.None)
	close_shared(&l, s)
	testing.expect_value(t, l.active, 0)

	addr := linux.Sock_Addr_Un{sun_family = .UNIX}
	copy(addr.sun_path[:], path)
	client, e := linux.socket(.UNIX, .STREAM, {.CLOEXEC}, .UNSPECIFIED)
	testing.expect_value(t, e, linux.Errno.NONE)
	defer backend_close(client)
	testing.expect_value(t, linux.connect(client, &addr), linux.Errno.NONE)

	start_tick := time.tick_now()
	testing.expect_value(t, loop_run_once(&l, 100), Error.None)
	testing.expect(t, time.tick_since(start_tick) >= 90 * time.Millisecond, "the closed listener woke the loop")

	testing.expect_value(t, unix_close(&u), Error.None)
	testing.expect(t, !os.exists(path))
	testing.expect_value(t, unix_close(&u), Error.Invalid)
}
