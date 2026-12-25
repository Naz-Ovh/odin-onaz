package wallet_calls

import "base:runtime"
import client "onaz:chain/evm/client"
import eip5792 "onaz:chain/evm/eip5792"
import types "onaz:chain/evm/types"

// Origin-bound EIP-5792 request router joining the EIP-1193 client with the
// sans-I/O Wallet_Calls_Handler. The four batch methods are decoded,
// authorized by both the caller permission store and the handler's own
// authorizations, approved, registered Pending and submitted once. Every
// other method is forwarded unchanged to client.wallet_handle_request_from.

// Submit_Result reports how the host submission hook finished.
Submit_Result :: enum u8 {
	Submitted,
	Not_Sent,
	Unknown,
}

// Batch_View is the exact approved account, chain, calls, values and
// capabilities. Slices and origin are borrowed for the hook call only.
Batch_View :: struct {
	origin:          string,
	account:         types.Address,
	chain_id:        u64,
	atomic_required: bool,
	calls:           []eip5792.Call,
	capabilities:    []eip5792.Capability,
}

// Approve_Hook returns true only for explicit approval of the exact batch.
Approve_Hook :: proc(user: rawptr, batch: Batch_View) -> bool

// Submit_Hook submits the approved batch under id exactly once.
Submit_Hook :: proc(user: rawptr, batch: Batch_View, id: string) -> Submit_Result

// Show_Status_Hook presents batch status in the host UI.
Show_Status_Hook :: proc(user: rawptr, origin: string, id: string)

// Router borrows one client and one handler. Hooks are optional: nil approve
// rejects with 4001, nil submit/show_status refuse with 4200.
Router :: struct {
	client:            ^client.Client,
	handler:           ^eip5792.Wallet_Calls_Handler,
	approve_user:      rawptr,
	approve:           Approve_Hook,
	submit_user:       rawptr,
	submit:            Submit_Hook,
	show_status_user:  rawptr,
	show_status:       Show_Status_Hook,
}

// router_init builds a router borrowing c and handler with no hooks set.
router_init :: proc(c: ^client.Client, handler: ^eip5792.Wallet_Calls_Handler) -> Router {
	return Router{client = c, handler = handler}
}

@(private, require_results)
wc_unauthorized :: proc() -> client.Error {
	return client.Error(client.Eip1193_Error{
		code = client.EIP1193_UNAUTHORIZED, message = "Unauthorized",
	})
}

@(private, require_results)
wc_user_rejected :: proc(message := "User rejected the request") -> client.Error {
	return client.Error(client.Eip1193_Error{
		code = client.EIP1193_USER_REJECTED, message = message,
	})
}

@(private, require_results)
wc_unsupported_method :: proc(message := "Unsupported method") -> client.Error {
	return client.Error(client.Eip1193_Error{
		code = client.EIP1193_UNSUPPORTED_METHOD, message = message,
	})
}

@(private, require_results)
wc_internal :: proc(message := "Internal error") -> client.Error {
	return client.Error(client.Eip1193_Error{
		code = client.EIP1193_INTERNAL_ERROR, message = message,
	})
}

@(private, require_results)
wc_error_message :: proc(err: eip5792.Error) -> string {
	switch err {
	case .Unauthorized:
		return "Unauthorized"
	case .User_Rejected:
		return "User rejected the request"
	case .Unsupported_Capability:
		return "Unsupported capability"
	case .Unsupported_Chain:
		return "Unsupported chain"
	case .Duplicate_Id:
		return "Duplicate id"
	case .Unknown_Bundle_Id:
		return "Unknown bundle id"
	case .Bundle_Too_Large:
		return "Bundle too large"
	case .Atomic_Upgrade_Rejected:
		return "Atomic upgrade rejected"
	case .Atomicity_Unsupported:
		return "Atomicity not supported"
	case .Alloc_Failed:
		return "Internal error"
	case .None:
		return "Internal error"
	case .Invalid_Request, .Invalid_Id, .Invalid_Origin, .Invalid_Address,
		.Invalid_Size, .Invalid_Status, .Unsupported_Version, .Invalid_Json,
		.Duplicate_Field, .Wrong_Type, .Missing_Field, .Invalid_Quantity,
		.Invalid_Hex, .Invalid_Hash, .Overflow:
		return "Invalid params"
	}
	return "Invalid params"
}

@(private, require_results)
wc_map_error :: proc(err: eip5792.Error) -> client.Error {
	if err == .None { return nil }
	return client.Error(client.Eip1193_Error{
		code = i64(eip5792.rpc_error_code(err)),
		message = wc_error_message(err),
	})
}

@(private, require_results)
wc_caller_valid :: proc(caller: client.Wallet_Caller) -> bool {
	if caller.permissions == nil { return false }
	o := caller.origin
	if len(o) == 0 || len(o) > 1024 || o == "null" { return false }
	for b in transmute([]u8)o {
		if b <= 0x20 || b == 0x7f { return false }
	}
	return true
}

@(private, require_results)
wc_grant_account :: proc(caller: client.Wallet_Caller) -> (types.Address, bool) {
	return client.origin_permissions_lookup(caller.permissions, caller.origin)
}

@(private, require_results)
wc_batch_view :: proc(
	origin: string, account: types.Address, params: eip5792.Send_Calls_Params,
) -> Batch_View {
	return Batch_View{
		origin = origin,
		account = account,
		chain_id = params.chain_id,
		atomic_required = params.atomic_required,
		calls = params.calls,
		capabilities = params.capabilities,
	}
}

// handle_request_from handles the four EIP-5792 methods and forwards every
// other method unchanged to client.wallet_handle_request_from. Result strings
// are caller-owned allocator memory with the same ownership and error rules.
@(require_results)
handle_request_from :: proc(
	router: ^Router,
	caller: client.Wallet_Caller,
	method: string,
	params_json: string,
	allocator := context.allocator,
) -> (string, client.Error) {
	if router == nil || router.client == nil {
		return "", client.Error(client.Client_Error.Null_Client)
	}
	switch method {
	case client.WALLET_GET_CAPABILITIES_METHOD:
		return wc_handle_get_capabilities(router, caller, params_json, allocator)
	case eip5792.WALLET_SEND_CALLS_METHOD:
		return wc_handle_send_calls(router, caller, params_json, allocator)
	case eip5792.WALLET_GET_CALLS_STATUS_METHOD:
		return wc_handle_get_calls_status(router, caller, params_json, allocator)
	case eip5792.WALLET_SHOW_CALLS_STATUS_METHOD:
		return wc_handle_show_calls_status(router, caller, params_json, allocator)
	}
	return client.wallet_handle_request_from(router.client, caller, method, params_json, allocator)
}

@(private, require_results)
wc_handle_get_capabilities :: proc(
	router: ^Router,
	caller: client.Wallet_Caller,
	params_json: string,
	allocator: runtime.Allocator,
) -> (string, client.Error) {
	return wc_get_capabilities_result(router, caller, params_json, allocator)
}

@(private, require_results)
wc_handle_send_calls :: proc(
	router: ^Router,
	caller: client.Wallet_Caller,
	params_json: string,
	allocator: runtime.Allocator,
) -> (string, client.Error) {
	if !wc_caller_valid(caller) { return "", wc_unauthorized() }
	if router.submit == nil {
		return "", wc_unsupported_method("wallet_sendCalls is not supported")
	}
	st, st_err := wc_send_calls_pre_approve(router, caller, params_json, allocator)
	if st_err != nil { return "", st_err }
	defer wc_send_state_destroy(&st, allocator)
	if router.approve == nil {
		return "", wc_user_rejected("No approval hook configured")
	}
	submit, submit_user := router.submit, router.submit_user
	if !router.approve(router.approve_user, st.view) {
		return "", wc_user_rejected()
	}
	result_json, post_err := wc_send_calls_post_approve(router, caller, &st, allocator)
	if post_err != nil { return "", post_err }
	id, _ := st.req.id.?
	return wc_send_calls_submit_result(router, caller, id, result_json, submit(submit_user, st.view, id), allocator)
}

@(private, require_results)
wc_handle_post_approve_check :: proc(
	router: ^Router,
	caller: client.Wallet_Caller,
	account: types.Address,
	req: eip5792.Send_Calls_Params,
	allocator: runtime.Allocator,
) -> client.Error {
	if !wc_caller_valid(caller) { return wc_unauthorized() }
	granted, has := wc_grant_account(caller)
	if !has || granted != account { return wc_unauthorized() }
	resolved, rerr := eip5792.wallet_handler_resolve_account(router.handler, caller.origin, req.from)
	if rerr != .None { return wc_map_error(rerr) }
	if resolved != account { return wc_unauthorized() }
	policy := eip5792.wallet_handler_policy_for_chain(router.handler, req.chain_id)
	if perr := eip5792.validate_send_calls_policy(req, policy, allocator); perr != .None {
		return wc_map_error(perr)
	}
	if pcheck := eip5792.wallet_handler_precheck_batch(
		router.handler, caller.origin, account, req.id,
	); pcheck != .None {
		return wc_map_error(pcheck)
	}
	return nil
}

@(private, require_results)
wc_handle_get_calls_status :: proc(
	router: ^Router,
	caller: client.Wallet_Caller,
	params_json: string,
	allocator: runtime.Allocator,
) -> (string, client.Error) {
	return wc_get_calls_status_result(router, caller, params_json, allocator)
}

@(private, require_results)
wc_handle_show_calls_status :: proc(
	router: ^Router,
	caller: client.Wallet_Caller,
	params_json: string,
	allocator: runtime.Allocator,
) -> (string, client.Error) {
	return wc_show_calls_status_result(router, caller, params_json, allocator)
}

// Pure EIP-5792 request decoding, policy and approval helpers shared by the
// synchronous Router driver and the asynchronous router state machine.

// Wc_Send_State owns one decoded wallet_sendCalls request plus its exact
// approval view and pre-approval fingerprint.
Wc_Send_State :: struct {
	req:     eip5792.Send_Calls_Params,
	account: types.Address,
	view:    Batch_View,
	shown:   eip5792.Batch_Fingerprint,
}

wc_send_state_destroy :: proc(st: ^Wc_Send_State, allocator: runtime.Allocator) {
	if st == nil {
		return
	}
	eip5792.send_calls_params_destroy(&st.req, allocator)
	st^ = {}
}

// wc_get_capabilities_result answers wallet_getCapabilities immediately.
@(require_results)
wc_get_capabilities_result :: proc(
	router: ^Router,
	caller: client.Wallet_Caller,
	params_json: string,
	allocator: runtime.Allocator,
) -> (string, client.Error) {
	if !wc_caller_valid(caller) { return "", wc_unauthorized() }
	if router.handler == nil { return "", wc_internal() }
	req, derr := eip5792.decode_get_capabilities_params(params_json, allocator)
	if derr != .None { return "", wc_map_error(derr) }
	defer eip5792.get_capabilities_params_destroy(&req, allocator)
	granted, has := wc_grant_account(caller)
	if !has || granted != req.address { return "", wc_unauthorized() }
	if !eip5792.wallet_handler_account_authorized(router.handler, caller.origin, req.address) {
		return "", wc_unauthorized()
	}
	filter: []u64 = nil
	if len(req.chain_ids) > 0 {
		supported: [eip5792.WALLET_HANDLER_MAX_CHAINS]u64
		count := 0
		for cid in req.chain_ids {
			policy := eip5792.wallet_handler_policy_for_chain(router.handler, cid)
			if policy.chain_supported {
				supported[count] = cid
				count += 1
			}
		}
		if count == 0 {
			out, oerr := wc_clone_literal("{}", allocator)
			if oerr != .None { return "", wc_map_error(oerr) }
			return out, nil
		}
		filter = supported[:count]
	}
	out, herr := eip5792.handle_get_capabilities(
		router.handler, caller.origin, req.address, filter, allocator,
	)
	if herr != .None { return "", wc_map_error(herr) }
	return out, nil
}

// wc_send_calls_pre_approve authorizes, decodes and policy-checks one
// wallet_sendCalls request. The caller owns the returned state.
@(require_results)
wc_send_calls_pre_approve :: proc(
	router: ^Router,
	caller: client.Wallet_Caller,
	params_json: string,
	allocator: runtime.Allocator,
) -> (Wc_Send_State, client.Error) {
	if !wc_caller_valid(caller) { return {}, wc_unauthorized() }
	if router.handler == nil { return {}, wc_internal() }
	req, derr := eip5792.decode_send_calls_params(params_json, allocator)
	if derr != .None { return {}, wc_map_error(derr) }
	st := Wc_Send_State{req = req}
	keep := false
	defer if !keep { wc_send_state_destroy(&st, allocator) }

	// Caller permission store and the handler's own authorizations must both
	// authorize the resolved account; neither may widen the other.
	granted, has_grant := wc_grant_account(caller)
	if !has_grant { return {}, wc_unauthorized() }
	account, aerr := eip5792.wallet_handler_resolve_account(router.handler, caller.origin, st.req.from)
	if aerr != .None { return {}, wc_map_error(aerr) }
	if account != granted { return {}, wc_unauthorized() }
	st.account = account
	st.view = wc_batch_view(caller.origin, account, st.req)

	// Validate request and enforce chain/capability/atomicity policy.
	policy := eip5792.wallet_handler_policy_for_chain(router.handler, st.req.chain_id)
	if perr := eip5792.validate_send_calls_policy(st.req, policy, allocator); perr != .None {
		return {}, wc_map_error(perr)
	}
	if pcheck := eip5792.wallet_handler_precheck_batch(
		router.handler, caller.origin, account, st.req.id,
	); pcheck != .None {
		return {}, wc_map_error(pcheck)
	}
	// Bind the approval to the batch as shown, before host code can touch it.
	shown, shown_err := eip5792.batch_request_fingerprint(st.req, caller.origin, allocator)
	if shown_err != .None { return {}, wc_map_error(shown_err) }
	st.shown = shown
	keep = true
	return st, nil
}

// wc_send_calls_post_approve rechecks wallet state and fingerprint, assigns
// an id if needed, encodes the result and registers the batch Pending.
@(require_results)
wc_send_calls_post_approve :: proc(
	router: ^Router,
	caller: client.Wallet_Caller,
	st: ^Wc_Send_State,
	allocator: runtime.Allocator,
) -> (result_json: string, err: client.Error) {
	if check_err := wc_handle_post_approve_check(router, caller, st.account, st.req, allocator);
		check_err != nil {
		return "", check_err
	}
	approved, approved_err := eip5792.batch_request_fingerprint(st.req, caller.origin, allocator)
	if approved_err != .None { return "", wc_map_error(approved_err) }
	if approved != st.shown { return "", wc_map_error(.Invalid_Request) }

	if _, has_id := st.req.id.?; !has_id {
		gen, gerr := eip5792.wallet_handler_generate_id(
			router.handler, caller.origin, allocator,
		)
		if gerr != .None { return "", wc_map_error(gerr) }
		st.req.id = gen
	}
	id, _ := st.req.id.?
	result, eerr := wc_encode_send_calls_result(id, allocator)
	if eerr != .None { return "", wc_map_error(eerr) }
	keep_result := false
	defer if !keep_result && len(result) > 0 { delete(result, allocator) }
	approval, appr_err := eip5792.batch_approval_create(st.req, caller.origin, true, allocator)
	if appr_err != .None { return "", wc_map_error(appr_err) }
	res, serr := eip5792.handle_send_calls(router.handler, caller.origin, st.req, approval, allocator)
	if serr != .None { return "", wc_map_error(serr) }
	defer eip5792.send_calls_result_destroy(&res, allocator)
	if res.id != id { return "", wc_internal() }
	keep_result = true
	return result, nil
}

// wc_send_calls_submit_result applies the host submit outcome to a registered
// batch and returns the owned result or final error.
@(require_results)
wc_send_calls_submit_result :: proc(
	router: ^Router,
	caller: client.Wallet_Caller,
	id: string,
	result_json: string,
	submit_result: Submit_Result,
	allocator: runtime.Allocator,
) -> (string, client.Error) {
	switch submit_result {
	case .Submitted, .Unknown:
		return result_json, nil
	case .Not_Sent:
		if mark_err := eip5792.mark_failed(router.handler, caller.origin, id); mark_err != .None {
			if len(result_json) > 0 { delete(result_json, allocator) }
			return "", wc_map_error(mark_err)
		}
		if len(result_json) > 0 { delete(result_json, allocator) }
		return "", wc_internal("Batch was not sent")
	}
	if len(result_json) > 0 { delete(result_json, allocator) }
	return "", wc_internal()
}

@(private, require_results)
wc_status_account :: proc(
	router: ^Router, caller: client.Wallet_Caller, id: string,
) -> (types.Address, client.Error) {
	granted, has := wc_grant_account(caller)
	if !has { return {}, wc_unauthorized() }
	if !eip5792.wallet_handler_account_authorized(router.handler, caller.origin, granted) {
		return {}, wc_unauthorized()
	}
	if from, exists := eip5792.wallet_handler_batch_account(
		router.handler, caller.origin, id,
	); exists && from != granted {
		return {}, wc_map_error(.Unknown_Bundle_Id)
	}
	return granted, nil
}

// wc_get_calls_status_result answers wallet_getCallsStatus immediately.
@(require_results)
wc_get_calls_status_result :: proc(
	router: ^Router,
	caller: client.Wallet_Caller,
	params_json: string,
	allocator: runtime.Allocator,
) -> (string, client.Error) {
	if !wc_caller_valid(caller) { return "", wc_unauthorized() }
	if router.handler == nil { return "", wc_internal() }
	req, derr := eip5792.decode_calls_status_params(params_json, allocator)
	if derr != .None { return "", wc_map_error(derr) }
	defer eip5792.calls_status_params_destroy(&req, allocator)
	if _, account_err := wc_status_account(router, caller, req.id); account_err != nil {
		return "", account_err
	}
	status, serr := eip5792.handle_get_calls_status(router.handler, caller.origin, req.id, allocator)
	if serr != .None { return "", wc_map_error(serr) }
	defer eip5792.calls_status_result_destroy(&status, allocator)
	out, eerr := wc_encode_calls_status_result(status, allocator)
	if eerr != .None { return "", wc_map_error(eerr) }
	return out, nil
}

// wc_show_calls_status_result validates and presents one batch status.
@(require_results)
wc_show_calls_status_result :: proc(
	router: ^Router,
	caller: client.Wallet_Caller,
	params_json: string,
	allocator: runtime.Allocator,
) -> (string, client.Error) {
	if !wc_caller_valid(caller) { return "", wc_unauthorized() }
	if router.show_status == nil {
		return "", wc_unsupported_method("wallet_showCallsStatus is not supported")
	}
	if router.handler == nil { return "", wc_internal() }
	req, derr := eip5792.decode_calls_status_params(params_json, allocator)
	if derr != .None { return "", wc_map_error(derr) }
	defer eip5792.calls_status_params_destroy(&req, allocator)
	_, account_err := wc_status_account(router, caller, req.id)
	if account_err != nil { return "", account_err }
	status, serr := eip5792.handle_show_calls_status(router.handler, caller.origin, req.id, allocator)
	if serr != .None { return "", wc_map_error(serr) }
	eip5792.calls_status_result_destroy(&status, allocator)
	out, oerr := wc_clone_literal("null", allocator)
	if oerr != .None { return "", wc_map_error(oerr) }
	router.show_status(router.show_status_user, caller.origin, req.id)
	return out, nil
}
