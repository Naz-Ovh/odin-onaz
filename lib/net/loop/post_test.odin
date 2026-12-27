package loop

import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"

POSTERS :: 4
PER_POSTER :: 2500

// Seen records the posts one loop has run, with the order of each poster.
Seen :: struct {
	count:    int,
	next_seq: [POSTERS]int,
	bad:      int,
	total:    int,
	stop:     bool,
}

Note :: struct {
	post:   Post,
	poster: int,
	seq:    int,
}

note_run :: proc(l: ^Loop, p: ^Post) {
	s := cast(^Seen)l.user_data
	n := cast(^Note)p.data
	if s.next_seq[n.poster] != n.seq {
		s.bad += 1
	}
	s.next_seq[n.poster] = n.seq + 1
	s.count += 1
	if s.stop && s.count == s.total {
		loop_stop(l)
	}
}

Poster :: struct {
	l:      ^Loop,
	id:     int,
	notes:  []Note,
	errors: int,
}

poster_main :: proc(data: rawptr) {
	p := cast(^Poster)data
	for i in 0 ..< len(p.notes) {
		p.notes[i] = {poster = p.id, seq = i}
		p.notes[i].post = {run = note_run, data = &p.notes[i]}
		if loop_post(p.l, &p.notes[i].post) != .None {
			p.errors += 1
		}
	}
}

@(test)
test_posts_from_many_threads_keep_order :: proc(t: ^testing.T) {
	l: Loop
	if !testing.expect_value(t, loop_init(&l), .None) {
		return
	}
	defer loop_destroy(&l)
	seen := Seen{stop = true, total = POSTERS * PER_POSTER}
	l.user_data = &seen
	posters: [POSTERS]Poster
	threads: [POSTERS]^thread.Thread
	for i in 0 ..< POSTERS {
		posters[i] = {l = &l, id = i, notes = make([]Note, PER_POSTER)}
		threads[i] = thread.create_and_start_with_data(&posters[i], poster_main)
	}
	// loop_run stays alive while posts are still to come only if some are queued, so
	// run turns until the last post has run.
	for seen.count < seen.total {
		testing.expect_value(t, loop_run_once(&l, 1000), .None)
	}
	for i in 0 ..< POSTERS {
		thread.join(threads[i])
		thread.destroy(threads[i])
		testing.expect_value(t, posters[i].errors, 0)
		delete(posters[i].notes)
	}
	testing.expect_value(t, seen.count, seen.total)
	testing.expect_value(t, seen.bad, 0)
}

Again :: struct {
	post: Post,
	left: int,
}

again_run :: proc(l: ^Loop, p: ^Post) {
	a := cast(^Again)p.data
	a.left -= 1
	if a.left > 0 {
		_ = loop_post(l, &a.post)
	}
}

count_pre :: proc(l: ^Loop, data: rawptr) {
	(cast(^int)data)^ += 1
}

@(test)
test_post_from_a_post_runs_in_the_next_turn :: proc(t: ^testing.T) {
	l: Loop
	if !testing.expect_value(t, loop_init(&l), .None) {
		return
	}
	defer loop_destroy(&l)
	turns := 0
	l.pre = count_pre
	l.user_data = &turns
	a := Again{left = 50}
	a.post = {run = again_run, data = &a}
	testing.expect_value(t, loop_post(&l, &a.post), .None)
	// loop_run stays alive while a post waits, and ends when the chain is over.
	testing.expect_value(t, loop_run(&l), .None)
	testing.expect_value(t, a.left, 0)
	// Each post ran in its own turn, so the sockets and timers had a turn in between.
	testing.expect(t, turns >= 50, "re-posts ran in one batch")
}

Tick_State :: struct {
	post:     Post,
	timer:    Timer,
	posts:    int,
	timer_at: int,
	fired:    bool,
}

// tick_post posts itself again until the timer has run, so the loop is never idle.
tick_post :: proc(l: ^Loop, p: ^Post) {
	s := cast(^Tick_State)p.data
	s.posts += 1
	if !s.fired {
		_ = loop_post(l, &s.post)
	}
}

tick_timer :: proc(l: ^Loop, t: ^Timer) {
	s := cast(^Tick_State)t.data
	s.timer_at = s.posts
	s.fired = true
}

@(test)
test_posting_does_not_starve_timers :: proc(t: ^testing.T) {
	l: Loop
	if !testing.expect_value(t, loop_init(&l), .None) {
		return
	}
	defer loop_destroy(&l)
	s: Tick_State
	s.post = {run = tick_post, data = &s}
	s.timer = {run = tick_timer, data = &s}
	testing.expect_value(t, timer_start(&l, &s.timer, 5), .None)
	testing.expect_value(t, loop_post(&l, &s.post), .None)
	testing.expect_value(t, loop_run(&l), .None)
	// The loop took a turn for the timer while the posts kept coming, and ended after it.
	testing.expect(t, s.fired, "the timer never ran")
	testing.expect(t, s.posts > 1, "the posts did not run")
	testing.expect(t, s.posts - s.timer_at <= 2, "the posts went on after the timer")
}

@(test)
test_post_after_destroy_is_closed :: proc(t: ^testing.T) {
	l: Loop
	empty: Post
	good := Post{run = note_run}
	testing.expect_value(t, loop_post(&l, &good), .Closed) // never started
	testing.expect_value(t, loop_post(nil, &good), .Invalid)
	if !testing.expect_value(t, loop_init(&l), .None) {
		return
	}
	testing.expect_value(t, loop_post(&l, nil), .Invalid)
	testing.expect_value(t, loop_post(&l, &empty), .Invalid)
	// Posts that wait when the loop is destroyed are dropped, never run.
	seen: Seen
	l.user_data = &seen
	note := Note{poster = 0, seq = 0}
	note.post = {run = note_run, data = &note}
	testing.expect_value(t, loop_post(&l, &note.post), .None)
	loop_destroy(&l)
	testing.expect_value(t, seen.count, 0)
	testing.expect_value(t, loop_post(&l, &good), .Closed)
	// A loop can be started again on the same memory.
	testing.expect_value(t, loop_init(&l), .None)
	defer loop_destroy(&l)
	l.user_data = &seen
	testing.expect_value(t, loop_post(&l, &note.post), .None)
	testing.expect_value(t, loop_run(&l), .None)
	testing.expect_value(t, seen.count, 1)
}

Closer :: struct {
	l:      ^Loop,
	notes:  []Note,
	closed: int,
	other:  int,
}

// closer_main posts slowly until the notes are used up. The notes belong to the test, so
// the posts that destroy drops leak nothing.
closer_main :: proc(data: rawptr) {
	c := cast(^Closer)data
	for i in 0 ..< len(c.notes) {
		c.notes[i] = {poster = 0, seq = i}
		c.notes[i].post = {run = note_run, data = &c.notes[i]}
		#partial switch loop_post(c.l, &c.notes[i].post) {
		case .None:
		case .Closed:
			c.closed += 1
		case:
			c.other += 1
		}
		time.sleep(20 * time.Microsecond)
	}
}

@(test)
test_post_while_the_loop_is_destroyed :: proc(t: ^testing.T) {
	// A poster that is still running meets a destroy: each post is accepted, or gets .Closed.
	l: Loop
	if !testing.expect_value(t, loop_init(&l), .None) {
		return
	}
	seen: Seen
	l.user_data = &seen
	c := Closer{l = &l, notes = make([]Note, 3000)}
	defer delete(c.notes)
	th := thread.create_and_start_with_data(&c, closer_main)
	for seen.count < 50 {
		testing.expect_value(t, loop_run_once(&l, 10), .None)
	}
	loop_destroy(&l)
	thread.join(th)
	thread.destroy(th)
	testing.expect(t, c.closed > 0, "the poster never saw .Closed")
	testing.expect_value(t, c.other, 0)
}

Ping :: struct {
	post:   Post,
	peer:   ^Ping,
	loop:   ^Loop,
	left:   ^int,
	done:   ^bool,
	hits:   int,
}

ping_run :: proc(l: ^Loop, p: ^Post) {
	me := cast(^Ping)p.data
	me.hits += 1
	if sync.atomic_sub_explicit(me.left, 1, .Relaxed) <= 1 {
		sync.atomic_store_explicit(me.done, true, .Release)
		loop_stop(l)
		// The other loop is waiting too: wake it with one last post.
		_ = loop_post(me.peer.loop, &me.peer.post)
		return
	}
	if sync.atomic_load_explicit(me.done, .Acquire) {
		loop_stop(l)
		return
	}
	_ = loop_post(me.peer.loop, &me.peer.post)
}

Side :: struct {
	ping: Ping,
	l:    Loop,
	ready: sync.Sema,
	err:  Error,
}

side_main :: proc(data: rawptr) {
	s := cast(^Side)data
	s.err = loop_init(&s.l)
	sync.post(&s.ready)
	if s.err != .None {
		return
	}
	for !sync.atomic_load_explicit(s.ping.done, .Acquire) {
		_ = loop_run_once(&s.l, 100)
	}
	loop_destroy(&s.l)
}

@(test)
test_two_loops_post_to_each_other :: proc(t: ^testing.T) {
	left, done := 20000, false
	a, b := new(Side), new(Side)
	defer free(a)
	defer free(b)
	a.ping = {left = &left, done = &done}
	b.ping = {left = &left, done = &done}
	a.ping.post = {run = ping_run, data = &a.ping}
	b.ping.post = {run = ping_run, data = &b.ping}
	a.ping.peer, b.ping.peer = &b.ping, &a.ping
	a.ping.loop, b.ping.loop = &a.l, &b.l
	ta := thread.create_and_start_with_data(a, side_main)
	tb := thread.create_and_start_with_data(b, side_main)
	sync.wait(&a.ready)
	sync.wait(&b.ready)
	if testing.expect_value(t, a.err, .None) && testing.expect_value(t, b.err, .None) {
		testing.expect_value(t, loop_post(&a.l, &a.ping.post), .None)
	} else {
		sync.atomic_store(&done, true)
	}
	thread.join(ta)
	thread.join(tb)
	thread.destroy(ta)
	thread.destroy(tb)
	testing.expect_value(t, a.ping.hits + b.ping.hits >= 20000, true)
}
