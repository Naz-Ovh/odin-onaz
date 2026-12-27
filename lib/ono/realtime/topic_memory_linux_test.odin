#+build linux
package realtime

import "core:fmt"
import "core:mem"
import "core:net"
import "core:testing"
import "core:time"
import "onaz:ono"

// rt_topic_mem_open_ruled counts opens and joins one ruled topic.
rt_topic_mem_open_ruled :: proc(ws: ^ono.Ws(Rt_State)) {
	st_bump(ws.app, .Opens)
	_ = join(ws, "prices/A")
}

// rt_topic_mem_measure measures the tracked heap growth of count quiet members of one kind.
rt_topic_mem_measure :: proc(t: ^testing.T, ruled: bool, count: int) -> (per_conn: f64, total_bytes: int, opened_n: int) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	app := ono.app_init(Rt_State, Rt_State{}, ono.App_Options{capacity = count + 64}, alloc)
	defer ono.app_destroy(&app)
	if ruled {
		topic(&app, "prices/*", Topic{history = 10})
	}
	events(&app, "/live/:id", Events(Rt_State) {
		on = {on("move", rt_on_move)},
		open = ruled ? rt_topic_mem_open_ruled : rt_open_default,
	})
	if !testing.expectf(t, ono.app_error(&app) == "", "problem: %s", ono.app_error(&app)) {
		return 0, 0, 0
	}
	rs, err := ono.start(&app, "127.0.0.1", 0, 1)
	if !testing.expectf(t, err == .None, "start failed: %v", err) {
		return 0, 0, 0
	}
	defer ono.stop(&rs)
	warm, warm_ok := rt_mem_open(rs.port, RT_MEMORY_REQUEST_RT)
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
		sock, ok := rt_mem_open(rs.port, RT_MEMORY_REQUEST_RT)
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
test_realtime_topic_member_memory :: proc(t: ^testing.T) {
	fds := rt_mem_raise_fd_limit()
	count := min(RT_MEMORY_TARGET, (fds - 64) / 2)
	if !testing.expectf(t, count >= 100, "descriptor limit %d is too low for the test", fds) {
		return
	}
	plain_per, plain_total, plain_opened := rt_topic_mem_measure(t, false, count)
	ruled_per, ruled_total, ruled_opened := rt_topic_mem_measure(t, true, count)
	fmt.printfln("plain topic member memory: %d connections, %d heap bytes, %.1f bytes each", plain_opened, plain_total, plain_per)
	fmt.printfln("ruled topic member memory: %d connections, %d heap bytes, %.1f bytes each", ruled_opened, ruled_total, ruled_per)
	fmt.printfln("ruled extra over plain member: %.1f bytes each", ruled_per - plain_per)
	testing.expect_value(t, plain_opened, count)
	testing.expect_value(t, ruled_opened, count)
	testing.expectf(t, ruled_per - plain_per <= 64, "ruled member adds %.1f bytes each", ruled_per - plain_per)
}
