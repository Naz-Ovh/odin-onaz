#+build linux
package ono

import "core:sync"
import "core:sys/linux"
import "core:testing"
import "core:time"
import "onaz:net/loop"

// A loop that ends with an error is seen by the owner. The other loops stop and stop() reports it.
@(test)
listen_error_reaches_owner :: proc(t: ^testing.T) {
	app := app_init(Empty, Empty{})
	defer app_destroy(&app)
	rs, err := start(&app, "127.0.0.1", 0, 2)
	if !testing.expect_value(t, err, loop.Error.None) {
		return
	}
	testing.expect_value(t, server_error(&rs), loop.Error.None)
	// The epoll descriptor of the second loop now names /dev/null, so its next wait fails.
	// dup3 replaces the descriptor in place, so nothing is closed twice later.
	null, oerr := linux.open("/dev/null", {.RDWR, .CLOEXEC})
	if !testing.expect_value(t, oerr, linux.Errno.NONE) {
		stop(&rs)
		return
	}
	w := &rs.workers[1]
	_, derr := linux.dup3(null, w.server.lp.backend.epoll, {.CLOEXEC})
	testing.expect_value(t, derr, linux.Errno.NONE)
	_ = linux.close(null)
	testing.expect_value(t, loop.loop_wakeup(&w.server.lp), loop.Error.None)
	if !testing.expect(t, sync.sema_wait_with_timeout(&rs.workers[0].ended_sema, 5 * time.Second), "no loop ended") {
		stop(&rs)
		return
	}
	testing.expect_value(t, server_error(&rs), loop.Error.System)
	// The wait above took the post that serve_until_exit waits for. Give it back.
	sync.sema_post(&rs.workers[0].ended_sema)
	testing.expect_value(t, serve_until_exit(&rs), loop.Error.System)
	testing.expect(t, !rs.started, "the server is released")
}
