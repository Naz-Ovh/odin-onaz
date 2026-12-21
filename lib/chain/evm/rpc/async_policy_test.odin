package evm_rpc

import "core:strings"
import "core:testing"

@(private)
async_policy_test_delete_bytes :: proc(data: []u8) {
	if len(data) > 0 {
		delete(data)
	}
}

@(private)
async_policy_test_delete_string :: proc(data: string) {
	if len(data) > 0 {
		delete(data)
	}
}

@(private, require_results)
async_policy_test_options :: proc(
	endpoints: []Async_Policy_Endpoint,
	primary: int = 0,
	chain_id: u64 = 1,
	backoff_base: u64 = 0,
	backoff_cap: u64 = 0,
	jitter: u64 = 0,
) -> Async_Policy_Options {
	return Async_Policy_Options{
		chain_id         = chain_id,
		endpoints        = endpoints,
		primary_endpoint = primary,
		backoff_base     = backoff_base,
		backoff_cap      = backoff_cap,
		jitter           = jitter,
	}
}

@(private, require_results)
async_policy_test_request :: proc(
	method: string,
	group_id: u64 = 0,
	attempt_timeout: u64 = 0,
	operation_timeout: u64 = 0,
	max_retries: u32 = 0,
) -> Async_Policy_Request {
	return Async_Policy_Request{
		method            = method,
		group_id          = group_id,
		attempt_timeout   = attempt_timeout,
		operation_timeout = operation_timeout,
		max_retries       = max_retries,
	}
}

@(private, require_results)
async_policy_test_mark_status :: proc(
	policy: ^Async_Policy,
	logical_id, attempt, transport_id, now: u64,
) -> Async_Policy_Status {
	_, status := async_policy_mark_started(policy, logical_id, attempt, transport_id, now)
	return status
}

@(private, require_results)
async_policy_test_mark_ok :: proc(
	policy: ^Async_Policy,
	logical_id, attempt, transport_id, now: u64,
) -> bool {
	action, status := async_policy_mark_started(policy, logical_id, attempt, transport_id, now)
	return status == .Ok && action.kind == .None
}

@(test)
test_async_policy_disabled_defaults_and_init :: proc(t: ^testing.T) {
	request := async_policy_test_request("eth_chainId")
	p: Async_Policy
	action, status := async_policy_submit(&p, request, 10)
	testing.expect(t, status == .Disabled && action.kind == .None)
	testing.expect(t, !async_policy_enabled(&p))
	deadline, has_deadline := async_policy_next_deadline(&p)
	testing.expect(t, !has_deadline && deadline == 0)
	action, status = async_policy_advance(&p, 10)
	testing.expect(t, status == .Disabled && action.kind == .None)
	testing.expect(t, async_policy_test_mark_status(&p, 1, 1, 1, 0) == .Disabled)
	action, status = async_policy_on_event(
		&p,
		Async_Policy_Event{logical_id = 1, attempt = 1, transport_id = 1},
		0,
	)
	testing.expect(t, status == .Disabled && action.kind == .None)
	action, status = async_policy_cancel(&p, 1)
	testing.expect(t, status == .Disabled && action.kind == .None)
	action, status = async_policy_cancel_group(&p, 0)
	testing.expect(t, status == .Disabled && action.kind == .None)

	slots: [2]Async_Policy_Slot
	endpoints: [1]Async_Policy_Endpoint
	_, status = async_policy_init(nil, async_policy_test_options(endpoints[:]))
	testing.expect(t, status == .Disabled)
	_, status = async_policy_init(slots[:], {})
	testing.expect(t, status == .Disabled)

	_, status = async_policy_init(slots[:], async_policy_test_options(endpoints[:]))
	testing.expect(t, status == .Endpoint_Unavailable)
	endpoints[0] = Async_Policy_Endpoint{chain_id = 2, verified = true}
	_, status = async_policy_init(slots[:], async_policy_test_options(endpoints[:], chain_id = 1))
	testing.expect(t, status == .Endpoint_Unavailable)
	endpoints[0] = Async_Policy_Endpoint{chain_id = 1, verified = false}
	_, status = async_policy_init(slots[:], async_policy_test_options(endpoints[:]))
	testing.expect(t, status == .Endpoint_Unavailable)

	endpoints[0] = Async_Policy_Endpoint{chain_id = 1, verified = true}
	_, status = async_policy_init(slots[:], async_policy_test_options(endpoints[:], primary = 1))
	testing.expect(t, status == .Invalid)
	_, status = async_policy_init(slots[:], async_policy_test_options(endpoints[:], primary = -1))
	testing.expect(t, status == .Invalid)
	_, status = async_policy_init(
		slots[:],
		async_policy_test_options(endpoints[:], backoff_base = 10, backoff_cap = 5),
	)
	testing.expect(t, status == .Invalid)

	p, status = async_policy_init(
		slots[:],
		async_policy_test_options(endpoints[:], backoff_base = 10, backoff_cap = 10),
	)
	testing.expect(t, status == .Ok && async_policy_enabled(&p))
	_, has_deadline = async_policy_next_deadline(&p)
	testing.expect(t, !has_deadline)
}

@(test)
test_async_policy_allowlist_and_transient_errors :: proc(t: ^testing.T) {
	allowed := [?]string{
		"eth_chainId",
		"eth_getBalance",
		"eth_getTransactionCount",
		"eth_call",
		"eth_getLogs",
		"eth_getBlockByNumber",
		"net_version",
	}
	for method in allowed {
		testing.expect(t, async_policy_method_retryable(method))
	}
	denied := [?]string{
		"",
		"eth_sendRawTransaction",
		"eth_sendTransaction",
		"eth_signTransaction",
		"eth_subscribe",
		"eth_unsubscribe",
		"eth_newFilter",
		"eth_requestAccounts",
		"personal_sign",
		"wallet_switchEthereumChain",
		"eth_unknown",
		"ETH_GETBALANCE",
		" eth_getBalance",
	}
	for method in denied {
		testing.expect(t, !async_policy_method_retryable(method))
	}

	testing.expect(t, async_policy_error_is_transient(Transport_Error.Http_Failed))
	testing.expect(t, async_policy_error_is_transient(Transport_Error.Ws_Failed))
	testing.expect(t, !async_policy_error_is_transient(nil))
	non_transient := [?]Error{
		Transport_Error.Not_Configured,
		Transport_Error.Not_Found,
		Transport_Error.Custom_Failed,
		Transport_Error.Http_Status,
		Transport_Error.Response_Too_Large,
		Transport_Error.Unsupported_Transport,
		Transport_Error.Mock_Response_Invalid,
		Transport_Error.Subscription_Queue_Full,
		Transport_Error.Subscription_Not_Found,
		Decode_Error.Invalid_Json,
	}
	for err in non_transient {
		testing.expect(t, !async_policy_error_is_transient(err))
	}
	message, _ := strings.clone("server rejected")
	borrowed: Error = Rpc_Error{code = -32000, message = message}
	testing.expect(t, !async_policy_error_is_transient(borrowed))
	testing.expect_value(t, borrowed.(Rpc_Error).message, "server rejected")
	error_destroy(&borrowed)
}

@(test)
test_async_policy_backoff_saturation_and_jitter :: proc(t: ^testing.T) {
	testing.expect_value(t, async_policy_backoff_delay(0, 0, 100, 0, 1), u64(0))
	testing.expect_value(t, async_policy_backoff_delay(100, 50, 0, 0, 1), u64(50))
	testing.expect_value(t, async_policy_backoff_delay(100, 1000, 0, 0, 1), u64(100))
	testing.expect_value(t, async_policy_backoff_delay(100, 1000, 1, 0, 1), u64(200))
	testing.expect_value(t, async_policy_backoff_delay(100, 1000, 2, 0, 1), u64(400))
	testing.expect_value(t, async_policy_backoff_delay(100, 1000, 3, 0, 1), u64(800))
	testing.expect_value(t, async_policy_backoff_delay(100, 1000, 4, 0, 1), u64(1000))
	testing.expect_value(t, async_policy_backoff_delay(100, 1000, 1000, 0, 1), u64(1000))
	huge_base := u64(1) << 63
	testing.expect_value(
		t,
		async_policy_backoff_delay(huge_base, max(u64), 0, 0, 1),
		huge_base,
	)
	testing.expect_value(
		t,
		async_policy_backoff_delay(huge_base, max(u64), 1, 0, 1),
		max(u64),
	)
	testing.expect_value(
		t,
		async_policy_backoff_delay(max(u64), max(u64), 32, 0, 1),
		max(u64),
	)

	first := async_policy_backoff_delay(100, 1000, 2, 77, 999)
	second := async_policy_backoff_delay(100, 1000, 2, 77, 999)
	testing.expect_value(t, first, second)
	testing.expect(t, first >= 400 && first <= 1000)
	changed := false
	for seed in u64(1) ..< 9 {
		jittered := async_policy_backoff_delay(100, 1000, 2, seed, 999)
		testing.expect(t, jittered >= 400 && jittered <= 1000)
		if jittered != 400 {
			changed = true
		}
	}
	testing.expect(t, changed)
}

@(test)
test_async_policy_verified_same_chain_failover :: proc(t: ^testing.T) {
	action: Async_Policy_Action
	retry: Async_Policy_Action
	next_action: Async_Policy_Action
	terminal: Async_Policy_Action
	endpoints := [4]Async_Policy_Endpoint{
		{chain_id = 1, verified = true}, // 0: primary
		{chain_id = 2, verified = true}, // 1: wrong chain
		{chain_id = 1, verified = false}, // 2: unverified
		{chain_id = 1, verified = true}, // 3: eligible failover
	}
	slots: [2]Async_Policy_Slot
	p, status := async_policy_init(
		slots[:],
		async_policy_test_options(
			endpoints[:],
			backoff_base = 10,
			backoff_cap = 100,
		),
	)
	testing.expect(t, status == .Ok)

	action, status = async_policy_submit(
		&p,
		async_policy_test_request("eth_getBalance", group_id = 7, max_retries = 3),
		0,
	)
	testing.expect(t, status == .Ok && action.kind == .Start_Attempt)
	testing.expect_value(t, action.endpoint_index, 0)
	testing.expect_value(t, action.attempt, u64(1))
	testing.expect_value(t, action.group_id, u64(7))
	testing.expect_value(t, action.transport_id, u64(0))
	testing.expect(t, async_policy_test_mark_ok(&p, action.logical_id, 1, 1, 0))

	retry, status = async_policy_on_event(
		&p,
		Async_Policy_Event{
			logical_id   = action.logical_id,
			attempt      = 1,
			transport_id = 1,
			err          = Transport_Error.Http_Failed,
		},
		10,
	)
	testing.expect(t, status == .Ok && retry.kind == .Retry_Scheduled)
	testing.expect(t, retry.reason == .Transient_Failure)
	testing.expect_value(t, retry.attempt, u64(1))
	testing.expect_value(t, retry.retry_index, u32(1))
	testing.expect_value(t, retry.endpoint_index, 0)
	testing.expect_value(t, retry.transport_id, u64(1))
	testing.expect_value(t, retry.retry_at, u64(20))

	deadline, has_deadline := async_policy_next_deadline(&p)
	testing.expect(t, has_deadline && deadline == 20)
	next_action, status = async_policy_advance(&p, 19)
	testing.expect(t, status == .None && next_action.kind == .None)
	next_action, status = async_policy_advance(&p, 20)
	testing.expect(t, status == .Ok && next_action.kind == .Start_Attempt)
	testing.expect_value(t, next_action.attempt, u64(2))
	testing.expect_value(t, next_action.retry_index, u32(1))
	testing.expect_value(t, next_action.endpoint_index, 3)
	testing.expect(t, async_policy_test_mark_ok(&p, action.logical_id, 2, 1, 20))

	retry, status = async_policy_on_event(
		&p,
		Async_Policy_Event{
			logical_id   = action.logical_id,
			attempt      = 2,
			transport_id = 1,
			err          = Transport_Error.Ws_Failed,
		},
		20,
	)
	testing.expect(t, status == .Ok && retry.kind == .Retry_Scheduled)
	testing.expect_value(t, retry.retry_index, u32(2))
	testing.expect_value(t, retry.endpoint_index, 3)
	testing.expect_value(t, retry.retry_at, u64(40))
	next_action, status = async_policy_advance(&p, 40)
	testing.expect(t, status == .Ok && next_action.kind == .Start_Attempt)
	testing.expect_value(t, next_action.attempt, u64(3))
	testing.expect_value(t, next_action.endpoint_index, 0)
	testing.expect(t, async_policy_test_mark_ok(&p, action.logical_id, 3, 1, 40))
	terminal, status = async_policy_on_event(
		&p,
		Async_Policy_Event{logical_id = action.logical_id, attempt = 3, transport_id = 1},
		45,
	)
	testing.expect(t, status == .Ok && terminal.kind == .Terminal)
	testing.expect(t, terminal.reason == .Completed)
	testing.expect_value(t, terminal.retry_index, u32(2))
	_, has_deadline = async_policy_next_deadline(&p)
	testing.expect(t, !has_deadline)
}

@(test)
test_async_policy_success_exact_once_and_borrowed_error :: proc(t: ^testing.T) {
	start: Async_Policy_Action
	terminal: Async_Policy_Action
	second: Async_Policy_Action
	endpoints := [1]Async_Policy_Endpoint{{chain_id = 1, verified = true}}
	slots: [2]Async_Policy_Slot
	p, status := async_policy_init(slots[:], async_policy_test_options(endpoints[:]))
	testing.expect(t, status == .Ok)

	session, session_err := async_session_init(2)
	testing.expect(t, session_err == nil)
	defer async_session_destroy(&session)

	start, status = async_policy_submit(
		&p,
		async_policy_test_request("eth_getBalance", group_id = 5),
		0,
	)
	testing.expect(t, status == .Ok && start.kind == .Start_Attempt)
	transport_id, request, begin_err := async_begin(&session, "eth_getBalance", `["latest"]`)
	testing.expect(t, begin_err == nil && transport_id == 1)
	async_policy_test_delete_bytes(request)
	testing.expect(t, async_policy_test_mark_status(&p, start.logical_id, 2, transport_id, 0) == .Stale)
	testing.expect(t, async_policy_test_mark_status(&p, start.logical_id, 1, 0, 0) == .Invalid)
	testing.expect(t, async_policy_test_mark_ok(&p, start.logical_id, 1, transport_id, 0))
	testing.expect(t, async_policy_test_mark_status(&p, start.logical_id, 1, transport_id, 0) == .Stale)

	terminal, status = async_policy_on_event(
		&p,
		Async_Policy_Event{logical_id = start.logical_id, attempt = 1, transport_id = transport_id},
		25,
	)
	testing.expect(t, status == .Ok && terminal.kind == .Terminal)
	testing.expect(t, terminal.reason == .Completed && terminal.group_id == 5)
	testing.expect_value(t, terminal.attempt, u64(1))
	testing.expect_value(t, terminal.transport_id, u64(1))
	raw, complete_err := async_complete(
		&session,
		transport_id,
		`{"jsonrpc":"2.0","id":1,"result":"0x2a"}`,
	)
	testing.expect(t, complete_err == nil)
	async_policy_test_delete_string(raw)
	_, has_deadline := async_policy_next_deadline(&p)
	testing.expect(t, !has_deadline)

	duplicate, dup_status := async_policy_on_event(
		&p,
		Async_Policy_Event{logical_id = start.logical_id, attempt = 1, transport_id = transport_id},
		30,
	)
	testing.expect(t, dup_status == .Stale && duplicate.kind == .None)

	// Borrowed non-transient Rpc_Error ends the attempt once; policy never
	// mutates or destroys the host-owned error payload.
	second, status = async_policy_submit(&p, async_policy_test_request("eth_chainId"), 40)
	testing.expect(t, status == .Ok)
	id2, request2, err2 := async_begin(&session, "eth_chainId", "[]")
	testing.expect(t, err2 == nil)
	async_policy_test_delete_bytes(request2)
	testing.expect(t, async_policy_test_mark_ok(&p, second.logical_id, 1, id2, 40))
	message, _ := strings.clone("boom")
	host_err: Error = Rpc_Error{code = -32000, message = message}
	failed_action, failed_status := async_policy_on_event(
		&p,
		Async_Policy_Event{
			logical_id   = second.logical_id,
			attempt      = 1,
			transport_id = id2,
			err          = host_err,
		},
		50,
	)
	testing.expect(t, failed_status == .Ok && failed_action.kind == .Terminal)
	testing.expect(t, failed_action.reason == .Failed)
	testing.expect_value(t, host_err.(Rpc_Error).message, "boom")
	data, data_err := async_complete(&session, id2, `{"jsonrpc":"2.0","id":2,"result":"0x1"}`)
	testing.expect(t, data_err == nil)
	async_policy_test_delete_string(data)
	error_destroy(&host_err)
}

@(test)
test_async_policy_non_read_methods_never_retry_or_failover :: proc(t: ^testing.T) {
	endpoints := [2]Async_Policy_Endpoint{
		{chain_id = 1, verified = true},
		{chain_id = 1, verified = true},
	}
	slots: [2]Async_Policy_Slot
	p, status := async_policy_init(
		slots[:],
		async_policy_test_options(endpoints[:], backoff_base = 10, backoff_cap = 100),
	)
	testing.expect(t, status == .Ok)
	methods := [4]string{
		"eth_sendRawTransaction",
		"eth_subscribe",
		"eth_requestAccounts",
		"eth_unknown",
	}
	session, serr := async_session_init(4)
	testing.expect(t, serr == nil)
	defer async_session_destroy(&session)

	for method in methods {
		start, sub_status := async_policy_submit(
			&p,
			async_policy_test_request(method, max_retries = 3, attempt_timeout = 100),
			0,
		)
		testing.expect(t, sub_status == .Ok && start.kind == .Start_Attempt)
		testing.expect_value(t, start.endpoint_index, 0)
		id, req, berr := async_begin(&session, method, "[]")
		testing.expect(t, berr == nil)
		async_policy_test_delete_bytes(req)
		testing.expect(t, async_policy_test_mark_ok(&p, start.logical_id, 1, id, 0))
		failed, fail_status := async_policy_on_event(
			&p,
			Async_Policy_Event{
				logical_id   = start.logical_id,
				attempt      = 1,
				transport_id = id,
				err          = Transport_Error.Http_Failed,
			},
			10,
		)
		testing.expect(t, fail_status == .Ok && failed.kind == .Terminal)
		testing.expect(t, failed.reason == .Failed)
		testing.expect_value(t, failed.endpoint_index, 0)
		_, has_deadline := async_policy_next_deadline(&p)
		testing.expect(t, !has_deadline)
		testing.expect(t, async_fail(&session, id, Transport_Error.Http_Failed) == Transport_Error.Http_Failed)
	}

	// A non-read attempt timeout ends directly without scheduling failover.
	start, sub_status := async_policy_submit(
		&p,
		async_policy_test_request("eth_subscribe", max_retries = 2, attempt_timeout = 50),
		100,
	)
	testing.expect(t, sub_status == .Ok)
	id, req, berr := async_begin(&session, "eth_subscribe", "[]")
	testing.expect(t, berr == nil)
	async_policy_test_delete_bytes(req)
	testing.expect(t, async_policy_test_mark_ok(&p, start.logical_id, 1, id, 100))
	terminal, adv_status := async_policy_advance(&p, 150)
	testing.expect(t, adv_status == .Ok && terminal.kind == .Terminal)
	testing.expect(t, terminal.reason == .Attempt_Timeout)
	testing.expect_value(t, terminal.endpoint_index, 0)
	testing.expect(t, async_cancel(&session, id))
}
