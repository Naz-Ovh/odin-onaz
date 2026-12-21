package client

import rpc "onaz:chain/evm/rpc"
import tx "onaz:chain/evm/tx"
import types "onaz:chain/evm/types"

// Fill progression and transaction assembly for Async_Tx_State.

@(private, require_results)
async_tx_advance :: proc(
	c: ^Client,
	s: ^Async_Tx_State,
	validate_caps: bool,
) -> (Async_Tx_Action, Error) {
	f, ok := &s.data.(Async_Tx_Fill)
	if !ok {
		return async_tx_fail(s, Error(Client_Error.Internal))
	}
	if _, has := f.req.chain_id.?; !has {
		if cached, cok := c.chain_id.?; cok {
			f.req.chain_id = cached
		} else {
			return async_tx_send_action(s, .Chain_Fill), nil
		}
	}
	if _, has := f.req.kind.?; !has {
		kind, need_probe := async_tx_choose_kind(&f.req, &f.probe)
		if need_probe {
			return async_tx_send_action(s, .Fee_Probe), nil
		}
		f.req.kind = kind
	}
	kind := f.req.kind.?
	if verr := async_tx_validate_kind(&f.req, kind); verr != nil {
		return async_tx_fail(s, verr)
	}
	if validate_caps && !f.max_fee_derived && (kind == .Eip_1559 || kind == .Eip_7702) {
		max_fee, has_max := f.req.max_fee_per_gas.?
		priority, has_priority := f.req.max_priority_fee_per_gas.?
		if has_max && has_priority && eip1559_caps_invalid(max_fee, priority) {
			return async_tx_fail(s, Error(Client_Error.Invalid_Params))
		}
	}
	if _, has := f.req.nonce.?; !has {
		return async_tx_send_action(s, .Nonce), nil
	}
	if _, has := f.req.gas_limit.?; !has {
		if perr := async_tx_prepare_estimate(s, f); perr != nil {
			return async_tx_fail(s, perr)
		}
		return async_tx_send_action(s, .Gas_Estimate), nil
	}
	switch kind {
	case .Legacy, .Eip_2930:
		if f.req.max_fee_per_gas != nil || f.req.max_priority_fee_per_gas != nil {
			return async_tx_fail(s, Error(Client_Error.Unsupported_Field))
		}
		if _, has := f.req.gas_price.?; !has {
			return async_tx_send_action(s, .Gas_Price), nil
		}
	case .Eip_1559, .Eip_7702:
		if f.req.gas_price != nil {
			return async_tx_fail(s, Error(Client_Error.Unsupported_Field))
		}
		if _, has := f.req.max_fee_per_gas.?; !has {
			if !f.probe.probed {
				return async_tx_send_action(s, .Fee_Probe), nil
			}
			if !f.probe.has_base {
				return async_tx_fail(s, Error(Client_Error.No_Base_Fee))
			}
			doubled, derr := types.u256_checked_add(f.probe.base, f.probe.base)
			if derr != .None {
				return async_tx_fail(s, Error(Client_Error.Fee_Overflow))
			}
			f.req.max_fee_per_gas = doubled
			f.max_fee_derived = true
		}
		if _, has := f.req.max_priority_fee_per_gas.?; !has {
			return async_tx_send_action(s, .Max_Priority), nil
		}
		if f.max_fee_derived {
			max_fee := f.req.max_fee_per_gas.?
			priority := f.req.max_priority_fee_per_gas.?
			sum, serr := types.u256_checked_add(max_fee, priority)
			if serr != .None {
				return async_tx_fail(s, Error(Client_Error.Fee_Overflow))
			}
			f.req.max_fee_per_gas = sum
			f.max_fee_derived = false
		}
	}
	return async_tx_assemble(s)
}

// async_tx_assign_fetched_priority records a fetched/fallback tip; advance validates the pair once.
@(private, require_results)
async_tx_assign_fetched_priority :: proc(
	c: ^Client,
	s: ^Async_Tx_State,
	f: ^Async_Tx_Fill,
	priority: types.U256,
) -> (Async_Tx_Action, Error) {
	f.req.max_priority_fee_per_gas = priority
	return async_tx_advance(c, s, true)
}

@(private, require_results)
async_tx_choose_kind :: proc(req: ^Tx_Request, probe: ^Fee_Probe) -> (tx.Tx_Type, bool) {
	if kind, ok := req.kind.?; ok {
		return kind, false
	}
	has_auth := false
	if list, ok := req.authorization_list.?; ok && len(list) > 0 {
		has_auth = true
	}
	if has_auth {
		return .Eip_7702, false
	}
	if req.max_fee_per_gas != nil || req.max_priority_fee_per_gas != nil {
		return .Eip_1559, false
	}
	if req.gas_price != nil {
		return .Legacy, false
	}
	if !probe.probed {
		return .Legacy, true
	}
	if probe.has_base {
		return .Eip_1559, false
	}
	return .Legacy, false
}

@(private, require_results)
async_tx_validate_kind :: proc(req: ^Tx_Request, kind: tx.Tx_Type) -> Error {
	has_auth := false
	if list, ok := req.authorization_list.?; ok && len(list) > 0 {
		has_auth = true
	}
	if kind == .Eip_7702 && !has_auth {
		return Error(Client_Error.Missing_Authorization_List)
	}
	if kind != .Eip_7702 && has_auth {
		return Error(Client_Error.Unsupported_Field)
	}
	if kind == .Legacy {
		if _, ok := req.access_list.?; ok {
			return Error(Client_Error.Unsupported_Field)
		}
	}
	if kind == .Eip_7702 {
		if _, ok := req.to.?; !ok {
			return Error(Client_Error.Missing_To)
		}
	}
	return nil
}

@(private, require_results)
async_tx_assemble :: proc(s: ^Async_Tx_State) -> (Async_Tx_Action, Error) {
	f, ok := &s.data.(Async_Tx_Fill)
	if !ok {
		return async_tx_fail(s, Error(Client_Error.Internal))
	}
	kind := f.req.kind.?
	chain := f.req.chain_id.?
	nonce := f.req.nonce.?
	gas_limit := f.req.gas_limit.?
	gas_price: types.U256
	max_fee: types.U256
	priority: types.U256
	switch kind {
	case .Legacy, .Eip_2930:
		gp, has_gp := f.req.gas_price.?
		if !has_gp {
			return async_tx_fail(s, Error(Client_Error.Internal))
		}
		gas_price = gp
	case .Eip_1559, .Eip_7702:
		mf, has_mf := f.req.max_fee_per_gas.?
		pf, has_pf := f.req.max_priority_fee_per_gas.?
		if !has_mf || !has_pf {
			return async_tx_fail(s, Error(Client_Error.Internal))
		}
		max_fee = mf
		priority = pf
	}
	input: []u8
	if data, has := f.req.data.?; has {
		input = data
		f.req.data = nil
	}
	access: []tx.Access_List_Item
	if list, has := f.req.access_list.?; has {
		access = list
		f.req.access_list = nil
	}
	auths: []tx.Signed_Authorization
	if list, has := f.req.authorization_list.?; has {
		auths = list
		f.req.authorization_list = nil
	}
	filled := assemble_tx(kind, chain, nonce, gas_limit, gas_price, max_fee, priority, f.req, input, access, auths)
	tx_request_destroy(&f.req, s.allocator)
	if len(f.call_access) > 0 {
		delete(f.call_access, s.allocator)
	}
	if len(f.call_auths) > 0 {
		delete(f.call_auths, s.allocator)
	}
	if f.saved_error != nil {
		rpc.error_destroy(&f.saved_error, s.allocator)
	}
	s.bound_chain = chain
	s.data = Async_Tx_Approval{tx = filled}
	return async_tx_approve_action(s), nil
}
