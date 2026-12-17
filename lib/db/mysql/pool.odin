package mysql

POOL_MAX_SLOTS                 :: 128
POOL_DEFAULT_MAX_SIZE          :: 20
POOL_DEFAULT_CHECK_DELAY_MS    :: i64(30_000)
POOL_DEFAULT_LIFETIME_MS       :: i64(3_600_000)
POOL_DEFAULT_IDLE_TIMEOUT_MS   :: i64(600_000)
POOL_DEFAULT_RESERVE_POOL_SIZE :: 0
POOL_DEFAULT_RESERVE_TIMEOUT_MS :: i64(5_000)
POOL_DEFAULT_QUERY_WAIT_MS     :: i64(120_000)
POOL_DEFAULT_CONNECT_TIMEOUT_MS :: i64(15_000)
POOL_DEFAULT_JITTER_PERCENT    :: u8(25)

// Pool_Handle is a generational handle to a pool slot.
Pool_Handle :: struct {
	index:      u32,
	generation: u32,
}

// Pool_Waiter_Handle is a generational handle to a pending checkout waiter.
Pool_Waiter_Handle :: struct {
	index:      u32,
	generation: u32,
}

// Pool_Action tells the caller what to do after a successful checkout.
Pool_Action :: enum u8 {
	Use,
	Reset,
	Check,
	Connect,
	Wait,
}

// Pool_Checkout is the result of checkout or waiter poll.
Pool_Checkout :: struct {
	handle: Pool_Handle,
	waiter: Pool_Waiter_Handle,
	action: Pool_Action,
}

// Pool_Config holds PgBouncer-style pool policies; zero values use the defaults.
Pool_Config :: struct {
	max_size:               int,
	min_size:               int,
	check_delay_ms:         i64,
	lifetime_ms:            i64,
	idle_timeout_ms:        i64,
	reserve_pool_size:      int,
	reserve_pool_timeout_ms: i64,
	query_wait_timeout_ms:  i64,
	connect_timeout_ms:     i64,
	jitter_percent:         u8,
	jitter_seed:            u64,
}

Pool_Slot_State :: enum u8 {
	Free,
	Checked_Out,
	Idle,
	Assigned,
}

Pool_Slot :: struct {
	in_use:        bool,
	generation:    u32,
	state:         Pool_Slot_State,
	conn_id:       u64,
	created_ms:    i64,
	last_used_ms:  i64,
	idle_since_ms: i64,
	expires_ms:    i64,
	needs_reset:   bool,
}

Pool_Waiter_State :: enum u8 {
	Free,
	Waiting,
	Assigned,
}

Pool_Waiter :: struct {
	generation:      u32,
	state:           Pool_Waiter_State,
	enqueued_ms:     i64,
	order:           u64,
	assigned_handle: Pool_Handle,
}

// Pool is a fixed-array, lock-free per-loop connection pool; the zero value is valid but inert.
Pool :: struct {
	initialized:   bool,
	cfg:           Pool_Config,
	slots:         [POOL_MAX_SLOTS]Pool_Slot,
	idle_stack:    [POOL_MAX_SLOTS]u32,
	idle_count:    int,
	waiters:       [POOL_MAX_SLOTS]Pool_Waiter,
	waiter_order:  u64,
	closed_ids:    [POOL_MAX_SLOTS]u64,
	closed_head:   int,
	closed_count:  int,
	next_conn_id:  u64,
	rng_state:     u64,
}

// pool_init validates cfg and initializes p; zero timing fields take PgBouncer defaults.
@(require_results)
pool_init :: proc(p: ^Pool, config: Pool_Config = {}) -> Error {
	if p == nil {
		return .Invalid_Argument
	}
	p^ = {}
	cfg := config
	if cfg.max_size == 0 {
		cfg.max_size = POOL_DEFAULT_MAX_SIZE
	}
	if cfg.max_size < 1 || cfg.max_size > POOL_MAX_SLOTS {
		return .Invalid_Argument
	}
	if cfg.min_size < 0 || cfg.min_size > cfg.max_size {
		return .Invalid_Argument
	}
	if cfg.reserve_pool_size < 0 || cfg.max_size + cfg.reserve_pool_size > POOL_MAX_SLOTS {
		return .Invalid_Argument
	}
	if cfg.check_delay_ms == 0 {
		cfg.check_delay_ms = POOL_DEFAULT_CHECK_DELAY_MS
	}
	if cfg.lifetime_ms == 0 {
		cfg.lifetime_ms = POOL_DEFAULT_LIFETIME_MS
	}
	if cfg.idle_timeout_ms == 0 {
		cfg.idle_timeout_ms = POOL_DEFAULT_IDLE_TIMEOUT_MS
	}
	if cfg.reserve_pool_timeout_ms == 0 {
		cfg.reserve_pool_timeout_ms = POOL_DEFAULT_RESERVE_TIMEOUT_MS
	}
	if cfg.query_wait_timeout_ms == 0 {
		cfg.query_wait_timeout_ms = POOL_DEFAULT_QUERY_WAIT_MS
	}
	if cfg.connect_timeout_ms == 0 {
		cfg.connect_timeout_ms = POOL_DEFAULT_CONNECT_TIMEOUT_MS
	}
	if cfg.jitter_percent == 0 {
		cfg.jitter_percent = POOL_DEFAULT_JITTER_PERCENT
	}
	if cfg.jitter_percent > 100 {
		return .Invalid_Argument
	}
	if cfg.jitter_seed == 0 {
		cfg.jitter_seed = 0x9e3779b97f4a7c15
	}
	p.cfg = cfg
	p.next_conn_id = 1
	p.rng_state = cfg.jitter_seed
	p.initialized = true
	return .None
}

@(private)
pool_validate :: proc(p: ^Pool, h: Pool_Handle) -> (slot: ^Pool_Slot, ok: bool) {
	if p == nil || !p.initialized {
		return nil, false
	}
	if int(h.index) >= POOL_MAX_SLOTS || h.generation == 0 {
		return nil, false
	}
	s := &p.slots[h.index]
	if !s.in_use || s.generation != h.generation {
		return nil, false
	}
	return s, true
}

@(private)
pool_next_rand :: proc(p: ^Pool) -> u64 {
	x := p.rng_state
	if x == 0 {
		x = 0x9e3779b97f4a7c15
	}
	x ~= x << 13
	x ~= x >> 7
	x ~= x << 17
	p.rng_state = x
	return x
}

@(private)
pool_effective_lifetime :: proc(p: ^Pool) -> i64 {
	base := p.cfg.lifetime_ms
	if base <= 0 || p.cfg.jitter_percent == 0 {
		return base
	}
	span := base * i64(p.cfg.jitter_percent) / 100
	if span <= 0 {
		return base
	}
	r := pool_next_rand(p)
	delta := i64(r % u64(span + 1))
	return base - delta
}

@(private)
pool_count_in_use :: proc(p: ^Pool) -> int {
	n := 0
	for i in 0 ..< POOL_MAX_SLOTS {
		if p.slots[i].in_use {
			n += 1
		}
	}
	return n
}

@(private)
pool_record_closed :: proc(p: ^Pool, conn_id: u64) -> bool {
	if p.closed_count >= POOL_MAX_SLOTS {
		return false
	}
	tail := (p.closed_head + p.closed_count) % POOL_MAX_SLOTS
	p.closed_ids[tail] = conn_id
	p.closed_count += 1
	return true
}

// pool_take_closed pops one connection id that pool_reap closed.
@(require_results)
pool_take_closed :: proc(p: ^Pool) -> (conn_id: u64, ok: bool) {
	if p == nil || p.closed_count <= 0 {
		return 0, false
	}
	conn_id = p.closed_ids[p.closed_head]
	p.closed_head = (p.closed_head + 1) % POOL_MAX_SLOTS
	p.closed_count -= 1
	return conn_id, true
}

// pool_reap closes idle connections past their lifetime or idle timeout.
@(require_results)
pool_reap :: proc(p: ^Pool, now_ms: i64) -> (closed: int, err: Error) {
	if p == nil || !p.initialized {
		return 0, .Invalid_State
	}
	in_use_total := pool_count_in_use(p)
	new_count := 0
	for i in 0 ..< p.idle_count {
		idx := p.idle_stack[i]
		s := &p.slots[idx]
		if !s.in_use || s.state != .Idle {
			continue
		}
		expired := now_ms >= s.expires_ms
		idle_expired := p.cfg.idle_timeout_ms > 0 &&
			now_ms - s.idle_since_ms >= p.cfg.idle_timeout_ms &&
			in_use_total > p.cfg.min_size
		if expired || idle_expired {
			if !pool_record_closed(p, s.conn_id) {
				p.idle_stack[new_count] = idx
				new_count += 1
				continue
			}
			s.state = .Free
			s.in_use = false
			s.needs_reset = false
			in_use_total -= 1
			closed += 1
		} else {
			p.idle_stack[new_count] = idx
			new_count += 1
		}
	}
	p.idle_count = new_count
	return closed, .None
}

@(private)
pool_slot_action :: proc(p: ^Pool, s: ^Pool_Slot, now_ms: i64) -> Pool_Action {
	if s.needs_reset {
		return .Reset
	}
	if p.cfg.check_delay_ms > 0 && now_ms - s.last_used_ms >= p.cfg.check_delay_ms {
		return .Check
	}
	return .Use
}

@(private)
pool_new_slot :: proc(p: ^Pool, now_ms: i64) -> (Pool_Checkout, Error) {
	idx := -1
	for i in 0 ..< POOL_MAX_SLOTS {
		if !p.slots[i].in_use {
			idx = i
			break
		}
	}
	if idx < 0 {
		return {}, .Pool_Full
	}
	s := &p.slots[idx]
	s.in_use = true
	s.generation = 1 if s.generation == 0 else s.generation + 1
	s.state = .Checked_Out
	s.conn_id = p.next_conn_id
	p.next_conn_id += 1
	s.created_ms = now_ms
	s.last_used_ms = now_ms
	s.idle_since_ms = 0
	s.expires_ms = now_ms + pool_effective_lifetime(p)
	s.needs_reset = false
	return Pool_Checkout{handle = Pool_Handle{index = u32(idx), generation = s.generation},
		action = .Connect}, .None
}

@(private)
pool_enqueue_waiter :: proc(p: ^Pool, now_ms: i64) -> (Pool_Waiter_Handle, Error) {
	free_idx := -1
	for i in 0 ..< POOL_MAX_SLOTS {
		if p.waiters[i].state == .Free {
			free_idx = i
			break
		}
	}
	if free_idx < 0 {
		return {}, .Pool_Full
	}
	w := &p.waiters[free_idx]
	w.generation = 1 if w.generation == 0 else w.generation + 1
	w.state = .Waiting
	w.enqueued_ms = now_ms
	p.waiter_order += 1
	w.order = p.waiter_order
	w.assigned_handle = {}
	return Pool_Waiter_Handle{index = u32(free_idx), generation = w.generation}, .None
}

@(private)
pool_oldest_waiter_index :: proc(p: ^Pool, now_ms: i64, expire: bool) -> int {
	oldest := -1
	best_order := max(u64)
	for i in 0 ..< POOL_MAX_SLOTS {
		w := &p.waiters[i]
		if w.state != .Waiting {
			continue
		}
		if expire && p.cfg.query_wait_timeout_ms > 0 &&
		   now_ms - w.enqueued_ms >= p.cfg.query_wait_timeout_ms {
			w.state = .Free
			continue
		}
		if w.order < best_order {
			best_order = w.order
			oldest = i
		}
	}
	return oldest
}

// pool_checkout checks out an idle connection, opens a new slot, or queues a FIFO waiter.
@(require_results)
pool_checkout :: proc(p: ^Pool, now_ms: i64) -> (res: Pool_Checkout, err: Error) {
	if p == nil || !p.initialized {
		return {}, .Invalid_State
	}
	_, rerr := pool_reap(p, now_ms)
	if rerr != .None {
		return {}, rerr
	}
	for p.idle_count > 0 {
		idx := p.idle_stack[p.idle_count - 1]
		p.idle_count -= 1
		s := &p.slots[idx]
		if !s.in_use || s.state != .Idle {
			continue
		}
		res = Pool_Checkout{
			handle = Pool_Handle{index = u32(idx), generation = s.generation},
			action = pool_slot_action(p, s, now_ms),
		}
		s.state = .Checked_Out
		s.idle_since_ms = 0
		s.last_used_ms = now_ms
		return res, .None
	}
	in_use := pool_count_in_use(p)
	if in_use < p.cfg.max_size {
		return pool_new_slot(p, now_ms)
	}
	if p.cfg.reserve_pool_size > 0 && in_use < p.cfg.max_size + p.cfg.reserve_pool_size {
		old := pool_oldest_waiter_index(p, now_ms, false)
		if old >= 0 && now_ms - p.waiters[old].enqueued_ms >= p.cfg.reserve_pool_timeout_ms {
			return pool_new_slot(p, now_ms)
		}
	}
	wh, werr := pool_enqueue_waiter(p, now_ms)
	if werr != .None {
		return {}, werr
	}
	return Pool_Checkout{waiter = wh, action = .Wait}, .None
}

// pool_waiter_poll checks whether a queued checkout got a connection or timed out.
@(require_results)
pool_waiter_poll :: proc(p: ^Pool, wh: Pool_Waiter_Handle, now_ms: i64) -> (res: Pool_Checkout, err: Error) {
	if p == nil || !p.initialized {
		return {}, .Invalid_State
	}
	if int(wh.index) >= POOL_MAX_SLOTS || wh.generation == 0 {
		return {}, .Pool_Invalid_Handle
	}
	w := &p.waiters[wh.index]
	if w.state == .Free || w.generation != wh.generation {
		return {}, .Pool_Invalid_Handle
	}
	if w.state == .Waiting {
		if p.cfg.query_wait_timeout_ms > 0 && now_ms - w.enqueued_ms >= p.cfg.query_wait_timeout_ms {
			w.state = .Free
			return {}, .Pool_Wait_Timeout
		}
		return Pool_Checkout{waiter = wh, action = .Wait}, .None
	}
	if w.state == .Assigned {
		h := w.assigned_handle
		w.state = .Free
		s, ok := pool_validate(p, h)
		if !ok || s.state != .Assigned {
			return {}, .Pool_Invalid_Handle
		}
		s.state = .Checked_Out
		return Pool_Checkout{handle = h, action = pool_slot_action(p, s, now_ms)}, .None
	}
	return {}, .Pool_Invalid_Handle
}

// pool_return returns a checked-out connection to the idle stack or the oldest waiter.
@(require_results)
pool_return :: proc(p: ^Pool, h: Pool_Handle, now_ms: i64) -> Error {
	if p == nil || !p.initialized {
		return .Invalid_State
	}
	s, ok := pool_validate(p, h)
	if !ok {
		return .Pool_Invalid_Handle
	}
	if s.state != .Checked_Out {
		return .Pool_Invalid_Handle
	}
	s.needs_reset = true
	s.last_used_ms = now_ms
	wi := pool_oldest_waiter_index(p, now_ms, true)
	if wi >= 0 {
		w := &p.waiters[wi]
		w.state = .Assigned
		w.assigned_handle = h
		s.state = .Assigned
		return .None
	}
	s.state = .Idle
	s.idle_since_ms = now_ms
	if p.idle_count < POOL_MAX_SLOTS {
		p.idle_stack[p.idle_count] = h.index
		p.idle_count += 1
	} else {
		s.state = .Free
		s.in_use = false
		return .Pool_Full
	}
	return .None
}

// pool_reset_done marks COM_RESET_CONNECTION complete for a checked-out handle.
@(require_results)
pool_reset_done :: proc(p: ^Pool, h: Pool_Handle) -> Error {
	if p == nil || !p.initialized {
		return .Invalid_State
	}
	s, ok := pool_validate(p, h)
	if !ok {
		return .Pool_Invalid_Handle
	}
	if s.state != .Checked_Out {
		return .Pool_Invalid_Handle
	}
	s.needs_reset = false
	return .None
}

// pool_discard frees a slot and invalidates its handle.
@(require_results)
pool_discard :: proc(p: ^Pool, h: Pool_Handle) -> Error {
	if p == nil || !p.initialized {
		return .Invalid_State
	}
	s, ok := pool_validate(p, h)
	if !ok {
		return .Pool_Invalid_Handle
	}
	s.state = .Free
	s.in_use = false
	s.needs_reset = false
	return .None
}

// pool_conn_id returns the opaque connection id stored in a live slot.
@(require_results)
pool_conn_id :: proc(p: ^Pool, h: Pool_Handle) -> (conn_id: u64, ok: bool) {
	s, vok := pool_validate(p, h)
	if !vok {
		return 0, false
	}
	return s.conn_id, true
}

// pool_slot_expires_ms returns the jittered lifetime deadline of a live slot.
@(require_results)
pool_slot_expires_ms :: proc(p: ^Pool, h: Pool_Handle) -> (expires_ms: i64, ok: bool) {
	s, vok := pool_validate(p, h)
	if !vok {
		return 0, false
	}
	return s.expires_ms, true
}

// pool_in_use_count returns the number of allocated slots.
@(require_results)
pool_in_use_count :: proc(p: ^Pool) -> int {
	if p == nil || !p.initialized {
		return 0
	}
	return pool_count_in_use(p)
}
