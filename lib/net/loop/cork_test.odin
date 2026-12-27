package loop

import "core:testing"

@(private)
Cork_Storage :: struct {
	left, right: Context,
}

// cork_pair opens a loop with a connected pair, both endpoints open. The
// caller owns storage: the contexts must outlive both sockets.
@(private)
cork_pair :: proc(t: ^testing.T, l: ^Loop, storage: ^Cork_Storage) -> (a, b: Socket, ok: bool) {
	if err := loop_init(l, 8, 0); err != .None {
		testing.expectf(t, false, "loop_init: %v", err)
		return 0, 0, false
	}
	storage.left = Context{max_backpressure = 1 << 20}
	storage.right = Context{max_backpressure = 1 << 20}
	perr: Error
	a, b, perr = socket_pair(l, &storage.left, &storage.right)
	if perr != .None {
		testing.expectf(t, false, "socket_pair: %v", perr)
		loop_destroy(l)
		return 0, 0, false
	}
	for _ in 0 ..< 20 {
		_ = loop_run_once(l, 10)
	}
	testing.expect_value(t, cork(l, a), .None)
	testing.expect_value(t, uncork(l, a), .None)
	return a, b, true
}

@(test)
test_cork_reserve_not_corked :: proc(t: ^testing.T) {
	when ODIN_OS == .Linux || ODIN_OS == .Windows || ODIN_OS == .Darwin {
		l: Loop
		storage: Cork_Storage
		a, b, ok := cork_pair(t, &l, &storage)
		if !ok {
			return
		}
		defer loop_destroy(&l)
		// Not corked: reserve and commit both refuse and commit nothing.
		room, fits := cork_reserve(&l, a, 8)
		testing.expect_value(t, fits, false)
		testing.expect(t, room == nil, "reserve outside a cork returns no room")
		testing.expect_value(t, cork_commit(&l, a, 8), false)
		testing.expect_value(t, l.cork_len, 0)
		testing.expect_value(t, queued_bytes(&l, a), 0)
		close(&l, a)
		close(&l, b)
	}
}

@(test)
test_cork_reserve_other_socket_and_uncommitted :: proc(t: ^testing.T) {
	when ODIN_OS == .Linux || ODIN_OS == .Windows || ODIN_OS == .Darwin {
		l: Loop
		storage: Cork_Storage
		a, b, ok := cork_pair(t, &l, &storage)
		if !ok {
			return
		}
		defer loop_destroy(&l)
		testing.expect_value(t, cork(&l, a), .None)
		// The other socket is not corked, although a is.
		_, fits_other := cork_reserve(&l, b, 8)
		testing.expect_value(t, fits_other, false)
		testing.expect_value(t, cork_commit(&l, b, 8), false)
		testing.expect_value(t, l.cork_len, 0)
		// A reservation that is never committed leaves the batch untouched:
		// the next reservation starts at the same byte.
		room, fits := cork_reserve(&l, a, 8)
		testing.expect(t, fits && len(room) == 8, "reserve in a cork")
		copy(room, "hello123")
		again, fits_again := cork_reserve(&l, a, 8)
		testing.expect(t, fits_again, "reserve again before any commit")
		testing.expect_value(t, raw_data(again), raw_data(room))
		testing.expect_value(t, l.cork_len, 0)
		testing.expect_value(t, queued_bytes(&l, a), 0)
		// A failed commit (other socket, negative, past the buffer) commits nothing.
		testing.expect_value(t, cork_commit(&l, b, 8), false)
		testing.expect_value(t, cork_commit(&l, a, -1), false)
		testing.expect_value(t, cork_commit(&l, a, CORK_CAPACITY + 1), false)
		testing.expect_value(t, l.cork_len, 0)
		// The reserved bytes commit in one piece.
		testing.expect_value(t, cork_commit(&l, a, 8), true)
		testing.expect_value(t, l.cork_len, 8)
		testing.expect_value(t, queued_bytes(&l, a), 8)
		testing.expect_value(t, uncork(&l, a), .None)
		testing.expect_value(t, queued_bytes(&l, a), 0)
		close(&l, a)
		close(&l, b)
	}
}

@(test)
test_cork_reserve_full :: proc(t: ^testing.T) {
	when ODIN_OS == .Linux || ODIN_OS == .Windows || ODIN_OS == .Darwin {
		l: Loop
		storage: Cork_Storage
		a, b, ok := cork_pair(t, &l, &storage)
		if !ok {
			return
		}
		defer loop_destroy(&l)
		testing.expect_value(t, cork(&l, a), .None)
		// One whole buffer never fits in a single reservation.
		_, fits_all := cork_reserve(&l, a, CORK_CAPACITY)
		testing.expect_value(t, fits_all, false)
		// Everything but the last byte fits and commits.
		room, fits := cork_reserve(&l, a, CORK_CAPACITY - 1)
		testing.expect(t, fits && len(room) == CORK_CAPACITY - 1, "reserve all but one byte")
		room[0] = 'x'
		testing.expect_value(t, cork_commit(&l, a, CORK_CAPACITY - 1), true)
		testing.expect_value(t, queued_bytes(&l, a), CORK_CAPACITY - 1)
		// Two more bytes do not fit beside the batch; one does.
		_, fits_two := cork_reserve(&l, a, 2)
		testing.expect_value(t, fits_two, false)
		last, fits_last := cork_reserve(&l, a, 1)
		testing.expect(t, fits_last && len(last) == 1, "reserve the last byte")
		last[0] = 'y'
		// Uncommitted, the last byte is still free; committed, the cork is full.
		testing.expect_value(t, queued_bytes(&l, a), CORK_CAPACITY - 1)
		testing.expect_value(t, cork_commit(&l, a, 1), true)
		testing.expect_value(t, queued_bytes(&l, a), CORK_CAPACITY)
		_, fits_none := cork_reserve(&l, a, 1)
		testing.expect_value(t, fits_none, false)
		testing.expect_value(t, uncork(&l, a), .None)
		testing.expect_value(t, queued_bytes(&l, a), 0)
		testing.expect_value(t, l.cork_len, 0)
		close(&l, a)
		close(&l, b)
	}
}
