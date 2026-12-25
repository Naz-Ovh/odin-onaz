package client

import "base:runtime"
import "core:strings"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

// Sans-I/O asynchronous EIP-1193 wallet request state machine. One state
// value answers one dapp request; the host performs Send/Approve steps and
// feeds replies. The synchronous router shares decoding, approval content,
// checks and result encoding with this file.

Async_Wallet_Phase :: enum u8 {
	Idle,
	Sending,
	Awaiting_Reply,
	Awaiting_Approval,
	Signing,
	Working,
	Awaiting_Recovery,
	Done,
	Failed,
	Cancelled,
	Unknown,
}

Async_Wallet_Action_Kind :: enum u8 {
	None,
	Send,
	Approve,
	Prepare,
	Done,
	Cancelled,
	Unknown,
}

Async_Wallet_Method_Kind :: enum u8 {
	None,
	Chain_Id,
	Accounts,
	Request_Accounts,
	Personal_Sign,
	Eth_Sign,
	Typed_Data,
	Send_Transaction,
	Switch_Chain,
	Passthrough,
}

Async_Wallet_Step :: enum u8 {
	None,
	Chain_Id,
	Typed_Chain_Pre,
	Typed_Chain_Post,
	Tx_Live_Chain,
	Tx_Embedded,
	Switch_Candidate,
	Passthrough,
}

// Async_Wallet_Action is one host step. result is owned by the caller when
// kind is Done (delete with the allocator passed to async_wallet_start).
// method, target and the approval view borrow state until the next state call.
// Unknown may carry an owned error returned beside it.
Async_Wallet_Action :: struct {
	kind:               Async_Wallet_Action_Kind,
	generation:         u64,
	approval_token:     u64,
	prepare_generation: u64,
	request_id:         u64,
	method:             string,
	target:             ^rpc.Client,
	result:             string,
	tx_hash:            types.Hash,
	attempt:            Async_Tx_Attempt,
}

// Async_Wallet_Reply is a borrowed terminal RPC reply matching Adapter_Event.
Async_Wallet_Reply :: struct {
	request_id: u64,
	result:     string,
	err:        rpc.Error,
}

// Async_Wallet_Host_Begin_Proc bridges async_wallet_begin_host to a browser
// adapter's begin_builder. target is the live client or the switch candidate.
Async_Wallet_Host_Begin_Proc :: #type proc(
	user: rawptr,
	target: ^rpc.Client,
	method: string,
	params_user: rawptr,
	params_build: rpc.Async_Params_Builder,
) -> (u64, rpc.Error)

@(private)
Async_Wallet_Message_Data :: struct {
	data: []u8,
}

@(private)
Async_Wallet_Typed_Data :: struct {
	params: Wallet_Typed_Params,
}

@(private)
Async_Wallet_Send_Data :: struct {
	req:       Tx_Request,
	tx:        ^Async_Tx_State,
	tx_action: Async_Tx_Action,
	raw_hash:  types.Hash,
	raw_begun: bool,
}

@(private)
Async_Wallet_Data :: union {
	Async_Wallet_Message_Data,
	Async_Wallet_Typed_Data,
	Async_Wallet_Send_Data,
}

// Async_Wallet_State is caller-owned per-request state. Zero value is idle.
// Start pins allocator for all owned data and results; destroy releases it.
Async_Wallet_State :: struct {
	phase:            Async_Wallet_Phase,
	method_kind:      Async_Wallet_Method_Kind,
	step:             Async_Wallet_Step,
	allocator:        runtime.Allocator,
	caller:           Wallet_Caller,
	origin_owned:     string,
	trusted_local:    bool,
	method_owned:     string,
	params_owned:     string,
	account:          types.Address,
	approval_chain:   Maybe(u64),
	expected_chain:   Maybe(u64),
	requested_chain:  u64,
	data:             Async_Wallet_Data,
	request_id:       u64,
	host_id:          u64,
	generation:       u64,
	approval_token:   u64,
	bound_epoch:      u64,
	begun:            bool,
	busy:             bool,
	has_candidate:    bool,
	candidate:        rpc.Client,
	recovery:         ^Async_Tx_Recovery_State,
	recovery_scratch: Async_Tx_Recovery_Scratch,
}

@(private, require_results)
async_wallet_phase_terminal :: proc(phase: Async_Wallet_Phase) -> bool {
	switch phase {
	case .Idle, .Done, .Failed, .Cancelled, .Unknown:
		return true
	case .Sending, .Awaiting_Reply, .Awaiting_Approval, .Signing, .Working, .Awaiting_Recovery:
		return false
	}
	return false
}

@(private, require_results)
async_wallet_phase_reusable :: proc(phase: Async_Wallet_Phase) -> bool {
	return async_wallet_phase_terminal(phase)
}

@(private)
async_wallet_clear_data :: proc(s: ^Async_Wallet_State) {
	if s == nil {
		return
	}
	alloc := s.allocator
	if s.data != nil {
		switch &d in s.data {
		case Async_Wallet_Message_Data:
			if len(d.data) > 0 {
				delete(d.data, alloc)
			}
		case Async_Wallet_Typed_Data:
			wallet_typed_params_destroy(&d.params, alloc)
		case Async_Wallet_Send_Data:
			tx_request_destroy(&d.req, alloc)
			if d.tx != nil {
				async_tx_destroy(d.tx)
				free(d.tx, alloc)
				d.tx = nil
			}
		}
		s.data = nil
	}
	if s.has_candidate {
		rpc.client_destroy(&s.candidate)
		s.has_candidate = false
	}
	if s.recovery != nil {
		async_tx_recovery_destroy(s.recovery)
		s.recovery = nil
	}
	if len(s.origin_owned) > 0 {
		delete(s.origin_owned, alloc)
	}
	if len(s.method_owned) > 0 {
		delete(s.method_owned, alloc)
	}
	if len(s.params_owned) > 0 {
		delete(s.params_owned, alloc)
	}
	s.origin_owned = ""
	s.method_owned = ""
	s.params_owned = ""
	s.caller = {}
}

@(private, require_results)
async_wallet_ok :: proc(s: ^Async_Wallet_State, phase: Async_Wallet_Phase, action: Async_Wallet_Action) -> (Async_Wallet_Action, Error) {
	s.phase = phase
	return action, nil
}

@(private, require_results)
async_wallet_fail :: proc(s: ^Async_Wallet_State, err: Error) -> (Async_Wallet_Action, Error) {
	s.phase = .Failed
	s.step = .None
	s.request_id = 0
	s.host_id = 0
	s.begun = false
	s.approval_token = 0
	s.generation += 1
	async_wallet_clear_data(s)
	return {}, err
}

@(private, require_results)
async_wallet_finish_done :: proc(s: ^Async_Wallet_State, result: string) -> (Async_Wallet_Action, Error) {
	act := Async_Wallet_Action{kind = .Done, generation = s.generation, result = result}
	s.phase = .Done
	s.step = .None
	s.request_id = 0
	s.host_id = 0
	s.begun = false
	s.approval_token = 0
	async_wallet_clear_data(s)
	return act, nil
}

@(private, require_results)
async_wallet_finish_cancelled :: proc(s: ^Async_Wallet_State, request_id: u64) -> (Async_Wallet_Action, Error) {
	s.phase = .Cancelled
	s.step = .None
	s.request_id = 0
	s.host_id = 0
	s.begun = false
	s.approval_token = 0
	s.generation += 1
	act := Async_Wallet_Action{kind = .Cancelled, generation = s.generation, request_id = request_id}
	async_wallet_clear_data(s)
	return act, nil
}

@(private, require_results)
async_wallet_finish_unknown :: proc(s: ^Async_Wallet_State, hash: types.Hash, request_id: u64, err: Error) -> (Async_Wallet_Action, Error) {
	s.phase = .Unknown
	s.step = .None
	s.request_id = 0
	s.host_id = 0
	s.begun = false
	s.approval_token = 0
	s.generation += 1
	act := Async_Wallet_Action{kind = .Unknown, generation = s.generation, tx_hash = hash, request_id = request_id}
	async_wallet_clear_data(s)
	return act, err
}

@(private, require_results)
async_wallet_format_chain_json :: proc(cid: u64, allocator: runtime.Allocator) -> (string, Error) {
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	write_quantity_json(&b, cid)
	return finish_json_builder(&b, allocator)
}

@(private, require_results)
async_wallet_send_action :: proc(
	c: ^Client,
	s: ^Async_Wallet_State,
	step: Async_Wallet_Step,
	method: string,
	target: ^rpc.Client,
) -> Async_Wallet_Action {
	s.phase = .Sending
	s.step = step
	s.request_id = 0
	s.host_id = 0
	s.begun = false
	s.bound_epoch = c.chain_epoch
	s.generation += 1
	return Async_Wallet_Action{
		kind       = .Send,
		generation = s.generation,
		method     = method,
		target     = target,
	}
}

@(private, require_results)
async_wallet_approve_action :: proc(s: ^Async_Wallet_State, token: u64 = 0) -> Async_Wallet_Action {
	s.phase = .Awaiting_Approval
	s.step = .None
	s.request_id = 0
	s.begun = false
	s.generation += 1
	s.approval_token = token if token != 0 else s.generation
	return Async_Wallet_Action{
		kind           = .Approve,
		generation     = s.generation,
		approval_token = s.approval_token,
	}
}

@(private, require_results)
async_wallet_action_matches_send :: proc(c: ^Client, s: ^Async_Wallet_State, action: Async_Wallet_Action, allow_begun: bool) -> bool {
	if s == nil || s.phase != .Sending || action.kind != .Send || action.generation != s.generation {
		return false
	}
	if !allow_begun && (s.begun || s.request_id != 0) {
		return false
	}
	if action.method != async_wallet_current_method(s) || action.target == nil {
		return false
	}
	if action.target == &c.rpc {
		return true
	}
	return s.has_candidate && action.target == &s.candidate
}

@(private)
async_wallet_write_passthrough_inner :: proc(b: ^strings.Builder, params_json: string) {
	trimmed := strings.trim_space(params_json)
	if len(trimmed) > 2 {
		rpc.param_raw(b, trimmed[1:len(trimmed) - 1])
	}
}

@(private)
Async_Wallet_Params_Context :: struct {
	s:          ^Async_Wallet_State,
	generation: u64,
	step:       Async_Wallet_Step,
	used:       bool,
}

@(private)
async_wallet_params_builder :: proc(user: rawptr, b: ^strings.Builder) {
	if b == nil || user == nil {
		return
	}
	ctx := (^Async_Wallet_Params_Context)(user)
	s := ctx.s
	if s == nil {
		return
	}
	ctx.used = true
	if s.phase != .Sending || s.step != ctx.step || s.generation != ctx.generation ||
		s.request_id != 0 || s.begun {
		return
	}
	switch ctx.step {
	case .Chain_Id, .Typed_Chain_Pre, .Typed_Chain_Post, .Tx_Live_Chain, .Switch_Candidate:
	case .Passthrough:
		async_wallet_write_passthrough_inner(b, s.params_owned)
	case .None, .Tx_Embedded:
	}
}

