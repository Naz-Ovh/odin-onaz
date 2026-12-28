package realtime

import "base:runtime"
import "core:mem"
import "core:net"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import "onaz:ono"

// Sp_Fail_Alloc fails one chosen allocation of the space code on the threads it recorded.
Sp_Fail_Alloc :: struct {
	backing:   mem.Allocator,
	mu:        sync.Mutex,
	calls:     int,
	fail_at:   int,
	record:    bool,
	tids:      [16]int,
	tids_n:    int,
}

// sp_fail_is_space_file tells whether loc is in a space implementation file.
sp_fail_is_space_file :: proc(path: string) -> bool {
	return strings.contains(path, "/ws_space") || strings.contains(path, "/realtime/space")
}

// sp_fail_note_tid records tid in f when new.
sp_fail_note_tid :: proc(f: ^Sp_Fail_Alloc, tid: int) {
	for i in 0 ..< f.tids_n {
		if f.tids[i] == tid {
			return
		}
	}
	if f.tids_n < len(f.tids) {
		f.tids[f.tids_n] = tid
		f.tids_n += 1
	}
}

// sp_fail_ours tells whether tid is one of the recorded loop threads of this test.
sp_fail_ours :: proc(f: ^Sp_Fail_Alloc, tid: int) -> bool {
	for i in 0 ..< f.tids_n {
		if f.tids[i] == tid {
			return true
		}
	}
	return false
}

// sp_fail_proc is the failing allocator over the backing allocator of the test.
sp_fail_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]u8, mem.Allocator_Error) {
	f := cast(^Sp_Fail_Alloc)data
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if sp_fail_is_space_file(loc.file_path) {
			tid := sync.current_thread_id()
			fail_now := false
			sync.mutex_lock(&f.mu)
			if f.record {
				sp_fail_note_tid(f, tid)
			}
			if f.fail_at > 0 && sp_fail_ours(f, tid) {
				f.calls += 1
				fail_now = f.calls == f.fail_at
			}
			sync.mutex_unlock(&f.mu)
			if fail_now {
				return nil, .Out_Of_Memory
			}
		}
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

// sp_fail_arm makes the fail_at-th space allocation of the recorded threads fail from now.
sp_fail_arm :: proc(f: ^Sp_Fail_Alloc, fail_at: int) {
	sync.mutex_lock(&f.mu)
	f.calls = 0
	f.fail_at = fail_at
	sync.mutex_unlock(&f.mu)
}

@(test)
test_space_allocation_failure_at_each_step :: proc(t: ^testing.T) {
	failing := Sp_Fail_Alloc{backing = context.allocator, record = true}
	allocator := runtime.Allocator{procedure = sp_fail_proc, data = &failing}
	app := ono.app_init(Sp_State, Sp_State{}, ono.App_Options{}, allocator)
	cfg := sp_cfg_default()
	cfg.on = {space_on("move", sp_on_move), space_on("flood", sp_on_flood)}
	cfg.idle_seconds = 60
	rs, ok := sp_begin(t, &app, "/game/:id", cfg, ono.Ws_Options{max_waiting = 4 * 1024 * 1024}, 2)
	if !ok {
		ono.app_destroy(&app)
		return
	}
	// Warm up on both loops so the recorded threads cover the join and batch paths.
	warm: [4]Rt_Cli
	warm_open := 0
	defer for i in 0 ..< warm_open {
		rt_close_cli(&warm[i])
	}
	for i in 0 ..< 4 {
		c, cok := rt_open(t, rs.port, "/game/warm")
		if !cok {
			return
		}
		warm[i] = c
		warm_open += 1
		sp_send_move(t, &warm[i], 1)
		sp_expect_moved(t, &warm[i], 1)
	}
	for i in 0 ..< warm_open {
		rt_close_cli(&warm[i])
	}
	warm_open = 0
	time.sleep(100 * time.Millisecond)
	sync.mutex_lock(&failing.mu)
	failing.record = false
	sync.mutex_unlock(&failing.mu)
	for fail_at in 1 ..= 24 {
		sp_fail_arm(&failing, fail_at)
		c, cok := rt_open(t, rs.port, "/game/1")
		if !cok {
			sp_fail_arm(&failing, 0)
			continue
		}
		sp_send_move(t, &c, 1)
		_ = net_set_timeout(c, 700 * time.Millisecond)
		raw: [8192]u8
		_, _ = net.recv_tcp(c.sock, raw[:])
		rt_close_cli(&c)
		sp_fail_arm(&failing, 0)
		// The server survived the failed step and serves the next member.
		c2, cok2 := rt_open(t, rs.port, "/game/2")
		if !cok2 {
			continue
		}
		sp_send_move(t, &c2, 1)
		sp_expect_moved(t, &c2, 1)
		rt_close_cli(&c2)
	}
	ono.stop(&rs)
	ono.app_destroy(&app)
}

// net_set_timeout sets the receive timeout of a client socket and returns true.
net_set_timeout :: proc(c: Rt_Cli, d: time.Duration) -> bool {
	_ = net.set_option(c.sock, .Receive_Timeout, d)
	return true
}
