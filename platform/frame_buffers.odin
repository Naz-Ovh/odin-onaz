// Portable frame-buffer pool lifecycle for one surface: acquire, cancel,
// submit, compositor release, retire and reclaim. No OS types, no
// callbacks, no allocation on any path: the caller supplies slot storage
// and owns every OS buffer; this package only tracks ownership state.
//
// One Frame_Buffers per surface, never shared. Pool_Id values and handle
// tokens are manager-local identities, meaningful only for the manager
// that issued them. A raw OS buffer id (for example a wl_buffer) carries
// no token, and buffer_handle returns the slot's LATEST token, so it
// cannot identify an event that was queued earlier. Backends are
// responsible for raw event identity: when an OS release event arrives
// they resolve OS id -> slot through their own buffer array, capture
// the handle at that moment (with buffer_handle, or retained from
// submit), and store the captured handle in the queued event. Later
// dispatch presents the captured handle — never a re-resolved one,
// which after slot reuse would carry the new submission's token and
// wrongly release it. A delayed duplicate queued event then fails
// Stale_Handle against the reused slot while the real submission
// stays Held.
package platform

@(private)
POOL_ID_MAX :: u32(0xFFFF_FFFF)

@(private)
TOKEN_MAX :: u64(0xFFFF_FFFF_FFFF_FFFF)

// Frame_Error is the complete failure vocabulary of this package.
// Exhaustion comes in two kinds: Storage_Exhausted is retryable
// (reclaiming a retired pool frees a chunk) while Id_Exhausted is
// terminal (the pool/token counters are spent; the manager can only
// be retired at surface teardown, see Frame_Buffers).
Frame_Error :: enum {
	None,
	Bad_Input,
	Not_Initialized,
	Bad_Handle,
	Stale_Handle,
	No_Pool,
	Pool_Active,
	No_Free_Buffer,
	Frame_In_Progress,
	Not_Drawing,
	Not_Held,
	Pool_Retired,
	Already_Retired,
	Not_Reclaimable,
	Storage_Exhausted,
	Id_Exhausted,
}

// Pool_Id identifies one pool generation inside one Frame_Buffers.
// Zero is invalid; ids increase monotonically and never wrap.
Pool_Id :: distinct u32

// Buffer_Handle is the manager-local capability for one drawn buffer.
// Zero is invalid. The token changes on every acquire, so a handle from
// an earlier use of the same slot can never act on the current one.
Buffer_Handle :: struct {
	pool:  Pool_Id,
	slot:  u32,
	token: u64,
}

// Buffer_Slot is one caller-owned storage record. Its byte size is the
// entire memory cost of tracking; the caller chooses the backing
// (arena, heap, stack) and sizes it for the pools that may be retired
// but not yet reclaimed.
// Field order groups wide fields first so padding stays minimal:
// 24 bytes on 64-bit hosts (token, pool+slot, state+retired).
Buffer_Slot :: struct {
	token:   u64,
	pool:    Pool_Id,
	slot:    u32,
	state:   Buffer_State,
	retired: bool,
}

@(private)
Buffer_State :: enum u8 {
	Free,
	Drawing,
	Held,
}

// Frame_Buffers tracks the pools of one surface. The zero value is
// valid but unusable: every proc reports Not_Initialized (or false)
// until init succeeds. There is no reset: releasing the tracking of a
// live pool would let outstanding handles be revalidated. Discarding
// the manager (and its storage) is teardown, allowed only after every
// pool has drained and been reclaimed, or at guaranteed shutdown
// (surface/connection gone, so no event will ever be presented to
// this manager again).
Frame_Buffers :: struct {
	slots:       []Buffer_Slot,
	per_pool:    int,
	current:     Pool_Id,
	next_pool:   u32,
	next_token:  u64,
	drawing:     Buffer_Handle,
	initialized: bool,
}

// init binds caller storage to the manager and stamps every slot free
// and pool-less. storage length must be a non-zero multiple of
// buffers_per_pool; on 32-bit hosts both widths are checked before any
// narrowing to u32. Calling init on a live manager is Bad_Input — to
// start over, discard the manager storage wholesale.
@(require_results)
init :: proc(m: ^Frame_Buffers, storage: []Buffer_Slot, buffers_per_pool: int) -> Frame_Error {
	if m == nil {
		return .Bad_Input
	}
	if m.initialized {
		return .Bad_Input
	}
	if buffers_per_pool < 1 {
		return .Bad_Input
	}
	// Width check before narrowing: per_pool must fit the u32 slot field
	// of Buffer_Handle on every host, including 32-bit ones.
	if i64(buffers_per_pool) > i64(POOL_ID_MAX) {
		return .Bad_Input
	}
	if len(storage) == 0 || len(storage) % buffers_per_pool != 0 {
		return .Bad_Input
	}
	for &s in storage {
		s.pool = 0
		s.slot = 0
		s.state = .Free
		s.token = 0
		s.retired = false
	}
	m.slots = storage
	m.per_pool = buffers_per_pool
	m.current = 0
	m.next_pool = 1
	m.next_token = 1
	m.drawing = {}
	m.initialized = true
	return .None
}

// pool_begin claims one unused chunk of slots as the current pool.
// The previous pool must be retired first (Pool_Active). Every chunk
// live or retired-but-unreclaimed is Storage_Exhausted (retryable:
// reclaiming a retired pool frees a chunk); a spent pool id counter
// is Id_Exhausted (terminal).
@(require_results)
pool_begin :: proc(m: ^Frame_Buffers) -> (Pool_Id, Frame_Error) {
	if m == nil || !m.initialized {
		return 0, .Not_Initialized
	}
	if m.current != 0 {
		return 0, .Pool_Active
	}
	if m.next_pool == 0 {
		return 0, .Id_Exhausted
	}
	start, ok := claim_chunk(m)
	if !ok {
		return 0, .Storage_Exhausted
	}
	id := Pool_Id(m.next_pool)
	if m.next_pool == POOL_ID_MAX {
		m.next_pool = 0
	} else {
		m.next_pool += 1
	}
	for i in start ..< start + m.per_pool {
		// offset < per_pool <= POOL_ID_MAX, proven once in init's width
		// check, so this narrowing cannot truncate. No per-stamp check:
		// a failure here would strand a half-stamped chunk.
		offset := i - start
		m.slots[i].pool = id
		m.slots[i].slot = u32(offset)
		m.slots[i].state = .Free
		m.slots[i].token = 0
		m.slots[i].retired = false
	}
	m.current = id
	return id, .None
}

// acquire takes one free buffer of the current pool into Drawing state
// and returns its handle. Exactly one buffer may be Drawing at a time.
// No_Free_Buffer is back-pressure: the caller waits for a release
// event, it never blocks or allocates here.
@(require_results)
acquire :: proc(m: ^Frame_Buffers) -> (Buffer_Handle, Frame_Error) {
	if m == nil || !m.initialized {
		return {}, .Not_Initialized
	}
	if m.current == 0 {
		return {}, .No_Pool
	}
	if m.drawing.token != 0 {
		return {}, .Frame_In_Progress
	}
	for &s in m.slots {
		if s.pool == m.current && s.state == .Free {
			if m.next_token == 0 {
				return {}, .Id_Exhausted
			}
			token := m.next_token
			if token == TOKEN_MAX {
				m.next_token = 0
			} else {
				m.next_token = token + 1
			}
			s.state = .Drawing
			s.token = token
			h := Buffer_Handle{pool = s.pool, slot = s.slot, token = token}
			m.drawing = h
			return h, .None
		}
	}
	return {}, .No_Free_Buffer
}

// submit hands the Drawing buffer to the compositor (Held). From here
// the buffer must not be touched or destroyed until release. A buffer
// whose pool was retired mid-draw cannot be submitted; cancel it.
@(require_results)
submit :: proc(m: ^Frame_Buffers, h: Buffer_Handle) -> Frame_Error {
	s, err := slot_for_handle(m, h)
	if err != .None {
		return err
	}
	if s.state != .Drawing {
		return .Not_Drawing
	}
	if s.retired {
		return .Pool_Retired
	}
	s.state = .Held
	m.drawing = {}
	return .None
}

// cancel returns a Drawing buffer without presenting it. In a retired
// pool the slot becomes reclaimable; in the current pool it is free.
@(require_results)
cancel :: proc(m: ^Frame_Buffers, h: Buffer_Handle) -> Frame_Error {
	s, err := slot_for_handle(m, h)
	if err != .None {
		return err
	}
	if s.state != .Drawing {
		return .Not_Drawing
	}
	s.state = .Free
	m.drawing = {}
	return .None
}

// release records the compositor release event for a Held buffer. It
// is the only path back to Free for a submitted buffer: releasing a
// Drawing or already-Free slot is Not_Held and changes nothing, so
// duplicate or stale release events are harmless.
@(require_results)
release :: proc(m: ^Frame_Buffers, h: Buffer_Handle) -> Frame_Error {
	s, err := slot_for_handle(m, h)
	if err != .None {
		return err
	}
	if s.state != .Held {
		return .Not_Held
	}
	s.state = .Free
	return .None
}

// retire_pool marks a pool dead for acquisition (resize and close).
// Free slots become reclaimable immediately; Drawing and Held slots
// stay outstanding until cancel/release. Destroying the OS pool while
// any slot is outstanding is the premature-retirement bug this
// package exists to prevent — gate destruction on pool_reclaimable.
@(require_results)
retire_pool :: proc(m: ^Frame_Buffers, pool: Pool_Id) -> Frame_Error {
	if m == nil || !m.initialized {
		return .Not_Initialized
	}
	if pool == 0 {
		return .Bad_Handle
	}
	found := false
	for &s in m.slots {
		if s.pool == pool {
			if s.retired {
				return .Already_Retired
			}
			found = true
		}
	}
	if !found {
		return .Stale_Handle
	}
	for &s in m.slots {
		if s.pool == pool {
			s.retired = true
		}
	}
	if m.current == pool {
		m.current = 0
	}
	return .None
}

// pool_reclaimable reports whether every slot of a retired pool is
// Free, i.e. the backend may now destroy the OS pool and its buffers.
@(require_results)
pool_reclaimable :: proc(m: ^Frame_Buffers, pool: Pool_Id) -> bool {
	if m == nil || !m.initialized || pool == 0 {
		return false
	}
	found := false
	for &s in m.slots {
		if s.pool == pool {
			found = true
			if !s.retired || s.state != .Free {
				return false
			}
		}
	}
	return found
}

// pool_reclaim recycles a retired pool's tracking chunk after the
// backend has destroyed the OS objects. The chunk may then be claimed
// by a later pool; handles naming the old pool go stale.
@(require_results)
pool_reclaim :: proc(m: ^Frame_Buffers, pool: Pool_Id) -> Frame_Error {
	if m == nil || !m.initialized {
		return .Not_Initialized
	}
	if pool == 0 {
		return .Bad_Handle
	}
	if !pool_reclaimable(m, pool) {
		if find_pool(m, pool) {
			return .Not_Reclaimable
		}
		return .Stale_Handle
	}
	for &s in m.slots {
		if s.pool == pool {
			s.pool = 0
			s.slot = 0
			s.state = .Free
			s.token = 0
			s.retired = false
		}
	}
	return .None
}

// buffer_handle returns the current handle for one (pool, slot) pair:
// the slot's LATEST token. That is the right handle only at the moment
// a raw OS release event is ingested, while that event still names the
// current submission. Backends must capture the returned handle into
// the queued event at ingest time (or retain it from submit) and
// present the captured handle at dispatch — re-resolving after the
// slot was reused would fetch the new submission's token and release
// the wrong frame. Identifying queued raw events is the backend's
// job; this proc cannot do it after the fact. A never-acquired slot
// reports token 0.
@(require_results)
buffer_handle :: proc(m: ^Frame_Buffers, pool: Pool_Id, slot: u32) -> (Buffer_Handle, Frame_Error) {
	if m == nil || !m.initialized {
		return {}, .Not_Initialized
	}
	if pool == 0 || u64(slot) >= u64(m.per_pool) {
		return {}, .Bad_Handle
	}
	s, err := slot_for(m, pool, slot)
	if err != .None {
		return {}, err
	}
	return Buffer_Handle{pool = s.pool, slot = s.slot, token = s.token}, .None
}

@(private, require_results)
claim_chunk :: proc(m: ^Frame_Buffers) -> (int, bool) {
	per := m.per_pool
	for chunk in 0 ..< len(m.slots) / per {
		start := chunk * per
		free := true
		for i in start ..< start + per {
			if m.slots[i].pool != 0 {
				free = false
				break
			}
		}
		if free {
			return start, true
		}
	}
	return 0, false
}

@(private, require_results)
find_pool :: proc(m: ^Frame_Buffers, pool: Pool_Id) -> bool {
	for &s in m.slots {
		if s.pool == pool {
			return true
		}
	}
	return false
}

@(private, require_results)
slot_for :: proc(m: ^Frame_Buffers, pool: Pool_Id, slot: u32) -> (^Buffer_Slot, Frame_Error) {
	for &s in m.slots {
		if s.pool == pool && s.slot == slot {
			return &s, .None
		}
	}
	return nil, .Stale_Handle
}

@(private, require_results)
slot_for_handle :: proc(m: ^Frame_Buffers, h: Buffer_Handle) -> (^Buffer_Slot, Frame_Error) {
	if m == nil || !m.initialized {
		return nil, .Not_Initialized
	}
	if h.pool == 0 || h.token == 0 || u64(h.slot) >= u64(m.per_pool) {
		return nil, .Bad_Handle
	}
	s, err := slot_for(m, h.pool, h.slot)
	if err != .None {
		return nil, err
	}
	if s.token != h.token {
		return nil, .Stale_Handle
	}
	return s, .None
}
