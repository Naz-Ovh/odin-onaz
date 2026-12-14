package client

import "base:runtime"
import "core:encoding/json"
import "core:strconv"
import "core:strings"
import rpc "onaz:chain/evm/rpc"
import tx "onaz:chain/evm/tx"
import types "onaz:chain/evm/types"

@(private, require_results)
finish_json_builder :: proc(b: ^strings.Builder, allocator: runtime.Allocator) -> (string, Error) {
	out, cerr := strings.clone(strings.to_string(b^), allocator)
	if cerr != nil {
		return "", Error(Client_Error.Alloc_Failed)
	}
	return out, nil
}

@(private, require_results)
parse_params :: proc(params_json: string, allocator: runtime.Allocator) -> (json.Value, json.Array, Error) {
	root, jerr := json.parse_string(params_json, .JSON, true, allocator)
	if jerr != nil {
		return nil, nil, invalid_params()
	}
	arr, ok := root.(json.Array)
	if !ok {
		json.destroy_value(root, allocator)
		return nil, nil, invalid_params()
	}
	return root, arr, nil
}

@(private, require_results)
json_is_null :: proc(v: json.Value) -> bool {
	switch _ in v {
	case json.Null:
		return true
	case json.Integer, json.Float, json.Boolean, json.String, json.Array, json.Object:
		return false
	}
	return false
}

@(private, require_results)
json_string_value :: proc(v: json.Value) -> (string, bool) {
	switch val in v {
	case json.String:
		return string(val), true
	case json.Null, json.Integer, json.Float, json.Boolean, json.Array, json.Object:
		return "", false
	}
	return "", false
}

@(private, require_results)
param_string :: proc(arr: json.Array, index: int) -> (string, bool) {
	if index < 0 || index >= len(arr) {
		return "", false
	}
	return json_string_value(arr[index])
}

@(private, require_results)
json_to_u64 :: proc(v: json.Value) -> (u64, bool) {
	switch val in v {
	case json.String:
		n, err := rpc.parse_quantity_u64(string(val))
		if err != nil {
			return 0, false
		}
		return n, true
	case json.Integer:
		if i64(val) < 0 {
			return 0, false
		}
		return u64(val), true
	case json.Null, json.Float, json.Boolean, json.Array, json.Object:
		return 0, false
	}
	return 0, false
}

@(private, require_results)
parse_u256_value :: proc(v: json.Value, allocator: runtime.Allocator) -> (types.U256, bool) {
	s, ok := json_string_value(v)
	if !ok {
		if val, is_int := v.(json.Integer); is_int && i64(val) >= 0 {
			return types.u256_from_u64(u64(val)), true
		}
		return {}, false
	}
	if n, err := rpc.parse_quantity_u256(s); err == nil {
		return n, true
	}
	bytes, berr := rpc.parse_data_bytes(s, allocator)
	if berr != nil {
		return {}, false
	}
	defer delete(bytes, allocator)
	if len(bytes) > 32 {
		return {}, false
	}
	val, ferr := types.u256_from_be_slice(bytes)
	if ferr != .None {
		return {}, false
	}
	return val, true
}

@(private, require_results)
obj_opt_address :: proc(obj: json.Object, key: string) -> (Maybe(types.Address), bool) {
	v, has := obj[key]
	if !has || json_is_null(v) {
		return nil, true
	}
	s, sok := json_string_value(v)
	if !sok {
		return nil, false
	}
	addr, aerr := rpc.parse_data_address(s)
	if aerr != nil {
		return nil, false
	}
	return addr, true
}

@(private, require_results)
obj_opt_u64 :: proc(obj: json.Object, key: string) -> (Maybe(u64), bool) {
	v, has := obj[key]
	if !has || json_is_null(v) {
		return nil, true
	}
	n, ok := json_to_u64(v)
	if !ok {
		return nil, false
	}
	return n, true
}

@(private, require_results)
obj_opt_u256 :: proc(obj: json.Object, key: string, allocator: runtime.Allocator) -> (Maybe(types.U256), bool) {
	v, has := obj[key]
	if !has || json_is_null(v) {
		return nil, true
	}
	n, ok := parse_u256_value(v, allocator)
	if !ok {
		return nil, false
	}
	return n, true
}

@(private)
write_hex_bytes_json :: proc(b: ^strings.Builder, data: []u8) {
	digits := types.HEX_DIGITS_LOWER
	strings.write_string(b, "\"0x")
	for c in data {
		strings.write_byte(b, digits[c >> 4])
		strings.write_byte(b, digits[c & 0x0f])
	}
	strings.write_byte(b, '"')
}

@(private)
write_address_json :: proc(b: ^strings.Builder, addr: types.Address) {
	buf: [42]u8
	buf[0] = '0'
	buf[1] = 'x'
	a := addr
	_, err := types.hex_encode_buf(a[:], buf[2:])
	if err != .None {
		strings.write_string(b, "null")
		return
	}
	rpc.write_json_string(b, string(buf[:]))
}

@(private)
write_hash_json :: proc(b: ^strings.Builder, h: types.Hash) {
	buf: [66]u8
	buf[0] = '0'
	buf[1] = 'x'
	hh := h
	_, err := types.hex_encode_buf(hh[:], buf[2:])
	if err != .None {
		strings.write_string(b, "null")
		return
	}
	rpc.write_json_string(b, string(buf[:]))
}

@(private)
write_quantity_json :: proc(b: ^strings.Builder, v: u64) {
	strings.write_byte(b, '"')
	if v == 0 {
		strings.write_string(b, "0x0")
	} else {
		buf: [24]u8
		hex, _ := strconv.write_uint(buf[:], v, 16)
		strings.write_string(b, "0x")
		strings.write_string(b, hex)
	}
	strings.write_byte(b, '"')
}

@(private)
write_signature_json :: proc(b: ^strings.Builder, sig: types.Signature) {
	bytes := types.signature_to_bytes65(sig, legacy_v = true)
	write_hex_bytes_json(b, bytes[:])
}

@(private, require_results)
format_hash_json :: proc(h: types.Hash, allocator: runtime.Allocator) -> (string, Error) {
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	write_hash_json(&b, h)
	return finish_json_builder(&b, allocator)
}

@(private, require_results)
format_signature_json :: proc(sig: types.Signature, allocator: runtime.Allocator) -> (string, Error) {
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	write_signature_json(&b, sig)
	return finish_json_builder(&b, allocator)
}

@(private, require_results)
parse_access_item :: proc(v: json.Value, allocator: runtime.Allocator) -> (tx.Access_List_Item, Error) {
	obj, ok := v.(json.Object)
	if !ok {
		return {}, invalid_params()
	}
	addr_v, has := obj["address"]
	if !has {
		return {}, invalid_params()
	}
	s, sok := json_string_value(addr_v)
	if !sok {
		return {}, invalid_params()
	}
	addr, aerr := rpc.parse_data_address(s)
	if aerr != nil {
		return {}, invalid_params()
	}
	item := tx.Access_List_Item{address = addr}
	keys_v, has_keys := obj["storageKeys"]
	if !has_keys || json_is_null(keys_v) {
		return item, nil
	}
	keys_arr, kok := keys_v.(json.Array)
	if !kok {
		return {}, invalid_params()
	}
	if len(keys_arr) == 0 {
		return item, nil
	}
	keys, kerr := make([]types.Hash, len(keys_arr), allocator)
	if kerr != nil {
		return {}, Error(Client_Error.Alloc_Failed)
	}
	for kv, i in keys_arr {
		ks, ksok := json_string_value(kv)
		if !ksok {
			delete(keys, allocator)
			return {}, invalid_params()
		}
		h, herr := rpc.parse_data_hash(ks)
		if herr != nil {
			delete(keys, allocator)
			return {}, invalid_params()
		}
		keys[i] = h
	}
	item.storage_keys = keys
	return item, nil
}

@(private, require_results)
parse_access_list :: proc(v: json.Value, allocator: runtime.Allocator) -> ([]tx.Access_List_Item, Error) {
	arr, ok := v.(json.Array)
	if !ok {
		return nil, invalid_params()
	}
	if len(arr) == 0 {
		return nil, nil
	}
	items, aerr := make([]tx.Access_List_Item, len(arr), allocator)
	if aerr != nil {
		return nil, Error(Client_Error.Alloc_Failed)
	}
	for elem, i in arr {
		item, ierr := parse_access_item(elem, allocator)
		if ierr != nil {
			for j in 0 ..< i {
				if len(items[j].storage_keys) > 0 {
					delete(items[j].storage_keys, allocator)
				}
			}
			delete(items, allocator)
			return nil, ierr
		}
		items[i] = item
	}
	return items, nil
}

@(private, require_results)
parse_auth_item :: proc(v: json.Value, allocator: runtime.Allocator) -> (tx.Signed_Authorization, Error) {
	obj, ok := v.(json.Object)
	if !ok {
		return {}, invalid_params()
	}
	chain_v, has_chain := obj["chainId"]
	if !has_chain {
		return {}, invalid_params()
	}
	chain_id, cok := parse_u256_value(chain_v, allocator)
	if !cok {
		return {}, invalid_params()
	}
	addr_v, has_addr := obj["address"]
	if !has_addr {
		return {}, invalid_params()
	}
	addr_s, aok := json_string_value(addr_v)
	if !aok {
		return {}, invalid_params()
	}
	address, aerr := rpc.parse_data_address(addr_s)
	if aerr != nil {
		return {}, invalid_params()
	}
	nonce_v, has_nonce := obj["nonce"]
	if !has_nonce {
		return {}, invalid_params()
	}
	nonce, nok := json_to_u64(nonce_v)
	if !nok {
		return {}, invalid_params()
	}
	r_v, has_r := obj["r"]
	s_v, has_s := obj["s"]
	if !has_r || !has_s {
		return {}, invalid_params()
	}
	r_val, rok := parse_u256_value(r_v, allocator)
	s_val, sok := parse_u256_value(s_v, allocator)
	if !rok || !sok {
		return {}, invalid_params()
	}
	parity: u8
	if p_v, has_p := obj["yParity"]; has_p && !json_is_null(p_v) {
		p, pok := json_to_u64(p_v)
		if !pok || p > 1 {
			return {}, invalid_params()
		}
		parity = u8(p)
	} else if v_v, has_v := obj["v"]; has_v && !json_is_null(v_v) {
		vv, vok := json_to_u64(v_v)
		if !vok {
			return {}, invalid_params()
		}
		p, _, perr := types.signature_v_to_parity(vv)
		if perr != .None {
			return {}, invalid_params()
		}
		parity = p
	} else {
		return {}, invalid_params()
	}
	auth := tx.Authorization{chain_id = chain_id, address = address, nonce = nonce}
	sig := types.Signature{r = r_val, s = s_val, y_parity = parity}
	return tx.Signed_Authorization{auth = auth, signature = sig}, nil
}

@(private, require_results)
parse_auth_list :: proc(v: json.Value, allocator: runtime.Allocator) -> ([]tx.Signed_Authorization, Error) {
	arr, ok := v.(json.Array)
	if !ok {
		return nil, invalid_params()
	}
	if len(arr) == 0 {
		return nil, nil
	}
	items, aerr := make([]tx.Signed_Authorization, len(arr), allocator)
	if aerr != nil {
		return nil, Error(Client_Error.Alloc_Failed)
	}
	for elem, i in arr {
		item, ierr := parse_auth_item(elem, allocator)
		if ierr != nil {
			delete(items, allocator)
			return nil, ierr
		}
		items[i] = item
	}
	return items, nil
}

@(private, require_results)
parse_tx_request :: proc(obj: json.Object, signer_addr: types.Address, allocator: runtime.Allocator) -> (Tx_Request, Error) {
	req := Tx_Request{}
	req.from = signer_addr
	if v, has := obj["from"]; has && !json_is_null(v) {
		s, sok := json_string_value(v)
		if !sok {
			return {}, invalid_params()
		}
		addr, aerr := rpc.parse_data_address(s)
		if aerr != nil {
			return {}, invalid_params()
		}
		if addr != signer_addr {
			return {}, Error(Eip1193_Error{code = EIP1193_UNAUTHORIZED, message = "Unauthorized account"})
		}
	}
	to_maybe, ok := obj_opt_address(obj, "to")
	if !ok {
		return {}, invalid_params()
	}
	req.to = to_maybe
	val_maybe, val_ok := obj_opt_u256(obj, "value", allocator)
	nonce_maybe, nonce_ok := obj_opt_u64(obj, "nonce")
	gas_maybe, gas_ok := obj_opt_u64(obj, "gas")
	gp_maybe, gp_ok := obj_opt_u256(obj, "gasPrice", allocator)
	mf_maybe, mf_ok := obj_opt_u256(obj, "maxFeePerGas", allocator)
	mp_maybe, mp_ok := obj_opt_u256(obj, "maxPriorityFeePerGas", allocator)
	cid_maybe, cid_ok := obj_opt_u64(obj, "chainId")
	if !val_ok || !nonce_ok || !gas_ok || !gp_ok || !mf_ok || !mp_ok || !cid_ok {
		return {}, invalid_params()
	}
	req.value = val_maybe
	req.nonce = nonce_maybe
	req.gas_limit = gas_maybe
	req.gas_price = gp_maybe
	req.max_fee_per_gas = mf_maybe
	req.max_priority_fee_per_gas = mp_maybe
	req.chain_id = cid_maybe
	if type_v, has := obj["type"]; has && !json_is_null(type_v) {
		n, nok := json_to_u64(type_v)
		if !nok {
			return {}, invalid_params()
		}
		switch n {
		case 0:
			req.kind = tx.Tx_Type.Legacy
		case 1:
			req.kind = tx.Tx_Type.Eip_2930
		case 2:
			req.kind = tx.Tx_Type.Eip_1559
		case 4:
			req.kind = tx.Tx_Type.Eip_7702
		case:
			return {}, invalid_params()
		}
	}
	data_v, has_data := obj["data"]
	if !has_data {
		data_v, has_data = obj["input"]
	}
	if has_data && !json_is_null(data_v) {
		s, sok := json_string_value(data_v)
		if !sok {
			return {}, invalid_params()
		}
		data, derr := rpc.parse_data_bytes(s, allocator)
		if derr != nil {
			return {}, invalid_params()
		}
		req.data = data
	}
	if v, has := obj["accessList"]; has && !json_is_null(v) {
		list, lerr := parse_access_list(v, allocator)
		if lerr != nil {
			tx_request_destroy(&req, allocator)
			return {}, lerr
		}
		if len(list) > 0 {
			req.access_list = list
		}
	}
	if v, has := obj["authorizationList"]; has && !json_is_null(v) {
		list, lerr := parse_auth_list(v, allocator)
		if lerr != nil {
			tx_request_destroy(&req, allocator)
			return {}, lerr
		}
		if len(list) > 0 {
			req.authorization_list = list
		}
	}
	return req, nil
}
