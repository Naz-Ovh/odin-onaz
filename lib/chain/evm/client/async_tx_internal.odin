package client

import "base:runtime"
import rpc "onaz:chain/evm/rpc"
import tx "onaz:chain/evm/tx"

@(private)
Async_Tx_Step :: enum u8 {
	None,
	Chain_Fill,
	Fee_Probe,
	Nonce,
	Gas_Estimate,
	Gas_Price,
	Max_Priority,
	Priority_Fallback_Probe,
	Verify_Chain,
	Send_Raw,
}

@(private)
Async_Tx_Fill :: struct {
	req:               Tx_Request,
	probe:             Fee_Probe,
	max_fee_derived:   bool,
	nonce_supplied:    bool,
	chain_supplied:    bool,
	call_access:       []rpc.Access_List_Entry,
	call_auths:        []rpc.Authorization_List_Entry,
	saved_error:       rpc.Error,
}

@(private)
Async_Tx_Approval :: struct {
	tx:           tx.Tx,
	cached_chain: Maybe(u64),
}

@(private)
Async_Tx_Send :: struct {
	raw: []u8,
}

@(private)
Async_Tx_Data :: union {
	Async_Tx_Fill,
	Async_Tx_Approval,
	Async_Tx_Send,
}

@(private)
async_tx_clear_data :: proc(s: ^Async_Tx_State) {
	if s == nil || s.data == nil {
		return
	}
	alloc := s.allocator
	switch &d in s.data {
	case Async_Tx_Fill:
		tx_request_destroy(&d.req, alloc)
		if len(d.call_access) > 0 {
			delete(d.call_access, alloc)
		}
		if len(d.call_auths) > 0 {
			delete(d.call_auths, alloc)
		}
		if d.saved_error != nil {
			rpc.error_destroy(&d.saved_error, alloc)
		}
	case Async_Tx_Approval:
		tx.tx_destroy(&d.tx, alloc)
	case Async_Tx_Send:
		if len(d.raw) > 0 {
			delete(d.raw, alloc)
		}
	}
	s.data = nil
}

@(private)
async_tx_mark_failed :: proc(s: ^Async_Tx_State) {
	async_tx_clear_data(s)
	s.phase = .Failed
	s.step = .None
	s.request_id = 0
	s.builder_used = false
	s.generation += 1
}

@(private, require_results)
async_tx_fail :: proc(s: ^Async_Tx_State, err: Error) -> (Async_Tx_Action, Error) {
	async_tx_mark_failed(s)
	return {}, err
}

// async_tx_clone_rpc_error copies a borrowed reply error into caller-owned
// storage. Transport and decode enums are plain values and copy directly.
@(private, require_results)
async_tx_clone_rpc_error :: proc(err: rpc.Error, allocator: runtime.Allocator) -> (rpc.Error, bool) {
	if err == nil {
		return nil, true
	}
	switch v in err {
	case rpc.Transport_Error:
		return rpc.Transport_Error(v), true
	case rpc.Decode_Error:
		return rpc.Decode_Error(v), true
	case rpc.Rpc_Error:
		out := rpc.Rpc_Error{code = v.code}
		if len(v.message) > 0 {
			buf, aerr := make([]u8, len(v.message), allocator)
			if aerr != nil {
				return rpc.Decode_Error.Allocation_Failed, false
			}
			copy(buf, v.message)
			out.message = string(buf)
		}
		if len(v.data) > 0 {
			buf, aerr := make([]u8, len(v.data), allocator)
			if aerr != nil {
				if len(out.message) > 0 {
					delete(out.message, allocator)
				}
				return rpc.Decode_Error.Allocation_Failed, false
			}
			copy(buf, v.data)
			out.data = string(buf)
		}
		return out, true
	}
	return rpc.Decode_Error.Invalid_Json, false
}

@(private, require_results)
async_tx_fail_reply_error :: proc(s: ^Async_Tx_State, err: rpc.Error) -> (Async_Tx_Action, Error) {
	actual := err
	if actual == nil {
		actual = rpc.Transport_Error.Custom_Failed
	}
	owned, ok := async_tx_clone_rpc_error(actual, s.allocator)
	if !ok {
		async_tx_mark_failed(s)
		return {}, Error(rpc.Decode_Error.Allocation_Failed)
	}
	async_tx_mark_failed(s)
	return {}, map_rpc_error(owned)
}

@(private, require_results)
async_tx_fail_owned_rpc :: proc(s: ^Async_Tx_State, err: rpc.Error) -> (Async_Tx_Action, Error) {
	async_tx_mark_failed(s)
	return {}, map_rpc_error(err)
}

@(private, require_results)
async_tx_fail_saved_error :: proc(s: ^Async_Tx_State) -> (Async_Tx_Action, Error) {
	f, ok := &s.data.(Async_Tx_Fill)
	if !ok || f.saved_error == nil {
		return async_tx_fail(s, Error(Client_Error.Internal))
	}
	owned := f.saved_error
	f.saved_error = nil
	async_tx_mark_failed(s)
	return {}, map_rpc_error(owned)
}

@(private, require_results)
async_tx_clone_request :: proc(req: Tx_Request, allocator: runtime.Allocator) -> (Tx_Request, Error) {
	out := req
	if data, ok := req.data.?; ok {
		cloned, cerr := clone_owned_bytes(data, allocator)
		if cerr != nil {
			return {}, cerr
		}
		out.data = cloned
	}
	if list, ok := req.access_list.?; ok {
		cloned, cerr := clone_access_list(list, allocator)
		if cerr != nil {
			if d, dok := out.data.?; dok && len(d) > 0 {
				delete(d, allocator)
			}
			return {}, cerr
		}
		out.access_list = cloned
	}
	if auths, ok := req.authorization_list.?; ok {
		cloned, cerr := clone_authorizations(auths, allocator)
		if cerr != nil {
			if d, dok := out.data.?; dok && len(d) > 0 {
				delete(d, allocator)
			}
			if list, lok := out.access_list.?; lok {
				destroy_access_items(list, allocator)
				if len(list) > 0 {
					delete(list, allocator)
				}
			}
			return {}, cerr
		}
		out.authorization_list = cloned
	}
	return out, nil
}

@(private)
async_tx_release_sent_transients :: proc(s: ^Async_Tx_State) {
	switch &d in s.data {
	case Async_Tx_Fill:
		if len(d.call_access) > 0 {
			delete(d.call_access, s.allocator)
			d.call_access = nil
		}
		if len(d.call_auths) > 0 {
			delete(d.call_auths, s.allocator)
			d.call_auths = nil
		}
	case Async_Tx_Approval:
	case Async_Tx_Send:
		if len(d.raw) > 0 {
			delete(d.raw, s.allocator)
			d.raw = nil
		}
	}
}


@(private, require_results)
async_tx_maybe_u64_equal :: proc(a, b: Maybe(u64)) -> bool {
	if av, aok := a.?; aok {
		bv, bok := b.?
		return bok && av == bv
	}
	_, bok := b.?
	return !bok
}

@(private, require_results)
async_tx_rpc_method_not_found :: proc(err: rpc.Error) -> bool {
	switch v in err {
	case rpc.Rpc_Error:
		return v.code == -32601
	case rpc.Transport_Error, rpc.Decode_Error:
		return false
	}
	return false
}
