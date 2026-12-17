// Sans-I/O lock-free per-loop connection pool with generations and FIFO waiters.
package postgres

// Pool constants bound the fixed arrays; no heap allocation happens on checkout.
POOL_MAX_SLOTS   :: 64
POOL_MAX_WAITERS :: 64

// Pool_Config follows PgBouncer defaults plus max-lifetime jitter.
Pool_Config :: struct {
	max_size:            int,
	min_size:            int,
	reserve_size:        int,
	reserve_timeout_ms:  i64,
	check_delay_ms:      i64,
	max_lifetime_ms:     i64,
	idle_timeout_ms:     i64,
	wait_timeout_ms:     i64,
	connect_timeout_ms:  i64,
	lifetime_jitter_pct: int,
	jitter_seed:         u64,
}

// DEFAULT_POOL_CONFIG is the PgBouncer-compatible default configuration.
DEFAULT_POOL_CONFIG :: Pool_Config{
	max_size = 20,
	min_size = 0,
	reserve_size = 0,
	reserve_timeout_ms = 5_000,
	check_delay_ms = 30_000,
	max_lifetime_ms = 3_600_000,
	idle_timeout_ms = 600_000,
	wait_timeout_ms = 120_000,
	connect_timeout_ms = 15_000,
	lifetime_jitter_pct = 25,
	jitter_seed = 0x9E3779B97F4A7C15,
}

// Pool_Handle is a generational slot handle; stale handles are rejected.
Pool_Handle :: distinct u64

// Pool_Waiter is a generational FIFO waiter token.
Pool_Waiter :: distinct u64

// Pool_Action tells the caller what pool_acquire granted.
Pool_Action :: enum u8 {
	Acquired,
	Connect,
	Wait,
}

// Pool_Acquire_Result is the outcome of pool_acquire.
Pool_Acquire_Result :: struct {
	action:     Pool_Action,
	handle:     Pool_Handle,
	waiter:     Pool_Waiter,
	connection: rawptr,
	need_check: bool,
}

// Pool_Eviction reports a connection evicted by pool_sweep.
Pool_Eviction :: struct {
	handle:     Pool_Handle,
	connection: rawptr,
}

// Pool_Stats is a point-in-time pool snapshot.
Pool_Stats :: struct {
	max_size:    int,
	total:       int,
	idle:        int,
	checked_out: int,
	connecting:  int,
	waiting:     int,
}

@(private)
Pool_Slot_State :: enum u8 {
	Free,
	Connecting,
	Idle,
	Checked_Out,
}

@(private)
Pool_Slot :: struct {
	generation:  u32,
	state:       Pool_Slot_State,
	connection:  rawptr,
	created_ms:  i64,
	deadline_ms: i64,
	last_used_ms: i64,
}

@(private)
Pool_Waiter_Slot :: struct {
	generation: u32,
	active:     bool,
	started_ms: i64,
	next:       int,
}

// Pool is a fixed-array LIFO pool; copy is forbidden, zero init plus pool_init.
Pool :: struct {
	config:       Pool_Config,
	slots:        [POOL_MAX_SLOTS]Pool_Slot,
	idle_stack:   [POOL_MAX_SLOTS]int,
	idle_len:     int,
	waiters:      [POOL_MAX_WAITERS]Pool_Waiter_Slot,
	waiter_head:  int,
	waiter_tail:  int,
	waiter_count: int,
	rng:          u64,
	evicted:      [POOL_MAX_SLOTS]Pool_Eviction,
	evicted_count: int,
}

// pool_init validates cfg and resets the fixed pool state.
@(require_results)
pool_init :: proc(p: ^Pool, config := DEFAULT_POOL_CONFIG) -> Error {
	if p == nil {
		return .Invalid_Argument
	}
	if config.max_size <= 0 || config.max_size > POOL_MAX_SLOTS ||
	   config.min_size < 0 || config.min_size > config.max_size ||
	   config.reserve_size < 0 || config.max_size + config.reserve_size > POOL_MAX_SLOTS ||
	   config.reserve_timeout_ms < 0 || config.check_delay_ms < 0 ||
	   config.max_lifetime_ms < 0 || config.idle_timeout_ms < 0 ||
	   config.wait_timeout_ms < 0 || config.connect_timeout_ms < 0 ||
	   config.lifetime_jitter_pct < 0 || config.lifetime_jitter_pct > 100 {
		return .Invalid_Argument
	}
	p^ = {}
	p.config = config
	if p.config.jitter_seed == 0 {
		p.config.jitter_seed = 0x9E3779B97F4A7C15
	}
	p.rng = p.config.jitter_seed
	p.waiter_head = -1
	p.waiter_tail = -1
	return .None
}

// pool_destroy frees every slot and returns borrowed eviction records to close.
pool_destroy :: proc(p: ^Pool) -> []Pool_Eviction {
	if p == nil {
		return nil
	}
	p.evicted_count = 0
	for i in 0 ..< POOL_MAX_SLOTS {
		slot := &p.slots[i]
		if slot.state != .Free && p.evicted_count < len(p.evicted) {
			p.evicted[p.evicted_count] = Pool_Eviction{
				handle = _pool_handle(i, slot.generation),
				connection = slot.connection,
			}
			p.evicted_count += 1
		}
		slot.state = .Free
		slot.connection = nil
	}
	p.idle_len = 0
	for i in 0 ..< POOL_MAX_WAITERS {
		p.waiters[i].active = false
		p.waiters[i].next = -1
	}
	p.waiter_head = -1
	p.waiter_tail = -1
	p.waiter_count = 0
	return p.evicted[:p.evicted_count]
}

// pool_acquire checks out an idle connection, reserves a new slot, or queues a waiter.
@(require_results)
pool_acquire :: proc(
	p: ^Pool,
	now_ms: i64,
	waiter := Pool_Waiter(0),
) -> (res: Pool_Acquire_Result, err: Error) {
	if p == nil {
		return {}, .Invalid_Argument
	}
	if waiter != 0 {
		return _pool_acquire_waiter(p, now_ms, waiter)
	}
	if p.waiter_count > 0 {
		return _pool_new_waiter(p, now_ms)
	}
	if w, ok := _pool_idle_pop(p, now_ms); ok {
		res.action = .Acquired
		res.handle = w.handle
		res.connection = w.connection
		res.need_check = w.need_check
		return res, .None
	}
	if _pool_live_count(p) < p.config.max_size {
		return _pool_alloc_connecting(p, now_ms)
	}
	return _pool_new_waiter(p, now_ms)
}

// pool_attach marks a Connecting slot as checked out by the caller.
@(require_results)
pool_attach :: proc(p: ^Pool, handle: Pool_Handle, connection: rawptr, now_ms: i64) -> Error {
	if p == nil {
		return .Invalid_Argument
	}
	idx, slot, ok := _pool_lookup(p, handle, .Connecting)
	if !ok {
		return .Pool_Invalid_Handle
	}
	_ = idx
	slot.connection = connection
	slot.state = .Checked_Out
	slot.last_used_ms = now_ms
	return .None
}

// pool_release returns a checked-out slot to the LIFO idle stack; returns an evicted connection.
@(require_results)
pool_release :: proc(p: ^Pool, handle: Pool_Handle, now_ms: i64) -> (evicted: rawptr, err: Error) {
	if p == nil {
		return nil, .Invalid_Argument
	}
	idx, slot, ok := _pool_lookup(p, handle, .Checked_Out)
	if !ok {
		return nil, .Pool_Invalid_Handle
	}
	if slot.deadline_ms > 0 && now_ms >= slot.deadline_ms {
		conn := slot.connection
		slot.state = .Free
		slot.connection = nil
		return conn, .None
	}
	slot.last_used_ms = now_ms
	slot.state = .Idle
	if p.idle_len < len(p.idle_stack) {
		p.idle_stack[p.idle_len] = idx
		p.idle_len += 1
	}
	return nil, .None
}

// pool_discard invalidates a handle and returns its connection to close.
@(require_results)
pool_discard :: proc(p: ^Pool, handle: Pool_Handle) -> (connection: rawptr, err: Error) {
	if p == nil {
		return nil, .Invalid_Argument
	}
	idx, slot, ok := _pool_lookup_any(p, handle)
	if !ok {
		return nil, .Pool_Invalid_Handle
	}
	_pool_idle_remove(p, idx)
	conn := slot.connection
	slot.connection = nil
	slot.state = .Free
	return conn, .None
}

// pool_sweep evicts idle connections past lifetime or idle timeout, respecting min_size.
pool_sweep :: proc(p: ^Pool, now_ms: i64) -> []Pool_Eviction {
	if p == nil {
		return nil
	}
	p.evicted_count = 0
	live := _pool_live_count(p)
	new_len := 0
	for i in 0 ..< p.idle_len {
		idx := p.idle_stack[i]
		if idx < 0 || idx >= POOL_MAX_SLOTS {
			continue
		}
		slot := &p.slots[idx]
		if slot.state != .Idle {
			continue
		}
		expired := false
		if slot.deadline_ms > 0 && now_ms >= slot.deadline_ms {
			expired = true
		} else if p.config.idle_timeout_ms > 0 &&
		          now_ms - slot.last_used_ms >= p.config.idle_timeout_ms &&
		          live > p.config.min_size {
			expired = true
		}
		if expired && p.evicted_count < len(p.evicted) {
			p.evicted[p.evicted_count] = Pool_Eviction{
				handle = _pool_handle(idx, slot.generation),
				connection = slot.connection,
			}
			p.evicted_count += 1
			slot.state = .Free
			slot.connection = nil
			live -= 1
			continue
		}
		p.idle_stack[new_len] = idx
		new_len += 1
	}
	p.idle_len = new_len
	return p.evicted[:p.evicted_count]
}

// pool_stats reports slot and waiter counts.
@(require_results)
pool_stats :: proc(p: ^Pool) -> Pool_Stats {
	stats: Pool_Stats
	if p == nil {
		return stats
	}
	stats.max_size = p.config.max_size
	stats.waiting = p.waiter_count
	for i in 0 ..< POOL_MAX_SLOTS {
		switch p.slots[i].state {
		case .Free:
		case .Connecting:
			stats.total += 1
			stats.connecting += 1
		case .Idle:
			stats.total += 1
			stats.idle += 1
		case .Checked_Out:
			stats.total += 1
			stats.checked_out += 1
		}
	}
	return stats
}

// --- internal ---

@(private)
_pool_handle :: proc(idx: int, gen: u32) -> Pool_Handle {
	return Pool_Handle(u64(gen) << 32 | u64(u32(idx)))
}

@(private)
_pool_index :: proc(h: Pool_Handle) -> int {
	return int(u32(u64(h)))
}

@(private)
_pool_gen :: proc(h: Pool_Handle) -> u32 {
	return u32(u64(h) >> 32)
}

@(private)
_pool_waiter_handle :: proc(idx: int, gen: u32) -> Pool_Waiter {
	return Pool_Waiter(u64(gen) << 32 | u64(u32(idx)))
}

@(private)
_pool_lookup :: proc(p: ^Pool, handle: Pool_Handle, want: Pool_Slot_State) -> (int, ^Pool_Slot, bool) {
	idx := _pool_index(handle)
	if idx < 0 || idx >= POOL_MAX_SLOTS || u64(handle) == 0 {
		return 0, nil, false
	}
	slot := &p.slots[idx]
	if slot.state != want || slot.generation != _pool_gen(handle) {
		return 0, nil, false
	}
	return idx, slot, true
}

@(private)
_pool_lookup_any :: proc(p: ^Pool, handle: Pool_Handle) -> (int, ^Pool_Slot, bool) {
	idx := _pool_index(handle)
	if idx < 0 || idx >= POOL_MAX_SLOTS || u64(handle) == 0 {
		return 0, nil, false
	}
	slot := &p.slots[idx]
	if slot.state == .Free || slot.generation != _pool_gen(handle) {
		return 0, nil, false
	}
	return idx, slot, true
}

@(private)
_pool_live_count :: proc(p: ^Pool) -> int {
	n := 0
	for i in 0 ..< POOL_MAX_SLOTS {
		if p.slots[i].state != .Free {
			n += 1
		}
	}
	return n
}

@(private)
_pool_idle_remove :: proc(p: ^Pool, idx: int) {
	for i in 0 ..< p.idle_len {
		if p.idle_stack[i] == idx {
			for j in i ..< p.idle_len - 1 {
				p.idle_stack[j] = p.idle_stack[j + 1]
			}
			p.idle_len -= 1
			return
		}
	}
}

@(private)
_pool_idle_pop :: proc(p: ^Pool, now_ms: i64) -> (res: Pool_Acquire_Result, ok: bool) {
	for p.idle_len > 0 {
		p.idle_len -= 1
		idx := p.idle_stack[p.idle_len]
		if idx < 0 || idx >= POOL_MAX_SLOTS {
			continue
		}
		slot := &p.slots[idx]
		if slot.state != .Idle {
			continue
		}
		need_check := p.config.check_delay_ms <= 0 ||
			(now_ms - slot.last_used_ms >= p.config.check_delay_ms)
		slot.generation += 1
		if slot.generation == 0 {
			slot.generation = 1
		}
		slot.state = .Checked_Out
		slot.last_used_ms = now_ms
		return Pool_Acquire_Result{
			action = .Acquired,
			handle = _pool_handle(idx, slot.generation),
			connection = slot.connection,
			need_check = need_check,
		}, true
	}
	return {}, false
}

@(private)
_pool_next_rand :: proc(p: ^Pool) -> u64 {
	x := p.rng
	x ~= x >> 12
	x ~= x << 25
	x ~= x >> 27
	p.rng = x
	return x * 2685821657736338717
}

@(private)
_pool_deadline :: proc(p: ^Pool, created_ms: i64) -> i64 {
	base := p.config.max_lifetime_ms
	if base <= 0 {
		return 0
	}
	jitter := i64(0)
	if p.config.lifetime_jitter_pct > 0 {
		span := base * i64(p.config.lifetime_jitter_pct) / 100
		jitter = i64(_pool_next_rand(p) % u64(span + 1))
	}
	if base > max(i64) - jitter - created_ms {
		return max(i64)
	}
	return created_ms + base + jitter
}

@(private)
_pool_alloc_connecting :: proc(p: ^Pool, now_ms: i64) -> (res: Pool_Acquire_Result, err: Error) {
	for i in 0 ..< POOL_MAX_SLOTS {
		slot := &p.slots[i]
		if slot.state != .Free {
			continue
		}
		slot.generation += 1
		if slot.generation == 0 {
			slot.generation = 1
		}
		slot.state = .Connecting
		slot.connection = nil
		slot.created_ms = now_ms
		slot.deadline_ms = _pool_deadline(p, now_ms)
		slot.last_used_ms = now_ms
		res.action = .Connect
		res.handle = _pool_handle(i, slot.generation)
		return res, .None
	}
	return {}, .Pool_Full
}

@(private)
_pool_new_waiter :: proc(p: ^Pool, now_ms: i64) -> (res: Pool_Acquire_Result, err: Error) {
	free_idx := -1
	for i in 0 ..< POOL_MAX_WAITERS {
		if !p.waiters[i].active {
			free_idx = i
			break
		}
	}
	if free_idx < 0 {
		return {}, .Pool_Full
	}
	w := &p.waiters[free_idx]
	w.generation += 1
	if w.generation == 0 {
		w.generation = 1
	}
	w.active = true
	w.started_ms = now_ms
	w.next = -1
	if p.waiter_tail >= 0 {
		p.waiters[p.waiter_tail].next = free_idx
	} else {
		p.waiter_head = free_idx
	}
	p.waiter_tail = free_idx
	p.waiter_count += 1
	res.action = .Wait
	res.waiter = _pool_waiter_handle(free_idx, w.generation)
	return res, .None
}

@(private)
_pool_waiter_lookup :: proc(p: ^Pool, waiter: Pool_Waiter) -> int {
	idx := int(u32(u64(waiter)))
	if idx < 0 || idx >= POOL_MAX_WAITERS || u64(waiter) == 0 {
		return -1
	}
	w := &p.waiters[idx]
	if !w.active || w.generation != u32(u64(waiter) >> 32) {
		return -1
	}
	return idx
}

@(private)
_pool_waiter_unlink :: proc(p: ^Pool, idx: int) -> bool {
	prev := -1
	cur := p.waiter_head
	for cur >= 0 && cur < POOL_MAX_WAITERS {
		if cur == idx {
			w := &p.waiters[idx]
			if prev < 0 {
				p.waiter_head = w.next
			} else {
				p.waiters[prev].next = w.next
			}
			if p.waiter_tail == idx {
				p.waiter_tail = prev
			}
			w.next = -1
			w.active = false
			p.waiter_count -= 1
			return true
		}
		prev = cur
		cur = p.waiters[cur].next
	}
	return false
}

@(private)
_pool_acquire_waiter :: proc(p: ^Pool, now_ms: i64, waiter: Pool_Waiter) -> (res: Pool_Acquire_Result, err: Error) {
	idx := _pool_waiter_lookup(p, waiter)
	if idx < 0 {
		return {}, .Pool_Invalid_Handle
	}
	w := &p.waiters[idx]
	if p.config.wait_timeout_ms > 0 && now_ms - w.started_ms >= p.config.wait_timeout_ms {
		_pool_waiter_unlink(p, idx)
		return {}, .Pool_Wait_Timeout
	}
	if idx != p.waiter_head {
		res.action = .Wait
		res.waiter = waiter
		return res, .None
	}
	if idle, ok := _pool_idle_pop(p, now_ms); ok {
		_pool_waiter_unlink(p, idx)
		return idle, .None
	}
	live := _pool_live_count(p)
	if live < p.config.max_size {
		_pool_waiter_unlink(p, idx)
		return _pool_alloc_connecting(p, now_ms)
	}
	if p.config.reserve_size > 0 &&
	   now_ms - w.started_ms >= p.config.reserve_timeout_ms &&
	   live < p.config.max_size + p.config.reserve_size {
		_pool_waiter_unlink(p, idx)
		return _pool_alloc_connecting(p, now_ms)
	}
	res.action = .Wait
	res.waiter = waiter
	return res, .None
}
