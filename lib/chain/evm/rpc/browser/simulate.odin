#+build js
package evm_rpc_browser

import rpc "onaz:chain/evm/rpc"

// fetch_adapter_begin_simulation starts one typed eth_call simulation request
// on a Fetch_Adapter. It builds the checked request directly on the adapter's
// Async_Session with rpc.simulate_call_begin, then hands ownership to the
// existing fetch dispatch path. Validation/OOM failures happen before any slot
// or id is committed and never dispatch. params and its slices are borrowed
// only for this call; the adapter owns the consumed request bytes and
// completion uses the normal fetch callback/async_complete flow.
@(require_results)
fetch_adapter_begin_simulation :: proc(
	a: ^Fetch_Adapter,
	params: rpc.Eth_Call_Params,
) -> (u64, rpc.Error) {
	if a == nil || a.state == nil {
		return 0, rpc.Transport_Error.Not_Configured
	}
	state := a.state
	id, request, err := rpc.simulate_call_begin(&state.core.session, params, state.core.allocator)
	if err != nil {
		return 0, err
	}
	return fetch_adapter_submit(state, id, request)
}

// provider_adapter_begin_simulation starts one typed eth_call simulation
// request on a Provider_Adapter. It builds the checked request directly on the
// adapter's Async_Session with rpc.simulate_call_begin, then hands ownership
// to the existing provider dispatch path. Validation/OOM failures happen
// before any slot or id is committed and never dispatch. params and its slices
// are borrowed only for this call; the adapter owns the consumed request bytes
// and completion uses the normal provider callback/async_complete flow.
@(require_results)
provider_adapter_begin_simulation :: proc(
	a: ^Provider_Adapter,
	params: rpc.Eth_Call_Params,
) -> (u64, rpc.Error) {
	if a == nil || a.state == nil {
		return 0, rpc.Transport_Error.Not_Configured
	}
	state := a.state
	id, request, err := rpc.simulate_call_begin(&state.core.session, params, state.core.allocator)
	if err != nil {
		return 0, err
	}
	return provider_adapter_submit(state, id, request)
}
