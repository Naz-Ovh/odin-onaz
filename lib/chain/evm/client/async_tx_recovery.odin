package client

import tx "onaz:chain/evm/tx"
import types "onaz:chain/evm/types"

// Opt-in recovery gate for one pending raw send; existing async_tx APIs stay
// unchanged and allocate nothing extra unless a host uses this gate.
// Storage is a separate caller-owned single bounded slot, never OWAL. Only an
// empty/absent slot may be filled by strict-durable CAS; conflict requires
// reload. A verified matching result allows a zero-byte tombstone CAS with
// the marker's revision as precondition. The write advances the revision.

// Async_Tx_Recovery_Scratch is caller-owned stable storage kept until destroy;
// origin and record slices must be disjoint and are never allocated by core.
Async_Tx_Recovery_Scratch :: struct {
	origin: []u8,
	record: []u8,
}

// Async_Tx_Recovery_Save registers a save already started by the host, before
// its completion callback. prepare_generation is the Prepare event value.
// Callers must use a distinct nonzero storage_session per independently
// initialized lifetime (never reuse it across state objects), a non-reused
// nonzero op_id within that session, and the next strict CAS fill revision.
Async_Tx_Recovery_Save :: struct {
	prepare_generation: u64,
	storage_session:    u64,
	op_id:              u64,
	next_revision:      u64,
}

// Async_Tx_Recovery_Commit is trusted host proof of a completed strict-durable
// CAS fill. Every field must match the registered save and exact record bytes;
// no second readback or I/O is required.
Async_Tx_Recovery_Commit :: struct {
	prepare_generation: u64,
	storage_session:    u64,
	op_id:              u64,
	revision:           u64,
	record:             []u8,
}

// Async_Tx_Recovery_Cleanup authorizes a CAS zero-byte tombstone if the slot
// still has the same revision and exact record bytes.
Async_Tx_Recovery_Cleanup :: struct {
	revision: u64,
	hash:     types.Hash,
	record:   []u8,
}

Async_Tx_Recovery_Event_Kind :: enum u8 {
	None,
	Action,
	Prepare,
	Submitted,
	Unknown,
}

// Async_Tx_Recovery_Event carries one gate step. attempt and record borrow
// caller scratch or validated input. Prepare adds prepare_generation and
// withholds action until save registration and arm succeed. Submitted appears
// only for a matching reply hash.
Async_Tx_Recovery_Event :: struct {
	kind:               Async_Tx_Recovery_Event_Kind,
	prepare_generation: u64,
	action:             Async_Tx_Action,
	attempt:            Async_Tx_Attempt,
	record:             []u8,
}

@(private)
async_tx_recovery_phase :: enum u8 {
	Empty,
	Bound,
	Prepared,
	Save_Registered,
	Armed,
	Submitted,
	Unknown,
}

// Async_Tx_Recovery_State is caller-owned, zero-initialized and opaque.
// It borrows tx, origin scratch and record scratch; it allocates no heap.
// Same-object destroy+init preserves prepare_generation; separate objects are
// distinct lifetimes and require distinct host storage_session tokens.
Async_Tx_Recovery_State :: struct {
	tx:                  ^Async_Tx_State,
	origin:              string,
	record:              []u8,
	attempt:             Async_Tx_Attempt,
	bound_signer:        types.Address,
	pending_generation:  u64,
	prepare_generation:  u64,
	armed_generation:    u64,
	save_session:        u64,
	save_op_id:          u64,
	save_next_revision:  u64,
	phase:               async_tx_recovery_phase,
	busy:                bool,
}

@(private, require_results)
async_tx_recovery_slices_overlap :: proc(a, b: []u8) -> bool {
	return async_tx_recovery_ranges_overlap(
		uintptr(raw_data(a)), len(a), uintptr(raw_data(b)), len(b),
	)
}

@(private, require_results)
async_tx_recovery_attempt_equal :: proc(a, b: Async_Tx_Attempt) -> bool {
	return a.version == b.version && a.hash == b.hash && a.chain_id == b.chain_id &&
		a.signer == b.signer && a.nonce == b.nonce && a.origin == b.origin
}

@(private, require_results)
async_tx_recovery_bytes_equal :: proc(a, b: []u8) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

@(private, require_results)
async_tx_recovery_check_scope :: proc(
	c: ^Client,
	caller: Wallet_Caller,
	origin: string,
	signer: types.Address,
) -> Error {
	if c == nil {
		return Error(Client_Error.Null_Client)
	}
	if err := check_caller(caller); err != nil {
		return err
	}
	if caller.origin != origin {
		return unauthorized()
	}
	active, has_signer := client_signer_address(c)
	if !has_signer || active != signer {
		return unauthorized()
	}
	return require_origin_account(caller, false, signer)
}

@(private, require_results)
async_tx_recovery_chain_error :: proc() -> Error {
	return Error(Eip1193_Error{code = EIP1193_INVALID_PARAMS, message = "Chain changed"})
}

@(private, require_results)
async_tx_recovery_chain_matches :: proc(c: ^Client, s: ^Async_Tx_State, chain_id: u64) -> bool {
	if chain_id == 0 || s.bound_chain != chain_id {
		return false
	}
	cached, has := c.chain_id.?
	return has && cached == chain_id
}

@(private, require_results)
async_tx_recovery_tx_nonce :: proc(t: tx.Tx) -> (u64, bool) {
	switch v in t {
	case tx.Legacy_Tx:
		return v.nonce, true
	case tx.Eip2930_Tx:
		return v.nonce, true
	case tx.Eip1559_Tx:
		return v.nonce, true
	case tx.Eip7702_Tx:
		return v.nonce, true
	}
	return 0, false
}

@(private)
async_tx_recovery_invalidate :: proc(r: ^Async_Tx_Recovery_State) {
	s := r.tx
	generation := r.pending_generation
	if r.phase == .Armed {
		generation = r.armed_generation
	}
	if s != nil && generation != 0 &&
		s.phase == .Sending && s.step == .Send_Raw &&
		s.generation == generation {
		s.generation += 1
	}
	r.pending_generation = 0
	r.armed_generation = 0
	async_tx_recovery_clear_save(r)
	r.phase = .Unknown
}

@(private)
async_tx_recovery_clear_save :: proc(r: ^Async_Tx_Recovery_State) {
	r.save_session = 0
	r.save_op_id = 0
	r.save_next_revision = 0
}

@(private)
async_tx_recovery_scope_failed :: proc(r: ^Async_Tx_Recovery_State) {
	switch r.phase {
	case .Prepared, .Save_Registered, .Armed:
		async_tx_recovery_invalidate(r)
	case .Empty, .Bound, .Submitted, .Unknown:
	}
}

// async_tx_recovery_init binds caller scratch and the origin/signer grant
// before async_tx_start. Origin is copied into caller scratch with no heap.
@(require_results)
async_tx_recovery_init :: proc(
	c: ^Client,
	s: ^Async_Tx_State,
	r: ^Async_Tx_Recovery_State,
	caller: Wallet_Caller,
	scratch: Async_Tx_Recovery_Scratch,
) -> Error {
	if c == nil || s == nil || r == nil {
		return Error(Client_Error.Invalid_Params)
	}
	if r.tx != nil || r.phase != .Empty || r.busy {
		return Error(Client_Error.Invalid_Params)
	}
	switch s.phase {
	case .Idle, .Done, .Failed, .Cancelled:
	case .Filling, .Beginning, .Signing, .Sending, .Awaiting_Reply, .Awaiting_Approval:
		return Error(Client_Error.Invalid_Params)
	}
	if err := check_caller(caller); err != nil {
		return err
	}
	addr, has_signer := client_signer_address(c)
	if !has_signer {
		return Error(Client_Error.Missing_Signer)
	}
	if err := require_origin_account(caller, false, addr); err != nil {
		return err
	}
	origin_len := len(caller.origin)
	if origin_len == 0 || origin_len > ASYNC_TX_ATTEMPT_MAX_ORIGIN {
		return Error(Client_Error.Invalid_Params)
	}
	need_record := ASYNC_TX_ATTEMPT_FIXED_BYTES + origin_len
	if len(scratch.origin) < origin_len || len(scratch.record) < need_record {
		return Error(Client_Error.Invalid_Params)
	}
	if async_tx_recovery_slices_overlap(scratch.origin, scratch.record) {
		return Error(Client_Error.Invalid_Params)
	}
	copy(scratch.origin[:origin_len], caller.origin)
	origin := string(scratch.origin[:origin_len])
	generation := r.prepare_generation
	r^ = Async_Tx_Recovery_State{
		tx                 = s,
		origin             = origin,
		record             = scratch.record,
		bound_signer       = addr,
		prepare_generation = generation,
		phase              = .Bound,
	}
	return nil
}

@(private, require_results)
async_tx_recovery_send_reply_event :: proc(
	r: ^Async_Tx_Recovery_State,
	act: Async_Tx_Action,
) -> Async_Tx_Recovery_Event {
	if act.kind == .Submitted && act.generation == r.armed_generation &&
		act.tx_hash == r.attempt.hash {
		r.phase = .Submitted
		return Async_Tx_Recovery_Event{
			kind               = .Submitted,
			prepare_generation = r.prepare_generation,
			action             = act,
			attempt            = r.attempt,
			record             = r.record,
		}
	}
	r.phase = .Unknown
	return Async_Tx_Recovery_Event{
		kind               = .Unknown,
		prepare_generation = r.prepare_generation,
		attempt            = r.attempt,
		record             = r.record,
	}
}

@(private, require_results)
async_tx_recovery_prepare_event :: proc(
	c: ^Client,
	r: ^Async_Tx_Recovery_State,
	caller: Wallet_Caller,
	s: ^Async_Tx_State,
	act: Async_Tx_Action,
	nonce: u64,
	nonce_ok: bool,
) -> (Async_Tx_Recovery_Event, Error) {
	if !nonce_ok || s.bound_signer != r.bound_signer {
		r.phase = .Unknown
		s.generation += 1
		return {}, Error(Client_Error.Invalid_Params)
	}
	if err := async_tx_recovery_check_scope(c, caller, r.origin, r.bound_signer); err != nil {
		r.phase = .Unknown
		s.generation += 1
		return {}, err
	}
	chain, has_chain := c.chain_id.?
	if !has_chain || chain == 0 || chain != s.bound_chain {
		r.phase = .Unknown
		s.generation += 1
		return {}, async_tx_recovery_chain_error()
	}
	send, ok := &s.data.(Async_Tx_Send)
	if !ok || len(send.raw) == 0 {
		r.phase = .Unknown
		s.generation += 1
		return {}, Error(Client_Error.Internal)
	}
	if r.prepare_generation == ~u64(0) {
		r.phase = .Unknown
		s.generation += 1
		return {}, Error(Client_Error.Invalid_Params)
	}
	attempt := Async_Tx_Attempt{
		version  = ASYNC_TX_ATTEMPT_VERSION,
		hash     = types.keccak256(send.raw),
		chain_id = chain,
		signer   = r.bound_signer,
		nonce    = nonce,
		origin   = r.origin,
	}
	record, eerr := async_tx_attempt_encode(attempt, r.record)
	if eerr != nil {
		r.phase = .Unknown
		s.generation += 1
		return {}, eerr
	}
	r.prepare_generation += 1
	r.attempt = attempt
	r.record = record
	r.pending_generation = act.generation
	r.armed_generation = 0
	async_tx_recovery_clear_save(r)
	r.phase = .Prepared
	return Async_Tx_Recovery_Event{
		kind               = .Prepare,
		prepare_generation = r.prepare_generation,
		attempt            = r.attempt,
		record             = r.record,
	}, nil
}

// async_tx_recovery_on_reply forwards existing reply logic. Verify_Chain stores
// a Prepare event without exposing send; send replies require armed generation
// and unchanged scope/chain. Signer callback reentry returns Invalid_Params.
@(require_results)
async_tx_recovery_on_reply :: proc(
	c: ^Client,
	r: ^Async_Tx_Recovery_State,
	caller: Wallet_Caller,
	reply: Async_Tx_Reply,
) -> (Async_Tx_Recovery_Event, Error) {
	if r == nil || r.busy || r.tx == nil || r.phase == .Empty {
		return {}, Error(Client_Error.Invalid_Params)
	}
	r.busy = true
	defer r.busy = false
	s := r.tx
	if c == nil {
		return {}, Error(Client_Error.Null_Client)
	}
	if err := async_tx_recovery_check_scope(c, caller, r.origin, r.bound_signer); err != nil {
		async_tx_recovery_scope_failed(r)
		return {}, err
	}
	if s.bound_signer != r.bound_signer {
		async_tx_recovery_scope_failed(r)
		return {}, unauthorized()
	}
	was_send := s.phase == .Awaiting_Reply && s.step == .Send_Raw
	if was_send {
		if r.phase != .Armed || s.generation != r.armed_generation {
			return {}, Error(Client_Error.Invalid_Params)
		}
		if !async_tx_recovery_chain_matches(c, s, r.attempt.chain_id) {
			r.phase = .Unknown
			return {}, async_tx_recovery_chain_error()
		}
	}
	verify_nonce: u64
	verify_nonce_ok := false
	if s.phase == .Awaiting_Reply && s.step == .Verify_Chain {
		if ap, ok := &s.data.(Async_Tx_Approval); ok {
			verify_nonce, verify_nonce_ok = async_tx_recovery_tx_nonce(ap.tx)
		}
	}
	act, err := async_tx_on_reply(c, s, reply)
	if err != nil {
		if was_send && r.phase == .Armed {
			r.phase = .Unknown
			return Async_Tx_Recovery_Event{
				kind               = .Unknown,
				prepare_generation = r.prepare_generation,
				attempt            = r.attempt,
				record             = r.record,
			}, err
		}
		return {}, err
	}
	if act.kind == .None {
		return {}, nil
	}
	if was_send {
		return async_tx_recovery_send_reply_event(r, act), nil
	}
	if act.kind == .Send && act.method == "eth_sendRawTransaction" {
		return async_tx_recovery_prepare_event(
			c, r, caller, s, act, verify_nonce, verify_nonce_ok,
		)
	}
	return Async_Tx_Recovery_Event{kind = .Action, action = act}, nil
}

// async_tx_recovery_register_save binds a started save to this Prepare before
// its callback: exact prepare generation, adapter session, op id and next
// revision. Duplicate registrations and stale generations are rejected.
@(require_results)
async_tx_recovery_register_save :: proc(
	c: ^Client,
	r: ^Async_Tx_Recovery_State,
	caller: Wallet_Caller,
	save: Async_Tx_Recovery_Save,
) -> Error {
	if r == nil || r.busy || c == nil || r.tx == nil {
		return Error(Client_Error.Invalid_Params)
	}
	r.busy = true
	defer r.busy = false
	if r.phase != .Prepared || save.prepare_generation == 0 ||
		save.prepare_generation != r.prepare_generation || save.storage_session == 0 ||
		save.op_id == 0 || save.next_revision == 0 {
		return Error(Client_Error.Invalid_Params)
	}
	s := r.tx
	if err := async_tx_recovery_check_scope(c, caller, r.origin, r.bound_signer); err != nil {
		async_tx_recovery_invalidate(r)
		return err
	}
	if s.bound_signer != r.bound_signer {
		async_tx_recovery_invalidate(r)
		return unauthorized()
	}
	if !async_tx_recovery_chain_matches(c, s, r.attempt.chain_id) {
		async_tx_recovery_invalidate(r)
		return async_tx_recovery_chain_error()
	}
	decoded, derr := async_tx_attempt_decode(r.record)
	if derr != nil || !async_tx_recovery_attempt_equal(decoded, r.attempt) {
		async_tx_recovery_invalidate(r)
		return Error(Client_Error.Invalid_Params)
	}
	if s.phase != .Sending || s.step != .Send_Raw || s.request_id != 0 ||
		s.builder_used || s.generation != r.pending_generation {
		async_tx_recovery_invalidate(r)
		return Error(Client_Error.Invalid_Params)
	}
	r.save_session = save.storage_session
	r.save_op_id = save.op_id
	r.save_next_revision = save.next_revision
	r.phase = .Save_Registered
	return nil
}

// async_tx_recovery_arm consumes the registered save only when the host's
// trusted strict-CAS completion matches it exactly. Mismatches leave the
// pending save intact; scope/chain changes invalidate. Success bumps state
// generation and exposes the raw send action.
@(require_results)
async_tx_recovery_arm :: proc(
	c: ^Client,
	r: ^Async_Tx_Recovery_State,
	caller: Wallet_Caller,
	commit: Async_Tx_Recovery_Commit,
) -> (Async_Tx_Action, Error) {
	if r == nil || r.busy || c == nil || r.tx == nil {
		return {}, Error(Client_Error.Invalid_Params)
	}
	r.busy = true
	defer r.busy = false
	s := r.tx
	if r.phase != .Save_Registered {
		return {}, Error(Client_Error.Invalid_Params)
	}
	if commit.prepare_generation == 0 || commit.storage_session == 0 ||
		commit.op_id == 0 || commit.revision == 0 ||
		commit.prepare_generation != r.prepare_generation ||
		commit.storage_session != r.save_session ||
		commit.op_id != r.save_op_id || commit.revision != r.save_next_revision ||
		!async_tx_recovery_bytes_equal(commit.record, r.record) {
		return {}, Error(Client_Error.Invalid_Params)
	}
	if err := async_tx_recovery_check_scope(c, caller, r.origin, r.bound_signer); err != nil {
		async_tx_recovery_invalidate(r)
		return {}, err
	}
	if s.bound_signer != r.bound_signer {
		async_tx_recovery_invalidate(r)
		return {}, unauthorized()
	}
	decoded, derr := async_tx_attempt_decode(r.record)
	if derr != nil || !async_tx_recovery_attempt_equal(decoded, r.attempt) {
		async_tx_recovery_invalidate(r)
		return {}, Error(Client_Error.Invalid_Params)
	}
	if !async_tx_recovery_chain_matches(c, s, r.attempt.chain_id) {
		async_tx_recovery_invalidate(r)
		return {}, async_tx_recovery_chain_error()
	}
	if s.phase != .Sending || s.step != .Send_Raw || s.request_id != 0 ||
		s.builder_used || s.generation != r.pending_generation {
		async_tx_recovery_invalidate(r)
		return {}, Error(Client_Error.Invalid_Params)
	}
	s.generation += 1
	r.armed_generation = s.generation
	r.pending_generation = 0
	async_tx_recovery_clear_save(r)
	r.phase = .Armed
	return Async_Tx_Action{
		kind       = .Send,
		generation = s.generation,
		method     = "eth_sendRawTransaction",
	}, nil
}

@(private, require_results)
async_tx_recovery_validate_attempt :: proc(
	c: ^Client,
	caller: Wallet_Caller,
	verified_chain_id: u64,
	record: []u8,
) -> (Async_Tx_Attempt, Error) {
	if c == nil || verified_chain_id == 0 || len(record) == 0 {
		return {}, Error(Client_Error.Invalid_Params)
	}
	attempt, derr := async_tx_attempt_decode(record)
	if derr != nil {
		return {}, derr
	}
	if verified_chain_id != attempt.chain_id {
		return {}, async_tx_recovery_chain_error()
	}
	if cached, has := c.chain_id.?; has && cached != verified_chain_id {
		return {}, async_tx_recovery_chain_error()
	}
	if err := async_tx_recovery_check_scope(c, caller, attempt.origin, attempt.signer); err != nil {
		return {}, err
	}
	return attempt, nil
}

// async_tx_recovery_unknown validates a recovered record for explicit hash
// lookup only; it returns no action, approval, raw bytes or automatic resend.
@(require_results)
async_tx_recovery_unknown :: proc(
	c: ^Client,
	caller: Wallet_Caller,
	verified_chain_id: u64,
	record: []u8,
) -> (Async_Tx_Attempt, Error) {
	return async_tx_recovery_validate_attempt(c, caller, verified_chain_id, record)
}

// async_tx_recovery_cleanup returns a zero-byte tombstone CAS token only for
// a verified matching result hash. The host compares the current revision
// and bytes before writing; it never unconditionally deletes the slot.
@(require_results)
async_tx_recovery_cleanup :: proc(
	c: ^Client,
	caller: Wallet_Caller,
	verified_chain_id: u64,
	record: []u8,
	revision: u64,
	result_hash: types.Hash,
) -> (Async_Tx_Recovery_Cleanup, Error) {
	if revision == 0 {
		return {}, Error(Client_Error.Invalid_Params)
	}
	attempt, err := async_tx_recovery_validate_attempt(c, caller, verified_chain_id, record)
	if err != nil {
		return {}, err
	}
	if result_hash == (types.Hash{}) || result_hash != attempt.hash {
		return {}, Error(Eip1193_Error{code = EIP1193_INVALID_PARAMS, message = "Transaction hash mismatch"})
	}
	return Async_Tx_Recovery_Cleanup{
		revision = revision,
		hash     = result_hash,
		record   = record,
	}, nil
}

// async_tx_recovery_destroy drops borrowed references without freeing caller
// scratch; it is a no-op while a callback is executing.
async_tx_recovery_destroy :: proc(r: ^Async_Tx_Recovery_State) {
	if r == nil || r.busy {
		return
	}
	generation := r.prepare_generation
	r^ = {}
	r.prepare_generation = generation
}
