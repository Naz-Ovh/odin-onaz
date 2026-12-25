#+build js
package main

import browser "onaz:chain/evm/rpc/browser"
import client "onaz:chain/evm/client"
import rpc "onaz:chain/evm/rpc"

Adapter_Context :: struct {
	sel: i32,
}

Request_Kind :: enum u8 {
	Discovery,
	Estimate_V07,
	Estimate_V08,
	Estimate_7702,
	Send_V07,
	Send_V08,
	Send_7702,
	Tracker_Poll,
}

Pending_Entry :: struct {
	active: bool,
	sel:    i32,
	id:     u64,
	tag:    i32,
	kind:   Request_Kind,
}

@(private, require_results)
bt_pending_find :: proc(s: ^Test_State, sel: i32, id: u64) -> (int, bool) {
	for i in 0 ..< len(s.pending) {
		e := s.pending[i]
		if e.active && e.sel == sel && e.id == id {
			return i, true
		}
	}
	return 0, false
}

@(private)
bt_pending_remove_at :: proc(s: ^Test_State, idx: int) {
	s.pending[idx] = {}
}

@(private)
bt_pending_remove :: proc(s: ^Test_State, sel: i32, id: u64) {
	idx, found := bt_pending_find(s, sel, id)
	if found {
		bt_pending_remove_at(s, idx)
	}
}

@(private, require_results)
bt_pending_add :: proc(s: ^Test_State, sel: i32, id: u64, tag: i32, kind: Request_Kind) -> bool {
	for i in 0 ..< len(s.pending) {
		if !s.pending[i].active {
			s.pending[i] = Pending_Entry{
				active = true,
				sel    = sel,
				id     = id,
				tag    = tag,
				kind   = kind,
			}
			return true
		}
	}
	s.stray_events += 1
	return false
}

@(private, require_results)
bt_estimate_query :: proc(s: ^Test_State, kind: Request_Kind) -> ^client.Bundler_Estimate_Query {
	switch kind {
	case .Estimate_V07:
		return &s.q_est_v07
	case .Estimate_V08:
		return &s.q_est_v08
	case .Estimate_7702:
		return &s.q_est_7702
	case .Discovery, .Send_V07, .Send_V08, .Send_7702, .Tracker_Poll:
	}
	return nil
}

@(private, require_results)
bt_send_query :: proc(s: ^Test_State, kind: Request_Kind) -> ^client.Bundler_Send_Query {
	switch kind {
	case .Send_V07:
		return &s.q_send_v07
	case .Send_V08:
		return &s.q_send_v08
	case .Send_7702:
		return &s.q_send_7702
	case .Discovery, .Estimate_V07, .Estimate_V08, .Estimate_7702, .Tracker_Poll:
	}
	return nil
}

@(private, require_results)
bt_adapter_begin_builder :: proc(
	s: ^Test_State,
	sel: i32,
	method: string,
	user: rawptr,
	build: rpc.Async_Params_Builder,
) -> (u64, rpc.Error) {
	switch sel {
	case SEL_FETCH:
		if s.has_fetch {
			return browser.fetch_adapter_begin_builder(&s.fetch, method, user, build)
		}
	case SEL_PROVIDER:
		if s.has_provider {
			return browser.provider_adapter_begin_builder(&s.provider, method, user, build)
		}
	case SEL_TRACKER_FETCH:
		if s.has_tracker_fetch {
			return browser.fetch_adapter_begin_builder(&s.tracker_fetch, method, user, build)
		}
	case SEL_TRACKER_PROVIDER:
		if s.has_tracker_prov {
			return browser.provider_adapter_begin_builder(&s.tracker_provider, method, user, build)
		}
	case SEL_SMALL_FETCH:
		if s.has_small_fetch {
			return browser.fetch_adapter_begin_builder(&s.small_fetch, method, user, build)
		}
	case SEL_POLICY_FETCH:
		if s.has_policy_fetch {
			return browser.fetch_adapter_begin_builder(&s.policy_fetch, method, user, build)
		}
	}
	return 0, rpc.Transport_Error.Not_Configured
}

@(private, require_results)
bt_adapter_cancel_raw :: proc(s: ^Test_State, sel: i32, id: u64) -> bool {
	switch sel {
	case SEL_FETCH:
		if s.has_fetch {
			return browser.fetch_adapter_cancel(&s.fetch, id)
		}
	case SEL_PROVIDER:
		if s.has_provider {
			return browser.provider_adapter_cancel(&s.provider, id)
		}
	case SEL_TRACKER_FETCH:
		if s.has_tracker_fetch {
			return browser.fetch_adapter_cancel(&s.tracker_fetch, id)
		}
	case SEL_TRACKER_PROVIDER:
		if s.has_tracker_prov {
			return browser.provider_adapter_cancel(&s.tracker_provider, id)
		}
	case SEL_SMALL_FETCH:
		if s.has_small_fetch {
			return browser.fetch_adapter_cancel(&s.small_fetch, id)
		}
	case SEL_POLICY_FETCH:
		if s.has_policy_fetch {
			return browser.fetch_adapter_cancel(&s.policy_fetch, id)
		}
	}
	return false
}

// bt_begin starts one discovery, estimate or send request through the chosen
// browser adapter and returns its transport id (0 on failure).
@(export, link_name="bt_begin")
bt_begin :: proc(sel: i32, kind: i32, tag: i32) -> i32 {
	s := &test_state
	bt_clear_error(s)
	if sel < 0 || sel >= ADAPTER_COUNT || kind < 0 || kind > i32(Request_Kind.Tracker_Poll) {
		return 0
	}
	entry_kind := Request_Kind(kind)
	if entry_kind == .Tracker_Poll {
		return 0
	}
	id: u64
	derr: rpc.Error
	switch entry_kind {
	case .Discovery:
		req := client.async_bundler_supported_entry_points_request(&s.q_discovery)
		id, derr = bt_adapter_begin_builder(s, sel, req.method, req.user, req.build)
	case .Estimate_V07, .Estimate_V08, .Estimate_7702:
		q := bt_estimate_query(s, entry_kind)
		req, berr := client.async_bundler_estimate_user_operation_gas_request(q, s.alloc)
		if berr != nil {
			bt_record_bundler_error(s, berr)
			return 0
		}
		id, derr = bt_adapter_begin_builder(s, sel, req.method, req.user, req.build)
		client.async_bundler_request_destroy(&req)
	case .Send_V07, .Send_V08, .Send_7702:
		q := bt_send_query(s, entry_kind)
		req, berr := client.async_bundler_send_user_operation_request(q, s.alloc)
		if berr != nil {
			bt_record_bundler_error(s, berr)
			return 0
		}
		id, derr = bt_adapter_begin_builder(s, sel, req.method, req.user, req.build)
		client.async_bundler_request_destroy(&req)
	case .Tracker_Poll:
		return 0
	}
	if derr != nil {
		bt_record_client_error(s, bt_own_client_from_rpc(derr))
		return 0
	}
	if id == 0 || id > u64(max(i32)) {
		return 0
	}
	if !bt_pending_add(s, sel, id, tag, entry_kind) {
		_ = bt_adapter_cancel_raw(s, sel, id)
		return 0
	}
	return i32(id)
}

@(private)
bt_emit_adapter_result :: proc(s: ^Test_State, entry: Pending_Entry, event: browser.Adapter_Event) {
	switch entry.kind {
	case .Discovery:
		if event.err != nil {
			err := client.bundler_supported_entry_points_error_clone(event.err, s.alloc)
			bt_record_client_error(s, err)
			bt_event(EVENT_DISCOVERY, entry.tag, 1, s.last_error.kind, s.last_error.variant)
			return
		}
		res, err := client.bundler_supported_entry_points_result(event.result, s.alloc)
		if err != nil {
			bt_record_client_error(s, err)
			bt_event(EVENT_DISCOVERY, entry.tag, 1, s.last_error.kind, s.last_error.variant)
			return
		}
		if s.discovery_has {
			client.bundler_discovery_result_destroy(&s.discovery, s.alloc)
		}
		s.discovery = res
		s.discovery_has = true
		bt_event(EVENT_DISCOVERY, entry.tag, 0, i32(len(res.entry_points)), 0)

	case .Estimate_V07, .Estimate_V08, .Estimate_7702:
		q := bt_estimate_query(s, entry.kind)
		if event.err != nil {
			err := client.bundler_estimate_user_operation_gas_error_clone(event.err, s.alloc)
			bt_record_bundler_error(s, err)
			bt_event(EVENT_ESTIMATE, entry.tag, 1, s.last_error.kind, s.last_error.variant)
			return
		}
		res, err := client.bundler_estimate_user_operation_gas_checked_result(
			event.result, q, s.alloc,
		)
		if err != nil {
			bt_record_bundler_error(s, err)
			bt_event(EVENT_ESTIMATE, entry.tag, 1, s.last_error.kind, s.last_error.variant)
			return
		}
		s.estimate_result = res
		s.estimate_has = true
		bt_event(EVENT_ESTIMATE, entry.tag, 0, 0, 0)

	case .Send_V07, .Send_V08, .Send_7702:
		q := bt_send_query(s, entry.kind)
		if event.err != nil {
			outcome := client.bundler_send_user_operation_outcome_for_error(event.err)
			err := client.bundler_send_user_operation_error_clone(event.err, s.alloc)
			bt_record_bundler_error(s, err)
			expected, herr := client.user_operation_hash(q.op)
			s.send_result = client.Bundler_Send_Result{outcome = outcome}
			if herr == .None {
				s.send_result.user_op_hash = expected
			}
			s.send_has = true
			bt_event(EVENT_SEND, entry.tag, i32(outcome), 1, s.last_error.kind)
			return
		}
		res, err := client.bundler_send_user_operation_result(event.result, q, s.alloc)
		s.send_result = res
		s.send_has = true
		if err != nil {
			bt_record_bundler_error(s, err)
			bt_event(EVENT_SEND, entry.tag, i32(res.outcome), 1, s.last_error.kind)
			return
		}
		bt_event(EVENT_SEND, entry.tag, i32(res.outcome), 0, 0)

	case .Tracker_Poll:
	}
}

@(private)
bt_adapter_event :: proc(user: rawptr, event: browser.Adapter_Event) {
	ctx := (^Adapter_Context)(user)
	if ctx == nil {
		return
	}
	s := &test_state
	sel := ctx.sel
	idx, found := bt_pending_find(s, sel, event.id)
	if !found {
		s.stray_events += 1
		return
	}
	entry := s.pending[idx]
	bt_pending_remove_at(s, idx)
	if entry.kind == .Tracker_Poll {
		bt_tracker_on_event(s, sel, entry.tag, event)
		return
	}
	bt_clear_error(s)
	bt_emit_adapter_result(s, entry, event)
}

@(export, link_name="bt_cancel")
bt_cancel :: proc(sel: i32, id: u64) -> i32 {
	s := &test_state
	if sel < 0 || sel >= ADAPTER_COUNT {
		return 0
	}
	ok := bt_adapter_cancel_raw(s, sel, id)
	if ok {
		bt_pending_remove(s, sel, id)
	}
	return 1 if ok else 0
}

@(export, link_name="bt_pending")
bt_pending :: proc(sel: i32) -> i32 {
	s := &test_state
	switch sel {
	case SEL_FETCH:
		if s.has_fetch {
			return i32(browser.fetch_adapter_pending(&s.fetch))
		}
	case SEL_PROVIDER:
		if s.has_provider {
			return i32(browser.provider_adapter_pending(&s.provider))
		}
	case SEL_TRACKER_FETCH:
		if s.has_tracker_fetch {
			return i32(browser.fetch_adapter_pending(&s.tracker_fetch))
		}
	case SEL_TRACKER_PROVIDER:
		if s.has_tracker_prov {
			return i32(browser.provider_adapter_pending(&s.tracker_provider))
		}
	case SEL_SMALL_FETCH:
		if s.has_small_fetch {
			return i32(browser.fetch_adapter_pending(&s.small_fetch))
		}
	case SEL_POLICY_FETCH:
		if s.has_policy_fetch {
			return i32(browser.fetch_adapter_pending(&s.policy_fetch))
		}
	}
	return 0
}
