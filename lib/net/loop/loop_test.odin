package loop

import "core:testing"

@(test)
test_uninitialized :: proc(t: ^testing.T) {
	l: Loop
	testing.expect_value(t, loop_run_once(&l, 0), .Invalid)
	testing.expect_value(t, loop_wakeup(&l), .Invalid)
	loop_destroy(&l)
}

@(test)
test_wakeup_and_hooks :: proc(t: ^testing.T) {
	l: Loop
	err := loop_init(&l)
	when ODIN_OS == .Linux || ODIN_OS == .Windows || ODIN_OS == .Darwin {
		testing.expect_value(t, err, .None)
		if err != .None {
			return
		}
		defer loop_destroy(&l)
		calls := 0
		l.user_data = &calls
		l.pre = test_hook
		l.post = test_hook
		testing.expect_value(t, loop_wakeup(&l), .None)
		testing.expect_value(t, loop_run_once(&l, 1000), .None)
		testing.expect_value(t, calls, 2)
		testing.expect_value(t, loop_init(&l), .Invalid)
	} else {
		testing.expect_value(t, err, .Unsupported)
	}
}

@(test)
test_queued_bytes :: proc(t: ^testing.T) {
	l: Loop
	err := loop_init(&l, 4, 0)
	when ODIN_OS == .Linux || ODIN_OS == .Windows || ODIN_OS == .Darwin {
		testing.expect_value(t, err, .None)
		if err != .None {
			return
		}
		defer loop_destroy(&l)
		left := Context{max_backpressure = 1024}
		right := Context{max_backpressure = 1024}
		a, b, perr := socket_pair(&l, &left, &right)
		testing.expect_value(t, perr, .None)
		if perr != .None {
			return
		}
		for _ in 0 ..< 10 {
			_ = loop_run_once(&l, 10)
		}
		testing.expect_value(t, queued_bytes(&l, a), 0)
		testing.expect_value(t, queued_bytes(&l, Socket(999999)), 0)
		// Corked bytes count as queued until the flush.
		testing.expect_value(t, cork(&l, a), .None)
		hello := transmute([]u8)string("hello")
		n, werr := write(&l, a, hello)
		testing.expect_value(t, werr, .None)
		testing.expect_value(t, n, 5)
		testing.expect_value(t, queued_bytes(&l, a), 5)
		testing.expect_value(t, uncork(&l, a), .None)
		testing.expect_value(t, queued_bytes(&l, a), 0)
		// Fill until the bounded queue is full: at the first
		// Backpressure the queued amount is exactly the queue size.
		chunk := make([]u8, 64 * 1024)
		defer delete(chunk)
		for &v, i in chunk {
			v = u8(i)
		}
		full := false
		for _ in 0 ..< 1024 {
			_, e2 := write(&l, a, chunk)
			if e2 == .Backpressure {
				full = true
				break
			}
			testing.expect_value(t, e2, .None)
		}
		testing.expect(t, full, "queue filled")
		testing.expect_value(t, queued_bytes(&l, a), 1024)
		// Draining (the peer discards) empties the queue again.
		for _ in 0 ..< 4000 {
			if queued_bytes(&l, a) == 0 {
				break
			}
			_ = loop_run_once(&l, 1)
		}
		testing.expect_value(t, queued_bytes(&l, a), 0)
		close(&l, a)
		close(&l, b)
	} else {
		testing.expect_value(t, err, .Unsupported)
	}
}


@(private)
Lazy_State :: struct {
	payload: []u8,
	got, accepted: int,
}

@(private)
lazy_verify :: proc(l: ^Loop, s: Socket, data: []u8) {
	st := cast(^Lazy_State)l.user_data
	if st.got < 0 || st.got + len(data) > len(st.payload) {
		st.got = -1
		return
	}
	for b, i in data {
		if b != st.payload[st.got + i] {
			st.got = -1
			return
		}
	}
	st.got += len(data)
}

@(private, require_results)
lazy_fill :: proc(l: ^Loop, s: Socket, st: ^Lazy_State) -> bool {
	for _ in 0 ..< 100000 {
		if st.accepted >= len(st.payload) {
			return false
		}
		end := min(len(st.payload), st.accepted + 64 * 1024)
		n, err := write(l, s, st.payload[st.accepted:end])
		if n < 0 || n > end - st.accepted {
			return false
		}
		st.accepted += n
		if err == .Backpressure {
			return true
		}
		if err != .None || n == 0 {
			return false
		}
	}
	return false
}

@(private, require_results)
lazy_drain :: proc(l: ^Loop, s: Socket, st: ^Lazy_State) -> bool {
	for _ in 0 ..< 20000 {
		if queued_bytes(l, s) == 0 && st.got == st.accepted {
			return true
		}
		if loop_run_once(l, 1) != .None {
			return false
		}
	}
	return queued_bytes(l, s) == 0 && st.got == st.accepted
}

// A socket fills its queue, drains, sits idle until a sweep frees the
// allocation, then fills and drains again with byte-exact delivery.
@(test)
test_lazy_queue_refill_after_idle :: proc(t: ^testing.T) {
	l: Loop
	err := loop_init(&l, 4, 0)
	when ODIN_OS == .Linux || ODIN_OS == .Windows || ODIN_OS == .Darwin {
		testing.expect_value(t, err, .None)
		if err != .None {
			return
		}
		defer loop_destroy(&l)
		payload := make([]u8, 4 * 1024 * 1024)
		defer delete(payload)
		for &v, i in payload {
			v = u8(i % 251)
		}
		st := Lazy_State{payload = payload}
		l.user_data = &st
		limit := 4096
		left := Context{max_backpressure = limit}
		right := Context{max_backpressure = limit, on_data = lazy_verify}
		a, b, perr := socket_pair(&l, &left, &right)
		testing.expect_value(t, perr, .None)
		if perr != .None {
			return
		}
		for _ in 0 ..< 10 {
			_ = loop_run_once(&l, 10)
		}
		testing.expect(t, lookup(&l, a).queue == nil && lookup(&l, b).queue == nil,
			"idle sockets hold no queue allocation")
		testing.expect(t, lazy_fill(&l, a, &st), "first fill reaches backpressure")
		testing.expect_value(t, queued_bytes(&l, a), limit)
		testing.expect(t, lookup(&l, a).queue != nil && len(lookup(&l, a).queue) <= limit,
			"queue allocated within its cap on first partial write")
		testing.expect(t, lazy_drain(&l, a, &st), "first drain delivers every byte")
		testing.expect_value(t, queued_bytes(&l, a), 0)
		testing.expect(t, lookup(&l, a).queue != nil, "drained queue retained until sweep")
		sweep(&l, 1)
		testing.expect(t, lookup(&l, a).queue == nil, "idle sweep frees the queue")
		testing.expect_value(t, queued_bytes(&l, a), 0)
		testing.expect(t, lazy_fill(&l, a, &st), "refill after idle reaches backpressure")
		testing.expect_value(t, queued_bytes(&l, a), limit)
		testing.expect(t, lookup(&l, a).queue != nil && len(lookup(&l, a).queue) <= limit,
			"queue reallocated within its cap on refill")
		testing.expect(t, lazy_drain(&l, a, &st), "second drain delivers every byte")
		testing.expect_value(t, st.got, st.accepted)
		sweep(&l, 1)
		testing.expect(t, lookup(&l, a).queue == nil, "second idle sweep frees the queue")
		close(&l, a)
		close(&l, b)
	} else {
		testing.expect_value(t, err, .Unsupported)
	}
}

@(private)
test_hook :: proc(l: ^Loop, data: rawptr) {
	calls := cast(^int)data
	calls^ += 1
}
