package realtime

import "core:mem"
import "core:sync"
import njson "onaz:encoding/njson"
import "onaz:ono"

// ID_NUMBER_MAX is the largest absolute value of a numeric question id (2^53).
@(private)
ID_NUMBER_MAX :: i64(1) << 53

// MAX_ID_TEXT_BYTES is the largest string question id in bytes.
@(private)
MAX_ID_TEXT_BYTES :: 64

// DEFERRED_BLOCK_SLOTS is how many deferred slots one grown block of a route table holds.
@(private)
DEFERRED_BLOCK_SLOTS :: 32

// Id_Kind tells how a question id was sent by the client.
@(private)
Id_Kind :: enum u8 {
	None,
	Number,
	String,
}

// Id is the validated id of one question, copied out of the message.
@(private)
Id :: struct {
	kind:     Id_Kind,
	num:      i64,
	text_len: u8,
	text:     [MAX_ID_TEXT_BYTES]u8,
}

// Id_Value is the JSON form of an Id for njson: a number or a string.
@(private)
Id_Value :: union {
	i64,
	string,
}

// Answer_Data is the success envelope of a question.
@(private)
Answer_Data :: struct($T: typeid) {
	id:   Id_Value,
	data: T,
}

// Error_Body is the error object of an answer or an error event.
@(private)
Error_Body :: struct {
	code:    string,
	message: string,
}

// Answer_Error is the error envelope of a question.
@(private)
Answer_Error :: struct {
	id:    Id_Value,
	error: Error_Body,
}

// Event_Error is the error envelope of an event without a valid id.
@(private)
Event_Error :: struct {
	event: string,
	error: Error_Body,
}

// Event_Data is the envelope sent by emit and publish.
@(private)
Event_Data :: struct($T: typeid) {
	event: string,
	data:  T,
}

// Answer names one deferred question. Copy it whole; its fields are opaque.
// Memory: safe to use from any thread while the app lives. A closed connection makes it stale.
// See: answer_later, answer, answer_error
Answer :: struct {
	table:      rawptr,
	slot:       i32,
	generation: u32,
}

// Slot_State is the state of one deferred slot of a route table.
@(private)
Slot_State :: enum u8 {
	Free,
	Open,
	Claimed,
}

// Deferred_Slot holds one open deferred question in a route block. handle_words is the opaque
// copy of the connection handle, made at take time so any thread can post without the connection.
@(private)
Deferred_Slot :: struct {
	state:        Slot_State,
	generation:   u32,
	id:           Id,
	handle_words: [2]rawptr,
	owner:        rawptr,
	next:         i32,
}

// Deferred_Core is the deferred table of one whole route: blocks grown on demand in the prepare
// arena, reused through free_head, and alive for the life of the app so an Answer copied
// to a worker thread stays safe after the connection closes. post is set once at prepare time from
// the route state type and is never changed, so reading it needs no lock.
@(private)
Deferred_Core :: struct {
	mu:         sync.Mutex,
	prep_alloc: mem.Allocator,
	blocks:     [dynamic][]Deferred_Slot,
	free_head:  i32,
	post:       proc(handle: rawptr, text: string) -> bool,
}

// Pending is the question whose handler runs now on a loop thread. It lives on the stack of
// route_question, so a connection that never defers keeps no id of its own.
@(private)
Pending :: struct($S: typeid) {
	id:         Id,
	handle:     ono.Ws_Handle(S),
	slot:       i32,
	generation: u32,
	taken:      bool,
}

// answer_after_claim_hook, when set by a test, runs between claiming a slot and posting its answer.
@(private)
answer_after_claim_hook: proc()

// answer_hook_table, answer_hook_slot and answer_hook_generation name the one Answer a test hook
// runs for, so answers of other tests running beside it never trigger the hook.
@(private)
answer_hook_table: rawptr
@(private)
answer_hook_slot: i32
@(private)
answer_hook_generation: u32

// make_id_value converts a validated Id to its JSON form in out. The string form points into id, so marshal before id dies.
@(private)
make_id_value :: proc(id: ^Id, out: ^Id_Value) {
	switch id.kind {
	case .Number:
		out^ = id.num
	case .String:
		out^ = string(id.text[:id.text_len])
	case .None:
		out^ = i64(0)
	}
}

// error_body fills the defaults of an Error for the wire.
@(private)
error_body :: proc(e: Error) -> Error_Body {
	body: Error_Body
	body.code = e.code
	if len(body.code) == 0 {
		body.code = "error"
	}
	body.message = e.message
	if len(body.message) == 0 {
		body.message = e.code if len(e.code) > 0 else "error"
	}
	return body
}

// encode_answer marshals one success answer envelope with alloc.
@(private)
encode_answer :: proc(alloc: mem.Allocator, id: Id, value: $T) -> ([]u8, bool) {
	actual := id
	env: Answer_Data(T)
	make_id_value(&actual, &env.id)
	env.data = value
	data, err := njson.marshal(env, njson.MARSHAL_DEFAULT, alloc)
	return data, err == .None
}

// encode_error_answer marshals one error answer envelope with alloc.
@(private)
encode_error_answer :: proc(alloc: mem.Allocator, id: Id, e: Error) -> ([]u8, bool) {
	actual := id
	env: Answer_Error
	make_id_value(&actual, &env.id)
	env.error = error_body(e)
	data, err := njson.marshal(env, njson.MARSHAL_DEFAULT, alloc)
	return data, err == .None
}

// encode_error_event marshals one error event envelope with alloc.
@(private)
encode_error_event :: proc(alloc: mem.Allocator, code, message: string) -> ([]u8, bool) {
	env := Event_Error{event = "error", error = Error_Body{code = code, message = message}}
	data, err := njson.marshal(env, njson.MARSHAL_DEFAULT, alloc)
	return data, err == .None
}

// generation_next is the generation after g, skipping the zero value of a fresh slot.
@(private)
generation_next :: proc(g: u32) -> u32 {
	n := g + 1
	if n == 0 {
		n = 1
	}
	return n
}

// answer_later takes the deferred answer of the question whose handler runs now on ws.
// Fails: false outside an ask handler, on a second call, or at max_open_questions.
// Thread: loop thread, inside the ask handler. Use: answer, ok := realtime.answer_later(ws)
answer_later :: proc(ws: ^ono.Ws($S)) -> (Answer, bool) {
	conn := cast(^Conn(S))ono.ws_aux(ws)
	if conn == nil || conn.route == nil || conn.current == nil || conn.current.taken {
		return {}, false
	}
	pending := conn.current
	words: [2]rawptr
	#assert(size_of(words) == size_of(pending.handle))
	words = transmute([2]rawptr)pending.handle
	slot, generation, ok := deferred_take(&conn.route.deferred, &conn.chain, conn.route.max_questions, pending.id, words)
	if !ok {
		return {}, false
	}
	pending.taken = true
	pending.slot = slot
	pending.generation = generation
	return Answer{table = rawptr(&conn.route.deferred), slot = slot, generation = generation}, true
}

// answer sends value as the answer of a deferred question. It succeeds once.
// Fails: false for a stale answer, a second call, or when the answer cannot go out.
// Memory: value is encoded in this call. Thread: any thread.
// Use: if !realtime.answer(job.answer, Saved{text = job.text}) { ... }
answer :: proc(a: Answer, value: $T) -> bool {
	core := cast(^Deferred_Core)a.table
	if core == nil || a.slot < 0 || core.post == nil {
		return false
	}
	id, words, claimed := deferred_claim(core, a.slot, a.generation)
	if !claimed {
		return false
	}
	text, ok := encode_answer(context.allocator, id, value)
	if !ok {
		deferred_restore(core, a.slot, a.generation)
		return false
	}
	return answer_deliver(a, core, words, text)
}

// answer_error sends an error as the answer of a deferred question. It succeeds once.
// Fails: false for a stale answer, a second call, or when the answer cannot go out.
// Thread: any thread. Use: if !realtime.answer_error(a, "failed", "could not save") { ... }
answer_error :: proc(a: Answer, code, message: string) -> bool {
	core := cast(^Deferred_Core)a.table
	if core == nil || a.slot < 0 || core.post == nil {
		return false
	}
	id, words, claimed := deferred_claim(core, a.slot, a.generation)
	if !claimed {
		return false
	}
	text, ok := encode_error_answer(context.allocator, id, Error{code = code, message = message})
	if !ok {
		deferred_restore(core, a.slot, a.generation)
		return false
	}
	return answer_deliver(a, core, words, text)
}

// answer_deliver posts one encoded answer through the handle copied at claim time, then finishes
// or restores the slot. The copied handle names the one connection that asked, so a close and a
// reopen in between cannot redirect the answer to the next user of the slot.
@(private)
answer_deliver :: proc(a: Answer, core: ^Deferred_Core, handle_words: [2]rawptr, text: []u8) -> bool {
	if answer_after_claim_hook != nil && a.table == answer_hook_table && a.slot == answer_hook_slot && a.generation == answer_hook_generation {
		answer_after_claim_hook()
	}
	words := handle_words
	posted := core.post(rawptr(&words), string(text))
	delete(text, context.allocator)
	if posted {
		deferred_finish(core, a.slot, a.generation)
		return true
	}
	deferred_restore(core, a.slot, a.generation)
	return false
}

// deferred_slot_at returns the slot with global index idx in blocks, or nil when idx is out of range.
@(private)
deferred_slot_at :: proc(core: ^Deferred_Core, idx: i32) -> (^Deferred_Slot, bool) {
	if core == nil || idx < 0 {
		return nil, false
	}
	block := int(idx) / DEFERRED_BLOCK_SLOTS
	off := int(idx) % DEFERRED_BLOCK_SLOTS
	if block >= len(core.blocks) {
		return nil, false
	}
	slots := core.blocks[block]
	if off >= len(slots) {
		return nil, false
	}
	return &slots[off], true
}

// deferred_take takes one free slot for a new deferred question of chain, growing the table by one
// block when every grown slot is busy. The slot joins the small chain of its connection.
@(private)
deferred_take :: proc(core: ^Deferred_Core, chain: ^Conn_Chain, max_open: int, id: Id, handle_words: [2]rawptr) -> (slot: i32, generation: u32, ok: bool) {
	if core == nil || chain == nil {
		return -1, 0, false
	}
	sync.mutex_lock(&core.mu)
	defer sync.mutex_unlock(&core.mu)
	// open_count changes only under core.mu, so a relaxed atomic is enough here; the lockless
	// precheck in route_question reads the same relaxed count and this locked check is the hard cap.
	if sync.atomic_load_explicit(&chain.open_count, .Relaxed) >= i32(max_open) {
		return -1, 0, false
	}
	idx := core.free_head
	if idx < 0 {
		block, berr := make([]Deferred_Slot, DEFERRED_BLOCK_SLOTS, core.prep_alloc)
		if berr != nil {
			return -1, 0, false
		}
		start := i32(len(core.blocks) * DEFERRED_BLOCK_SLOTS)
		for i in 0 ..< len(block) {
			block[i].next = start + i32(i) + 1
		}
		block[len(block) - 1].next = -1
		if _, aerr := append(&core.blocks, block); aerr != nil {
			return -1, 0, false
		}
		core.free_head = start
		idx = start
	}
	s, sok := deferred_slot_at(core, idx)
	if !sok {
		return -1, 0, false
	}
	core.free_head = s.next
	s.generation = generation_next(s.generation)
	s.state = .Open
	s.id = id
	s.handle_words = handle_words
	s.owner = rawptr(chain)
	s.next = chain.open_head
	chain.open_head = idx
	_ = sync.atomic_add_explicit(&chain.open_count, 1, .Relaxed)
	return idx, s.generation, true
}

// deferred_claim atomically takes one open slot for a late answer and copies its id and handle out.
@(private)
deferred_claim :: proc(core: ^Deferred_Core, slot: i32, generation: u32) -> (id: Id, handle_words: [2]rawptr, claimed: bool) {
	if core == nil || slot < 0 {
		return {}, {}, false
	}
	sync.mutex_lock(&core.mu)
	defer sync.mutex_unlock(&core.mu)
	s, ok := deferred_slot_at(core, slot)
	if !ok || s.generation != generation || s.state != .Open {
		return {}, {}, false
	}
	s.state = .Claimed
	return s.id, s.handle_words, true
}

// deferred_finish releases a claimed slot after its answer was posted. A generation mismatch means
// the slot already belongs to its next user, so nothing of that user is touched.
@(private)
deferred_finish :: proc(core: ^Deferred_Core, slot: i32, generation: u32) {
	if core == nil || slot < 0 {
		return
	}
	sync.mutex_lock(&core.mu)
	defer sync.mutex_unlock(&core.mu)
	s, ok := deferred_slot_at(core, slot)
	if !ok || s.generation != generation || s.state != .Claimed {
		return
	}
	// The owner connection cannot be freed while this lock is held: route_close frees it only
	// after deferred_close_conn has taken the same lock and bumped this generation, which is the
	// mismatch checked above. So owner is safe to read here, and only here.
	chain := cast(^Conn_Chain)s.owner
	if chain != nil {
		prev: i32 = -1
		cur := chain.open_head
		steps := 0
		total := len(core.blocks) * DEFERRED_BLOCK_SLOTS
		for cur >= 0 && steps <= total {
			steps += 1
			if cur == slot {
				nxt := s.next
				if prev < 0 {
					chain.open_head = nxt
				} else if prev_slot, pok := deferred_slot_at(core, prev); pok {
					prev_slot.next = nxt
				}
				break
			}
			cs, cok := deferred_slot_at(core, cur)
			if !cok {
				break
			}
			prev = cur
			cur = cs.next
		}
	}
	s.state = .Free
	s.generation = generation_next(s.generation)
	s.id = {}
	s.handle_words = {}
	s.owner = nil
	s.next = core.free_head
	core.free_head = slot
	if chain != nil {
		_ = sync.atomic_add_explicit(&chain.open_count, -1, .Relaxed)
	}
}

// deferred_restore puts a claimed slot back to open when encoding or posting failed, so the answer
// may be retried. A generation mismatch means the slot was closed and reused, so nothing changes.
@(private)
deferred_restore :: proc(core: ^Deferred_Core, slot: i32, generation: u32) {
	if core == nil || slot < 0 {
		return
	}
	sync.mutex_lock(&core.mu)
	defer sync.mutex_unlock(&core.mu)
	s, ok := deferred_slot_at(core, slot)
	if ok && s.generation == generation && s.state == .Claimed {
		s.state = .Open
	}
}

// deferred_close_conn makes every open slot of one connection stale by walking only its own chain.
@(private)
deferred_close_conn :: proc(core: ^Deferred_Core, chain: ^Conn_Chain) {
	if core == nil || chain == nil {
		return
	}
	sync.mutex_lock(&core.mu)
	defer sync.mutex_unlock(&core.mu)
	idx := chain.open_head
	chain.open_head = -1
	steps := 0
	total := len(core.blocks) * DEFERRED_BLOCK_SLOTS
	for idx >= 0 && steps <= total {
		steps += 1
		s, ok := deferred_slot_at(core, idx)
		if !ok {
			break
		}
		next := s.next
		if s.owner == rawptr(chain) && (s.state == .Open || s.state == .Claimed) {
			s.state = .Free
			s.generation = generation_next(s.generation)
			s.id = {}
			s.handle_words = {}
			s.owner = nil
			s.next = core.free_head
			core.free_head = idx
			_ = sync.atomic_add_explicit(&chain.open_count, -1, .Relaxed)
		}
		idx = next
	}
}
