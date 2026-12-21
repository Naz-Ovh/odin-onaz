#+build js
package main

import "base:runtime"
import json "core:encoding/json"
import "core:strings"
import browser "onaz:chain/evm/rpc/browser"
import client "onaz:chain/evm/client"
import rpc "onaz:chain/evm/rpc"
import signer "onaz:chain/evm/signer"
import tx "onaz:chain/evm/tx"
import types "onaz:chain/evm/types"

// Public Anvil test key #0 only. The sample runs producer/lifecycle checks
// solely against the loopback fixture URL supplied through URL_TX.
API_ANVIL_KEY :: "ac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80"
API_SENDER_HEX :: "0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266"
API_RECIPIENT_HEX :: "0x70997970c51812dc3a010c7d01b50e0d17dc79c8"
API_ERC20_TOKEN_HEX :: "0x00000000000000000000000000000000000000e2"
API_ERC20_MALFORMED_HEX :: "0x00000000000000000000000000000000000000e3"
API_EXPECTED_HASH_HEX :: "0xebb6cdb3083d24c0ff2779d888ed12e7ca9bf6a8c8a8d5c80f5e2127c19cdcbe"
API_RECEIPT_BLOCK_HASH_HEX :: "0x2222222222222222222222222222222222222222222222222222222222222222"

API_CHAIN_ID :: u64(31337)
API_NONCE :: u64(42)
API_GAS_LIMIT :: u64(21000)
API_MAX_FEE :: u64(0xee6b2800)
API_PRIORITY_FEE :: u64(0x77359400)
API_BALANCE :: u64(1_000_000_000_000_000_000)
API_RECEIPT_BLOCK :: u64(16)

Sample_Api :: struct {
	fetch:                     browser.Fetch_Adapter,
	evm_client:                client.Client,
	has_client:                bool,
	tx:                        client.Async_Tx_State,
	tracker:                   client.Receipt_Tracker,
	sender:                    types.Address,
	recipient:                 types.Address,
	token:                     types.Address,
	malformed_token:           types.Address,
	expected_tx_hash:          types.Hash,
	expected_receipt_hash:     types.Hash,
	balance_id:                u64,
	erc20_id:                  u64,
	erc20_bad_id:              u64,
	tx_request_id:             u64,
	receipt_id:                u64,
	receipt_tracker_id:        u64,
	receipt_stage:             int,
	receipt_params:            Api_Receipt_Params,
	tx_active:                 bool,
	tx_finished:               bool,
	receipt_finished:          bool,
}

sample_api_state: Sample_Api

Api_Receipt_Params :: struct {
	hash: types.Hash,
}

api_receipt_params :: proc(user: rawptr, b: ^strings.Builder) {
	p := (^Api_Receipt_Params)(user)
	rpc.param_hash(b, p.hash)
}

sample_api_parse_addr :: proc(s: ^Sample, hex: string) -> (types.Address, bool) {
	addr, err := types.address_from_hex(hex)
	if err != .None {
		sample_fail_init(s, "invalid API fixture address")
		return {}, false
	}
	return addr, true
}

sample_api_parse_hash :: proc(s: ^Sample, hex: string) -> (types.Hash, bool) {
	h, err := rpc.parse_data_hash(hex)
	if err != nil {
		sample_fail_init(s, "invalid API fixture hash")
		return {}, false
	}
	return h, true
}

sample_api_init :: proc(s: ^Sample, tx_url: string) -> bool {
	opts := browser.Adapter_Options{user = s, on_event = sample_api_event}
	fetch, ferr := browser.fetch_adapter_init(tx_url, opts, s.allocator)
	if ferr != nil {
		sample_fail_init(s, "api fetch adapter")
		return false
	}
	sample_api_state.fetch = fetch

	sender, sender_ok := sample_api_parse_addr(s, API_SENDER_HEX)
	if !sender_ok {
		return false
	}
	recipient, recipient_ok := sample_api_parse_addr(s, API_RECIPIENT_HEX)
	if !recipient_ok {
		return false
	}
	token, token_ok := sample_api_parse_addr(s, API_ERC20_TOKEN_HEX)
	if !token_ok {
		return false
	}
	malformed, malformed_ok := sample_api_parse_addr(s, API_ERC20_MALFORMED_HEX)
	if !malformed_ok {
		return false
	}
	expected_hash, hash_ok := sample_api_parse_hash(s, API_EXPECTED_HASH_HEX)
	if !hash_ok {
		return false
	}
	expected_receipt_hash, receipt_hash_ok := sample_api_parse_hash(s, API_RECEIPT_BLOCK_HASH_HEX)
	if !receipt_hash_ok {
		return false
	}
	sample_api_state.sender = sender
	sample_api_state.recipient = recipient
	sample_api_state.token = token
	sample_api_state.malformed_token = malformed
	sample_api_state.expected_tx_hash = expected_hash
	sample_api_state.expected_receipt_hash = expected_receipt_hash

	local, lerr := signer.from_hex(API_ANVIL_KEY)
	if lerr != .None {
		sample_fail_init(s, "api dummy signer")
		return false
	}
	sgn: signer.Signer = local
	sample_api_state.evm_client = client.client_init(rpc.client_init(rpc.Mock_Transport{}), sgn, s.allocator)
	sample_api_state.has_client = true
	return true
}

sample_api_destroy :: proc(s: ^Sample) {
	if s == nil {
		return
	}
	client.async_tx_destroy(&sample_api_state.tx)
	if sample_api_state.has_client {
		client.client_destroy(&sample_api_state.evm_client)
		sample_api_state.has_client = false
	}
	browser.fetch_adapter_destroy(&sample_api_state.fetch)
}

sample_api_submit :: proc(s: ^Sample) {
	a := &sample_api_state

	balance_q := client.Async_Balance_Query{addr = a.sender}
	balance_req := client.async_balance_request(&balance_q)
	balance_id, berr := browser.fetch_adapter_begin_builder(
		&a.fetch, balance_req.method, balance_req.user, balance_req.build,
	)
	if berr != nil {
		rpc.error_destroy(&berr, s.allocator)
		sample_finish_job(s, "typed fetch balance", false)
	} else {
		a.balance_id = balance_id
	}

	erc20_q := client.Async_ERC20_Balance_Query{token = a.token, owner = a.sender}
	erc20_req := client.async_erc20_balance_request(&erc20_q)
	erc20_id, eerr := browser.fetch_adapter_begin_builder(
		&a.fetch, erc20_req.method, erc20_req.user, erc20_req.build,
	)
	if eerr != nil {
		rpc.error_destroy(&eerr, s.allocator)
		sample_finish_job(s, "typed fetch ERC20 balance", false)
	} else {
		a.erc20_id = erc20_id
	}

	bad_q := client.Async_ERC20_Balance_Query{token = a.malformed_token, owner = a.sender}
	bad_req := client.async_erc20_balance_request(&bad_q)
	bad_id, bad_begin_err := browser.fetch_adapter_begin_builder(
		&a.fetch, bad_req.method, bad_req.user, bad_req.build,
	)
	if bad_begin_err != nil {
		rpc.error_destroy(&bad_begin_err, s.allocator)
		sample_finish_job(s, "typed fetch ERC20 malformed", false)
	} else {
		a.erc20_bad_id = bad_id
	}

	a.tx_active = true
	a.tx_finished = false
	a.receipt_finished = false
	act, terr := client.async_tx_start(
		&a.evm_client,
		&a.tx,
		client.Tx_Request{
			to    = a.recipient,
			value = types.u256_from_u64(1),
			kind  = tx.Tx_Type.Eip_1559,
		},
		s.allocator,
	)
	if terr != nil {
		api_tx_error(s, terr)
		return
	}
	api_process_tx_action(s, act)
}

sample_api_expect_view :: proc(view: client.Tx_Request, a: ^Sample_Api) -> bool {
	from, from_ok := view.from.?
	to, to_ok := view.to.?
	value, value_ok := view.value.?
	chain, chain_ok := view.chain_id.?
	nonce, nonce_ok := view.nonce.?
	gas, gas_ok := view.gas_limit.?
	kind, kind_ok := view.kind.?
	max_fee, max_fee_ok := view.max_fee_per_gas.?
	priority, priority_ok := view.max_priority_fee_per_gas.?
	return from_ok && from == a.sender &&
		to_ok && to == a.recipient &&
		value_ok && types.u256_eq(value, types.u256_from_u64(1)) &&
		chain_ok && chain == API_CHAIN_ID &&
		nonce_ok && nonce == API_NONCE &&
		gas_ok && gas == API_GAS_LIMIT &&
		kind_ok && kind == tx.Tx_Type.Eip_1559 &&
		max_fee_ok && types.u256_eq(max_fee, types.u256_from_u64(API_MAX_FEE)) &&
		priority_ok && types.u256_eq(priority, types.u256_from_u64(API_PRIORITY_FEE))
}

api_tx_host_begin :: proc(
	user: rawptr,
	method: string,
	params_user: rawptr,
	params_build: rpc.Async_Params_Builder,
) -> (u64, rpc.Error) {
	a := (^Sample_Api)(user)
	return browser.fetch_adapter_begin_builder(&a.fetch, method, params_user, params_build)
}

api_tx_error :: proc(s: ^Sample, err: client.Error) {
	if err != nil {
		err_copy := err
		client.error_destroy(&err_copy, s.allocator)
	}
	sample_api_state.tx_active = false
	sample_api_state.tx_request_id = 0
	if !sample_api_state.tx_finished {
		sample_api_state.tx_finished = true
		sample_finish_job(s, "signed EIP1559 submit", false)
	}
	if !sample_api_state.receipt_finished {
		sample_api_state.receipt_finished = true
		sample_finish_job(s, "receipt confirmed by pushed head", false)
	}
}

api_receipt_begin_request :: proc(s: ^Sample) -> bool {
	a := &sample_api_state
	id, rerr := browser.fetch_adapter_begin_builder(
		&a.fetch, "eth_getTransactionReceipt", &a.receipt_params, api_receipt_params,
	)
	if rerr != nil {
		rpc.error_destroy(&rerr, s.allocator)
		return false
	}
	a.receipt_id = id
	return true
}

api_start_receipt :: proc(s: ^Sample, tx_hash: types.Hash) {
	a := &sample_api_state
	a.receipt_params = Api_Receipt_Params{hash = tx_hash}
	action := client.receipt_tracker_start(
		&a.tracker,
		client.Receipt_Tracker_Config{
			tx_hash       = tx_hash,
			confirmations = 2,
			deadline_ms   = 1_000,
			head_source   = .Push,
		},
		0,
	)
	if action.kind != .Request_Receipt {
		a.receipt_finished = true
		sample_finish_job(s, "receipt confirmed by pushed head", false)
		return
	}
	a.receipt_tracker_id = action.request_id
	a.receipt_stage = 1
	if !api_receipt_begin_request(s) {
		_ = client.receipt_tracker_cancel(&a.tracker)
		a.receipt_finished = true
		sample_finish_job(s, "receipt confirmed by pushed head", false)
	}
}

api_process_tx_action :: proc(s: ^Sample, act: client.Async_Tx_Action) {
	a := &sample_api_state
	switch act.kind {
	case .Send:
		id, berr := client.async_tx_begin_host(&a.tx, act, api_tx_host_begin, a)
		if berr != nil {
			cleanup := client.async_tx_on_send_failed(&a.tx, act, nil)
			if cleanup != nil {
				client.error_destroy(&cleanup, s.allocator)
			}
			api_tx_error(s, berr)
			return
		}
		serr := client.async_tx_on_sent(&a.tx, act, id)
		if serr != nil {
			api_tx_error(s, serr)
			return
		}
		a.tx_request_id = id
		a.tx_active = true
	case .Approve:
		view, view_ok := client.async_tx_approval_view(&a.tx, act.approval_token)
		if !view_ok || !sample_api_expect_view(view, a) {
			_, _ = client.async_tx_cancel(&a.tx)
			api_tx_error(s, nil)
			return
		}
		next, aerr := client.async_tx_approve(&a.evm_client, &a.tx, act.approval_token, true)
		if aerr != nil {
			api_tx_error(s, aerr)
			return
		}
		api_process_tx_action(s, next)
	case .Submitted:
		a.tx_active = false
		a.tx_request_id = 0
		ok := act.tx_hash == a.expected_tx_hash
		if !a.tx_finished {
			a.tx_finished = true
			sample_finish_job(s, "signed EIP1559 submit", ok)
		}
		if !ok {
			a.receipt_finished = true
			sample_finish_job(s, "receipt confirmed by pushed head", false)
			return
		}
		api_start_receipt(s, act.tx_hash)
	case .Cancelled, .None:
		api_tx_error(s, nil)
	}
}

api_parse_receipt :: proc(
	raw: string,
	allocator: runtime.Allocator,
) -> (client.Receipt_Snapshot, bool) {
	root, jerr := json.parse_string(raw, json.DEFAULT_SPECIFICATION, true, allocator)
	if jerr != nil {
		return {}, false
	}
	defer json.destroy_value(root, allocator)
	obj, ok := root.(json.Object)
	if !ok {
		return {}, false
	}
	tx_value, has_tx := obj["transactionHash"]
	block_hash_value, has_block_hash := obj["blockHash"]
	block_number_value, has_block_number := obj["blockNumber"]
	if !has_tx || !has_block_hash || !has_block_number {
		return {}, false
	}
	tx_string, tx_string_ok := tx_value.(json.String)
	block_hash_string, block_hash_string_ok := block_hash_value.(json.String)
	block_number_string, block_number_string_ok := block_number_value.(json.String)
	if !tx_string_ok || !block_hash_string_ok || !block_number_string_ok {
		return {}, false
	}
	tx_hash, tx_err := rpc.parse_data_hash(string(tx_string))
	if tx_err != nil {
		return {}, false
	}
	block_hash, block_hash_err := rpc.parse_data_hash(string(block_hash_string))
	if block_hash_err != nil {
		return {}, false
	}
	block_number, block_number_err := rpc.parse_quantity_u64(string(block_number_string))
	if block_number_err != nil {
		return {}, false
	}
	receipt := rpc.Receipt{
		transaction_hash = tx_hash,
		block_hash       = block_hash,
		block_number     = block_number,
	}
	snapshot, has_snapshot := client.receipt_snapshot_from_rpc(receipt).?
	return snapshot, has_snapshot
}

sample_api_receipt_event :: proc(s: ^Sample, event: browser.Adapter_Event) {
	a := &sample_api_state
	a.receipt_id = 0
	if event.err != nil {
		_ = client.receipt_tracker_cancel(&a.tracker)
		a.receipt_finished = true
		sample_finish_job(s, "receipt confirmed by pushed head", false)
		return
	}
	snapshot, parsed := api_parse_receipt(event.result, s.allocator)
	if !parsed {
		_ = client.receipt_tracker_cancel(&a.tracker)
		a.receipt_finished = true
		sample_finish_job(s, "receipt confirmed by pushed head", false)
		return
	}
	now := u64(10)
	if a.receipt_stage == 2 {
		now = 30
	}
	next := client.receipt_tracker_on_receipt(
		&a.tracker,
		client.Receipt_Event{
			request_id = a.receipt_tracker_id,
			now_ms     = now,
			receipt    = snapshot,
		},
	)
	if a.receipt_stage == 1 {
		if next.kind != .Wait {
			_ = client.receipt_tracker_cancel(&a.tracker)
			a.receipt_finished = true
			sample_finish_job(s, "receipt confirmed by pushed head", false)
			return
		}
		head := client.receipt_tracker_on_new_head(
			&a.tracker,
			client.Head_Event{request_id = 0, now_ms = 20, number = API_RECEIPT_BLOCK + 1},
		)
		if head.kind != .Request_Receipt {
			_ = client.receipt_tracker_cancel(&a.tracker)
			a.receipt_finished = true
			sample_finish_job(s, "receipt confirmed by pushed head", false)
			return
		}
		a.receipt_tracker_id = head.request_id
		a.receipt_stage = 2
		if !api_receipt_begin_request(s) {
			_ = client.receipt_tracker_cancel(&a.tracker)
			a.receipt_finished = true
			sample_finish_job(s, "receipt confirmed by pushed head", false)
		}
		return
	}
	ok := next.kind == .Confirmed &&
		next.block_number == API_RECEIPT_BLOCK &&
		next.block_hash == a.expected_receipt_hash
	a.receipt_finished = true
	sample_finish_job(s, "receipt confirmed by pushed head", ok)
}

sample_api_event :: proc(user: rawptr, event: browser.Adapter_Event) {
	s := (^Sample)(user)
	a := &sample_api_state
	switch event.id {
	case a.balance_id:
		a.balance_id = 0
		if event.err != nil {
			sample_finish_job(s, "typed fetch balance", false)
			return
		}
		value, derr := client.async_balance_result(event.result, s.allocator)
		ok := derr == nil && types.u256_eq(value, types.u256_from_u64(API_BALANCE))
		if derr != nil {
			client.error_destroy(&derr, s.allocator)
		}
		sample_finish_job(s, "typed fetch balance", ok)
	case a.erc20_id:
		a.erc20_id = 0
		if event.err != nil {
			sample_finish_job(s, "typed fetch ERC20 balance", false)
			return
		}
		value, derr := client.async_erc20_balance_result(event.result, s.allocator)
		ok := derr == nil && types.u256_eq(value, types.u256_from_u64(API_BALANCE))
		if derr != nil {
			client.error_destroy(&derr, s.allocator)
		}
		sample_finish_job(s, "typed fetch ERC20 balance", ok)
	case a.erc20_bad_id:
		a.erc20_bad_id = 0
		if event.err != nil {
			sample_finish_job(s, "typed fetch ERC20 malformed", false)
			return
		}
		_, derr := client.async_erc20_balance_result(event.result, s.allocator)
		invalid_length := false
		if derr != nil {
			if type_err, is_type := derr.(types.Error); is_type && type_err == .Invalid_Length {
				invalid_length = true
			}
			client.error_destroy(&derr, s.allocator)
		}
		sample_finish_job(s, "typed fetch ERC20 malformed", invalid_length)
	case a.tx_request_id:
		if !a.tx_active {
			sample_unexpected(s, "api inactive tx event")
			return
		}
		a.tx_request_id = 0
		reply := client.Async_Tx_Reply{
			request_id = event.id,
			result     = event.result,
			err        = event.err,
		}
		next, rerr := client.async_tx_on_reply(&a.evm_client, &a.tx, reply)
		if rerr != nil {
			api_tx_error(s, rerr)
			return
		}
		api_process_tx_action(s, next)
	case a.receipt_id:
		sample_api_receipt_event(s, event)
	case:
		sample_unexpected(s, "api event id")
	}
}
