package mirror

import "base:runtime"
import json "core:encoding/json"

@(private, require_results)
decode_exchange_rate_obj :: proc(obj: json.Object) -> (Exchange_Rate, Error) {
	out: Exchange_Rate
	cent, cerr := opt_i64_field(obj, "cent_equivalent")
	if cerr != nil {
		return {}, cerr
	}
	if cv, has_cv := cent.?; has_cv {
		out.cent_equivalent = cv
	}
	hbar, herr := opt_i64_field(obj, "hbar_equivalent")
	if herr != nil {
		return {}, herr
	}
	if hv, has_hv := hbar.?; has_hv {
		out.hbar_equivalent = hv
	}
	exp, eerr := opt_i64_field(obj, "expiration_time")
	if eerr != nil {
		return {}, eerr
	}
	if ev, has_ev := exp.?; has_ev {
		out.expiration_time = ev
	}
	return out, nil
}

// decode_exchange_rate_set parses a GET /network/exchangerate body.
@(require_results)
decode_exchange_rate_set :: proc(text: string, allocator := context.allocator) -> (Exchange_Rate_Set, Error) {
	root, perr := parse_json_text(text, allocator)
	if perr != nil {
		return {}, perr
	}
	defer json.destroy_value(root, allocator)
	obj, ok := json_as_object(root)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	out: Exchange_Rate_Set
	cur_v, cur_err := req_field(obj, "current_rate")
	if cur_err != nil {
		return {}, cur_err
	}
	cur_obj, cur_ok := json_as_object(cur_v)
	if !cur_ok {
		return {}, Decode_Error.Wrong_Type
	}
	cur, derr := decode_exchange_rate_obj(cur_obj)
	if derr != nil {
		return {}, derr
	}
	out.current_rate = cur
	if next_v, has_next := obj["next_rate"]; has_next && !json_is_null(next_v) {
		next_obj, nok := json_as_object(next_v)
		if !nok {
			return {}, Decode_Error.Wrong_Type
		}
		next_rate, nerr2 := decode_exchange_rate_obj(next_obj)
		if nerr2 != nil {
			return {}, nerr2
		}
		out.next_rate = next_rate
	}
	ts, ts_err := opt_timestamp_field(obj, "timestamp")
	if ts_err != nil {
		return {}, ts_err
	}
	out.timestamp = ts
	return out, nil
}

// decode_network_fees parses a GET /network/fees body.
@(require_results)
decode_network_fees :: proc(text: string, allocator := context.allocator) -> (Network_Fees_Response, Error) {
	root, perr := parse_json_text(text, allocator)
	if perr != nil {
		return {}, perr
	}
	defer json.destroy_value(root, allocator)
	obj, ok := json_as_object(root)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	out: Network_Fees_Response
	fees_v, has_fees := obj["fees"]
	if has_fees && !json_is_null(fees_v) {
		arr, aok := json_as_array(fees_v)
		if !aok {
			return {}, Decode_Error.Wrong_Type
		}
		if len(arr) > 0 {
			fees, aerr := make([]Network_Fee, len(arr), allocator)
			if aerr != nil {
				return {}, Decode_Error.Allocation_Failed
			}
			for i in 0 ..< len(arr) {
				entry_obj, eok := json_as_object(arr[i])
				if !eok {
					for j in 0 ..< i {
						if len(fees[j].transaction_type) > 0 {
							delete(fees[j].transaction_type, allocator)
						}
					}
					delete(fees, allocator)
					return {}, Decode_Error.Wrong_Type
				}
				gas, gerr := opt_i64_field(entry_obj, "gas")
				if gerr != nil {
					for j in 0 ..< i {
						if len(fees[j].transaction_type) > 0 {
							delete(fees[j].transaction_type, allocator)
						}
					}
					delete(fees, allocator)
					return {}, gerr
				}
				ttype, tt_err := opt_string_owned(entry_obj, "transaction_type", allocator)
				if tt_err != nil {
					for j in 0 ..< i {
						if len(fees[j].transaction_type) > 0 {
							delete(fees[j].transaction_type, allocator)
						}
					}
					delete(fees, allocator)
					return {}, tt_err
				}
				fee: Network_Fee
				fee.transaction_type = ttype
				if gv, has_gv := gas.?; has_gv {
					fee.gas = gv
				}
				fees[i] = fee
			}
			out.fees = fees
		}
	}
	ts, ts_err := opt_timestamp_field(obj, "timestamp")
	if ts_err != nil {
		network_fees_destroy(&out, allocator)
		return {}, ts_err
	}
	out.timestamp = ts
	return out, nil
}

@(private, require_results)
decode_network_node_value :: proc(v: json.Value, allocator: runtime.Allocator) -> (Network_Node, Error) {
	obj, ok := json_as_object(v)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	out: Network_Node
	nid, nerr := opt_i64_field(obj, "node_id")
	if nerr != nil {
		return {}, nerr
	}
	if nv, has_nv := nid.?; has_nv {
		out.node_id = nv
	}
	acct_v, aerr := req_field(obj, "node_account_id")
	if aerr != nil {
		return {}, aerr
	}
	acct, derr := decode_entity_value(acct_v)
	if derr != nil {
		return {}, derr
	}
	out.node_account_id = acct
	file_id, ferr := opt_entity_field(obj, "file_id")
	if ferr != nil {
		return {}, ferr
	}
	out.file_id = file_id
	desc, derr2 := opt_string_owned(obj, "description", allocator)
	if derr2 != nil {
		return {}, derr2
	}
	out.description = desc
	memo, merr := opt_string_owned(obj, "memo", allocator)
	if merr != nil {
		network_node_destroy(&out, allocator)
		return {}, merr
	}
	out.memo = memo
	drv, drv_err := opt_bool_field(obj, "decline_reward")
	if drv_err != nil {
		network_node_destroy(&out, allocator)
		return {}, drv_err
	}
	if drv2, has_drv := drv.?; has_drv {
		out.decline_reward = drv2
	}
	if eps_v, has_eps := obj["service_endpoints"]; has_eps && !json_is_null(eps_v) {
		eps, ep_err := decode_service_endpoints(eps_v, allocator)
		if ep_err != nil {
			network_node_destroy(&out, allocator)
			return {}, ep_err
		}
		out.service_endpoints = eps
	}
	return out, nil
}

@(private, require_results)
decode_service_endpoints :: proc(v: json.Value, allocator: runtime.Allocator) -> ([]Service_Endpoint, Error) {
	arr, ok := json_as_array(v)
	if !ok {
		return nil, Decode_Error.Wrong_Type
	}
	if len(arr) == 0 {
		return nil, nil
	}
	out, aerr := make([]Service_Endpoint, len(arr), allocator)
	if aerr != nil {
		return nil, Decode_Error.Allocation_Failed
	}
	for i in 0 ..< len(arr) {
		obj, eok := json_as_object(arr[i])
		if !eok {
			for j in 0 ..< i {
				if len(out[j].domain_name) > 0 {
					delete(out[j].domain_name, allocator)
				}
				if len(out[j].ip_address_v4) > 0 {
					delete(out[j].ip_address_v4, allocator)
				}
			}
			delete(out, allocator)
			return nil, Decode_Error.Wrong_Type
		}
		dom, dom_err := opt_string_owned(obj, "domain_name", allocator)
		if dom_err != nil {
			for j in 0 ..< i {
				if len(out[j].domain_name) > 0 {
					delete(out[j].domain_name, allocator)
				}
				if len(out[j].ip_address_v4) > 0 {
					delete(out[j].ip_address_v4, allocator)
				}
			}
			delete(out, allocator)
			return nil, dom_err
		}
		ip, ip_err := opt_string_owned(obj, "ip_address_v4", allocator)
		if ip_err != nil {
			if len(dom) > 0 {
				delete(dom, allocator)
			}
			for j in 0 ..< i {
				if len(out[j].domain_name) > 0 {
					delete(out[j].domain_name, allocator)
				}
				if len(out[j].ip_address_v4) > 0 {
					delete(out[j].ip_address_v4, allocator)
				}
			}
			delete(out, allocator)
			return nil, ip_err
		}
		port, port_err := opt_i64_field(obj, "port")
		if port_err != nil {
			if len(dom) > 0 {
				delete(dom, allocator)
			}
			if len(ip) > 0 {
				delete(ip, allocator)
			}
			for j in 0 ..< i {
				if len(out[j].domain_name) > 0 {
					delete(out[j].domain_name, allocator)
				}
				if len(out[j].ip_address_v4) > 0 {
					delete(out[j].ip_address_v4, allocator)
				}
			}
			delete(out, allocator)
			return nil, port_err
		}
		ep: Service_Endpoint
		ep.domain_name = dom
		ep.ip_address_v4 = ip
		if pv, has_pv := port.?; has_pv {
			ep.port = pv
		}
		out[i] = ep
	}
	return out, nil
}

// decode_network_nodes_page parses one GET /network/nodes page.
@(require_results)
decode_network_nodes_page :: proc(text: string, allocator := context.allocator) -> (Network_Nodes_Page, Error) {
	root, perr := parse_json_text(text, allocator)
	if perr != nil {
		return {}, perr
	}
	defer json.destroy_value(root, allocator)
	obj, ok := json_as_object(root)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	nodes_v, nerr0 := req_field(obj, "nodes")
	if nerr0 != nil {
		return {}, nerr0
	}
	arr, aok := json_as_array(nodes_v)
	if !aok {
		return {}, Decode_Error.Wrong_Type
	}
	out: Network_Nodes_Page
	if len(arr) > 0 {
		nodes, aerr := make([]Network_Node, len(arr), allocator)
		if aerr != nil {
			return {}, Decode_Error.Allocation_Failed
		}
		for i in 0 ..< len(arr) {
			node, node_err := decode_network_node_value(arr[i], allocator)
			if node_err != nil {
				for j in 0 ..< i {
					network_node_destroy(&nodes[j], allocator)
				}
				delete(nodes, allocator)
				return {}, node_err
			}
			nodes[i] = node
		}
		out.nodes = nodes
	}
	next_path, nerr := decode_links_next(obj, allocator)
	if nerr != nil {
		network_nodes_page_destroy(&out, allocator)
		return {}, nerr
	}
	out.next_path = next_path
	return out, nil
}

// decode_contract_call_result parses a POST /contracts/call body
// ({"result":"0x..."}); the result is decoded hex bytes (owned).
@(require_results)
decode_contract_call_result :: proc(text: string, allocator := context.allocator) -> ([]u8, Error) {
	root, perr := parse_json_text(text, allocator)
	if perr != nil {
		return nil, perr
	}
	defer json.destroy_value(root, allocator)
	obj, ok := json_as_object(root)
	if !ok {
		return nil, Decode_Error.Wrong_Type
	}
	result_v, rerr := req_field(obj, "result")
	if rerr != nil {
		return nil, rerr
	}
	result_s, sok := json_as_string(result_v)
	if !sok {
		return nil, Decode_Error.Wrong_Type
	}
	return decode_hex_bytes(result_s, allocator)
}
