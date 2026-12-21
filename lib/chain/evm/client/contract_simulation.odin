package client

import "base:runtime"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

// Contract_Simulation is one move-only composed typed eth_call simulation.
// params borrows from/block/overrides from the caller; calldata is owned with
// allocator and params.call.data aliases it. Keep the value alive until a
// browser adapter begin returns, then destroy it. The zero value is inert.
Contract_Simulation :: struct {
	params:    rpc.Eth_Call_Params,
	calldata:  []u8,
	allocator: runtime.Allocator,
}

@(private, require_results)
contract_simulation_base_check :: proc(base: rpc.Eth_Call_Params) -> Error {
	if _, has_to := base.call.to.?; has_to {
		return Error(Client_Error.Invalid_Params)
	}
	if _, has_data := base.call.data.?; has_data {
		return Error(Client_Error.Invalid_Params)
	}
	return nil
}

// contract_simulation_prepare composes a typed contract encoder with base
// Eth_Call_Params. It rejects an existing base to or data, preserves every
// other call field, block tag and overrides, and owns one encoded calldata.
@(require_results)
contract_simulation_prepare :: proc(
	spec: Contract_Function($P, $R),
	to: types.Address,
	params: ^P,
	base: rpc.Eth_Call_Params,
	allocator := context.allocator,
) -> (out: Contract_Simulation, err: Error) {
	if berr := contract_simulation_base_check(base); berr != nil {
		return out, berr
	}
	calldata, cerr := contract_function_encode(spec, params, allocator)
	if cerr != nil {
		return out, cerr
	}
	out = Contract_Simulation{
		params    = base,
		calldata  = calldata,
		allocator = allocator,
	}
	out.params.call.to = to
	out.params.call.data = calldata
	return out, nil
}

// contract_simulation_request is an alias of contract_simulation_prepare for
// request-oriented call sites. The returned value owns calldata.
@(require_results)
contract_simulation_request :: proc(
	spec: Contract_Function($P, $R),
	to: types.Address,
	params: ^P,
	base: rpc.Eth_Call_Params,
	allocator := context.allocator,
) -> (Contract_Simulation, Error) {
	return contract_simulation_prepare(spec, to, params, base, allocator)
}

// contract_simulation_destroy releases owned calldata using the allocator
// stored by prepare (falling back to allocator for a zero allocator field)
// and zeroes the value. Safe on nil, zero and repeated calls.
contract_simulation_destroy :: proc(
	sim: ^Contract_Simulation,
	allocator := context.allocator,
) {
	if sim == nil {
		return
	}
	alloc := sim.allocator
	if alloc.procedure == nil {
		alloc = allocator
	}
	if len(sim.calldata) > 0 {
		delete(sim.calldata, alloc)
	}
	sim^ = {}
}

// contract_simulation_call performs one native synchronous simulation with
// the composed typed call and decodes the result through the typed descriptor.
// Raw Rpc_Error data is preserved for simulation_revert_interpret.
@(require_results)
contract_simulation_call :: proc(
	c: ^Client,
	to: types.Address,
	spec: Contract_Function($P, $R),
	params: ^P,
	base: rpc.Eth_Call_Params,
	allocator := context.allocator,
) -> (out: R, err: Error) {
	if c == nil {
		return out, Error(Client_Error.Null_Client)
	}
	prepared, perr := contract_simulation_prepare(spec, to, params, base, allocator)
	if perr != nil {
		return out, perr
	}
	defer contract_simulation_destroy(&prepared)
	raw, rerr := rpc.simulate_call(&c.rpc, prepared.params, allocator)
	if rerr != nil {
		return out, map_rpc_error(rerr)
	}
	defer if len(raw) > 0 {
		delete(raw, allocator)
	}
	return contract_function_decode_bytes(spec, raw, allocator)
}

// contract_simulation_begin builds one owned async simulation request on s
// using the composed params, frees temporary calldata before returning, and
// returns the id and request bytes for the caller to send and delete.
@(require_results)
contract_simulation_begin :: proc(
	s: ^rpc.Async_Session,
	to: types.Address,
	spec: Contract_Function($P, $R),
	params: ^P,
	base: rpc.Eth_Call_Params,
	allocator := context.allocator,
) -> (u64, []u8, Error) {
	if s == nil {
		return 0, nil, Error(rpc.Transport_Error.Not_Configured)
	}
	prepared, perr := contract_simulation_prepare(spec, to, params, base, allocator)
	if perr != nil {
		return 0, nil, perr
	}
	defer contract_simulation_destroy(&prepared)
	id, body, berr := rpc.simulate_call_begin(s, prepared.params, allocator)
	if berr != nil {
		return 0, nil, map_rpc_error(berr)
	}
	return id, body, nil
}

// contract_simulation_complete consumes the pending simulation id, frees the
// raw response, and decodes the owned typed result through the descriptor.
@(require_results)
contract_simulation_complete :: proc(
	s: ^rpc.Async_Session,
	spec: Contract_Function($P, $R),
	id: u64,
	response: string,
	allocator := context.allocator,
) -> (out: R, err: Error) {
	if len(spec.function.name) == 0 || spec.decode == nil {
		return out, Error(Client_Error.Invalid_Params)
	}
	raw, rerr := rpc.simulate_call_complete(s, id, response, allocator)
	if rerr != nil {
		return out, map_rpc_error(rerr)
	}
	defer if len(raw) > 0 {
		delete(raw, allocator)
	}
	return contract_function_decode_bytes(spec, raw, allocator)
}

// contract_simulation_decode decodes one browser Adapter_Event.result JSON
// string through the same typed descriptor path as contract_function_decode.
@(require_results)
contract_simulation_decode :: proc(
	spec: Contract_Function($P, $R),
	result: string,
	allocator := context.allocator,
) -> (out: R, err: Error) {
	return contract_function_decode(spec, result, allocator)
}

// Contract_Simulation_Begin_Proc bridges contract_simulation_begin_browser to
// a browser adapter begin_simulation proc. It borrows params for the call only
// and returns the adapter's registered id or rpc error.
Contract_Simulation_Begin_Proc :: #type proc(
	user: rawptr,
	params: rpc.Eth_Call_Params,
) -> (u64, rpc.Error)

// contract_simulation_begin_browser composes one typed simulation, invokes
// begin synchronously (for example fetch_adapter_begin_simulation), then frees
// temporary calldata. Browser completion decodes with contract_simulation_decode.
@(require_results)
contract_simulation_begin_browser :: proc(
	to: types.Address,
	spec: Contract_Function($P, $R),
	params: ^P,
	base: rpc.Eth_Call_Params,
	begin: Contract_Simulation_Begin_Proc,
	begin_user: rawptr,
	allocator := context.allocator,
) -> (u64, Error) {
	if begin == nil {
		return 0, Error(Client_Error.Invalid_Params)
	}
	prepared, perr := contract_simulation_prepare(spec, to, params, base, allocator)
	if perr != nil {
		return 0, perr
	}
	defer contract_simulation_destroy(&prepared)
	id, berr := begin(begin_user, prepared.params)
	if berr != nil {
		return 0, map_rpc_error(berr)
	}
	if id == 0 {
		return 0, Error(Client_Error.Invalid_Params)
	}
	return id, nil
}
