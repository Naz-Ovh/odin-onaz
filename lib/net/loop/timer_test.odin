package loop

import "core:log"
import "core:testing"
import "core:thread"

// The wheel is tested against a plain list of due ticks, with made-up ticks instead of
// the clock, so every case is exact and repeatable.

MODEL_TIMERS :: 400

Model :: struct {
	t:        ^testing.T,
	timers:   [MODEL_TIMERS]Timer,
	due:      [MODEL_TIMERS]u64,
	running:  [MODEL_TIMERS]bool,
	fired:    int,
	last_due: u64,
	now:      u64,
	rng:      u64,
	again:    bool,
}

rand_next :: proc(m: ^Model) -> u64 {
	m.rng ~= m.rng << 13
	m.rng ~= m.rng >> 7
	m.rng ~= m.rng << 17
	return m.rng
}

// rand_delay mixes short, medium, long and overflow delays.
rand_delay :: proc(m: ^Model) -> u64 {
	r := rand_next(m)
	switch r % 8 {
	case 0, 1, 2:
		return 1 + (r >> 8) % 70
	case 3, 4:
		return 1 + (r >> 8) % 5000
	case 5:
		return 1 + (r >> 8) % 300_000
	case 6:
		return 1 + (r >> 8) % (1 << 25)
	case:
		return 1 + (r >> 8) % (1 << 33)
	}
}

model_run :: proc(l: ^Loop, t: ^Timer) {
	m := cast(^Model)l.user_data
	i := int(uintptr(t.data))
	testing.expect(m.t, m.running[i], "a stopped timer fired")
	testing.expect_value(m.t, t.due, m.due[i])
	testing.expect_value(m.t, l.timers.elapsed, m.due[i])
	testing.expect(m.t, m.due[i] <= m.now, "timer fired early")
	testing.expect(m.t, m.due[i] >= m.last_due, "timers fired out of order")
	testing.expect(m.t, !t.active, "timer still active inside run")
	m.last_due = m.due[i]
	m.running[i] = false
	m.fired += 1
	if m.again && rand_next(m) % 3 == 0 {
		// Start itself again, and stop another timer.
		m.due[i] = m.now + 1 + rand_next(m) % 40
		timer_arm(&l.timers, t, m.due[i], m.now)
		m.running[i] = true
		j := int(rand_next(m) % MODEL_TIMERS)
		if m.running[j] && j != i {
			timer_stop_at(l, &m.timers[j])
			m.running[j] = false
		}
	}
}

// timer_stop_at stops a timer of a loop that is not the one of this thread.
timer_stop_at :: proc(l: ^Loop, t: ^Timer) {
	if t.active {
		wheel_unlink(&l.timers, t)
	}
}

model_check :: proc(m: ^Model, l: ^Loop) {
	count := 0
	for i in 0 ..< MODEL_TIMERS {
		testing.expect_value(m.t, m.timers[i].active, m.running[i])
		if m.running[i] {
			count += 1
			testing.expect(m.t, m.due[i] > m.now, "a due timer did not fire")
		}
	}
	testing.expect_value(m.t, l.timers.count, count)
}

@(test)
test_wheel_against_model :: proc(t: ^testing.T) {
	l: Loop
	if !testing.expect_value(t, loop_init(&l), .None) {
		return
	}
	defer loop_destroy(&l)
	for seed in 1 ..= u64(6) {
		m := new(Model)
		defer free(m)
		m.t = t
		m.rng = seed * 0x9E3779B97F4A7C15
		m.now = (seed - 1) * (1 << 30)
		m.again = seed % 2 == 0
		l.user_data = m
		l.timers = {}
		for i in 0 ..< MODEL_TIMERS {
			m.timers[i] = {run = model_run, data = rawptr(uintptr(i))}
		}
		for _ in 0 ..< 20000 {
			i := int(rand_next(m) % MODEL_TIMERS)
			switch rand_next(m) % 8 {
			case 0, 1, 2:
				m.due[i] = m.now + rand_delay(m)
				timer_arm(&l.timers, &m.timers[i], m.due[i], m.now)
				m.running[i] = true
			case 3:
				timer_stop_at(&l, &m.timers[i])
				m.running[i] = false
			case:
				step := u64(0)
				switch rand_next(m) % 16 {
				case 0 ..< 8:
					step = rand_next(m) % 3
				case 8 ..< 12:
					step = rand_next(m) % 200
				case 12, 13:
					step = rand_next(m) % 100_000
				case 14:
					step = rand_next(m) % (1 << 25)
				case:
					step = rand_next(m) % (1 << 33)
				}
				m.now += step
				m.last_due = 0
				timers_advance(&l, m.now)
				model_check(m, &l)
			}
		}
		// Run everything that is left, in one jump past the last due tick.
		m.again = false
		m.now += 1 << 34
		timers_advance(&l, m.now)
		model_check(m, &l)
		testing.expect_value(t, l.timers.count, 0)
	}
}

@(test)
test_timer_arm_in_the_past :: proc(t: ^testing.T) {
	w: Wheel
	a := Timer{run = model_run}
	w.elapsed = 100
	timer_arm(&w, &a, 50, 100)
	testing.expect_value(t, a.due, 101)
	// An empty wheel jumps to the present first.
	wheel_unlink(&w, &a)
	timer_arm(&w, &a, 5000, 4000)
	testing.expect_value(t, w.elapsed, 4000)
	testing.expect_value(t, a.due, 5000)
	timer_arm(&w, &a, 4000, 4000)
	testing.expect_value(t, a.due, 4001)
	testing.expect_value(t, w.count, 1)
}

Fire_Log :: struct {
	start_ns:  i64,
	fired_ns:  [8]i64,
	order:     [8]int,
	count:     int,
	turns:     int,
	timers:    [8]Timer,
}

log_run :: proc(l: ^Loop, t: ^Timer) {
	f := cast(^Fire_Log)l.user_data
	if f.count < len(f.fired_ns) {
		f.fired_ns[f.count] = backend_now()
		f.order[f.count] = int(uintptr(t.data))
	}
	f.count += 1
}

count_turn :: proc(l: ^Loop, data: rawptr) {
	f := cast(^Fire_Log)data
	f.turns += 1
}

@(test)
test_timer_fires_on_time_and_sleeps :: proc(t: ^testing.T) {
	l: Loop
	if !testing.expect_value(t, loop_init(&l), .None) {
		return
	}
	defer loop_destroy(&l)
	f: Fire_Log
	l.user_data = &f
	l.pre = count_turn
	f.timers[0] = {run = log_run, data = rawptr(uintptr(0))}
	f.start_ns = backend_now()
	testing.expect_value(t, timer_start(&l, &f.timers[0], 100), .None)
	testing.expect(t, timer_active(&f.timers[0]), "timer is not running")
	testing.expect_value(t, loop_run(&l), .None)
	testing.expect_value(t, f.count, 1)
	late := f.fired_ns[0] - f.start_ns - 100 * NS_PER_MS
	log.infof("100 ms timer fired %d us late, in %d turns", late / 1000, f.turns)
	testing.expect(t, late >= 0, "timer fired early")
	testing.expect(t, late < 30 * NS_PER_MS, "timer fired much too late")
	// No polling: a few wakes at most (the cascade steps and the fire).
	testing.expect(t, f.turns <= 6, "the loop woke too often")
	testing.expect(t, !timer_active(&f.timers[0]), "timer is still running")
}

@(test)
test_timer_stop_and_move :: proc(t: ^testing.T) {
	l: Loop
	if !testing.expect_value(t, loop_init(&l), .None) {
		return
	}
	defer loop_destroy(&l)
	f: Fire_Log
	l.user_data = &f
	for i in 0 ..< 4 {
		f.timers[i] = {run = log_run, data = rawptr(uintptr(i))}
	}
	timer_stop(&l, &f.timers[0]) // not running: no effect
	testing.expect_value(t, timer_start(&l, &f.timers[0], 5), .None)
	testing.expect_value(t, timer_start(&l, &f.timers[1], 5), .None)
	testing.expect_value(t, timer_start(&l, &f.timers[2], 600_000), .None)
	testing.expect_value(t, timer_start(&l, &f.timers[3], 5), .None)
	timer_stop(&l, &f.timers[1])
	timer_stop(&l, &f.timers[2])
	testing.expect_value(t, l.timers.count, 2)
	// Moving a running timer later: it does not fire at the old time.
	testing.expect_value(t, timer_start(&l, &f.timers[3], 40), .None)
	testing.expect_value(t, l.timers.count, 2)
	testing.expect_value(t, loop_run(&l), .None)
	testing.expect_value(t, f.count, 2)
	testing.expect_value(t, f.order[0], 0)
	testing.expect_value(t, f.order[1], 3)
	testing.expect(t, f.fired_ns[1] - f.fired_ns[0] >= 30 * NS_PER_MS, "moved timer fired at the old time")
	testing.expect_value(t, l.timers.count, 0)
}

Chain :: struct {
	left:      int,
	hits:      int,
	other:     Timer,
	pair_a:    Socket,
}

chain_run :: proc(l: ^Loop, t: ^Timer) {
	c := cast(^Chain)t.data
	c.hits += 1
	c.left -= 1
	if c.left > 0 {
		// A timer starts itself again.
		_ = timer_start(l, t, 1)
	}
	if c.hits == 1 {
		// It also stops another timer, and closes a socket.
		timer_stop(l, &c.other)
		if c.pair_a != 0 {
			close(l, c.pair_a)
		}
	}
}

@(test)
test_timer_run_may_restart_stop_and_close :: proc(t: ^testing.T) {
	l: Loop
	if !testing.expect_value(t, loop_init(&l, 8, 0), .None) {
		return
	}
	defer loop_destroy(&l)
	left, right := Context{}, Context{}
	a, b, err := socket_pair(&l, &left, &right)
	if !testing.expect_value(t, err, .None) {
		return
	}
	_ = b
	c := Chain{left = 5, pair_a = a}
	c.other = {run = chain_run, data = &c}
	timer := Timer{run = chain_run, data = &c}
	testing.expect_value(t, timer_start(&l, &c.other, 30), .None)
	testing.expect_value(t, timer_start(&l, &timer, 1), .None)
	testing.expect_value(t, loop_run(&l), .None)
	testing.expect_value(t, c.hits, 5)
	testing.expect(t, !timer_active(&c.other), "the stopped timer is running")
	testing.expect_value(t, l.timers.count, 0)
	testing.expect_value(t, l.active, 0)
}

Stopper :: struct {
	second: Timer,
	hits:   int,
}

stop_run :: proc(l: ^Loop, t: ^Timer) {
	loop_stop(l)
}

second_run :: proc(l: ^Loop, t: ^Timer) {
	(cast(^int)t.data)^ += 1
}

@(test)
test_timer_loop_stop_keeps_timers :: proc(t: ^testing.T) {
	l: Loop
	if !testing.expect_value(t, loop_init(&l), .None) {
		return
	}
	defer loop_destroy(&l)
	hits := 0
	first := Timer{run = stop_run}
	second := Timer{run = second_run, data = &hits}
	testing.expect_value(t, timer_start(&l, &first, 3), .None)
	testing.expect_value(t, timer_start(&l, &second, 30), .None)
	testing.expect_value(t, loop_run(&l), .None)
	testing.expect_value(t, hits, 0)
	testing.expect(t, timer_active(&second), "the second timer was lost by the stop")
	testing.expect_value(t, loop_run(&l), .None)
	testing.expect_value(t, hits, 1)
}

@(test)
test_timer_destroy_leaves_no_pointer :: proc(t: ^testing.T) {
	l: Loop
	if !testing.expect_value(t, loop_init(&l), .None) {
		return
	}
	hits := 0
	timers: [4]Timer
	for i in 0 ..< len(timers) {
		timers[i] = {run = second_run, data = &hits}
	}
	testing.expect_value(t, timer_start(&l, &timers[0], 10), .None)
	testing.expect_value(t, timer_start(&l, &timers[1], 5000), .None)
	testing.expect_value(t, timer_start(&l, &timers[2], 5_000_000), .None)
	testing.expect_value(t, timer_start(&l, &timers[3], MAX_TIMER_MS), .None)
	loop_destroy(&l)
	for i in 0 ..< len(timers) {
		testing.expect(t, !timer_active(&timers[i]), "timer is running after destroy")
		timer_stop(&l, &timers[i])
	}
	testing.expect_value(t, timer_start(&l, &timers[0], 1), .Invalid)
	// The same timers work on a new loop.
	testing.expect_value(t, loop_init(&l), .None)
	defer loop_destroy(&l)
	testing.expect_value(t, timer_start(&l, &timers[0], 1), .None)
	testing.expect_value(t, loop_run(&l), .None)
	testing.expect_value(t, hits, 1)
}

Start_Check :: struct {
	l:     ^Loop,
	timer: Timer,
	err:   Error,
}

start_from_thread :: proc(data: rawptr) {
	s := cast(^Start_Check)data
	s.err = timer_start(s.l, &s.timer, 1)
	timer_stop(s.l, &s.timer)
}

@(test)
test_timer_invalid_arguments :: proc(t: ^testing.T) {
	l: Loop
	if !testing.expect_value(t, loop_init(&l), .None) {
		return
	}
	defer loop_destroy(&l)
	good := Timer{run = second_run}
	empty: Timer
	testing.expect_value(t, timer_start(nil, &good, 1), .Invalid)
	testing.expect_value(t, timer_start(&l, nil, 1), .Invalid)
	testing.expect_value(t, timer_start(&l, &empty, 1), .Invalid)
	testing.expect_value(t, timer_start(&l, &good, -1), .Invalid)
	testing.expect_value(t, timer_start(&l, &good, MAX_TIMER_MS + 1), .Invalid)
	testing.expect(t, !timer_active(nil), "nil timer is active")
	timer_stop(nil, &good)
	timer_stop(&l, nil)
	s := Start_Check{l = &l, timer = {run = second_run}}
	th := thread.create_and_start_with_data(&s, start_from_thread)
	thread.join(th)
	thread.destroy(th)
	testing.expect_value(t, s.err, .Invalid)
	testing.expect_value(t, l.timers.count, 0)
}

@(test)
test_timer_wait_rounds_up :: proc(t: ^testing.T) {
	l: Loop
	if !testing.expect_value(t, loop_init(&l), .None) {
		return
	}
	defer loop_destroy(&l)
	hits := 0
	timer := Timer{run = second_run, data = &hits}
	testing.expect_value(t, timer_start(&l, &timer, 50), .None)
	// The wait is never longer than the time left, rounded up, and never negative.
	ms := timer_wait(&l, -1)
	testing.expect(t, ms >= 0 && ms <= 51, "wait is out of range")
	testing.expect_value(t, timer_wait(&l, 0), 0)
	testing.expect(t, timer_wait(&l, 1) <= 1, "caller timeout was ignored")
	timer_stop(&l, &timer)
	testing.expect_value(t, timer_start(&l, &timer, MAX_TIMER_MS), .None)
	ms = timer_wait(&l, -1)
	testing.expect(t, ms > 0 && ms <= 1 << TIMER_RANGE_BITS, "far timer wait is out of range")
}
