package upstream

import "core:log"
import "core:mem"
import "core:strconv"
import "core:testing"
import "core:time"
import "onaz:net/loop"

Bulk :: struct {
	total, started, ended, bad: int,
}

Lane :: struct {
	p:    Probe,
	buf:  [24]u8,
	size: int,
	bulk: ^Bulk,
	rig:  ^Rig,
}

lane_start :: proc(lane: ^Lane) {
	b := lane.bulk
	lane.size = (b.started * 37) % 3000
	n := copy(lane.buf[:], "/size/")
	digits, _ := strconv.write_int(lane.buf[n:], i64(lane.size), 10)
	lane.p.x.path = string(lane.buf[:n + len(digits)])
	b.started += 1
	probe_reset(&lane.p)
	if start(&lane.rig.c, &lane.p.x) != .None {
		b.bad += 1
	}
}

lane_end :: proc(p: ^Probe) {
	lane := cast(^Lane)p.user
	b := lane.bulk
	b.ended += 1
	if p.err != .None || !body_is(p, lane.size) {
		b.bad += 1
	}
	if b.started < b.total {
		lane_start(lane)
	}
}

// 10,000 exchanges, 64 at a time, over at most 4 connections. Every body is exact.
@(test)
test_ten_thousand_exchanges :: proc(t: ^testing.T) {
	r: Rig
	if !rig_start(t, &r, Options{max_connections = 4, max_waiting = 100}) {
		return
	}
	defer rig_stop(&r)
	bulk := Bulk {
		total = 10000,
	}
	lanes := new([64]Lane)
	defer free(lanes)
	for &lane in lanes {
		lane.bulk, lane.rig = &bulk, &r
		probe_get(&lane.p, "/")
		lane.p.user = &lane
		lane.p.on_end_hook = lane_end
	}
	began := time.tick_now()
	for &lane in lanes {
		lane_start(&lane)
	}
	testing.expect(t, pump_until(&r.l, &bulk.ended, bulk.total, 60000), "not all exchanges ended")
	took := time.tick_since(began)
	testing.expect_value(t, bulk.bad, 0)
	testing.expect_value(t, bulk.ended, bulk.total)
	testing.expect_value(t, r.f.accepted, 4)
	log.infof("10000 exchanges over %d connections in %v", r.f.accepted, took)
	for &lane in lanes {
		probe_free(&lane.p)
	}
}

// Slow receives a big answer and stops reading after each piece for a moment.
Slow :: struct {
	x:       Exchange,
	timer:   loop.Timer,
	l:       ^loop.Loop,
	pos:     int,
	pauses:  int,
	paused:  bool,
	broken:  bool,
	ended:   int,
	err:     Error,
	pause_every: int,
	since:   int,
}

slow_body :: proc(x: ^Exchange, data: []u8) {
	s := cast(^Slow)x.data
	if s.paused {
		s.broken = true // A byte came while the exchange was paused.
	}
	for b, i in data {
		if b != pattern(s.pos + i) {
			s.broken = true
			break
		}
	}
	s.pos += len(data)
	s.since += len(data)
	if s.since >= s.pause_every {
		s.since = 0
		s.paused = true
		s.pauses += 1
		pause(x)
		err := loop.timer_start(s.l, &s.timer, 1)
		assert(err == .None)
	}
}

slow_resume :: proc(l: ^loop.Loop, tm: ^loop.Timer) {
	s := cast(^Slow)tm.data
	s.paused = false
	resume(&s.x)
}

slow_end :: proc(x: ^Exchange, err: Error) {
	s := cast(^Slow)x.data
	s.ended += 1
	s.err = err
}

// A 100 MB answer goes to a receiver that pauses again and again. Memory stays small.
@(test)
test_hundred_megabytes_to_a_slow_receiver :: proc(t: ^testing.T) {
	r: Rig
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	size := 100 * 1000 * 1000
	if !rig_start(t, &r, Options{answer_timeout_ms = 5000}, nil, mem.tracking_allocator(&track)) {
		return
	}
	defer rig_stop(&r)
	r.f.big = size
	s := new(Slow)
	defer free(s)
	s.l, s.pause_every = &r.l, 4 << 20
	s.timer.run, s.timer.data = slow_resume, s
	s.x = Exchange {
		method  = "GET",
		path    = "/big",
		on_body = slow_body,
		on_end  = slow_end,
		data    = s,
	}
	before := peak_kib()
	began := time.tick_now()
	testing.expect_value(t, start(&r.c, &s.x), Error.None)
	testing.expect(t, pump_until(&r.l, &s.ended, 1, 120000), "the answer did not end")
	took := time.tick_since(began)
	testing.expect_value(t, s.err, Error.None)
	testing.expect_value(t, s.pos, size)
	testing.expect(t, !s.broken, "bytes were wrong, or came while paused")
	testing.expect(t, s.pauses > 10, "the receiver should have paused many times")
	after := peak_kib()
	log.infof(
		"100 MB in %v, %d pauses; peak resident memory %d KiB before, %d KiB after; allocator peak %d KiB",
		took,
		s.pauses,
		before,
		after,
		track.peak_memory_allocated / 1024,
	)
	// Loop buffer 512 KiB, the queue of the fake 1 MiB, and small things.
	testing.expect(t, track.peak_memory_allocated < 4 << 20, "the answer must stream, not pile up")
}
