package evm_rpc

import "base:runtime"
import "core:sort"
import "core:strings"
import types "onaz:chain/evm/types"

// Simulation_Error reports validation, size or allocation failures from the
// checked eth_call params builder. None means success; callers must not send a
// request when any other value is returned.
Simulation_Error :: enum u8 {
	None,
	Invalid_Builder,
	Invalid_Fee_Fields,
	Invalid_Block,
	State_And_State_Diff,
	Duplicate_Account,
	Duplicate_Slot,
	Overflow,
	Allocation_Failed,
}

// Storage_Override is one borrowed storage slot/value pair. Slots are serialized
// as a JSON object in input order after duplicate validation.
Storage_Override :: struct {
	slot:  types.Hash,
	value: types.Hash,
}

// State_Override_Account is one borrowed Geth state override entry. None omits
// a field; Some(empty) for code writes "0x", and Some(empty) for state/stateDiff
// writes {}. All slices borrow caller memory for the call only.
State_Override_Account :: struct {
	address:            types.Address,
	balance:            Maybe(types.U256),
	nonce:              Maybe(u64),
	code:               Maybe([]u8),
	state:              Maybe([]Storage_Override),
	state_diff:         Maybe([]Storage_Override),
	move_precompile_to: Maybe(types.Address),
}

// State_Overrides is the borrowed address-keyed Geth state override set.
State_Overrides :: []State_Override_Account

// Block_Overrides mirrors the Geth eth_call block override fields verified from
// override.BlockOverrides/objects docs: number, prevRandao, time, gasLimit,
// feeRecipient, baseFeePerGas, blobBaseFee. Unsupported beaconRoot/withdrawals
// and no-op difficulty are intentionally not exposed.
Block_Overrides :: struct {
	number:           Maybe(u64),
	prev_randao:      Maybe(types.Hash),
	time:             Maybe(u64),
	gas_limit:        Maybe(u64),
	fee_recipient:    Maybe(types.Address),
	base_fee_per_gas: Maybe(types.U256),
	blob_base_fee:    Maybe(types.U256),
}

// Eth_Call_Params is the borrowed shared eth_call parameter set; call/block are
// required and overrides are Maybe so absent and explicit empty differ.
// Limits: client-side validation only (nodes enforce fork/precompile/gas);
// beaconRoot/withdrawals/difficulty omitted; duplicate sort is O(n log n), O(n)
// scratch; movePrecompileToAddress node-validated; writes are atomic on failure.
Eth_Call_Params :: struct {
	call:            Call_Request,
	block:           Block_Tag,
	state_overrides: Maybe(State_Overrides),
	block_overrides: Maybe(Block_Overrides),
}

@(private)
Simulation_Account_Key :: struct {
	key: types.Address,
}

@(private)
Simulation_Slot_Key :: struct {
	key: types.Hash,
}

@(private)
SIMULATION_SMALL_DUPLICATE_LIMIT :: 4

@(private, require_results)
simulation_compare_bytes :: proc(a, b: []u8) -> int {
	n := min(len(a), len(b))
	for i in 0 ..< n {
		if a[i] < b[i] {
			return -1
		}
		if a[i] > b[i] {
			return 1
		}
	}
	if len(a) < len(b) {
		return -1
	}
	if len(a) > len(b) {
		return 1
	}
	return 0
}

@(private, require_results)
simulation_account_key_compare :: proc(a, b: Simulation_Account_Key) -> int {
	ka := a.key
	kb := b.key
	return simulation_compare_bytes(ka[:], kb[:])
}

@(private, require_results)
simulation_slot_key_compare :: proc(a, b: Simulation_Slot_Key) -> int {
	ka := a.key
	kb := b.key
	return simulation_compare_bytes(ka[:], kb[:])
}

@(private, require_results)
simulation_validate_call_fees :: proc(call: Call_Request) -> Simulation_Error {
	_, has_gas_price := call.gas_price.?
	max_fee, has_max_fee := call.max_fee_per_gas.?
	max_priority, has_max_priority := call.max_priority_fee_per_gas.?
	if has_gas_price && (has_max_fee || has_max_priority) {
		return .Invalid_Fee_Fields
	}
	if has_max_priority {
		if !has_max_fee || types.u256_lt(max_fee, max_priority) {
			return .Invalid_Fee_Fields
		}
	}
	return .None
}

@(private, require_results)
simulation_validate_block_tag :: proc(block: Block_Tag) -> Simulation_Error {
	if block == nil {
		return .Invalid_Block
	}
	switch value in block {
	case u64:
		return .None
	case Block_Tag_Name:
		if int(value) < int(Block_Tag_Name.Latest) || int(value) > int(Block_Tag_Name.Earliest) {
			return .Invalid_Block
		}
		return .None
	}
	return .Invalid_Block
}

@(private, require_results)
simulation_validate_block_overrides :: proc(overrides: Block_Overrides) -> Simulation_Error {
	if gas_limit, ok := overrides.gas_limit.?; ok && gas_limit == 0 {
		return .Invalid_Block
	}
	return .None
}

@(private, require_results)
simulation_validate_small_account_duplicates :: proc(overrides: State_Overrides) -> Simulation_Error {
	for i in 0 ..< len(overrides) {
		for j in i + 1 ..< len(overrides) {
			if overrides[i].address == overrides[j].address {
				return .Duplicate_Account
			}
		}
	}
	return .None
}

@(private, require_results)
simulation_validate_small_slot_duplicates :: proc(slots: []Storage_Override) -> Simulation_Error {
	for i in 0 ..< len(slots) {
		for j in i + 1 ..< len(slots) {
			if slots[i].slot == slots[j].slot {
				return .Duplicate_Slot
			}
		}
	}
	return .None
}

@(private, require_results)
simulation_validate_sorted_slots :: proc(
	slots: []Storage_Override,
	scratch: []Simulation_Slot_Key,
) -> Simulation_Error {
	if len(slots) != len(scratch) {
		return .Overflow
	}
	if len(slots) <= 1 {
		return .None
	}
	for slot, index in slots {
		scratch[index].key = slot.slot
	}
	sort.heap_sort_proc(scratch, simulation_slot_key_compare)
	for i in 1 ..< len(scratch) {
		if scratch[i].key == scratch[i - 1].key {
			return .Duplicate_Slot
		}
	}
	return .None
}

@(private, require_results)
simulation_validate_state_overrides :: proc(
	overrides: State_Overrides,
	allocator: runtime.Allocator,
) -> Simulation_Error {
	max_slots := 0
	for account in overrides {
		state, has_state := account.state.?
		diff, has_diff := account.state_diff.?
		if has_state && has_diff {
			return .State_And_State_Diff
		}
		if has_state && len(state) > max_slots {
			max_slots = len(state)
		}
		if has_diff && len(diff) > max_slots {
			max_slots = len(diff)
		}
	}

	if len(overrides) <= SIMULATION_SMALL_DUPLICATE_LIMIT {
		if err := simulation_validate_small_account_duplicates(overrides); err != .None {
			return err
		}
	} else {
		if u64(len(overrides)) > u64(max(int)) / u64(size_of(Simulation_Account_Key)) {
			return .Overflow
		}
		account_keys, account_err := make([]Simulation_Account_Key, len(overrides), allocator)
		if account_err != nil {
			return .Allocation_Failed
		}
		defer delete(account_keys, allocator)
		for account, index in overrides {
			account_keys[index].key = account.address
		}
		sort.heap_sort_proc(account_keys, simulation_account_key_compare)
		for i in 1 ..< len(account_keys) {
			if account_keys[i].key == account_keys[i - 1].key {
				return .Duplicate_Account
			}
		}
	}

	if max_slots <= SIMULATION_SMALL_DUPLICATE_LIMIT {
		for account in overrides {
			if state, ok := account.state.?; ok {
				if err := simulation_validate_small_slot_duplicates(state); err != .None {
					return err
				}
			}
			if diff, ok := account.state_diff.?; ok {
				if err := simulation_validate_small_slot_duplicates(diff); err != .None {
					return err
				}
			}
		}
		return .None
	}

	if u64(max_slots) > u64(max(int)) / u64(size_of(Simulation_Slot_Key)) {
		return .Overflow
	}
	slot_keys, slot_err := make([]Simulation_Slot_Key, max_slots, allocator)
	if slot_err != nil {
		return .Allocation_Failed
	}
	defer delete(slot_keys, allocator)
	for account in overrides {
		if state, ok := account.state.?; ok {
			if len(state) <= SIMULATION_SMALL_DUPLICATE_LIMIT {
				if err := simulation_validate_small_slot_duplicates(state); err != .None {
					return err
				}
			} else {
				if err := simulation_validate_sorted_slots(state, slot_keys[:len(state)]); err != .None {
					return err
				}
			}
		}
		if diff, ok := account.state_diff.?; ok {
			if len(diff) <= SIMULATION_SMALL_DUPLICATE_LIMIT {
				if err := simulation_validate_small_slot_duplicates(diff); err != .None {
					return err
				}
			} else {
				if err := simulation_validate_sorted_slots(diff, slot_keys[:len(diff)]); err != .None {
					return err
				}
			}
		}
	}
	return .None
}

// eth_call_params_validate checks fee-field combinations, block selector and
// override bounds, state/stateDiff conflicts and duplicate accounts/slots.
// Small duplicate lists use bounded pair compares; larger lists use O(n log n)
// heap-sort scratch (O(n) memory). Errors/OOM leave inputs untouched.
@(require_results)
eth_call_params_validate :: proc(
	params: Eth_Call_Params,
	allocator := context.allocator,
) -> Simulation_Error {
	if err := simulation_validate_call_fees(params.call); err != .None {
		return err
	}
	if err := simulation_validate_block_tag(params.block); err != .None {
		return err
	}
	if overrides, ok := params.state_overrides.?; ok {
		if err := simulation_validate_state_overrides(overrides, allocator); err != .None {
			return err
		}
	}
	if overrides, ok := params.block_overrides.?; ok {
		if err := simulation_validate_block_overrides(overrides); err != .None {
			return err
		}
	}
	return .None
}

@(private)
simulation_builder_rollback :: proc(
	b: ^strings.Builder,
	start_len, start_cap: int,
	old_allocator: runtime.Allocator,
	grew: bool,
) {
	if b == nil {
		return
	}
	if len(b.buf) > start_len {
		_ = resize(&b.buf, start_len)
	}
	if grew {
		shrink_ok := cap(b.buf) <= start_cap
		if cap(b.buf) > start_cap {
			did_shrink, _ := shrink(&b.buf, start_cap)
			shrink_ok = did_shrink || cap(b.buf) <= start_cap
		}
		// Restore the allocator only if the buffer was actually restored;
		// otherwise keep the allocator stdlib assigned to the live buffer.
		if shrink_ok {
			b.buf.allocator = old_allocator
		}
	}
}

// simulation_params_measure validates params once and returns the exact byte
// width of their unchecked write for initial_sep. Private shared helper used by
// eth_call_params_write and the opt-in request builder.
@(private, require_results)
simulation_params_measure :: proc(
	params: Eth_Call_Params,
	allocator: runtime.Allocator,
	initial_sep: bool,
) -> (needed: int, err: Simulation_Error) {
	if verr := eth_call_params_validate(params, allocator); verr != .None {
		return 0, verr
	}
	size_writer := Simulation_Writer{ok = true}
	simulation_write_params_unchecked(&size_writer, params, initial_sep)
	if !size_writer.ok || size_writer.count < 0 {
		return 0, .Overflow
	}
	return size_writer.count, .None
}

// simulation_params_write_checked performs only the checked write pass using a
// width from simulation_params_measure. It never validates or measures again.
@(private, require_results)
simulation_params_write_checked :: proc(
	b: ^strings.Builder,
	params: Eth_Call_Params,
	needed: int,
	initial_sep: bool,
) -> bool {
	if b == nil || needed < 0 {
		return false
	}
	start_len := len(b.buf)
	if u64(start_len) + u64(needed) > u64(max(int)) {
		return false
	}
	write_writer := Simulation_Writer{b = b, ok = true}
	simulation_write_params_unchecked(&write_writer, params, initial_sep)
	return write_writer.ok && write_writer.count == needed && len(b.buf) == start_len + needed
}

// eth_call_params_write directly appends checked Geth eth_call params into a
// builder holding the request prefix. Exact size is calculated with checked
// arithmetic; exact-fit growth uses the builder's real allocator, never the
// scratch allocator. Failure preserves the existing prefix and length. A
// successful growth may retain capacity if rollback cannot shrink the buffer.
// Keep borrowed inputs immutable and disjoint from the destination.
@(require_results)
eth_call_params_write :: proc(
	b: ^strings.Builder,
	params: Eth_Call_Params,
	allocator := context.allocator,
) -> Simulation_Error {
	if b == nil {
		return .Invalid_Builder
	}
	initial_sep := simulation_builder_needs_param_sep(b)
	needed, err := simulation_params_measure(params, allocator, initial_sep)
	if err != .None {
		return err
	}
	start_len := len(b.buf)
	if u64(start_len) + u64(needed) > u64(max(int)) {
		return .Overflow
	}
	total := start_len + needed
	start_cap := cap(b.buf)
	old_allocator := b.buf.allocator
	grew := false
	if total > start_cap {
		if grow_err := strings.builder_grow(b, total); grow_err != nil {
			// stdlib may replace a nil allocator before a failed grow; restore
			// the exact pre-call state for zero/fixed builders.
			b.buf.allocator = old_allocator
			return .Allocation_Failed
		}
		grew = true
	}

	if !simulation_params_write_checked(b, params, needed, initial_sep) || len(b.buf) != total {
		simulation_builder_rollback(b, start_len, start_cap, old_allocator, grew)
		return .Allocation_Failed
	}
	return .None
}
