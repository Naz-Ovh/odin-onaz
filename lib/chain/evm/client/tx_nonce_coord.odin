// Opt-in caller-owned nonce reservation and binding for wallet transactions.
//
// Caller owns exactly two fixed arrays: slots and account floors, referenced
// by one small coordinator value. All operations are serialized by a single
// host lifetime/serialization contract: do not share a coordinator across
// threads or interleaved hosts, and do not reinitialize storage while any old
// ref may be used. Slots are shared by all origins for a (chain_id, signer)
// pair so two origins cannot reserve the same nonce; each slot owns one exact
// borrowed stable origin (keep the string alive unchanged while live) and is
// only returned to that origin/caller. No heap, I/O, timers, callbacks or
// changes to existing client state exist.
//
// Lifecycle:
//   reserve -> Reserved (pre-sign, unbound, explicitly releasable by host)
//   bind(attempt) -> Bound (hash known; release is rejected forever)
//   import_unknown(record) -> Bound (validated OZAT unknown; never releasable)
//   retire(ref, verified_finalized_nonce) -> free slot + retained floor
//   release(ref) -> Reserved slots only; host promises no signature/broadcast
// Stale refs fail after release/retire/slot reuse via nonwrapping generation.
// Full slots, full floors, exhausted generations and EIP-2681 overflow fail
// closed without mutation. Replacement detection is intentionally separate.
//
// Trust boundary: host supplies verified_chain_id, fresh verified pending
// nonce and verified finalized nonce from live/finalized RPC observations;
// this file never calls RPC and never accepts provider account data. Exact
// caller origin, active signer, origin grant and committed non-nil Client
// chain are checked on every operation (import included). Nonces are never
// recycled after bind/uncertain/broadcast;
// only explicit pre-sign release may make an unbound reservation available
// again, and the retained per-(chain,signer) finalized floor never decreases.
// Slot origins are borrowed stable strings; keep caller.origin alive while a
// reservation is live. EIP-2681 limits valid transaction nonces to 2^64-2.
package client

import "base:intrinsics"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

// NONCE_COORD_MAX_NONCE is the largest valid transaction nonce under EIP-2681
// (account nonce may reach 2^64-1, so transaction nonce must be <= 2^64-2).
NONCE_COORD_MAX_NONCE :: max(u64) - 1

@(private)
nonce_slot_state :: enum u8 {
	Free,
	Reserved,
	Bound,
}

// Nonce_Slot is one caller-initialized opaque slot. Zero-init arrays; only
// Nonce_Coordinator procs inspect/mutate fields.
Nonce_Slot :: struct {
	chain_id:   u64,
	nonce:      u64,
	generation: u64,
	origin:     string,
	hash:       types.Hash,
	signer:     types.Address,
	version:    u16,
	state:      nonce_slot_state,
}

// Nonce_Account_Floor retains the monotonic finalized nonce floor for one
// (chain_id, signer), independent of slot reuse. Zero-init arrays.
Nonce_Account_Floor :: struct {
	chain_id:        u64,
	finalized_nonce: u64,
	signer:          types.Address,
	used:            bool,
}

// Nonce_Coordinator is caller-owned bounded state over fixed slices. Zero
// value is uninitialized; call nonce_coord_init once per storage lifetime.
Nonce_Coordinator :: struct {
	slots:           []Nonce_Slot,
	accounts:        []Nonce_Account_Floor,
	next_generation: u64,
}

// Nonce_Ref is an opaque slot/generation token. A ref is valid only for one
// live reservation; release/retire/slot reuse makes it stale.
Nonce_Ref :: struct {
	slot_index: u32,
	generation: u64,
}

// Nonce_Reservation is the caller's own nonce and opaque binding ref.
Nonce_Reservation :: struct {
	ref:   Nonce_Ref,
	nonce: u64,
}

@(private, require_results)
nonce_coord_invalid :: proc() -> Error {
	return Error(Client_Error.Invalid_Params)
}

@(private, require_results)
nonce_coord_overflow :: proc() -> Error {
	return Error(rpc.Decode_Error.Overflow)
}

@(private, require_results)
nonce_coord_chain_error :: proc() -> Error {
	return Error(Eip1193_Error{code = EIP1193_INVALID_PARAMS, message = "Chain changed"})
}

@(private, require_results)
nonce_coord_ready :: proc(coord: ^Nonce_Coordinator) -> bool {
	return coord != nil && len(coord.slots) > 0 && len(coord.accounts) > 0 &&
		raw_data(coord.slots) != nil && raw_data(coord.accounts) != nil
}

@(private, require_results)
nonce_coord_chain_matches :: proc(c: ^Client, chain_id: u64) -> bool {
	if c == nil || chain_id == 0 {
		return false
	}
	cached, has := c.chain_id.?
	return has && cached == chain_id
}

@(private, require_results)
nonce_coord_scope_basic :: proc(
	c: ^Client,
	caller: Wallet_Caller,
	signer: types.Address,
	origin: string,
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
nonce_coord_scope_slot :: proc(
	c: ^Client,
	caller: Wallet_Caller,
	slot: ^Nonce_Slot,
) -> Error {
	if err := nonce_coord_scope_basic(c, caller, slot.signer, slot.origin); err != nil {
		return err
	}
	if !nonce_coord_chain_matches(c, slot.chain_id) {
		return nonce_coord_chain_error()
	}
	return nil
}

@(private, require_results)
nonce_coord_find_floor :: proc(coord: ^Nonce_Coordinator, chain_id: u64, signer: types.Address) -> int {
	for account, i in coord.accounts {
		if account.used && account.chain_id == chain_id && account.signer == signer {
			return i
		}
	}
	return -1
}

@(private, require_results)
nonce_coord_free_floor :: proc(coord: ^Nonce_Coordinator) -> int {
	for account, i in coord.accounts {
		if !account.used {
			return i
		}
	}
	return -1
}

@(private, require_results)
nonce_coord_free_slot :: proc(coord: ^Nonce_Coordinator) -> int {
	for slot, i in coord.slots {
		if slot.state == .Free {
			return i
		}
	}
	return -1
}

@(private, require_results)
nonce_coord_find_nonce :: proc(
	coord: ^Nonce_Coordinator,
	chain_id: u64,
	signer: types.Address,
	nonce: u64,
) -> int {
	for slot, i in coord.slots {
		if slot.state != .Free && slot.chain_id == chain_id &&
			slot.signer == signer && slot.nonce == nonce {
			return i
		}
	}
	return -1
}

@(private, require_results)
nonce_coord_lookup_ref :: proc(coord: ^Nonce_Coordinator, ref: Nonce_Ref) -> (^Nonce_Slot, bool) {
	if coord == nil || ref.generation == 0 {
		return nil, false
	}
	if u64(ref.slot_index) >= u64(len(coord.slots)) {
		return nil, false
	}
	slot := &coord.slots[int(ref.slot_index)]
	if slot.state == .Free || slot.generation == 0 || slot.generation != ref.generation {
		return nil, false
	}
	return slot, true
}

@(private, require_results)
nonce_coord_pick_nonce :: proc(
	coord: ^Nonce_Coordinator,
	chain_id: u64,
	signer: types.Address,
	floor_nonce: u64,
	verified_pending_nonce: u64,
) -> (u64, bool) {
	if verified_pending_nonce > NONCE_COORD_MAX_NONCE ||
		floor_nonce > NONCE_COORD_MAX_NONCE {
		return 0, false
	}
	base := verified_pending_nonce
	if floor_nonce > base {
		base = floor_nonce
	}
	// Build one bounded 64-bit occupancy window per chunk of candidates.
	// Every window scans slots once; all-occupied windows advance by 64, so
	// each pass skips up to 64 consecutive busy nonces without extra storage.
	remaining := NONCE_COORD_MAX_NONCE - base + 1
	for remaining > 0 {
		span := u64(64)
		if remaining < 64 {
			span = remaining
		}
		occupied: u64
		for slot in coord.slots {
			if slot.state != .Free && slot.chain_id == chain_id &&
				slot.signer == signer && slot.nonce >= base {
				delta := slot.nonce - base
				if delta < span {
					occupied |= u64(1) << uint(delta)
				}
			}
		}
		free_mask: u64
		if span == 64 {
			free_mask = ~occupied
		} else {
			valid_mask := (u64(1) << uint(span)) - 1
			free_mask = (~occupied) & valid_mask
		}
		if free_mask != 0 {
			bit := u64(intrinsics.count_trailing_zeros(free_mask))
			return base + bit, true
		}
		if remaining <= 64 {
			return 0, false
		}
		base += 64
		remaining -= 64
	}
	return 0, false
}

@(private, require_results)
nonce_coord_allocate_slot :: proc(
	coord: ^Nonce_Coordinator,
	chain_id: u64,
	signer: types.Address,
	nonce: u64,
	origin: string,
	state: nonce_slot_state,
	hash: types.Hash,
	version: u16,
) -> (Nonce_Reservation, Error) {
	floor_idx := nonce_coord_find_floor(coord, chain_id, signer)
	free_floor := -1
	if floor_idx < 0 {
		free_floor = nonce_coord_free_floor(coord)
		if free_floor < 0 {
			return {}, nonce_coord_invalid()
		}
	}
	free_slot := nonce_coord_free_slot(coord)
	if free_slot < 0 {
		return {}, nonce_coord_invalid()
	}
	if coord.next_generation == 0 {
		return {}, nonce_coord_overflow()
	}
	generation := coord.next_generation
	if generation == max(u64) {
		coord.next_generation = 0
	} else {
		coord.next_generation = generation + 1
	}
	if floor_idx < 0 {
		coord.accounts[free_floor] = Nonce_Account_Floor{
			used     = true,
			chain_id = chain_id,
			signer   = signer,
		}
	}
	slot := &coord.slots[free_slot]
	slot^ = Nonce_Slot{
		state      = state,
		chain_id   = chain_id,
		signer     = signer,
		nonce      = nonce,
		hash       = hash,
		version    = version,
		origin     = origin,
		generation = generation,
	}
	return Nonce_Reservation{
		ref   = Nonce_Ref{slot_index = u32(free_slot), generation = generation},
		nonce = nonce,
	}, nil
}

// nonce_coord_init clears caller storage and activates coord. Empty slices,
// nil coord, or more than u32 slots fail closed; no allocation or I/O occurs.
// Never reinitialize storage while an old ref may still be used.
@(require_results)
nonce_coord_init :: proc(
	coord: ^Nonce_Coordinator,
	slots: []Nonce_Slot,
	accounts: []Nonce_Account_Floor,
) -> Error {
	if coord == nil || len(slots) == 0 || len(accounts) == 0 ||
		raw_data(slots) == nil || raw_data(accounts) == nil {
		return nonce_coord_invalid()
	}
	if u64(len(slots)) > u64(max(u32)) {
		return nonce_coord_invalid()
	}
	for &slot in slots {
		slot = {}
	}
	for &account in accounts {
		account = {}
	}
	coord^ = Nonce_Coordinator{
		slots           = slots,
		accounts        = accounts,
		next_generation = 1,
	}
	return nil
}

// nonce_coord_reserve reserves the lowest free nonce >= max(verified pending
// nonce, finalized floor) for the caller's exact (chain, signer, origin).
// Existing reservations of every origin on that chain/signer are skipped, so
// origins cannot reserve the same nonce. Storage full, EIP-2681 overflow,
// exhausted generation, bad caller/grant/chain or a revoked permission fail
// closed without mutation. Release only before signing and binding.
@(require_results)
nonce_coord_reserve :: proc(
	coord: ^Nonce_Coordinator,
	c: ^Client,
	caller: Wallet_Caller,
	verified_chain_id: u64,
	verified_pending_nonce: u64,
) -> (Nonce_Reservation, Error) {
	if !nonce_coord_ready(coord) {
		return {}, nonce_coord_invalid()
	}
	if c == nil {
		return {}, Error(Client_Error.Null_Client)
	}
	if err := check_caller(caller); err != nil {
		return {}, err
	}
	addr, has_signer := client_signer_address(c)
	if !has_signer {
		return {}, unauthorized()
	}
	if err := require_origin_account(caller, false, addr); err != nil {
		return {}, err
	}
	if verified_chain_id == 0 || !nonce_coord_chain_matches(c, verified_chain_id) {
		return {}, nonce_coord_chain_error()
	}
	if verified_pending_nonce > NONCE_COORD_MAX_NONCE {
		return {}, nonce_coord_overflow()
	}

	floor_idx := nonce_coord_find_floor(coord, verified_chain_id, addr)
	floor_nonce: u64
	if floor_idx >= 0 {
		floor_nonce = coord.accounts[floor_idx].finalized_nonce
	}
	nonce, nonce_ok := nonce_coord_pick_nonce(
		coord, verified_chain_id, addr, floor_nonce, verified_pending_nonce,
	)
	if !nonce_ok {
		return {}, nonce_coord_overflow()
	}
	return nonce_coord_allocate_slot(
		coord,
		verified_chain_id,
		addr,
		nonce,
		caller.origin,
		.Reserved,
		{},
		0,
	)
}

// nonce_coord_bind atomically binds a reserved nonce to a validated
// Async_Tx_Attempt hash/version. The attempt must match the slot's exact
// chain, signer, nonce and origin; exact repeat binding is idempotent, any
// other bound hash is a conflict. A slot below the account's retained
// finalized floor (even after retiring another origin's slot) is rejected,
// and bound slots can never be released.
@(require_results)
nonce_coord_bind :: proc(
	coord: ^Nonce_Coordinator,
	c: ^Client,
	caller: Wallet_Caller,
	ref: Nonce_Ref,
	attempt: Async_Tx_Attempt,
) -> Error {
	if !nonce_coord_ready(coord) {
		return nonce_coord_invalid()
	}
	slot, slot_ok := nonce_coord_lookup_ref(coord, ref)
	if !slot_ok {
		return nonce_coord_invalid()
	}
	if err := nonce_coord_scope_slot(c, caller, slot); err != nil {
		return err
	}
	floor_idx := nonce_coord_find_floor(coord, slot.chain_id, slot.signer)
	if floor_idx >= 0 && slot.nonce < coord.accounts[floor_idx].finalized_nonce {
		return nonce_coord_invalid()
	}
	if !async_tx_attempt_is_valid(attempt) {
		return nonce_coord_invalid()
	}
	if attempt.nonce > NONCE_COORD_MAX_NONCE {
		return nonce_coord_overflow()
	}
	if attempt.chain_id != slot.chain_id || attempt.signer != slot.signer ||
		attempt.nonce != slot.nonce || attempt.origin != slot.origin {
		return nonce_coord_invalid()
	}
	if slot.state == .Bound {
		if slot.hash == attempt.hash && slot.version == attempt.version {
			return nil
		}
		return nonce_coord_invalid()
	}
	if slot.state != .Reserved {
		return nonce_coord_invalid()
	}
	slot.state = .Bound
	slot.hash = attempt.hash
	slot.version = attempt.version
	return nil
}

// nonce_coord_release explicitly releases only an unbound pre-sign Reserved
// slot, under the host contract that no signature or broadcast exists. Bound,
// imported-unknown, already released or foreign-origin slots are rejected
// without mutation; no finalized floor is lowered. If this is the account's
// last active slot and its retained floor is still zero, that unused floor
// entry is removed so fixed floor storage can be reused by another account.
@(require_results)
nonce_coord_release :: proc(
	coord: ^Nonce_Coordinator,
	c: ^Client,
	caller: Wallet_Caller,
	ref: Nonce_Ref,
) -> Error {
	if !nonce_coord_ready(coord) {
		return nonce_coord_invalid()
	}
	slot, slot_ok := nonce_coord_lookup_ref(coord, ref)
	if !slot_ok {
		return nonce_coord_invalid()
	}
	if err := nonce_coord_scope_slot(c, caller, slot); err != nil {
		return err
	}
	if slot.state != .Reserved {
		return nonce_coord_invalid()
	}
	chain_id := slot.chain_id
	signer := slot.signer
	slot^ = {}
	// A zero finalized floor retained only for this released pre-sign slot
	// must not consume floor storage when no active slot remains for it.
	floor_idx := nonce_coord_find_floor(coord, chain_id, signer)
	if floor_idx >= 0 && coord.accounts[floor_idx].finalized_nonce == 0 {
		has_active := false
		for other in coord.slots {
			if other.state != .Free && other.chain_id == chain_id && other.signer == signer {
				has_active = true
				break
			}
		}
		if !has_active {
			coord.accounts[floor_idx] = {}
		}
	}
	return nil
}

// nonce_coord_retire frees one live slot only after the host supplies a
// verified finalized account nonce strictly above slot.nonce. The retained
// per-(chain,signer) floor advances monotonically and never decreases, so
// future reservations cannot reuse the retired nonce or any earlier one.
// Slot reuse assigns a fresh nonwrapping generation; every stale ref fails.
@(require_results)
nonce_coord_retire :: proc(
	coord: ^Nonce_Coordinator,
	c: ^Client,
	caller: Wallet_Caller,
	ref: Nonce_Ref,
	verified_finalized_nonce: u64,
) -> Error {
	if !nonce_coord_ready(coord) {
		return nonce_coord_invalid()
	}
	slot, slot_ok := nonce_coord_lookup_ref(coord, ref)
	if !slot_ok {
		return nonce_coord_invalid()
	}
	if err := nonce_coord_scope_slot(c, caller, slot); err != nil {
		return err
	}
	if verified_finalized_nonce <= slot.nonce {
		return nonce_coord_invalid()
	}
	floor_idx := nonce_coord_find_floor(coord, slot.chain_id, slot.signer)
	if floor_idx < 0 {
		return nonce_coord_invalid()
	}
	if verified_finalized_nonce > coord.accounts[floor_idx].finalized_nonce {
		coord.accounts[floor_idx].finalized_nonce = verified_finalized_nonce
	}
	slot^ = {}
	return nil
}

// nonce_coord_import_unknown validates an OZAT unknown recovery record via
// async_tx_recovery_unknown and imports its exact attempt as a Bound slot
// before new reservations. It requires committed non-nil Client.chain_id to
// match the record, enforces EIP-2681, finalized floor and full storage. Exact
// same bound identity is idempotent and returns the existing ref; any other
// hash/version/origin/state conflict rejects without mutation.
@(require_results)
nonce_coord_import_unknown :: proc(
	coord: ^Nonce_Coordinator,
	c: ^Client,
	caller: Wallet_Caller,
	verified_chain_id: u64,
	record: []u8,
) -> (Nonce_Reservation, Error) {
	if !nonce_coord_ready(coord) {
		return {}, nonce_coord_invalid()
	}
	if c == nil {
		return {}, Error(Client_Error.Null_Client)
	}
	attempt, aerr := async_tx_recovery_unknown(c, caller, verified_chain_id, record)
	if aerr != nil {
		return {}, aerr
	}
	if attempt.chain_id != verified_chain_id || attempt.origin != caller.origin {
		return {}, unauthorized()
	}
	if err := nonce_coord_scope_basic(c, caller, attempt.signer, caller.origin); err != nil {
		return {}, err
	}
	if !nonce_coord_chain_matches(c, attempt.chain_id) {
		return {}, nonce_coord_chain_error()
	}
	if attempt.nonce > NONCE_COORD_MAX_NONCE {
		return {}, nonce_coord_overflow()
	}

	floor_idx := nonce_coord_find_floor(coord, attempt.chain_id, attempt.signer)
	if floor_idx >= 0 && attempt.nonce < coord.accounts[floor_idx].finalized_nonce {
		return {}, nonce_coord_invalid()
	}
	existing := nonce_coord_find_nonce(coord, attempt.chain_id, attempt.signer, attempt.nonce)
	if existing >= 0 {
		slot := &coord.slots[existing]
		if slot.state == .Bound && slot.origin == caller.origin &&
			slot.hash == attempt.hash && slot.version == attempt.version &&
			slot.chain_id == attempt.chain_id && slot.signer == attempt.signer &&
			slot.nonce == attempt.nonce {
			return Nonce_Reservation{
				ref   = Nonce_Ref{slot_index = u32(existing), generation = slot.generation},
				nonce = slot.nonce,
			}, nil
		}
		return {}, nonce_coord_invalid()
	}
	return nonce_coord_allocate_slot(
		coord,
		attempt.chain_id,
		attempt.signer,
		attempt.nonce,
		caller.origin,
		.Bound,
		attempt.hash,
		attempt.version,
	)
}
