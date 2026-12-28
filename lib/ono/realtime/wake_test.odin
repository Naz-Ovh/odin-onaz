package realtime

import "base:intrinsics"
import "core:net"
import "core:testing"
import "core:time"
import "onaz:ono"

// RT_WAKE_ROUNDS is large enough that a wake that can get lost is lost in nearly every run.
RT_WAKE_ROUNDS :: 20_000

// rt_wake_open joins the topic of the wake test.
rt_wake_open :: proc(ws: ^ono.Ws(Rt_State)) {
	_ = join(ws, "prices/A")
	st_bump(ws.app, .Opens)
}

// A message of another thread must wake a sleeping loop, also when the loop is just finishing the
// one before it. A lost wake shows as a message that comes only with the 4 second sweep.
@(test)
test_realtime_publish_always_wakes_the_loop :: proc(t: ^testing.T) {
	app := ono.app_init(Rt_State, Rt_State{})
	defer ono.app_destroy(&app)
	app.state.app = &app
	topic(&app, "prices/*", Topic{history = 0})
	events(&app, "/live", Events(Rt_State) {
		on = {on("move", rt_on_move)},
		open = rt_wake_open,
		close = rt_close_default,
	})
	testing.expectf(t, ono.app_error(&app) == "", "unexpected problem: %s", ono.app_error(&app))
	rs, err := ono.start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer ono.stop(&rs)
	cli, ok := rt_open(t, rs.port, "/live")
	defer rt_close_cli(&cli)
	if !ok {
		return
	}
	st_wait(t, &app.state, .Opens, 1)
	testing.expect(t, net.set_option(cli.sock, .Receive_Timeout, 10 * time.Second) == nil, "timeout is set")
	slowest: time.Duration
	for round in 0 ..< RT_WAKE_ROUNDS {
		begin := time.tick_now()
		for i in 0 ..< 3 {
			testing.expect(t, publish(&app, "prices/A", "tick", Rt_Price{v = i64(i)}), "the message is taken")
			for _ in 0 ..< (round * 7) % 400 {
				intrinsics.cpu_relax()
			}
		}
		for _ in 0 ..< 3 {
			if len(rt_next_text(t, &cli)) == 0 {
				return
			}
		}
		slowest = max(slowest, time.tick_since(begin))
		if slowest > 2 * time.Second {
			break
		}
	}
	testing.expectf(t, slowest < 2 * time.Second, "a message waited %v for a wake", slowest)
}
