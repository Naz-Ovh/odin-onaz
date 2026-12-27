package loop

import "core:mem"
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
		testing.expect_value(t, sweep(&l, 1), Error.None)
		testing.expect(t, lookup(&l, a).queue == nil, "idle sweep frees the queue")
		testing.expect_value(t, queued_bytes(&l, a), 0)
		testing.expect(t, lazy_fill(&l, a, &st), "refill after idle reaches backpressure")
		testing.expect_value(t, queued_bytes(&l, a), limit)
		testing.expect(t, lookup(&l, a).queue != nil && len(lookup(&l, a).queue) <= limit,
			"queue reallocated within its cap on refill")
		testing.expect(t, lazy_drain(&l, a, &st), "second drain delivers every byte")
		testing.expect_value(t, st.got, st.accepted)
		testing.expect_value(t, sweep(&l, 1), Error.None)
		testing.expect(t, lookup(&l, a).queue == nil, "second idle sweep frees the queue")
		close(&l, a)
		close(&l, b)
	} else {
		testing.expect_value(t, err, .Unsupported)
	}
}

@(test)
test_sweep_hook :: proc(t: ^testing.T) {
	l: Loop
	err := loop_init(&l, 4, 0)
	when ODIN_OS == .Linux || ODIN_OS == .Windows || ODIN_OS == .Darwin {
		testing.expect_value(t, err, .None)
		if err != .None {
			return
		}
		defer loop_destroy(&l)
		testing.expect(t, l.on_sweep == nil)
		testing.expect_value(t, sweep(&l, 1), Error.None)
		calls := 0
		l.sweep_data = &calls
		l.on_sweep = test_hook
		testing.expect_value(t, sweep(&l, 1), Error.None)
		testing.expect_value(t, calls, 1)
		// Several elapsed ticks are still one sweep.
		testing.expect_value(t, sweep(&l, 3), Error.None)
		testing.expect_value(t, calls, 2)
	} else {
		testing.expect_value(t, err, .Unsupported)
	}
}

@(private)
test_hook :: proc(l: ^Loop, data: rawptr) {
	calls := cast(^int)data
	calls^ += 1
}

@(private)
Lazy_Buffer_State :: struct {
	got: int,
	bad: bool,
}

@(private)
lazy_buffer_data :: proc(l: ^Loop, s: Socket, data: []u8) {
	st := cast(^Lazy_Buffer_State)l.user_data
	msg := "hello"
	for b, i in data {
		if st.got + i >= len(msg) || b != msg[st.got + i] {
			st.bad = true
			return
		}
	}
	st.got += len(data)
}

@(test)
test_lazy_buffers_and_accounting :: proc(t: ^testing.T) {
	when ODIN_OS == .Linux || ODIN_OS == .Windows || ODIN_OS == .Darwin {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		defer mem.tracking_allocator_destroy(&track)
		allocator := mem.tracking_allocator(&track)

		l: Loop
		if !testing.expect_value(t, loop_init(&l, 4, 0, allocator), .None) {
			return
		}
		_, stride, base := storage_bytes(&l)
		testing.expect_value(t, base, u64(size_of(Loop) + 4 * stride))
		testing.expect(t, len(l.buffers.receive) == 0 && len(l.buffers.cork) == 0,
			"no shared buffers before first use")

		st: Lazy_Buffer_State
		l.user_data = &st
		left := Context{max_backpressure = 1024}
		right := Context{max_backpressure = 1024, on_data = lazy_buffer_data}
		a, b, perr := socket_pair(&l, &left, &right)
		if !testing.expect_value(t, perr, .None) {
			loop_destroy(&l)
			return
		}
		for _ in 0 ..< 10 {
			testing.expect_value(t, loop_run_once(&l, 10), .None)
		}
		_, _, open_total := storage_bytes(&l)
		testing.expect_value(t, open_total, base)

		testing.expect_value(t, cork(&l, a), .None)
		msg := []u8{'h', 'e', 'l', 'l', 'o'}
		n, werr := write(&l, a, msg)
		testing.expect_value(t, werr, .None)
		testing.expect_value(t, n, len(msg))
		testing.expect_value(t, len(l.buffers.cork), CORK_CAPACITY)
		testing.expect_value(t, len(l.buffers.receive), 0)
		_, _, cork_total := storage_bytes(&l)
		testing.expect_value(t, cork_total, base + u64(CORK_CAPACITY))
		testing.expect_value(t, uncork(&l, a), .None)

		for _ in 0 ..< 100 {
			if st.got == len(msg) || st.bad {
				break
			}
			testing.expect_value(t, loop_run_once(&l, 10), .None)
		}
		testing.expect(t, !st.bad, "received bytes match")
		testing.expect_value(t, st.got, len(msg))
		testing.expect_value(t, len(l.buffers.receive), RECEIVE_CAPACITY + 2 * RECEIVE_PAD)
		_, _, both_total := storage_bytes(&l)
		testing.expect_value(t, both_total,
			base + u64(CORK_CAPACITY + RECEIVE_CAPACITY + 2 * RECEIVE_PAD))

		close(&l, a)
		close(&l, b)
		loop_destroy(&l)
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, track.current_memory_allocated, i64(0))
	} else {
		l: Loop
		testing.expect_value(t, loop_init(&l), .Unsupported)
	}
}

@(private)
Fail_Allocator :: struct {
	backing:   mem.Allocator,
	fail_size: int,
	failed:    int,
}

@(private)
fail_allocator_proc :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int,
                            old_memory: rawptr, old_size: int,
                            loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	state := cast(^Fail_Allocator)data
	if state.fail_size > 0 &&
	   (mode == .Alloc || mode == .Alloc_Non_Zeroed) && size == state.fail_size {
		state.failed += 1
		return nil, .Out_Of_Memory
	}
	return state.backing.procedure(state.backing.data, mode, size, alignment,
		old_memory, old_size, loc)
}

@(test)
test_lazy_buffer_allocation_failure_recovers :: proc(t: ^testing.T) {
	when ODIN_OS == .Linux || ODIN_OS == .Windows || ODIN_OS == .Darwin {
		state := Fail_Allocator{backing = context.allocator}
		allocator := mem.Allocator{data = &state, procedure = fail_allocator_proc}
		l: Loop
		if !testing.expect_value(t, loop_init(&l, 4, 0, allocator), .None) {
			return
		}
		st: Lazy_Buffer_State
		l.user_data = &st
		left := Context{max_backpressure = 1024}
		right := Context{max_backpressure = 1024, on_data = lazy_buffer_data}
		a, b, perr := socket_pair(&l, &left, &right)
		if !testing.expect_value(t, perr, .None) {
			loop_destroy(&l)
			return
		}
		for _ in 0 ..< 10 {
			testing.expect_value(t, loop_run_once(&l, 10), .None)
		}

		testing.expect_value(t, cork(&l, a), .None)
		msg := []u8{'h', 'e', 'l', 'l', 'o'}
		state.fail_size = CORK_CAPACITY
		n, werr := write(&l, a, msg)
		testing.expect_value(t, n, 0)
		testing.expect_value(t, werr, .Allocation)
		testing.expect(t, state.failed > 0 && len(l.buffers.cork) == 0,
			"failed cork allocation leaves no buffer or bytes")
		state.fail_size = 0
		n, werr = write(&l, a, msg)
		testing.expect_value(t, werr, .None)
		testing.expect_value(t, n, len(msg))
		testing.expect_value(t, uncork(&l, a), .None)

		state.fail_size = RECEIVE_CAPACITY + 2 * RECEIVE_PAD
		state.failed = 0
		runerr := Error.None
		for _ in 0 ..< 10 {
			runerr = loop_run_once(&l, 10)
			if runerr == .Allocation {
				break
			}
		}
		testing.expect_value(t, runerr, .Allocation)
		testing.expect(t, state.failed > 0 && len(l.buffers.receive) == 0,
			"failed receive allocation returns Allocation without receiving")
		testing.expect(t, lookup(&l, b) != nil, "socket remains live after receive allocation failure")
		state.fail_size = 0
		for _ in 0 ..< 100 {
			if st.got == len(msg) || st.bad {
				break
			}
			if e := loop_run_once(&l, 10); e != .None {
				testing.expect_value(t, e, .None)
				break
			}
		}
		testing.expect(t, !st.bad, "retried receive matches")
		testing.expect_value(t, st.got, len(msg))
		close(&l, a)
		close(&l, b)
		loop_destroy(&l)
	} else {
		l: Loop
		testing.expect_value(t, loop_init(&l), .Unsupported)
	}
}

// A socket counts as waiting from the first refused byte until its queue has left or it closes.
@(test)
test_waiting_sockets_counts_refused_output :: proc(t: ^testing.T) {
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
		left := Context{max_backpressure = 4096}
		right := Context{max_backpressure = 4096, on_data = lazy_verify}
		a, b, perr := socket_pair(&l, &left, &right)
		testing.expect_value(t, perr, .None)
		if perr != .None {
			return
		}
		for _ in 0 ..< 10 {
			_ = loop_run_once(&l, 10)
		}
		testing.expect_value(t, waiting_sockets(&l), 0)
		testing.expect(t, lazy_fill(&l, a, &st), "the fill reaches backpressure")
		testing.expect_value(t, waiting_sockets(&l), 1)
		testing.expect(t, lazy_drain(&l, a, &st), "every byte arrives")
		testing.expect_value(t, waiting_sockets(&l), 0)
		testing.expect(t, lazy_fill(&l, a, &st), "the second fill reaches backpressure")
		testing.expect_value(t, waiting_sockets(&l), 1)
		close(&l, a)
		testing.expect_value(t, waiting_sockets(&l), 0)
		close(&l, b)
	} else {
		testing.expect_value(t, err, .Unsupported)
	}
}
