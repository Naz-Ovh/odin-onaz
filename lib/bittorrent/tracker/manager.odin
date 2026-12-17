package tracker

// Tracker manager (BEP 12 tiers): a pure state machine over the HTTP
// and UDP announce/scrape procs in this package. The manager does no
// I/O, threading or sleeping: the caller asks for the next action at
// its own clock (seconds, monotonic), performs the announce with
// http_announce/udp_announce, and reports the result with
// tracker_manager_on_success / tracker_manager_on_failure.
//
// Semantics: tiers are shuffled once at init; trackers are tried in
// tier order until one answers, and the winner is promoted to the front
// of its tier. Success schedules the next announce at
// max(interval, min interval) (next_announce_secs). Failure schedules a
// bounded exponential backoff with jitter, never before any retained
// min interval. Each tracker's first announce carries Started until it
// succeeds; after tracker_manager_mark_completed the next successful
// Announce carries Completed exactly once; tracker_manager_shutdown
// queues a Stopped announce per contacted tracker, best effort.

import "core:mem"
import "core:strings"

MANAGER_MAX_TRACKERS :: 200
MANAGER_DEFAULT_INTERVAL_SECS :: 1800
TRACKER_RETRY_BASE_SECS :: 60
TRACKER_RETRY_CAP_SECS :: 3600

Tracker_Manager_Action_Kind :: enum {
	None,
	Announce,
	Stopped,
}

// Tracker_Manager_Action is one announce the caller should perform now.
// url and tracker_id are borrowed from the manager (valid until the
// result is reported or the manager is destroyed).
Tracker_Manager_Action :: struct {
	kind:         Tracker_Manager_Action_Kind,
	tracker_index: int,
	tier:         int,
	url:          string,
	event:        Announce_Event,
	tracker_id:   []u8,
}

tracker_state :: struct {
	url:             string,
	tier:            int,
	failures:        u32,
	next_due:        u64,
	pending_started: bool,
	last_attempt:    u64,
	has_attempt:     bool,
	has_success:     bool,
	min_interval:    u64,
	interval:        u64,
	contacted:       bool,
	completed_sent:  bool,
	stopped_done:    bool,
	tracker_id:      []u8,
}

// Tracker_Manager is the tier state machine. The zero value is valid
// and inert; build a live one with tracker_manager_init.
Tracker_Manager :: struct {
	allocator:           mem.Allocator,
	trackers:            []tracker_state,
	tier_order:          [][]int,
	rng_state:           u64,
	in_flight:           int,
	in_flight_kind:      Tracker_Manager_Action_Kind,
	in_flight_event:     Announce_Event,
	completed_pending:   bool,
	completed_sent_any:  bool,
	stopping:            bool,
	stop_queue:          []int,
	stop_index:          int,
	last_success_tracker: int,
	initialized:         bool,
}

manager_rng_next :: proc(m: ^Tracker_Manager) -> u64 {
	// splitmix64, the same no-dependency generator as random_word.
	m.rng_state += 0x9e37_79b9_7f4a_7c15
	z := m.rng_state
	z = (z ~ (z >> 30)) * 0xbf58_476d_1ce4_e5b9
	z = (z ~ (z >> 27)) * 0x94d0_49bb_1331_11eb
	return z ~ (z >> 31)
}

add_sat_secs :: proc "contextless" (a, b: u64) -> u64 {
	if b > max(u64) - a {
		return max(u64)
	}
	return a + b
}

// tracker_manager_backoff_secs is the failure delay for the n-th
// consecutive failure (1-based) with the given jitter seed: 60s doubled
// per failure, plus up to 59s of jitter, capped at 3600s total. Zero
// failures have no delay.
tracker_manager_backoff_secs :: proc(failure_count: u32, jitter_seed: u64) -> u64 {
	if failure_count == 0 {
		return 0
	}
	base := u64(TRACKER_RETRY_BASE_SECS)
	for i: u32 = 1; i < failure_count && base < TRACKER_RETRY_CAP_SECS; i += 1 {
		base *= 2
		if base > TRACKER_RETRY_CAP_SECS {
			base = TRACKER_RETRY_CAP_SECS
		}
	}
	total := base + jitter_seed % 60
	if total > TRACKER_RETRY_CAP_SECS {
		total = TRACKER_RETRY_CAP_SECS
	}
	return total
}

manager_valid_url :: proc(url: string) -> bool {
	if len(url) == 0 || len(url) > MAX_TEXT {
		return false
	}
	return has_manager_scheme(url, "http://") || has_manager_scheme(url, "https://") || has_manager_scheme(url, "udp://")
}

has_manager_scheme :: proc(url: string, scheme: string) -> bool {
	if len(url) < len(scheme) {
		return false
	}
	return eq_ignore_case_tracker(url[:len(scheme)], scheme)
}

manager_free_partial :: proc(states: [dynamic]tracker_state, orders: [dynamic][]int, order: [dynamic]int, allocator: mem.Allocator) {
	for st in states {
		if len(st.url) > 0 {
			delete(st.url, allocator)
		}
	}
	delete(states)
	delete(order)
	for o in orders {
		if len(o) > 0 {
			delete(o, allocator)
		}
	}
	delete(orders)
}

// manager_append_url clones url into states unless it is a duplicate or
// over the cap. Returns (-1, false) for skip, (-1, true) for OOM.
manager_append_url :: proc(states: ^[dynamic]tracker_state, url: string, tier: int, allocator: mem.Allocator) -> (int, bool) {
	for st in states^ {
		if st.url == url {
			return -1, false
		}
	}
	if len(states^) >= MANAGER_MAX_TRACKERS {
		return -1, false
	}
	cloned, cerr := strings.clone(url, allocator)
	if cerr != nil {
		return -1, true
	}
	idx := len(states^)
	_, aerr := append(states, tracker_state{url = cloned, tier = tier, pending_started = true})
	if aerr != nil {
		delete(cloned, allocator)
		return -1, true
	}
	return idx, false
}

// tracker_manager_init clones and cleans the tiers (trimmed, non-empty,
// http/https/udp urls, deduplicated across the whole manager), shuffles
// each tier once with seed, and returns the state machine.
@(require_results)
tracker_manager_init :: proc(tiers: [][]string, seed: u64, allocator := context.allocator) -> (Tracker_Manager, Tracker_Error) {
	m: Tracker_Manager
	m.allocator = allocator
	m.in_flight = -1
	m.last_success_tracker = -1
	m.initialized = true
	m.rng_state = seed
	states := make([dynamic]tracker_state, allocator)
	orders := make([dynamic][]int, allocator)
	for tier in tiers {
		order := make([dynamic]int, allocator)
		failed := false
		for raw_url in tier {
			url := strings.trim_space(raw_url)
			if url == "" || !manager_valid_url(url) {
				continue
			}
			idx, oom := manager_append_url(&states, url, len(orders), allocator)
			if oom {
				failed = true
				break
			}
			if idx >= 0 {
				if _, aerr := append(&order, idx); aerr != nil {
					failed = true
					break
				}
			}
		}
		if failed {
			manager_free_partial(states, orders, order, allocator)
			return {}, out_of_memory_error()
		}
		if len(order) > 0 {
			if _, aerr := append(&orders, order[:]); aerr != nil {
				manager_free_partial(states, orders, order, allocator)
				return {}, out_of_memory_error()
			}
		} else {
			delete(order)
		}
	}
	if len(states) == 0 {
		manager_free_partial(states, orders, make([dynamic]int, allocator), allocator)
		return {}, invalid_error("no usable trackers")
	}
	m.trackers = states[:]
	m.tier_order = orders[:]
	// Fix tier indices now that empty tiers are dropped, then shuffle
	// each tier exactly once.
	for tier_idx in 0 ..< len(m.tier_order) {
		for idx in m.tier_order[tier_idx] {
			m.trackers[idx].tier = tier_idx
		}
		manager_shuffle_tier(&m, tier_idx)
	}
	return m, Tracker_Error{}
}
manager_shuffle_tier :: proc(m: ^Tracker_Manager, tier: int) {
	order := m.tier_order[tier]
	for i := len(order) - 1; i > 0; i -= 1 {
		j := int(manager_rng_next(m) % u64(i + 1))
		tmp := order[i]
		order[i] = order[j]
		order[j] = tmp
	}
}

// tracker_manager_destroy frees everything init allocated. Safe on the
// zero value.
tracker_manager_destroy :: proc(m: ^Tracker_Manager, allocator := context.allocator) {
	if m == nil {
		return
	}
	alloc := allocator
	if m.initialized {
		alloc = m.allocator
	}
	for st in m.trackers {
		if len(st.url) > 0 {
			delete(st.url, alloc)
		}
		if len(st.tracker_id) > 0 {
			delete(st.tracker_id, alloc)
		}
	}
	if len(m.trackers) > 0 {
		delete(m.trackers, alloc)
	}
	for order in m.tier_order {
		if len(order) > 0 {
			delete(order, alloc)
		}
	}
	if len(m.tier_order) > 0 {
		delete(m.tier_order, alloc)
	}
	if len(m.stop_queue) > 0 {
		delete(m.stop_queue, alloc)
	}
	m^ = Tracker_Manager{}
	m.in_flight = -1
	m.last_success_tracker = -1
}

manager_none_action :: proc "contextless" () -> Tracker_Manager_Action {
	return Tracker_Manager_Action{kind = .None, tracker_index = -1, tier = -1}
}

manager_issue :: proc(m: ^Tracker_Manager, index: int, kind: Tracker_Manager_Action_Kind, event: Announce_Event, now: u64) -> Tracker_Manager_Action {
	st := &m.trackers[index]
	st.contacted = true
	st.last_attempt = now
	st.has_attempt = true
	m.in_flight = index
	m.in_flight_kind = kind
	m.in_flight_event = event
	return Tracker_Manager_Action{
		kind = kind,
		tracker_index = index,
		tier = st.tier,
		url = st.url,
		event = event,
		tracker_id = st.tracker_id,
	}
}

manager_current_action :: proc(m: ^Tracker_Manager) -> Tracker_Manager_Action {
	idx := m.in_flight
	st := m.trackers[idx]
	return Tracker_Manager_Action{
		kind = m.in_flight_kind,
		tracker_index = idx,
		tier = st.tier,
		url = st.url,
		event = m.in_flight_event,
		tracker_id = st.tracker_id,
	}
}

// tracker_manager_next_action returns the announce due at now_secs, or
// a None action. Calling it again before reporting a result returns the
// same in-flight action.
tracker_manager_next_action :: proc(m: ^Tracker_Manager, now_secs: u64) -> Tracker_Manager_Action {
	if m == nil || len(m.trackers) == 0 {
		return manager_none_action()
	}
	if m.in_flight >= 0 && m.in_flight < len(m.trackers) {
		return manager_current_action(m)
	}
	m.in_flight = -1
	if m.stopping {
		return manager_next_stopped(m, now_secs)
	}
	if m.completed_pending && !m.completed_sent_any && m.last_success_tracker >= 0 {
		idx := m.last_success_tracker
		if !m.trackers[idx].stopped_done {
			return manager_issue(m, idx, .Announce, .Completed, now_secs)
		}
	}
	for tier in 0 ..< len(m.tier_order) {
		for idx in m.tier_order[tier] {
			st := m.trackers[idx]
			if st.stopped_done || st.next_due > now_secs {
				continue
			}
			event := Announce_Event.None
			if st.pending_started {
				event = .Started
			}
			return manager_issue(m, idx, .Announce, event, now_secs)
		}
	}
	return manager_none_action()
}

manager_next_stopped :: proc(m: ^Tracker_Manager, now_secs: u64) -> Tracker_Manager_Action {
	for m.stop_index < len(m.stop_queue) {
		idx := m.stop_queue[m.stop_index]
		if m.trackers[idx].stopped_done {
			m.stop_index += 1
			continue
		}
		return manager_issue(m, idx, .Stopped, .Stopped, now_secs)
	}
	return manager_none_action()
}

manager_promote :: proc(m: ^Tracker_Manager, index: int) {
	tier := m.trackers[index].tier
	if tier < 0 || tier >= len(m.tier_order) {
		return
	}
	order := m.tier_order[tier]
	pos := -1
	for i in 0 ..< len(order) {
		if order[i] == index {
			pos = i
			break
		}
	}
	if pos <= 0 {
		return
	}
	copy(order[1:pos + 1], order[0:pos])
	order[0] = index
}

// tracker_manager_on_success consumes the in-flight action after a
// successful announce at now_secs. resp stays owned by the caller; its
// tracker id is cloned when present.
tracker_manager_on_success :: proc(m: ^Tracker_Manager, resp: Announce_Response, now_secs: u64) {
	if m == nil || m.in_flight < 0 || m.in_flight >= len(m.trackers) {
		return
	}
	idx := m.in_flight
	kind := m.in_flight_kind
	event := m.in_flight_event
	m.in_flight = -1
	st := &m.trackers[idx]
	if kind == .Stopped {
		st.stopped_done = true
		if m.stop_index < len(m.stop_queue) && m.stop_queue[m.stop_index] == idx {
			m.stop_index += 1
		}
		return
	}
	manager_promote(m, idx)
	st.failures = 0
	st.has_success = true
	m.last_success_tracker = idx
	if min_secs, has_min := resp.min_interval.(u64); has_min {
		st.min_interval = min_secs
	}
	effective := next_announce_secs(resp)
	if st.min_interval > effective {
		effective = st.min_interval
	}
	if effective == 0 {
		effective = MANAGER_DEFAULT_INTERVAL_SECS
	}
	st.interval = effective
	st.next_due = add_sat_secs(now_secs, effective)
	if event == .Started {
		st.pending_started = false
	}
	if event == .Completed {
		m.completed_pending = false
		m.completed_sent_any = true
		st.completed_sent = true
	}
	if len(resp.tracker_id) > 0 {
		cloned := make([]u8, len(resp.tracker_id), m.allocator)
		copy(cloned, resp.tracker_id)
		if len(st.tracker_id) > 0 {
			delete(st.tracker_id, m.allocator)
		}
		st.tracker_id = cloned
	}
}

// tracker_manager_on_failure consumes the in-flight action after a
// failed announce at now_secs and schedules the backoff retry. A failed
// Stopped is dropped (shutdown is best effort).
tracker_manager_on_failure :: proc(m: ^Tracker_Manager, now_secs: u64) {
	if m == nil || m.in_flight < 0 || m.in_flight >= len(m.trackers) {
		return
	}
	idx := m.in_flight
	kind := m.in_flight_kind
	m.in_flight = -1
	st := &m.trackers[idx]
	if kind == .Stopped {
		st.stopped_done = true
		if m.stop_index < len(m.stop_queue) && m.stop_queue[m.stop_index] == idx {
			m.stop_index += 1
		}
		return
	}
	st.failures += 1
	delay := tracker_manager_backoff_secs(st.failures, manager_rng_next(m))
	due := add_sat_secs(now_secs, delay)
	if st.min_interval > 0 && st.has_attempt {
		min_due := add_sat_secs(st.last_attempt, st.min_interval)
		if min_due > due {
			due = min_due
		}
	}
	st.next_due = due
}

// tracker_manager_next_due is the earliest scheduled announce time, for
// caller-side timers. False when nothing is scheduled.
tracker_manager_next_due :: proc(m: ^Tracker_Manager) -> (u64, bool) {
	if m == nil || len(m.trackers) == 0 {
		return 0, false
	}
	best: u64
	found := false
	for st in m.trackers {
		if st.stopped_done {
			continue
		}
		if !found || st.next_due < best {
			best = st.next_due
			found = true
		}
	}
	return best, found
}

// tracker_manager_mark_completed queues the one Completed announce. It
// is sent urgently to the last successful tracker once one exists, and
// never repeated after it succeeds.
tracker_manager_mark_completed :: proc(m: ^Tracker_Manager) {
	if m == nil || m.completed_sent_any || m.stopping {
		return
	}
	m.completed_pending = true
}

// tracker_manager_shutdown switches to Stopped announces, one per
// contacted tracker in tier order, then no further actions. Any
// in-flight announce is abandoned (its later result report is ignored).
tracker_manager_shutdown :: proc(m: ^Tracker_Manager) {
	if m == nil || len(m.trackers) == 0 || m.stopping {
		return
	}
	m.stopping = true
	m.in_flight = -1
	queue := make([dynamic]int, m.allocator)
	for tier in 0 ..< len(m.tier_order) {
		for idx in m.tier_order[tier] {
			if m.trackers[idx].contacted && !m.trackers[idx].stopped_done {
				if _, aerr := append(&queue, idx); aerr != nil {
					break
				}
			}
		}
	}
	m.stop_queue = queue[:]
	m.stop_index = 0
}