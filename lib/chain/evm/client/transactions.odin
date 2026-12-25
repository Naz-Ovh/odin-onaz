package client

import "base:runtime"
import "core:time"
import rpc "onaz:chain/evm/rpc"
import signer "onaz:chain/evm/signer"
import tx "onaz:chain/evm/tx"
import types "onaz:chain/evm/types"

// Transaction filling, signing, sending and receipt polling.

@(private)
destroy_access_items :: proc(items: []tx.Access_List_Item, allocator: runtime.Allocator) {
	for item in items {
		if len(item.storage_keys) > 0 {
			delete(item.storage_keys, allocator)
		}
	}
}

@(private, require_results)
clone_owned_bytes :: proc(data: []u8, allocator: runtime.Allocator) -> ([]u8, Error) {
	if len(data) == 0 {
		return nil, nil
	}
	out, aerr := make([]u8, len(data), allocator)
	if aerr != nil {
		return nil, Error(Client_Error.Alloc_Failed)
	}
	copy(out, data)
	return out, nil
}

@(private, require_results)
clone_access_list :: proc(items: []tx.Access_List_Item, allocator: runtime.Allocator) -> ([]tx.Access_List_Item, Error) {
	if len(items) == 0 {
		return nil, nil
	}
	out, aerr := make([]tx.Access_List_Item, len(items), allocator)
	if aerr != nil {
		return nil, Error(Client_Error.Alloc_Failed)
	}
	for i in 0 ..< len(items) {
		out[i].address = items[i].address
		keys := items[i].storage_keys
		if len(keys) == 0 {
			continue
		}
		copied, kerr := make([]types.Hash, len(keys), allocator)
		if kerr != nil {
			destroy_access_items(out[:i], allocator)
			delete(out, allocator)
			return nil, Error(Client_Error.Alloc_Failed)
		}
		copy(copied, keys)
		out[i].storage_keys = copied
	}
	return out, nil
}

@(private, require_results)
clone_authorizations :: proc(items: []tx.Signed_Authorization, allocator: runtime.Allocator) -> ([]tx.Signed_Authorization, Error) {
	if len(items) == 0 {
		return nil, nil
	}
	out, aerr := make([]tx.Signed_Authorization, len(items), allocator)
	if aerr != nil {
		return nil, Error(Client_Error.Alloc_Failed)
	}
	copy(out, items)
	return out, nil
}

@(private, require_results)
estimate_tx_gas :: proc(c: ^Client, req: Tx_Request, allocator: runtime.Allocator) -> (u64, Error) {
	from := req.from
	if _, ok := from.?; !ok {
		if addr, addr_ok := client_signer_address(c); addr_ok {
			from = addr
		}
	}
	call := rpc.Call_Request{
		from     = from,
		to       = req.to,
		value    = req.value,
		data     = req.data,
		nonce    = req.nonce,
		chain_id = req.chain_id,
	}
	if req.gas_price != nil {
		call.gas_price = req.gas_price
	}
	if req.max_fee_per_gas != nil {
		call.max_fee_per_gas = req.max_fee_per_gas
	}
	if req.max_priority_fee_per_gas != nil {
		call.max_priority_fee_per_gas = req.max_priority_fee_per_gas
	}
	// The converted slices borrow storage_keys from req and live until
	// estimate_gas has serialized them; the deletes below (defer, so they
	// also run when estimate_gas fails) cover the whole serialization.
	access_entries: []rpc.Access_List_Entry
	if list, ok := req.access_list.?; ok && len(list) > 0 {
		arr, aerr := make([]rpc.Access_List_Entry, len(list), allocator)
		if aerr != nil {
			return 0, Error(Client_Error.Alloc_Failed)
		}
		for item, i in list {
			arr[i] = rpc.Access_List_Entry{address = item.address, storage_keys = item.storage_keys}
		}
		access_entries = arr
	}
	defer if len(access_entries) > 0 {
		delete(access_entries, allocator)
	}
	auth_entries: []rpc.Authorization_List_Entry
	if list, ok := req.authorization_list.?; ok && len(list) > 0 {
		arr, aerr := make([]rpc.Authorization_List_Entry, len(list), allocator)
		if aerr != nil {
			return 0, Error(Client_Error.Alloc_Failed)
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
		auth_entries = arr
	}
	defer if len(auth_entries) > 0 {
		delete(auth_entries, allocator)
	}
	if len(access_entries) > 0 {
		call.access_list = access_entries
	}
	if len(auth_entries) > 0 {
		call.authorization_list = auth_entries
	}
	est, err := rpc.estimate_gas(&c.rpc, call, allocator)
	if err != nil {
		return 0, map_rpc_error(err)
	}
	return est, nil
}

@(private)
Fee_Probe :: struct {
	probed:     bool,
	has_base:   bool,
	base:       types.U256,
	has_reward: bool,
	reward:     types.U256,
}

@(private, require_results)
rpc_method_unsupported :: proc(err: rpc.Error) -> bool {
	switch v in err {
	case rpc.Rpc_Error:
		return v.code == -32601
	case rpc.Transport_Error, rpc.Decode_Error:
		return false
	}
	return false
}

@(private, require_results)
probe_fee_history :: proc(c: ^Client, allocator: runtime.Allocator) -> (Fee_Probe, rpc.Error) {
	fh, err := rpc.fee_history(&c.rpc, 1, rpc.Block_Tag_Name.Latest, []f64{50}, allocator)
	if err != nil {
		return {}, err
	}
	defer rpc.fee_history_destroy(&fh, allocator)
	result := Fee_Probe{probed = true}
	if len(fh.base_fee_per_gas) > 0 {
		result.base = fh.base_fee_per_gas[len(fh.base_fee_per_gas) - 1]
		result.has_base = true
	}
	if len(fh.reward) > 0 {
		last := fh.reward[len(fh.reward) - 1]
		if len(last) > 0 {
			result.reward = last[0]
			result.has_reward = true
		}
	}
	return result, nil
}

// eip1559_caps_invalid reports whether a resolved EIP-1559/7702 cap pair has tip > max_fee.
@(private, require_results)
eip1559_caps_invalid :: proc(max_fee, priority: types.U256) -> bool {
	return types.u256_lt(max_fee, priority)
}

@(private, require_results)
fill_1559_fees :: proc(
	c: ^Client,
	req: Tx_Request,
	initial_probe: Fee_Probe,
	allocator: runtime.Allocator,
) -> (types.U256, types.U256, Error) {
	probe := initial_probe
	max_fee_set := false
	max_fee: types.U256
	if supplied, ok := req.max_fee_per_gas.?; ok {
		max_fee = supplied
		max_fee_set = true
	} else {
		if !probe.probed {
			next_probe, perr := probe_fee_history(c, allocator)
			if perr != nil {
				return {}, {}, map_rpc_error(perr)
			}
			probe = next_probe
		}
		if !probe.has_base {
			return {}, {}, Error(Client_Error.No_Base_Fee)
		}
		doubled, derr := types.u256_checked_add(probe.base, probe.base)
		if derr != .None {
			return {}, {}, Error(Client_Error.Fee_Overflow)
		}
		max_fee = doubled
	}
	priority: types.U256
	if supplied, ok := req.max_priority_fee_per_gas.?; ok {
		priority = supplied
	} else {
		mp, merr := rpc.max_priority_fee_per_gas(&c.rpc, allocator)
		if merr == nil {
			priority = mp
		} else {
			if !probe.probed {
				fallback_probe, perr := probe_fee_history(c, allocator)
				if perr != nil {
					rpc.error_destroy(&perr, allocator)
				} else {
					probe = fallback_probe
				}
			}
			if probe.has_reward {
				tmp := merr
				rpc.error_destroy(&tmp, allocator)
				priority = probe.reward
			} else {
				return {}, {}, map_rpc_error(merr)
			}
		}
		if max_fee_set && eip1559_caps_invalid(max_fee, priority) {
			return {}, {}, Error(Client_Error.Invalid_Params)
		}
	}
	if !max_fee_set {
		sum, serr := types.u256_checked_add(max_fee, priority)
		if serr != .None {
			return {}, {}, Error(Client_Error.Fee_Overflow)
		}
		max_fee = sum
	}
	return max_fee, priority, nil
}

@(private, require_results)
resolve_chain_id :: proc(c: ^Client, req: Tx_Request, allocator: runtime.Allocator) -> (u64, Error) {
	if supplied, ok := req.chain_id.?; ok {
		return supplied, nil
	}
	if cached, cached_ok := c.chain_id.?; cached_ok {
		return cached, nil
	}
	cid, cerr := rpc.chain_id(&c.rpc, allocator)
	if cerr != nil {
		return 0, map_rpc_error(cerr)
	}
	c.chain_id = cid
	return cid, nil
}

@(private, require_results)
choose_tx_kind :: proc(
	c: ^Client,
	req: Tx_Request,
	allocator: runtime.Allocator,
) -> (tx.Tx_Type, Fee_Probe, Error) {
	auth_list, has_auth := req.authorization_list.?
	if has_auth && len(auth_list) == 0 {
		has_auth = false
	}
	probe: Fee_Probe
	kind: tx.Tx_Type
	if explicit, ok := req.kind.?; ok {
		kind = explicit
	} else if has_auth {
		kind = .Eip_7702
	} else if req.max_fee_per_gas != nil || req.max_priority_fee_per_gas != nil {
		kind = .Eip_1559
	} else if req.gas_price != nil {
		kind = .Legacy
	} else {
		next_probe, perr := probe_fee_history(c, allocator)
		if perr != nil {
			if rpc_method_unsupported(perr) {
				rpc.error_destroy(&perr, allocator)
				probe = Fee_Probe{probed = true}
			} else {
				return {}, {}, map_rpc_error(perr)
			}
		} else {
			probe = next_probe
		}
		if probe.has_base {
			kind = .Eip_1559
		} else {
			kind = .Legacy
		}
	}
	if kind == .Eip_7702 && !has_auth {
		return {}, {}, Error(Client_Error.Missing_Authorization_List)
	}
	if kind != .Eip_7702 && has_auth {
		return {}, {}, Error(Client_Error.Unsupported_Field)
	}
	return kind, probe, nil
}

@(private, require_results)
resolve_nonce :: proc(c: ^Client, req: Tx_Request, allocator: runtime.Allocator) -> (u64, Error) {
	if supplied, ok := req.nonce.?; ok {
		return supplied, nil
	}
	from: types.Address
	has_from := false
	if supplied_from, from_ok := req.from.?; from_ok {
		from = supplied_from
		has_from = true
	} else if addr, addr_ok := client_signer_address(c); addr_ok {
		from = addr
		has_from = true
	}
	if !has_from {
		return 0, Error(Client_Error.Missing_From)
	}
	n, nerr := rpc.get_transaction_count(&c.rpc, from, rpc.Block_Tag_Name.Pending, allocator)
	if nerr != nil {
		return 0, map_rpc_error(nerr)
	}
	return n, nil
}

@(private, require_results)
resolve_fees :: proc(
	c: ^Client,
	req: Tx_Request,
	kind: tx.Tx_Type,
	probe: Fee_Probe,
	allocator: runtime.Allocator,
) -> (gas_price: types.U256, max_fee: types.U256, priority: types.U256, err: Error) {
	switch kind {
	case .Legacy, .Eip_2930:
		if req.max_fee_per_gas != nil || req.max_priority_fee_per_gas != nil {
			return {}, {}, {}, Error(Client_Error.Unsupported_Field)
		}
		if supplied, ok := req.gas_price.?; ok {
			return supplied, {}, {}, nil
		}
		gp, gerr := rpc.gas_price(&c.rpc, allocator)
		if gerr != nil {
			return {}, {}, {}, map_rpc_error(gerr)
		}
		return gp, {}, {}, nil
	case .Eip_1559, .Eip_7702:
		if req.gas_price != nil {
			return {}, {}, {}, Error(Client_Error.Unsupported_Field)
		}
		mf, pf, ferr := fill_1559_fees(c, req, probe, allocator)
		if ferr != nil {
			return {}, {}, {}, ferr
		}
		return {}, mf, pf, nil
	}
	return {}, {}, {}, Error(Client_Error.Internal)
}

@(private, require_results)
clone_tx_payload :: proc(
	req: Tx_Request,
	kind: tx.Tx_Type,
	allocator: runtime.Allocator,
) -> (input: []u8, access: []tx.Access_List_Item, auths: []tx.Signed_Authorization, err: Error) {
	if kind == .Legacy {
		if _, ok := req.access_list.?; ok {
			return nil, nil, nil, Error(Client_Error.Unsupported_Field)
		}
	}
	if kind == .Eip_7702 {
		if _, ok := req.to.?; !ok {
			return nil, nil, nil, Error(Client_Error.Missing_To)
		}
	}
	if data, ok := req.data.?; ok {
		cloned, cerr := clone_owned_bytes(data, allocator)
		if cerr != nil {
			return nil, nil, nil, cerr
		}
		input = cloned
	}
	if list, ok := req.access_list.?; ok && len(list) > 0 {
		cloned, cerr := clone_access_list(list, allocator)
		if cerr != nil {
			if len(input) > 0 {
				delete(input, allocator)
			}
			return nil, nil, nil, cerr
		}
		access = cloned
	}
	if kind == .Eip_7702 {
		if list, ok := req.authorization_list.?; ok && len(list) > 0 {
			cloned, cerr := clone_authorizations(list, allocator)
			if cerr != nil {
				if len(input) > 0 {
					delete(input, allocator)
				}
				destroy_access_items(access, allocator)
				if len(access) > 0 {
					delete(access, allocator)
				}
				return nil, nil, nil, cerr
			}
			auths = cloned
		}
	}
	return input, access, auths, nil
}

@(private, require_results)
assemble_tx :: proc(
	kind: tx.Tx_Type,
	chain: u64,
	nonce: u64,
	gas_limit: u64,
	gas_price: types.U256,
	max_fee: types.U256,
	priority: types.U256,
	req: Tx_Request,
	input: []u8,
	access: []tx.Access_List_Item,
	auths: []tx.Signed_Authorization,
) -> tx.Tx {
	value: types.U256
	if supplied, ok := req.value.?; ok {
		value = supplied
	}
	switch kind {
	case .Legacy:
		return tx.Tx(tx.Legacy_Tx{
			chain_id  = chain,
			nonce     = nonce,
			gas_price = gas_price,
			gas_limit = gas_limit,
			to        = req.to,
			value     = value,
			input     = input,
		})
	case .Eip_2930:
		return tx.Tx(tx.Eip2930_Tx{
			chain_id    = chain,
			nonce       = nonce,
			gas_price   = gas_price,
			gas_limit   = gas_limit,
			to          = req.to,
			value       = value,
			input       = input,
			access_list = access,
		})
	case .Eip_1559:
		return tx.Tx(tx.Eip1559_Tx{
			chain_id                 = chain,
			nonce                    = nonce,
			max_priority_fee_per_gas = priority,
			max_fee_per_gas          = max_fee,
			gas_limit                = gas_limit,
			to                       = req.to,
			value                    = value,
			input                    = input,
			access_list              = access,
		})
	case .Eip_7702:
		to_addr, _ := req.to.?
		return tx.Tx(tx.Eip7702_Tx{
			chain_id                 = chain,
			nonce                    = nonce,
			max_priority_fee_per_gas = priority,
			max_fee_per_gas          = max_fee,
			gas_limit                = gas_limit,
			to                       = to_addr,
			value                    = value,
			input                    = input,
			access_list              = access,
			authorization_list       = auths,
		})
	}
	return tx.Tx(tx.Legacy_Tx{})
}

// fill_tx fills absent fields of req and builds an owned tx.Tx: chain id
// (cached on the client), pending nonce, fees and gas estimate. EIP-1559
// fees use fee_history base fee x2 plus max_priority_fee_per_gas, with a
// legacy gas_price fallback when the chain reports no base fee. Caller
// fields are kept verbatim. Release the result with tx.tx_destroy.
@(require_results)
fill_tx :: proc(c: ^Client, req: Tx_Request, allocator := context.allocator) -> (tx.Tx, Error) {
	if c == nil {
		return {}, Error(Client_Error.Null_Client)
	}
	chain, chain_err := resolve_chain_id(c, req, allocator)
	if chain_err != nil {
		return {}, chain_err
	}
	kind, probe, kind_err := choose_tx_kind(c, req, allocator)
	if kind_err != nil {
		return {}, kind_err
	}
	if kind == .Eip_1559 || kind == .Eip_7702 {
		max_fee, has_max := req.max_fee_per_gas.?
		priority, has_priority := req.max_priority_fee_per_gas.?
		if has_max && has_priority && eip1559_caps_invalid(max_fee, priority) {
			return {}, Error(Client_Error.Invalid_Params)
		}
	}
	nonce, nonce_err := resolve_nonce(c, req, allocator)
	if nonce_err != nil {
		return {}, nonce_err
	}
	gas_limit: u64
	if supplied, ok := req.gas_limit.?; ok {
		gas_limit = supplied
	} else {
		est, eerr := estimate_tx_gas(c, req, allocator)
		if eerr != nil {
			return {}, eerr
		}
		gas_limit = est
	}
	gas_price, max_fee, priority, fee_err := resolve_fees(c, req, kind, probe, allocator)
	if fee_err != nil {
		return {}, fee_err
	}
	input, access, auths, clone_err := clone_tx_payload(req, kind, allocator)
	if clone_err != nil {
		return {}, clone_err
	}
	return assemble_tx(kind, chain, nonce, gas_limit, gas_price, max_fee, priority, req, input, access, auths), nil
}

// send_filled_tx signs an already-filled transaction with the client's
// signer and submits it via eth_sendRawTransaction, returning the
// transaction hash. filled is borrowed: it is encoded before this proc
// returns, so the caller keeps ownership and destroys it afterwards.
@(private, require_results)
send_filled_tx :: proc(c: ^Client, filled: tx.Tx, allocator := context.allocator) -> (types.Hash, Error) {
	if c == nil {
		return {}, Error(Client_Error.Null_Client)
	}
	if _, ok := &c.signer.?; !ok {
		return {}, Error(Client_Error.Missing_Signer)
	}
	signed, serr := signer.signer_sign_tx(&c.signer.?, filled, allocator)
	if serr != .None {
		return {}, Error(serr)
	}
	raw, eerr := tx.signed_tx_encode(signed, allocator)
	if eerr != .None {
		return {}, Error(eerr)
	}
	defer delete(raw, allocator)
	h, rerr := rpc.send_raw_transaction(&c.rpc, raw, allocator)
	if rerr != nil {
		return {}, map_rpc_error(rerr)
	}
	return h, nil
}

// send_tx fills req, signs it with the client's signer and submits it via
// eth_sendRawTransaction, returning the transaction hash.
@(require_results)
send_tx :: proc(c: ^Client, req: Tx_Request, allocator := context.allocator) -> (types.Hash, Error) {
	if c == nil {
		return {}, Error(Client_Error.Null_Client)
	}
	if _, ok := &c.signer.?; !ok {
		return {}, Error(Client_Error.Missing_Signer)
	}
	filled, ferr := fill_tx(c, req, allocator)
	if ferr != nil {
		return {}, ferr
	}
	defer tx.tx_destroy(&filled, allocator)
	return send_filled_tx(c, filled, allocator)
}

// wait_for_receipt blocks the calling thread until hash has a receipt at
// the requested confirmation depth or timeout elapses. A receipt without a
// block number never proves depth > 1 and keeps polling. A nonpositive
// poll_interval uses DEFAULT_RECEIPT_POLL_INTERVAL_MS. The sleep between
// polls is the only wait; release the receipt with rpc.receipt_destroy.
@(require_results)
wait_for_receipt :: proc(
	c: ^Client,
	hash: types.Hash,
	confirmations: u64 = 1,
	timeout: time.Duration = 60 * time.Second,
	poll_interval: time.Duration = time.Second,
	allocator := context.allocator,
) -> (rpc.Receipt, Error) {
	if c == nil {
		return {}, Error(Client_Error.Null_Client)
	}
	need := confirmations
	if need == 0 {
		need = 1
	}
	interval := poll_interval
	if interval <= 0 {
		interval = time.Duration(DEFAULT_RECEIPT_POLL_INTERVAL_MS) * time.Millisecond
	}
	start := time.tick_now()
	for {
		maybe_rec, rerr := rpc.get_transaction_receipt(&c.rpc, hash, allocator)
		if rerr != nil {
			return {}, map_rpc_error(rerr)
		}
		if rec, has := maybe_rec.?; has {
			done := true
			if need > 1 {
				if block_number, has_block := rec.block_number.?; has_block {
					head, herr := rpc.block_number(&c.rpc, allocator)
					if herr != nil {
						rpc.receipt_destroy(&rec, allocator)
						return {}, map_rpc_error(herr)
					}
					if head < block_number || head - block_number < need - 1 {
						done = false
					}
				} else {
					done = false
				}
			}
			if done {
				return rec, nil
			}
			rpc.receipt_destroy(&rec, allocator)
		}
		elapsed := time.tick_diff(start, time.tick_now())
		if elapsed >= timeout {
			return {}, Error(Client_Error.Timeout)
		}
		delay := interval
		remaining := timeout - elapsed
		if delay > remaining {
			delay = remaining
		}
		if delay > 0 {
			time.sleep(delay)
		}
	}
}
