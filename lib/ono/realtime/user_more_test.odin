package realtime

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import "onaz:ono"

// User_Pub_Job carries one publisher thread of the stress test. It lives on the heap allocator:
// the test thread allocates from the runner stack, which a worker thread must never free.
User_Pub_Job :: struct {
	app:   ^ono.App(User_State),
	id:    int,
	user:  string,
	alloc: mem.Allocator,
}

// u_publish_worker publishes a burst of notes to one user from its own thread.
u_publish_worker :: proc(data: rawptr) {
	job := cast(^User_Pub_Job)data
	buf: [64]u8
	for i in 0 ..< 300 {
		text := fmt.bprintf(buf[:], "%s-%d-%d", job.user, job.id, i)
		if publish_user(job.app, job.user, "note", Rt_Note{text = text}) {
			// pub_ok is touched only by these atomic adds and the joined test's atomic load;
			// Relaxed suffices because each add is independent and the thread joins order the read.
			sync.atomic_add_explicit(&job.app.state.pub_ok, 1, .Relaxed)
		}
		time.sleep(300 * time.Microsecond)
	}
	// pub_done uses the same Relaxed counting as pub_ok above: independent increments, ordered at join.
	sync.atomic_add_explicit(&job.app.state.pub_done, 1, .Relaxed)
	free(job, job.alloc)
}

// u_note_check validates one received frame for a client identified as user_id. It returns the
// kind of frame: 1 for a note of this user, -1 for a note of the other user, 0 for anything else.
u_note_check :: proc(frame: string, user_id: string) -> int {
	if !strings.contains(frame, `"event":"note"`) {
		return 0
	}
	other := "bob-"
	if user_id == "bob" {
		other = "alice-"
	}
	if strings.contains(frame, other) {
		return -1
	}
	buf: [64]u8
	needle := fmt.bprintf(buf[:], `"text":"%s-`, user_id)
	if strings.contains(frame, needle) {
		return 1
	}
	return 0
}

// u_drain_notes reads the backlog of one stationary client and counts its notes by owner.
u_drain_notes :: proc(st: ^User_State, c: ^Rt_Cli, user_id: string) {
	u_set_timeout(c, time.Second)
	for _ in 0 ..< 5000 {
		_, payload, has := rt_read_frame(c)
		if !has {
			break
		}
		switch u_note_check(string(payload), user_id) {
		case 1:
			st.received += 1
		case -1:
			st.wrong += 1
		case:
		}
	}
	u_set_timeout(c, 15 * time.Second)
}

@(test)
test_realtime_user_publish_storm :: proc(t: ^testing.T) {
	app := ono.app_init(User_State, User_State{})
	defer ono.app_destroy(&app)
	rs, ok := u_begin(t, &app, 0, ono.Ws_Options{}, 2)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	stay_alice, saok := u_open_identified(t, rs.port, "alice")
	defer rt_close_cli(&stay_alice)
	stay_bob, sbok := u_open_identified(t, rs.port, "bob")
	defer rt_close_cli(&stay_bob)
	if !(saok && sbok) {
		return
	}
	threads: [8]^thread.Thread
	jobs: [8]^User_Pub_Job
	for i in 0 ..< 8 {
		job := new(User_Pub_Job, runtime.heap_allocator())
		job^ = User_Pub_Job{
			app   = &app,
			id    = i,
			user  = "alice" if i % 2 == 0 else "bob",
			alloc = runtime.heap_allocator(),
		}
		jobs[i] = job
		threads[i] = thread.create_and_start_with_data(rawptr(job), u_publish_worker)
	}
	cycles := 0
	// pub_done is only ever touched by atomic operations in the workers and here; Relaxed is
	// enough for a polling progress count, and the joins below order every later read.
	for sync.atomic_load_explicit(&app.state.pub_done, .Relaxed) < 8 || cycles < 25 {
		user_id := "alice"
		if cycles % 2 == 1 {
			user_id = "bob"
		}
		c, cok := rt_open(t, rs.port, "/live/1")
		if !cok {
			break
		}
		u_identify_send(t, &c, user_id)
		u_set_timeout(&c, 200 * time.Millisecond)
		for _ in 0 ..< 24 {
			_, payload, has := rt_read_frame(&c)
			if !has {
				break
			}
			switch u_note_check(string(payload), user_id) {
			case 1:
				app.state.received += 1
			case -1:
				app.state.wrong += 1
			case:
			}
			if strings.contains(string(payload), `"event":"identified"`) {
				continue
			}
		}
		rt_close_cli(&c)
		cycles += 1
	}
	for th in threads {
		thread.destroy(th)
	}
	testing.expect_value(t, app.state.wrong, 0)
	// pub_ok is only ever touched atomically (see the workers); after the joins this Relaxed load
	// reads the final count the workers left.
	testing.expect(t, sync.atomic_load_explicit(&app.state.pub_ok, .Relaxed) > 0, "some publishes were accepted")
	u_drain_notes(&app.state, &stay_alice, "alice")
	u_drain_notes(&app.state, &stay_bob, "bob")
	testing.expect_value(t, app.state.wrong, 0)
	testing.expect(t, app.state.received > 0, "some notes arrived during the storm")
	testing.expect(t, publish_user(&app, "alice", "note", Rt_Note{text = "alice-final"}), "final alice note")
	testing.expect(t, publish_user(&app, "bob", "note", Rt_Note{text = "bob-final"}), "final bob note")
	rt_expect_text(t, &stay_alice, `{"event":"note","data":{"text":"alice-final"}}`)
	rt_expect_text(t, &stay_bob, `{"event":"note","data":{"text":"bob-final"}}`)
	rt_expect_none(t, &stay_alice)
	rt_expect_none(t, &stay_bob)
	u_client_close_now(&stay_alice)
	u_client_close_now(&stay_bob)
	u_wait_online(t, &app, "alice", 0)
	u_wait_online(t, &app, "bob", 0)
}

// User_Fail_Alloc fails allocations once a counted limit is passed; atomics make arming it from the
// test thread while a loop thread allocates race-free.
User_Fail_Alloc :: struct {
	backing: mem.Allocator,
	count:   int,
	limit:   int,
	thread:  int, // Atomic: only allocations of this thread count and fail; 0 is every thread.
}

// u_fail_alloc_proc is the allocator procedure of User_Fail_Alloc.
u_fail_alloc_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]byte, mem.Allocator_Error) {
	fa := cast(^User_Fail_Alloc)data
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		// thread is Relaxed: it changes only while no failure is armed.
		only := sync.atomic_load_explicit(&fa.thread, .Relaxed)
		if only != 0 && only != sync.current_thread_id() {
			break
		}
		// count and limit are touched only by atomic operations: loop threads allocate while the
		// test thread arms the limit. Relaxed suffices: the count only gates failures, and the
		// test thread disarms before it reads any result that depends on the count.
		n := sync.atomic_add_explicit(&fa.count, 1, .Relaxed) + 1
		if n > sync.atomic_load_explicit(&fa.limit, .Relaxed) {
			return nil, .Out_Of_Memory
		}
	}
	return fa.backing.procedure(fa.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

// u_arm_fail lets exactly n more allocations succeed from now on. The Relaxed read of count races
// only with allocation counting, which cannot move the armed step by more than the in-flight calls.
u_arm_fail :: proc(fa: ^User_Fail_Alloc, n: int) {
	target := sync.atomic_load_explicit(&fa.count, .Relaxed) + n
	sync.atomic_store_explicit(&fa.limit, target, .Relaxed)
}

// u_disarm_fail lets every allocation succeed again.
u_disarm_fail :: proc(fa: ^User_Fail_Alloc) {
	sync.atomic_store_explicit(&fa.limit, max(int), .Relaxed)
}

@(test)
test_realtime_user_out_of_memory_counts :: proc(t: ^testing.T) {
	fa := User_Fail_Alloc{backing = context.allocator, limit = max(int)}
	alloc := mem.Allocator{procedure = u_fail_alloc_proc, data = &fa}
	app := ono.app_init(User_State, User_State{}, ono.App_Options{}, alloc)
	defer ono.app_destroy(&app)
	rs, ok := u_begin(t, &app, 0, ono.Ws_Options{}, 1)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	saw_fail := false
	saw_ok := false
	for n in 0 ..< 40 {
		c, cok := rt_open(t, rs.port, "/live/1")
		if !cok {
			return
		}
		u_ping_expect(t, &c, "")
		u_arm_fail(&fa, n)
		u_identify_send(t, &c, "alice")
		frame := rt_next_text(t, &c)
		u_disarm_fail(&fa)
		identified := strings.contains(frame, `"ok":true`)
		saw_fail = saw_fail || !identified
		saw_ok = saw_ok || identified
		want := 0
		if identified {
			want = 1
		}
		testing.expect_value(t, online(&app, "alice"), want)
		rt_close_cli(&c)
		u_wait_online(t, &app, "alice", 0)
	}
	testing.expect(t, saw_fail, "a failing step was exercised")
	testing.expect(t, saw_ok, "a successful identify was exercised")
	c, cok := u_open_identified(t, rs.port, "alice")
	defer rt_close_cli(&c)
	if !cok {
		return
	}
	// A delivery that runs out of memory on the loop is dropped like a direct send, so only the
	// memory of the publishing thread fails here: its result must then match what arrives.
	sync.atomic_store_explicit(&fa.thread, sync.current_thread_id(), .Relaxed)
	for n in 0 ..< 16 {
		u_arm_fail(&fa, n)
		sent := publish_user(&app, "alice", "note", Rt_Note{text = "probe"})
		u_disarm_fail(&fa)
		testing.expect_value(t, online(&app, "alice"), 1)
		if sent {
			rt_expect_text(t, &c, `{"event":"note","data":{"text":"probe"}}`)
		} else {
			rt_expect_none(t, &c)
		}
	}
	sync.atomic_store_explicit(&fa.thread, 0, .Relaxed)
	u_client_close_now(&c)
	u_wait_online(t, &app, "alice", 0)
	c2, cok2 := u_open_identified(t, rs.port, "alice")
	defer rt_close_cli(&c2)
	if !cok2 {
		return
	}
	testing.expect(t, publish_user(&app, "alice", "note", Rt_Note{text = "after"}), "publish works after failures")
	rt_expect_text(t, &c2, `{"event":"note","data":{"text":"after"}}`)
}

@(test)
test_realtime_user_sizes_unchanged :: proc(t: ^testing.T) {
	testing.expect_value(t, size_of(ono.Ws(User_State)), 288)
	testing.expect_value(t, size_of(Conn(User_State)), 56)
}
