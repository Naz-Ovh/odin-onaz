package mux

import "core:testing"

Seen_Progress :: struct {
	values: [64]u64,
	count:  int,
	total:  u64,
}

seen_progress_proc :: proc "contextless" (ctx: rawptr, progress: Progress) -> bool {
	seen := (^Seen_Progress)(ctx)
	if seen.count < len(seen.values) {
		seen.values[seen.count] = progress.done
		seen.count += 1
	}
	seen.total = progress.total
	return true
}

reject_progress_proc :: proc "contextless" (ctx: rawptr, progress: Progress) -> bool {
	_ = ctx
	_ = progress
	return false
}

@(test)
test_index_positions_move_the_bar :: proc(t: ^testing.T) {
	seen: Seen_Progress
	callback := Progress_Callback{ctx = &seen, call = seen_progress_proc}
	sink := progress_sink_new(200 << 20, callback)
	position := index_position_new(&sink)
	pos: u64 = 0
	for pos < 100 << 20 {
		testing.expect(t, index_position_at(&position, pos) == nil, "position at failed")
		pos += 1 << 20
	}
	testing.expect(t, index_position_finish(&position, 100 << 20) == nil, "position finish failed")
	testing.expect_value(t, progress_sink_done(&sink), u64(100 << 20))
	testing.expect(t, seen.count >= 6, "too few progress reports")
	monotonic := true
	for i in 1 ..< seen.count {
		if seen.values[i] < seen.values[i - 1] {
			monotonic = false
		}
	}
	testing.expect(t, monotonic, "progress went backwards")
	if seen.count > 0 {
		testing.expect_value(t, seen.values[seen.count - 1], u64(100 << 20))
	}
	testing.expect_value(t, seen.total, u64(200 << 20))
}

@(test)
test_progress_cancel_and_total_clamp :: proc(t: ^testing.T) {
	rejecting := Progress_Callback{call = reject_progress_proc}
	sink := progress_sink_new(10 << 20, rejecting)
	testing.expect(t, progress_sink_add(&sink, 2 << 20) == Mux_Error.Cancelled, "expected cancel from sink add")
	testing.expect(t, is_cancelled(Mux_Error.Cancelled), "is_cancelled mismatch")
	testing.expect(t, !is_cancelled(Mux_Error.Truncated), "non-cancel reported as cancel")
	seen: Seen_Progress
	callback := Progress_Callback{ctx = &seen, call = seen_progress_proc}
	clamp_sink := progress_sink_new(0, callback)
	testing.expect(t, progress_sink_add(&clamp_sink, 100) == nil, "small add failed")
	testing.expect_value(t, seen.count, 0)
	progress_sink_set_total(&clamp_sink, 10)
	testing.expect(t, progress_sink_report(&clamp_sink) == nil, "report failed")
	testing.expect_value(t, seen.total, u64(100))
	testing.expect_value(t, seen.count, 1)
}