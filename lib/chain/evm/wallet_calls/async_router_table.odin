package wallet_calls

import "base:runtime"
import client "onaz:chain/evm/client"
import rpc "onaz:chain/evm/rpc"

// Async_Router_Request_Id carries a slot generation; stale handles never
// resolve to a new request in the same slot.
Async_Router_Request_Id :: distinct u64

@(private)
Async_Router_Table_Slot :: struct {
	state: Async_Router_State,
}

@(private)
Async_Router_Table_Handle :: struct {
	slot: ^Async_Router_Table_Slot,
	gen:  u32,
}

// Async_Router_Request_Table keeps a small bounded handle array; request
// slots are allocated on begin and freed on terminal outcomes.
Async_Router_Request_Table :: struct {
	handles:   []Async_Router_Table_Handle,
	allocator: runtime.Allocator,
}

@(private, require_results)
async_router_table_make_id :: proc(index: int, gen: u32) -> Async_Router_Request_Id {
	return Async_Router_Request_Id((u64(gen) << 32) | u64(index + 1))
}

@(private, require_results)
async_router_table_handle :: proc(t: ^Async_Router_Request_Table, id: Async_Router_Request_Id) -> (int, ^Async_Router_Table_Handle, bool) {
	if t == nil || len(t.handles) == 0 {
		return 0, nil, false
	}
	raw := u64(id)
	low := int(raw & 0xffff_ffff)
	gen := u32(raw >> 32)
	index := low - 1
	if low == 0 || index < 0 || index >= len(t.handles) {
		return 0, nil, false
	}
	h := &t.handles[index]
	if h.slot == nil || h.gen == 0 || h.gen != gen {
		return 0, nil, false
	}
	return index, h, true
}

@(private, require_results)
async_router_table_handle_slot :: proc(t: ^Async_Router_Request_Table, id: Async_Router_Request_Id) -> (^Async_Router_Table_Handle, ^Async_Router_Table_Slot, bool) {
	_, h, ok := async_router_table_handle(t, id)
	if !ok || h.slot == nil {
		return nil, nil, false
	}
	return h, h.slot, true
}

@(private)
async_router_table_release_handle :: proc(t: ^Async_Router_Request_Table, h: ^Async_Router_Table_Handle) {
	if h.slot != nil {
		async_router_destroy(&h.slot.state)
		free(h.slot, t.allocator)
		h.slot = nil
	}
}

// async_router_table_init creates a table holding at most capacity pending
// requests. Its fixed handle array is the only persistent allocation.
@(require_results)
async_router_table_init :: proc(
	t: ^Async_Router_Request_Table,
	capacity: int,
	allocator := context.allocator,
) -> client.Error {
	if t == nil || capacity <= 0 || capacity > 1 << 24 {
		return client.Error(client.Client_Error.Invalid_Params)
	}
	handles, err := make([]Async_Router_Table_Handle, capacity, allocator)
	if err != nil {
		return client.Error(client.Client_Error.Alloc_Failed)
	}
	t^ = Async_Router_Request_Table{handles = handles, allocator = allocator}
	return nil
}

// async_router_table_destroy aborts up to len(outcomes) active requests,
// copying each outcome, and frees the table once no active slot remains.
@(require_results)
async_router_table_destroy :: proc(
	t: ^Async_Router_Request_Table,
	outcomes: []Async_Router_Outcome,
) -> int {
	if t == nil {
		return 0
	}
	count := async_router_table_abort(t, nil, outcomes)
	all_free := true
	for h in t.handles {
		if h.slot != nil {
			all_free = false
			break
		}
	}
	if all_free {
		if len(t.handles) > 0 {
			delete(t.handles, t.allocator)
		}
		t^ = {}
	}
	return count
}

@(private, require_results)
async_router_table_phase_terminal :: proc(phase: Async_Router_Phase) -> bool {
	switch phase {
	case .Idle, .Done, .Failed, .Cancelled, .Unknown:
		return true
	case .Sending, .Awaiting_Reply, .Awaiting_Approval, .Awaiting_Submit, .Awaiting_Recovery, .Working:
		return false
	}
	return false
}

@(private)
async_router_table_after :: proc(t: ^Async_Router_Request_Table, h: ^Async_Router_Table_Handle, action: Async_Router_Action, err: client.Error) -> (Async_Router_Action, client.Error) {
	if h != nil && h.slot != nil && async_router_table_phase_terminal(h.slot.state.phase) {
		async_router_table_release_handle(t, h)
	}
	return action, err
}

@(private, require_results)
async_router_table_begin_impl :: proc(
	router: ^Router,
	t: ^Async_Router_Request_Table,
	caller: client.Wallet_Caller,
	method: string,
	params_json: string,
	recovery: ^client.Async_Tx_Recovery_State,
	scratch: client.Async_Tx_Recovery_Scratch,
	allocator: runtime.Allocator,
) -> (Async_Router_Request_Id, Async_Router_Action, client.Error) {
	if t == nil || len(t.handles) == 0 {
		return 0, {}, client.Error(client.Client_Error.Invalid_Params)
	}
	index := -1
	for &h, i in t.handles {
		if h.slot == nil {
			index = i
			break
		}
	}
	if index < 0 {
		return 0, {}, client.Error(client.Eip1193_Error{code = client.EIP1193_INTERNAL_ERROR, message = "Too many pending requests"})
	}
	h := &t.handles[index]
	h.gen += 1
	if h.gen == 0 {
		h.gen = 1
	}
	slot := new(Async_Router_Table_Slot, t.allocator)
	if slot == nil {
		return 0, {}, client.Error(client.Client_Error.Alloc_Failed)
	}
	slot.state = Async_Router_State{allocator = allocator}
	h.slot = slot
	action: Async_Router_Action
	err: client.Error
	if recovery != nil {
		action, err = async_router_start_recovery(router, &slot.state, caller, method, params_json, recovery, scratch, allocator)
	} else {
		action, err = async_router_start(router, &slot.state, caller, method, params_json, allocator)
	}
	if err != nil {
		async_router_table_release_handle(t, h)
		return 0, {}, err
	}
	id := async_router_table_make_id(index, h.gen)
	if action.kind == .Done {
		async_router_table_release_handle(t, h)
		return 0, action, nil
	}
	return id, action, nil
}

// async_router_table_begin starts one origin-bound request in a free slot.
@(require_results)
async_router_table_begin :: proc(
	router: ^Router,
	t: ^Async_Router_Request_Table,
	caller: client.Wallet_Caller,
	method: string,
	params_json: string,
	allocator := context.allocator,
) -> (Async_Router_Request_Id, Async_Router_Action, client.Error) {
	return async_router_table_begin_impl(router, t, caller, method, params_json, nil, {}, allocator)
}

// async_router_table_begin_recovery starts a forwarded request with recovery.
@(require_results)
async_router_table_begin_recovery :: proc(
	router: ^Router,
	t: ^Async_Router_Request_Table,
	caller: client.Wallet_Caller,
	method: string,
	params_json: string,
	recovery: ^client.Async_Tx_Recovery_State,
	scratch: client.Async_Tx_Recovery_Scratch,
	allocator := context.allocator,
) -> (Async_Router_Request_Id, Async_Router_Action, client.Error) {
	if recovery == nil {
		return 0, {}, client.Error(client.Client_Error.Invalid_Params)
	}
	return async_router_table_begin_impl(router, t, caller, method, params_json, recovery, scratch, allocator)
}

// async_router_table_begin_rpc builds a native request for id.
@(require_results)
async_router_table_begin_rpc :: proc(
	router: ^Router,
	t: ^Async_Router_Request_Table,
	id: Async_Router_Request_Id,
	action: Async_Router_Action,
	session: ^rpc.Async_Session,
	allocator := context.allocator,
) -> (u64, []u8, client.Error) {
	_, slot, ok := async_router_table_handle_slot(t, id)
	if !ok {
		return 0, nil, client.Error(client.Client_Error.Invalid_Params)
	}
	return async_router_begin(router, &slot.state, action, session, allocator)
}

// async_router_table_begin_host builds a browser-adapter request for id.
@(require_results)
async_router_table_begin_host :: proc(
	router: ^Router,
	t: ^Async_Router_Request_Table,
	id: Async_Router_Request_Id,
	action: Async_Router_Action,
	begin: client.Async_Wallet_Host_Begin_Proc,
	begin_user: rawptr,
) -> (u64, client.Error) {
	_, slot, ok := async_router_table_handle_slot(t, id)
	if !ok {
		return 0, client.Error(client.Client_Error.Invalid_Params)
	}
	return async_router_begin_host(router, &slot.state, action, begin, begin_user)
}

// async_router_table_on_sent binds a begun Send to its host id.
@(require_results)
async_router_table_on_sent :: proc(
	t: ^Async_Router_Request_Table,
	id: Async_Router_Request_Id,
	action: Async_Router_Action,
	request_id: u64,
) -> client.Error {
	_, slot, ok := async_router_table_handle_slot(t, id)
	if !ok {
		return client.Error(client.Client_Error.Invalid_Params)
	}
	return async_router_on_sent(&slot.state, action, request_id)
}

// async_router_table_on_reply feeds one reply for id.
@(require_results)
async_router_table_on_reply :: proc(
	router: ^Router,
	t: ^Async_Router_Request_Table,
	id: Async_Router_Request_Id,
	reply: Async_Router_Reply,
) -> (Async_Router_Action, client.Error) {
	_, slot, ok := async_router_table_handle_slot(t, id)
	if !ok {
		return {}, nil
	}
	action, err := async_router_on_reply(router, &slot.state, reply)
	_, h, _ := async_router_table_handle(t, id)
	return async_router_table_after(t, h, action, err)
}

// async_router_table_on_send_failed reports a failed Send for id.
@(require_results)
async_router_table_on_send_failed :: proc(
	router: ^Router,
	t: ^Async_Router_Request_Table,
	id: Async_Router_Request_Id,
	action_in: Async_Router_Action,
	err: rpc.Error,
) -> (Async_Router_Action, client.Error) {
	_, slot, ok := async_router_table_handle_slot(t, id)
	if !ok {
		return {}, client.Error(client.Client_Error.Invalid_Params)
	}
	action, out_err := async_router_on_send_failed(router, &slot.state, action_in, err)
	_, h, _ := async_router_table_handle(t, id)
	return async_router_table_after(t, h, action, out_err)
}

// async_router_table_approve reports approval for id.
@(require_results)
async_router_table_approve :: proc(
	router: ^Router,
	t: ^Async_Router_Request_Table,
	id: Async_Router_Request_Id,
	approval_token: u64,
	approved: bool,
) -> (Async_Router_Action, client.Error) {
	_, slot, ok := async_router_table_handle_slot(t, id)
	if !ok {
		return {}, client.Error(client.Client_Error.Invalid_Params)
	}
	action, err := async_router_approve(router, &slot.state, approval_token, approved)
	_, h, _ := async_router_table_handle(t, id)
	return async_router_table_after(t, h, action, err)
}

// async_router_table_on_submit reports host submit outcome for id's Submit.
@(require_results)
async_router_table_on_submit :: proc(
	router: ^Router,
	t: ^Async_Router_Request_Table,
	id: Async_Router_Request_Id,
	action_in: Async_Router_Action,
	submit_result: Submit_Result,
) -> (Async_Router_Action, client.Error) {
	_, slot, ok := async_router_table_handle_slot(t, id)
	if !ok {
		return {}, client.Error(client.Client_Error.Invalid_Params)
	}
	action, err := async_router_on_submit(router, &slot.state, action_in, submit_result)
	_, h, _ := async_router_table_handle(t, id)
	return async_router_table_after(t, h, action, err)
}

// async_router_table_approval_view returns the borrowed approval content.
@(require_results)
async_router_table_approval_view :: proc(
	t: ^Async_Router_Request_Table,
	id: Async_Router_Request_Id,
	approval_token: u64,
) -> (Async_Router_Approval_View, bool) {
	_, slot, ok := async_router_table_handle_slot(t, id)
	if !ok {
		return {}, false
	}
	return async_router_approval_view(&slot.state, approval_token)
}

// async_router_table_cancel cancels id; Submit returns Unknown with owned batch_id.
@(require_results)
async_router_table_cancel :: proc(
	t: ^Async_Router_Request_Table,
	id: Async_Router_Request_Id,
) -> (Async_Router_Action, client.Error) {
	h, slot, ok := async_router_table_handle_slot(t, id)
	if !ok {
		return {}, nil
	}
	action, err := async_router_cancel(&slot.state)
	if action.kind == .None && err == nil && h != nil && h.slot != nil {
		async_router_table_release_handle(t, h)
		return action, err
	}
	return async_router_table_after(t, h, action, err)
}

// async_router_table_abort ends matching idle requests (all when origin is
// nil) and writes one outcome each, stopping when outcomes is full.
@(private, require_results)
async_router_table_abort :: proc(
	t: ^Async_Router_Request_Table,
	origin: Maybe(string),
	outcomes: []Async_Router_Outcome,
) -> int {
	if t == nil {
		return 0
	}
	want, by_origin := origin.?
	count := 0
	for &h, i in t.handles {
		if h.slot == nil || h.slot.state.busy || (by_origin && async_router_origin(&h.slot.state) != want) {
			continue
		}
		if count >= len(outcomes) {
			return count
		}
		outcome: Async_Router_Outcome
		if !async_router_destroy_outcome(&h.slot.state, &outcome) {
			continue
		}
		outcome.id = async_router_table_make_id(i, h.gen)
		outcomes[count] = outcome
		count += 1
		async_router_table_release_handle(t, &h)
	}
	return count
}

// async_router_table_fail_origin aborts matching requests in one call. One
// outcome is written per request; if outcomes is too small, later requests
// stay active and are reported by the next call.
@(require_results)
async_router_table_fail_origin :: proc(
	t: ^Async_Router_Request_Table,
	origin: string,
	outcomes: []Async_Router_Outcome,
) -> int {
	return async_router_table_abort(t, origin, outcomes)
}

// async_router_table_fail_all aborts every active request in one call with
// the same outcome and capacity rules as fail_origin.
@(require_results)
async_router_table_fail_all :: proc(
	t: ^Async_Router_Request_Table,
	outcomes: []Async_Router_Outcome,
) -> int {
	return async_router_table_abort(t, nil, outcomes)
}
