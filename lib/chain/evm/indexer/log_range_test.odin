package evm_indexer

import "core:testing"
import rpc "onaz:chain/evm/rpc"

@(test)
test_planner_validation_and_zero_value :: proc(t: ^testing.T) {
	p: Log_Range_Planner
	pending: [2]Range_Window
	if w, ok := planner_next_window(&p); ok || w != (Range_Window{}) {
		testing.fail_now(t, "zero-value planner must be exhausted")
	}
	config := Planner_Config{from_block = 10, to_block = 5, max_span = 10, min_span = 1}
	testing.expect_value(t, planner_init(&p, config, pending[:]), Planner_Error.Invalid_Range)
	config = Planner_Config{from_block = 0, to_block = 100, max_span = 10, min_span = 0}
	testing.expect_value(t, planner_init(&p, config, pending[:]), Planner_Error.Invalid_Span)
	config = Planner_Config{from_block = 0, to_block = 100, max_span = 5, min_span = 6}
	testing.expect_value(t, planner_init(&p, config, pending[:]), Planner_Error.Invalid_Span)
	config = Planner_Config{from_block = 0, to_block = 100, max_span = 10, min_span = 1, max_splits = 3}
	testing.expect_value(t, planner_init(&p, config, pending[:]), Planner_Error.Buffer_Too_Small)
	config.max_splits = 2
	testing.expect_value(t, planner_init(&p, config, pending[:]), Planner_Error.None)
	testing.expect_value(t, planner_complete_window(&p), Planner_Error.No_Active_Window)
	testing.expect_value(t, planner_split_window(&p), Planner_Error.No_Active_Window)
	planner_destroy(&p)
	testing.expect(t, !p.initialized)
}

@(test)
test_planner_sequential_windows_and_widening :: proc(t: ^testing.T) {
	p: Log_Range_Planner
	pending: [4]Range_Window
	config := Planner_Config{from_block = 100, to_block = 125, max_span = 10, min_span = 1}
	testing.expect_value(t, planner_init(&p, config, pending[:]), Planner_Error.None)
	w, ok := planner_next_window(&p)
	testing.expect(t, ok)
	testing.expect_value(t, w, Range_Window{100, 109})
	if _, again := planner_next_window(&p); again {
		testing.fail_now(t, "active window must be completed first")
	}
	testing.expect_value(t, planner_complete_window(&p), Planner_Error.None)
	w, ok = planner_next_window(&p)
	testing.expect(t, ok)
	testing.expect_value(t, w, Range_Window{110, 119})
	testing.expect_value(t, planner_complete_window(&p), Planner_Error.None)
	w, ok = planner_next_window(&p)
	testing.expect(t, ok)
	testing.expect_value(t, w, Range_Window{120, 125})
	testing.expect_value(t, planner_complete_window(&p), Planner_Error.None)
	if _, done := planner_next_window(&p); done {
		testing.fail_now(t, "planner must finish after last window")
	}
	testing.expect(t, p.done)
}

@(test)
test_planner_split_halves_and_restores_span :: proc(t: ^testing.T) {
	p: Log_Range_Planner
	pending: [4]Range_Window
	config := Planner_Config{from_block = 0, to_block = 31, max_span = 32, min_span = 1, max_splits = 2}
	testing.expect_value(t, planner_init(&p, config, pending[:]), Planner_Error.None)
	w, ok := planner_next_window(&p)
	testing.expect(t, ok && w == Range_Window{0, 31})
	testing.expect_value(t, planner_split_window(&p), Planner_Error.None)
	testing.expect_value(t, p.active, Range_Window{0, 15})
	testing.expect_value(t, p.effective_span, u64(16))
	testing.expect_value(t, planner_split_window(&p), Planner_Error.None)
	testing.expect_value(t, p.active, Range_Window{0, 7})
	testing.expect_value(t, planner_complete_window(&p), Planner_Error.None)
	testing.expect_value(t, p.effective_span, u64(16))
	w, ok = planner_next_window(&p)
	testing.expect(t, ok && w == Range_Window{8, 15})
	testing.expect_value(t, planner_complete_window(&p), Planner_Error.None)
	w, ok = planner_next_window(&p)
	testing.expect(t, ok && w == Range_Window{16, 31})
	testing.expect_value(t, planner_complete_window(&p), Planner_Error.None)
	if _, done := planner_next_window(&p); done {
		testing.fail_now(t, "split planner must complete")
	}
}

@(test)
test_planner_split_limits :: proc(t: ^testing.T) {
	p: Log_Range_Planner
	pending: [2]Range_Window
	config := Planner_Config{from_block = 0, to_block = 9, max_span = 10, min_span = 2, max_splits = 2}
	testing.expect_value(t, planner_init(&p, config, pending[:]), Planner_Error.None)
	_, _ = planner_next_window(&p)
	testing.expect_value(t, planner_split_window(&p), Planner_Error.None)
	testing.expect_value(t, p.active, Range_Window{0, 4})
	testing.expect_value(t, planner_split_window(&p), Planner_Error.None)
	testing.expect_value(t, p.active, Range_Window{0, 1})
	testing.expect_value(t, planner_split_window(&p), Planner_Error.Split_Limit_Reached)
	testing.expect_value(t, planner_complete_window(&p), Planner_Error.None)
	_, _ = planner_next_window(&p)
	testing.expect_value(t, p.active, Range_Window{2, 4})

	p2: Log_Range_Planner
	pending2: [5]Range_Window
	cfg2 := Planner_Config{from_block = 0, to_block = 1, max_span = 2, min_span = 2, max_splits = 5}
	testing.expect_value(t, planner_init(&p2, cfg2, pending2[:]), Planner_Error.None)
	_, _ = planner_next_window(&p2)
	testing.expect_value(t, planner_split_window(&p2), Planner_Error.Min_Span_Reached)
}

@(test)
test_planner_u64_boundaries :: proc(t: ^testing.T) {
	p: Log_Range_Planner
	pending: [2]Range_Window
	config := Planner_Config{
		from_block = max(u64) - 5,
		to_block   = max(u64),
		max_span   = 10,
		min_span   = 1,
	}
	testing.expect_value(t, planner_init(&p, config, pending[:]), Planner_Error.None)
	w, ok := planner_next_window(&p)
	testing.expect(t, ok)
	testing.expect_value(t, w, Range_Window{max(u64) - 5, max(u64)})
	testing.expect_value(t, planner_complete_window(&p), Planner_Error.None)
	if _, done := planner_next_window(&p); done {
		testing.fail_now(t, "max u64 end must terminate cleanly")
	}
	config = Planner_Config{from_block = 0, to_block = max(u64), max_span = max(u64), min_span = 1}
	testing.expect_value(t, planner_init(&p, config, pending[:]), Planner_Error.None)
	w, ok = planner_next_window(&p)
	testing.expect(t, ok)
	testing.expect_value(t, w, Range_Window{0, max(u64) - 1})
	testing.expect_value(t, planner_complete_window(&p), Planner_Error.None)
	w, ok = planner_next_window(&p)
	testing.expect(t, ok)
	testing.expect_value(t, w, Range_Window{max(u64), max(u64)})
	testing.expect_value(t, planner_complete_window(&p), Planner_Error.None)
	if _, done := planner_next_window(&p); done {
		testing.fail_now(t, "full u64 range must terminate cleanly")
	}
}

@(test)
test_planner_filter_builder :: proc(t: ^testing.T) {
	window := Range_Window{from_block = 7, to_block = 9}
	base := rpc.Log_Filter{topics = nil}
	filter := window_filter(window, base)
	from_tag, has_from := filter.from_block.?
	to_tag, has_to := filter.to_block.?
	testing.expect(t, has_from && has_to)
	from_num, from_ok := from_tag.(u64)
	to_num, to_ok := to_tag.(u64)
	testing.expect(t, from_ok && to_ok)
	testing.expect_value(t, from_num, u64(7))
	testing.expect_value(t, to_num, u64(9))
}
