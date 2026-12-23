package evm_indexer

import rpc "onaz:chain/evm/rpc"

// Range_Window is an inclusive block range for one eth_getLogs request.
Range_Window :: struct {
	from_block: u64,
	to_block:   u64,
}

// Planner_Config bounds how a historical block range is split into requests.
// max_span and min_span are inclusive block counts; min_span must be >= 1.
Planner_Config :: struct {
	from_block: u64,
	to_block:   u64,
	max_span:   u64,
	min_span:   u64,
	max_splits: u32,
}

// Planner_Error reports validation and state-machine failures.
Planner_Error :: enum {
	None,
	Invalid_Range,
	Invalid_Span,
	Buffer_Too_Small,
	No_Active_Window,
	Min_Span_Reached,
	Split_Limit_Reached,
}

// Log_Range_Planner is a zero-allocation bounded eth_getLogs range planner.
// All backing storage for pending splits is borrowed from the caller.
Log_Range_Planner :: struct {
	range_from:     u64,
	range_to:       u64,
	cursor_block:   u64,
	has_cursor:     bool,
	max_span:       u64,
	min_span:       u64,
	effective_span: u64,
	max_splits:     u32,
	split_count:    u32,
	pending:        []Range_Window,
	pending_count:  int,
	active:         Range_Window,
	has_active:     bool,
	done:           bool,
	initialized:    bool,
}

// planner_window_len returns the inclusive block count, saturating at max(u64).
@(private)
planner_window_len :: proc(window: Range_Window) -> u64 {
	if window.to_block < window.from_block {
		return 0
	}
	diff := window.to_block - window.from_block
	if diff == max(u64) {
		return max(u64)
	}
	return diff + 1
}

// planner_range_valid checks an inclusive range without overflowing.
@(private)
planner_range_valid :: proc(from_block, to_block: u64) -> bool {
	return from_block <= to_block
}

// planner_init validates config and arms the planner. pending must hold at
// least max_splits windows; no memory is allocated by the planner.
@(require_results)
planner_init :: proc(planner: ^Log_Range_Planner, config: Planner_Config, pending: []Range_Window) -> Planner_Error {
	if planner == nil {
		return .Invalid_Range
	}
	planner^ = {}
	if !planner_range_valid(config.from_block, config.to_block) {
		return .Invalid_Range
	}
	if config.max_span == 0 || config.min_span == 0 || config.min_span > config.max_span {
		return .Invalid_Span
	}
	if u64(config.max_splits) > u64(max(int)) || len(pending) < int(config.max_splits) {
		return .Buffer_Too_Small
	}
	planner.range_from = config.from_block
	planner.range_to = config.to_block
	planner.cursor_block = config.from_block
	planner.has_cursor = true
	planner.max_span = config.max_span
	planner.min_span = config.min_span
	planner.effective_span = config.max_span
	planner.max_splits = config.max_splits
	planner.pending = pending
	planner.initialized = true
	return .None
}

// planner_next_window returns the next inclusive window to query, or false
// when the range is exhausted. It never allocates.
@(require_results)
planner_next_window :: proc(planner: ^Log_Range_Planner) -> (window: Range_Window, ok: bool) {
	if planner == nil || !planner.initialized || planner.done || planner.has_active {
		return {}, false
	}
	if planner.pending_count > 0 {
		planner.pending_count -= 1
		planner.active = planner.pending[planner.pending_count]
		planner.has_active = true
		return planner.active, true
	}
	if !planner.has_cursor {
		planner.done = true
		return {}, false
	}
	available := planner.range_to - planner.cursor_block
	remaining := max(u64)
	if available != max(u64) {
		remaining = available + 1
	}
	span := min(planner.effective_span, remaining)
	end_offset := span - 1
	if end_offset > available {
		end_offset = available
	}
	planner.active = Range_Window{
		from_block = planner.cursor_block,
		to_block   = planner.cursor_block + end_offset,
	}
	planner.has_active = true
	return planner.active, true
}

// planner_widen_span doubles the effective span safely toward max_span.
@(private)
planner_widen_span :: proc(planner: ^Log_Range_Planner) {
	if planner.effective_span >= planner.max_span {
		planner.effective_span = planner.max_span
		return
	}
	if planner.effective_span > planner.max_span / 2 {
		planner.effective_span = planner.max_span
		return
	}
	planner.effective_span = min(planner.max_span, planner.effective_span * 2)
}

// planner_complete_window retires the active window, advances the range
// cursor, and optionally widens the effective span back toward max_span.
@(require_results)
planner_complete_window :: proc(planner: ^Log_Range_Planner, widen := true) -> Planner_Error {
	if planner == nil || !planner.initialized || !planner.has_active {
		return .No_Active_Window
	}
	if planner.active.to_block >= planner.range_to || planner.active.to_block == max(u64) {
		planner.has_cursor = false
	} else {
		planner.cursor_block = planner.active.to_block + 1
		planner.has_cursor = planner.cursor_block <= planner.range_to
	}
	planner.active = {}
	planner.has_active = false
	if widen {
		planner_widen_span(planner)
	}
	return .None
}

// planner_split_window halves the active window after a provider range or
// limit error, keeping the lower half active and stacking the upper half.
@(require_results)
planner_split_window :: proc(planner: ^Log_Range_Planner) -> Planner_Error {
	if planner == nil || !planner.initialized || !planner.has_active {
		return .No_Active_Window
	}
	if planner.split_count >= planner.max_splits {
		return .Split_Limit_Reached
	}
	length := planner_window_len(planner.active)
	if planner.min_span > max(u64) / 2 || length < planner.min_span * 2 {
		return .Min_Span_Reached
	}
	if planner.pending_count >= len(planner.pending) {
		return .Buffer_Too_Small
	}
	lower_len := length / 2
	lower_end := planner.active.from_block + (lower_len - 1)
	upper := Range_Window{
		from_block = lower_end + 1,
		to_block   = planner.active.to_block,
	}
	planner.pending[planner.pending_count] = upper
	planner.pending_count += 1
	planner.active = Range_Window{
		from_block = planner.active.from_block,
		to_block   = lower_end,
	}
	planner.split_count += 1
	planner.effective_span = min(planner.effective_span, lower_len)
	return .None
}

// planner_destroy resets the planner; backing slices remain caller-owned.
planner_destroy :: proc(planner: ^Log_Range_Planner) {
	if planner == nil {
		return
	}
	planner^ = {}
}

// window_filter copies base and points its inclusive block range at window.
@(require_results)
window_filter :: proc(window: Range_Window, base: rpc.Log_Filter = {}) -> rpc.Log_Filter {
	out := base
	out.from_block = rpc.Block_Tag(window.from_block)
	out.to_block = rpc.Block_Tag(window.to_block)
	return out
}
