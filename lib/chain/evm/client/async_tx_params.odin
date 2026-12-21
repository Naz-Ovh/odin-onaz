package client

import "core:strings"
import rpc "onaz:chain/evm/rpc"

// Native hosts call async_tx_begin with an rpc.Async_Session; browser hosts
// wrap fetch_adapter_begin_builder, ws_adapter_begin_builder or
// provider_adapter_begin_builder in an Async_Tx_Host_Begin_Proc and call
// async_tx_begin_host. The builder stays private and writes only validated
// action params; stale or duplicate actions fail before the host builder runs.

// Async_Tx_Host_Begin_Proc bridges async_tx_begin_host to a host adapter's
// begin_builder. It must call params_build synchronously and return a nonzero
// registered id or a begin error (transport/decode enum). If it registers an
// id before failing or violating this contract, the host must cancel that
// registration itself; params_user is borrowed for the call only.
Async_Tx_Host_Begin_Proc :: #type proc(
	user: rawptr,
	method: string,
	params_user: rawptr,
	params_build: rpc.Async_Params_Builder,
) -> (u64, rpc.Error)

@(private, require_results)
async_tx_step_method :: proc(step: Async_Tx_Step) -> string {
	switch step {
	case .Chain_Fill, .Verify_Chain:
		return "eth_chainId"
	case .Fee_Probe, .Priority_Fallback_Probe:
		return "eth_feeHistory"
	case .Nonce:
		return "eth_getTransactionCount"
	case .Gas_Estimate:
		return "eth_estimateGas"
	case .Gas_Price:
		return "eth_gasPrice"
	case .Max_Priority:
		return "eth_maxPriorityFeePerGas"
	case .Send_Raw:
		return "eth_sendRawTransaction"
	case .None:
		return ""
	}
	return ""
}

@(private, require_results)
async_tx_action_matches_send :: proc(s: ^Async_Tx_State, action: Async_Tx_Action) -> bool {
	if s == nil || s.phase != .Sending || s.step == .None || action.kind != .Send {
		return false
	}
	if action.generation != s.generation {
		return false
	}
	return action.method == async_tx_step_method(s.step)
}

@(private, require_results)
async_tx_send_action :: proc(s: ^Async_Tx_State, step: Async_Tx_Step) -> Async_Tx_Action {
	s.generation += 1
	s.phase = .Sending
	s.step = step
	s.request_id = 0
	s.builder_used = false
	return Async_Tx_Action{
		kind       = .Send,
		generation = s.generation,
		method     = async_tx_step_method(step),
	}
}

@(private, require_results)
async_tx_approve_action :: proc(s: ^Async_Tx_State) -> Async_Tx_Action {
	s.generation += 1
	s.phase = .Awaiting_Approval
	s.step = .None
	s.request_id = 0
	s.builder_used = false
	return Async_Tx_Action{
		kind           = .Approve,
		generation     = s.generation,
		approval_token = s.generation,
	}
}

@(private, require_results)
async_tx_call_request :: proc(s: ^Async_Tx_State, f: ^Async_Tx_Fill) -> rpc.Call_Request {
	call := rpc.Call_Request{
		to    = f.req.to,
		value = f.req.value,
		data  = f.req.data,
	}
	if f.nonce_supplied {
		call.nonce = f.req.nonce
	}
	if f.chain_supplied {
		call.chain_id = f.req.chain_id
	}
	if from, has := f.req.from.?; has {
		call.from = from
	} else {
		call.from = s.bound_signer
	}
	if gp, has := f.req.gas_price.?; has {
		call.gas_price = gp
	}
	if mf, has := f.req.max_fee_per_gas.?; has {
		call.max_fee_per_gas = mf
	}
	if pf, has := f.req.max_priority_fee_per_gas.?; has {
		call.max_priority_fee_per_gas = pf
	}
	if len(f.call_access) > 0 {
		call.access_list = f.call_access
	}
	if len(f.call_auths) > 0 {
		call.authorization_list = f.call_auths
	}
	return call
}

@(private, require_results)
async_tx_prepare_estimate :: proc(s: ^Async_Tx_State, f: ^Async_Tx_Fill) -> Error {
	alloc := s.allocator
	if list, has := f.req.access_list.?; has && len(list) > 0 {
		arr, aerr := make([]rpc.Access_List_Entry, len(list), alloc)
		if aerr != nil {
			return Error(Client_Error.Alloc_Failed)
		}
		for item, i in list {
			arr[i] = rpc.Access_List_Entry{address = item.address, storage_keys = item.storage_keys}
		}
		f.call_access = arr
	}
	if list, has := f.req.authorization_list.?; has && len(list) > 0 {
		arr, aerr := make([]rpc.Authorization_List_Entry, len(list), alloc)
		if aerr != nil {
			if len(f.call_access) > 0 {
				delete(f.call_access, alloc)
				f.call_access = nil
			}
			return Error(Client_Error.Alloc_Failed)
		}
		for item, i in list {
			arr[i] = rpc.Authorization_List_Entry{
				chain_id = item.auth.chain_id,
				address  = item.auth.address,
				nonce    = item.auth.nonce,
				y_parity = item.signature.y_parity,
				r        = item.signature.r,
				s        = item.signature.s,
			}
		}
		f.call_auths = arr
	}
	return nil
}

@(private)
async_tx_write_fee_probe_params :: proc(b: ^strings.Builder) {
	rpc.param_quantity_u64(b, 1)
	rpc.param_block_tag(b, rpc.Block_Tag_Name.Latest)
	percentiles := [?]f64{50}
	rpc.param_percentiles(b, percentiles[:])
}

@(private)
Async_Tx_Params_Context :: struct {
	s:          ^Async_Tx_State,
	step:       Async_Tx_Step,
	generation: u64,
	used:       bool,
}

// async_tx_params_builder writes params for the validated context step. It is
// private and never writes invalid JSON; stale actions are rejected before
// this builder is handed to a host begin call.
@(private)
async_tx_params_builder :: proc(user: rawptr, b: ^strings.Builder) {
	if b == nil || user == nil {
		return
	}
	ctx := (^Async_Tx_Params_Context)(user)
	if ctx.s == nil {
		return
	}
	ctx.used = true
	if ctx.s.phase != .Beginning || ctx.s.step != ctx.step || !ctx.s.builder_used {
		return
	}
	if ctx.s.generation != ctx.generation || ctx.s.request_id != 0 {
		return
	}
	switch ctx.step {
	case .Chain_Fill, .Verify_Chain, .Gas_Price, .Max_Priority:
	case .Fee_Probe, .Priority_Fallback_Probe:
		async_tx_write_fee_probe_params(b)
	case .Nonce:
		f, ok := &ctx.s.data.(Async_Tx_Fill)
		if !ok {
			return
		}
		from := ctx.s.bound_signer
		if supplied, has := f.req.from.?; has {
			from = supplied
		}
		rpc.param_address(b, from)
		rpc.param_block_tag(b, rpc.Block_Tag_Name.Pending)
	case .Gas_Estimate:
		f, ok := &ctx.s.data.(Async_Tx_Fill)
		if !ok {
			return
		}
		call := async_tx_call_request(ctx.s, f)
		rpc.param_call_object(b, call)
	case .Send_Raw:
		d, ok := &ctx.s.data.(Async_Tx_Send)
		if !ok {
			return
		}
		rpc.param_bytes(b, d.raw)
	case .None:
	}
}

// async_tx_begin validates action generation and builds one native request;
// bytes are owned by the caller. Send them, then call on_sent with the same
// action and returned id. Duplicate/stale actions, zero ids and missing
// builder consumption fail. If host transport fails after begin, the host
// must cancel its session id and call on_send_failed.
@(require_results)
async_tx_begin :: proc(
	s: ^Async_Tx_State,
	action: Async_Tx_Action,
	session: ^rpc.Async_Session,
	allocator := context.allocator,
) -> (u64, []u8, Error) {
	if !async_tx_action_matches_send(s, action) || s.builder_used || s.request_id != 0 {
		return 0, nil, Error(Client_Error.Invalid_Params)
	}
	if session == nil {
		return 0, nil, Error(rpc.Transport_Error.Not_Configured)
	}
	step := s.step
	s.phase = .Beginning
	s.builder_used = true
	ctx := Async_Tx_Params_Context{s = s, step = step, generation = action.generation}
	id, request, rerr := rpc.async_begin_builder(session, action.method, &ctx, async_tx_params_builder, allocator)
	if rerr != nil {
		if s.phase == .Beginning && s.generation == action.generation {
			s.phase = .Sending
		}
		if len(request) > 0 {
			delete(request, allocator)
		}
		return 0, nil, map_rpc_error(rerr)
	}
	if id == 0 || !ctx.used {
		if id != 0 {
			_ = rpc.async_cancel(session, id)
		}
		if len(request) > 0 {
			delete(request, allocator)
		}
		if s.phase == .Beginning && s.generation == action.generation {
			s.phase = .Sending
		}
		return 0, nil, Error(Client_Error.Invalid_Params)
	}
	if s.phase != .Beginning || s.generation != action.generation || s.request_id != 0 || !s.builder_used {
		_ = rpc.async_cancel(session, id)
		if len(request) > 0 {
			delete(request, allocator)
		}
		return 0, nil, Error(Client_Error.Invalid_Params)
	}
	s.phase = .Sending
	s.request_id = id
	return id, request, nil
}

// async_tx_begin_host validates generation and calls begin synchronously.
// Browser call site: wrap rpc_browser.fetch_adapter_begin_builder (or ws/
// provider begin_builder) in an Async_Tx_Host_Begin_Proc forwarding args and
// pass the adapter as begin_user. Success requires nonzero id plus synchronous
// builder use; host cancels its adapter registration if transport fails after.
@(require_results)
async_tx_begin_host :: proc(
	s: ^Async_Tx_State,
	action: Async_Tx_Action,
	begin: Async_Tx_Host_Begin_Proc,
	begin_user: rawptr,
) -> (u64, Error) {
	if !async_tx_action_matches_send(s, action) || s.builder_used || s.request_id != 0 {
		return 0, Error(Client_Error.Invalid_Params)
	}
	if begin == nil {
		return 0, Error(Client_Error.Invalid_Params)
	}
	step := s.step
	s.phase = .Beginning
	s.builder_used = true
	ctx := Async_Tx_Params_Context{s = s, step = step, generation = action.generation}
	id, rerr := begin(begin_user, action.method, &ctx, async_tx_params_builder)
	if rerr != nil {
		if s.phase == .Beginning && s.generation == action.generation {
			s.phase = .Sending
		}
		return 0, map_rpc_error(rerr)
	}
	if id == 0 || !ctx.used {
		if s.phase == .Beginning && s.generation == action.generation {
			s.phase = .Sending
		}
		return 0, Error(Client_Error.Invalid_Params)
	}
	if s.phase != .Beginning || s.generation != action.generation || s.request_id != 0 || !s.builder_used {
		return 0, Error(Client_Error.Invalid_Params)
	}
	s.phase = .Sending
	s.request_id = id
	return id, nil
}
