#+build linux
package loop

import "core:testing"
import "core:thread"

Burst :: struct {
	l:     ^Loop,
	notes: []Note,
	errs:  int,
}

burst_main :: proc(data: rawptr) {
	b := cast(^Burst)data
	for i in 0 ..< len(b.notes) {
		b.notes[i] = {poster = 0, seq = i}
		b.notes[i].post = {run = note_run, data = &b.notes[i]}
		if loop_post(b.l, &b.notes[i].post) != .None {
			b.errs += 1
		}
	}
}

@(test)
test_post_burst_wakes_the_loop_once :: proc(t: ^testing.T) {
	l: Loop
	if !testing.expect_value(t, loop_init(&l), .None) {
		return
	}
	defer loop_destroy(&l)
	seen: Seen
	l.user_data = &seen
	b := Burst{l = &l, notes = make([]Note, 1000)}
	defer delete(b.notes)
	th := thread.create_and_start_with_data(&b, burst_main)
	thread.join(th)
	thread.destroy(th)
	testing.expect_value(t, b.errs, 0)
	// The eventfd adds up every wake that was written and not read yet.
	wakes, err := counter(l.backend.wake)
	testing.expect_value(t, err, .None)
	testing.expect_value(t, wakes, 1)
	// Put the wake back, as the loop would have read it, and run the batch.
	testing.expect_value(t, loop_wakeup(&l), .None)
	testing.expect_value(t, loop_run_once(&l, 1000), .None)
	testing.expect_value(t, seen.count, 1000)
	testing.expect_value(t, seen.bad, 0)
	testing.expect(t, !post_pending(&l), "posts are left")
}

@(test)
test_lost_wake_is_caught_by_the_sweep :: proc(t: ^testing.T) {
	l: Loop
	if !testing.expect_value(t, loop_init(&l), .None) {
		return
	}
	defer loop_destroy(&l)
	seen: Seen
	l.user_data = &seen
	note := Note{poster = 0, seq = 0}
	note.post = {run = note_run, data = &note}
	testing.expect_value(t, loop_post(&l, &note.post), .None)
	// Drop the wake as if its write had failed. The sweep still finds the post.
	_, err := counter(l.backend.wake)
	testing.expect_value(t, err, .None)
	testing.expect_value(t, sweep(&l, 1), .None)
	testing.expect_value(t, seen.count, 1)
}
