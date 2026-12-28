#+build linux
package realtime

import "core:fmt"
import "core:mem"
import "core:sync"
import "core:testing"
import "core:time"
import "onaz:ono"

// sp_mem_wait waits until one counter of st reaches want, bounded.
sp_mem_wait :: proc(st: ^Sp_State, which: int, want: int) -> bool {
	deadline := time.tick_now()
	for sp_count(st, which) < want && time.tick_since(deadline) < 15*time.Second {
		time.sleep(2 * time.Millisecond)
	}
	return sp_count(st, which) >= want
}

@(test)
test_space_member_and_empty_space_memory :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	app := ono.app_init(Sp_State, Sp_State{}, ono.App_Options{capacity = 512}, alloc)
	defer ono.app_destroy(&app)
	cfg := sp_cfg_default()
	cfg.on = {space_on("move", sp_on_move)}
	cfg.idle_seconds = 3600
	space(&app, "/game/:id", cfg, ono.Ws_Options{max_waiting = 4 * 1024 * 1024})
	if !testing.expectf(t, ono.app_error(&app) == "", "problem: %s", ono.app_error(&app)) {
		return
	}
	rs, err := ono.start(&app, "127.0.0.1", 0, 1)
	if !testing.expectf(t, err == .None, "start failed: %v", err) {
		return
	}
	defer ono.stop(&rs)
	warm, wok := rt_open(t, rs.port, "/game/warm")
	defer rt_close_cli(&warm)
	if !wok {
		return
	}
	testing.expect(t, sp_mem_wait(&app.state, 1, 1), "warmup member opened")
	time.sleep(50 * time.Millisecond)
	count := 200
	// Bytes of one more member in a space that already exists.
	base := track.current_memory_allocated
	clis := make([]Rt_Cli, count)
	defer delete(clis)
	opened := 0
	defer for i in 0 ..< opened {
		rt_close_cli(&clis[i])
	}
	for i in 0 ..< count {
		c, cok := rt_open(t, rs.port, "/game/1")
		if !cok {
			break
		}
		clis[i] = c
		opened += 1
	}
	testing.expect_value(t, opened, count)
	testing.expect(t, sp_mem_wait(&app.state, 1, 1 + count), "members opened")
	member_bytes := track.current_memory_allocated - base
	for i in 0 ..< opened {
		rt_close_cli(&clis[i])
	}
	opened = 0
	testing.expect(t, sp_mem_wait(&app.state, 2, count), "members closed")
	time.sleep(100 * time.Millisecond)
	// Bytes of one empty space that stays alive after its member left.
	base = track.current_memory_allocated
	for i in 0 ..< count {
		path := sp_path("/game/", 1000 + i)
		c, cok := rt_open(t, rs.port, path)
		delete(path)
		if !cok {
			break
		}
		clis[i] = c
		opened += 1
	}
	testing.expect_value(t, opened, count)
	testing.expect(t, sp_mem_wait(&app.state, 1, 1 + 2 * count), "space members opened")
	for i in 0 ..< opened {
		rt_close_cli(&clis[i])
	}
	opened = 0
	testing.expect(t, sp_mem_wait(&app.state, 2, 2 * count), "space members closed")
	time.sleep(100 * time.Millisecond)
	space_bytes := track.current_memory_allocated - base
	fmt.printfln("space member memory: %d heap bytes each", member_bytes / i64(count))
	fmt.printfln("empty space memory: %d heap bytes each", space_bytes / i64(count))
	testing.expectf(t, member_bytes > 0 && member_bytes / i64(count) < 8192, "member bytes sane: %d total", member_bytes)
	testing.expectf(t, space_bytes > 0 && space_bytes / i64(count) < 8192, "space bytes sane: %d total", space_bytes)
}

// sp_mem_tick_count counts ticks only, for the allocations per turn measurement.
sp_mem_tick_count :: proc(sp: ^Live_Space(Sp_State, Sp_Game), _dt: time.Duration) {
	sync.mutex_lock(&sp.app.mu)
	sp.app.tick_rounds += 1
	sync.mutex_unlock(&sp.app.mu)
}

// sp_mem_tick_send counts the tick and sends one event to every member, also to those on other loops.
sp_mem_tick_send :: proc(sp: ^Live_Space(Sp_State, Sp_Game), dt: time.Duration) {
	_ = space_send_all(sp, "t", 1)
	sp_mem_tick_count(sp, dt)
}

// sp_track_alloc_count reads the allocation count of a tracking allocator under its lock.
sp_track_alloc_count :: proc(track: ^mem.Tracking_Allocator) -> i64 {
	sync.mutex_lock(&track.mutex)
	defer sync.mutex_unlock(&track.mutex)
	return track.total_allocation_count
}

@(test)
test_space_allocations_quiet_tick :: proc(t: ^testing.T) {
	sp_alloc_check(t, sp_mem_tick_count, 8, 0)
}

@(test)
test_space_allocations_sending_tick :: proc(t: ^testing.T) {
	sp_alloc_check(t, sp_mem_tick_send, 32, 12)
}

// sp_alloc_check opens members in eight spaces and bounds the allocations of 1000 warm space ticks.
sp_alloc_check :: proc(t: ^testing.T, tick: proc(sp: ^Live_Space(Sp_State, Sp_Game), dt: time.Duration), members: int, max_per_tick: i64) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	app := ono.app_init(Sp_State, Sp_State{}, ono.App_Options{capacity = 128}, alloc)
	defer ono.app_destroy(&app)
	cfg := sp_cfg_default()
	cfg.on = {space_on("move", sp_on_move)}
	cfg.tick = tick
	cfg.tick_ms = 1
	cfg.idle_seconds = 60
	space(&app, "/game/:id", cfg, ono.Ws_Options{max_waiting = 4 * 1024 * 1024})
	if !testing.expectf(t, ono.app_error(&app) == "", "problem: %s", ono.app_error(&app)) {
		return
	}
	rs, err := ono.start(&app, "127.0.0.1", 0, 4)
	if !testing.expectf(t, err == .None, "start failed: %v", err) {
		return
	}
	defer ono.stop(&rs)
	clis := make([]Rt_Cli, members)
	defer delete(clis)
	opened := 0
	defer for i in 0 ..< opened {
		rt_close_cli(&clis[i])
	}
	for i in 0 ..< members {
		path := sp_path("/game/", i % 8 + 1)
		c, cok := rt_open(t, rs.port, path)
		delete(path)
		if !cok {
			break
		}
		clis[i] = c
		opened += 1
	}
	testing.expect_value(t, opened, members)
	testing.expect(t, sp_mem_wait(&app.state, 1, members), "members opened")
	// Warm up: timers armed, buffers made, then count allocations over 1000 ticks.
	time.sleep(300 * time.Millisecond)
	sync.mutex_lock(&app.state.mu)
	before_ticks := app.state.tick_rounds
	sync.mutex_unlock(&app.state.mu)
	before_allocs := sp_track_alloc_count(&track)
	deadline := time.tick_now()
	for time.tick_since(deadline) < 15*time.Second {
		sync.mutex_lock(&app.state.mu)
		rounds := app.state.tick_rounds
		sync.mutex_unlock(&app.state.mu)
		if rounds >= before_ticks + 1000 {
			break
		}
		time.sleep(2 * time.Millisecond)
	}
	sync.mutex_lock(&app.state.mu)
	rounds := app.state.tick_rounds
	sync.mutex_unlock(&app.state.mu)
	testing.expectf(t, rounds >= before_ticks + 1000, "ticks reached %d of %d", rounds, before_ticks + 1000)
	used := sp_track_alloc_count(&track) - before_allocs
	per_tick := used / i64(rounds - before_ticks)
	fmt.printfln("allocations of %d warm space ticks on 4 loops: %d, %d per tick", rounds - before_ticks, used, per_tick)
	testing.expectf(t, per_tick <= max_per_tick, "allocations per space tick: %d", per_tick)
}
