package client

import "base:runtime"
import "core:mem"
import "core:strings"
import "core:testing"
import rpc "onaz:chain/evm/rpc"
import signer "onaz:chain/evm/signer"
import types "onaz:chain/evm/types"

@(private)
Fuzz_Method :: enum u8 { Personal, Eth_Sign, Typed, Passthrough, Send_Tx, Switch }

@(private)
Fuzz_Phase :: enum u8 { Sending, Awaiting_Reply, Awaiting_Approval, Prepare }

@(private)
Fuzz_Model :: struct {
	used:      bool,
	id:        Async_Wallet_Request_Id,
	origin:    int,
	method:    Fuzz_Method,
	approved:  bool,
	phase:     Fuzz_Phase,
	action:    Async_Wallet_Action,
	host_id:   u64,
	raw_begun: bool,
	raw_count: int,
}

@(private)
Fuzz_Env :: struct {
	c:          Client,
	perms:      Origin_Permissions,
	caller_a:   Wallet_Caller,
	caller_b:   Wallet_Caller,
	table:      Async_Wallet_Request_Table,
	has_table:  bool,
	has_client: bool,
	has_perms:  bool,
	recovery_required: bool,
	fail:       R3_Fail_Alloc_State,
	alloc:      runtime.Allocator,
	session:    rpc.Async_Session,
	has_session: bool,
	chain:      u64,
	switch_calls: int,
	models:     [8]Fuzz_Model,
	rng:        u64,
	steps:      int,
	fail_line:  int,
	fail_step:  int,
	switches:   int,
	raw_sends:  int,
	approvals:  int,
	locks:      int,
	stale:      int,
	wrong_tok:  int,
	ooms:       int,
	fail_kind:  int,
	fail_method: int,
	began_tx:   int,
	began_sw:   int,
	raw_acts:   int,
}

@(private)
fuzz_rand :: proc(e: ^Fuzz_Env) -> u64 {
	x := e.rng
	x = x ~ (x << 13)
	x = x ~ (x >> 7)
	x = x ~ (x << 17)
	e.rng = x
	return x
}

@(private)
fuzz_find :: proc(e: ^Fuzz_Env, id: Async_Wallet_Request_Id) -> ^Fuzz_Model {
	for &m in e.models {
		if m.used && m.id == id { return &m }
	}
	return nil
}

@(private)
fuzz_active_count :: proc(e: ^Fuzz_Env) -> int {
	n := 0
	for m in e.models { if m.used { n += 1 } }
	return n
}



@(private)
fuzz_free_client_error :: proc(e: ^Fuzz_Env, err: Error) {
	if err == nil { return }
	v := err
	error_destroy(&v, e.alloc)
}

@(private)
fuzz_remove_model :: proc(e: ^Fuzz_Env, m: ^Fuzz_Model, terminal: Async_Wallet_Action, err: Error) {
	if m.raw_begun {
		ok := (terminal.kind == .Done && len(terminal.result) > 0) ||
			(terminal.kind == .Unknown && terminal.tx_hash != (types.Hash{}))
		if !ok {
			e.fail_kind = int(terminal.kind)
			e.fail_method = int(m.method)
		}
		fuzz_expect(e, ok)
	}
	if m.method == .Personal || m.method == .Eth_Sign || m.method == .Typed ||
		m.method == .Send_Tx {
		if terminal.kind == .Done || terminal.kind == .Unknown {
			fuzz_expect(e, m.approved)
		}
	}
	if m.host_id != 0 && e.has_session {
		_ = rpc.async_cancel(&e.session, m.host_id)
	}
	m^ = {}
}


@(private)
fuzz_begin :: proc(e: ^Fuzz_Env) -> bool {
	if fuzz_active_count(e) >= 5 { return false }
	method_pick := int(fuzz_rand(e) % 6)
	origin_idx := int(fuzz_rand(e) % 2)
	caller := e.caller_a if origin_idx == 0 else e.caller_b
	params: string
	method: string
	kind: Fuzz_Method
	switch method_pick {
	case 0:
		method = "personal_sign"; kind = .Personal
		params = `["0x68656c6c6f","` + ANVIL0_HEX + `"]`
	case 1:
		method = "eth_sign"; kind = .Eth_Sign
		params = `["` + ANVIL0_HEX + `","0x1111111111111111111111111111111111111111111111111111111111111111"]`
	case 2:
		method = "eth_signTypedData_v4"; kind = .Typed
		params = fuzz_typed_params(e.alloc)
	case 3:
		method = "eth_getBalance"; kind = .Passthrough
		params = `["` + ANVIL0_HEX + `","latest"]`
	case 4:
		method = "eth_sendTransaction"; kind = .Send_Tx
		params = `[{"to":"` + ANVIL1_HEX + `","value":"0x1"}]`
	case 5:
		method = "wallet_switchEthereumChain"; kind = .Switch
		if (fuzz_rand(e) & 1) == 0 {
			params = `[{"chainId":"0x1"}]`
		} else {
			params = `[{"chainId":"0x89"}]`
		}
	}
	id, act, err := async_wallet_table_begin(&e.c, &e.table, caller, method, params, e.alloc)
	if kind == .Typed {
		// params is owned from make_typed_params
		delete(params, e.alloc)
	}
	if err != nil {
		fuzz_free_client_error(e, err)
		return true
	}
	if id == 0 {
		if act.kind == .Done { delete(act.result, e.alloc) }
		return true
	}
	slot_idx := -1
	for &m, i in e.models { if !m.used { slot_idx = i; break } }
	if slot_idx < 0 {
		fuzz_expect(e, false)
		return false
	}
	if kind == .Send_Tx { e.began_tx += 1 }
	if kind == .Switch { e.began_sw += 1 }
	m := &e.models[slot_idx]
	m^ = Fuzz_Model{used = true, id = id, origin = origin_idx, method = kind, action = act}
	switch act.kind {
	case .Send: m.phase = .Sending
	case .Approve: m.phase = .Awaiting_Approval
	case .Prepare: m.phase = .Prepare
	case .None, .Done, .Cancelled, .Unknown:
		fuzz_expect(e, false)
	}
	return true
}

@(private)
fuzz_handle_action :: proc(e: ^Fuzz_Env, m: ^Fuzz_Model, act: Async_Wallet_Action, err: Error) {
	if m.host_id != 0 {
		_ = rpc.async_cancel(&e.session, m.host_id)
		m.host_id = 0
	}
	if err != nil && act.kind == .Unknown {
		fuzz_expect(e, m.raw_begun && act.tx_hash != (types.Hash{}))
		fuzz_free_client_error(e, err)
		fuzz_remove_model(e, m, act, nil)
		return
	}
	if err != nil {
		fuzz_free_client_error(e, err)
		_, _, exists := async_wallet_table_handle_slot(&e.table, m.id)
		if !exists {
			fuzz_remove_model(e, m, act, err)
		}
		return
	}
	switch act.kind {
	case .None:
		_, _, exists := async_wallet_table_handle_slot(&e.table, m.id)
		if !exists {
			fuzz_remove_model(e, m, act, nil)
		}
	case .Send:
		m.action = act
		m.phase = .Sending
		m.host_id = 0
		if act.method == "eth_sendRawTransaction" {
			e.raw_acts += 1
			fuzz_expect(e, m.approved)
		}
	case .Approve:
		m.action = act
		m.phase = .Awaiting_Approval
	case .Prepare:
		m.action = act
		m.phase = .Prepare
	case .Done:
		fuzz_expect(e, m.approved || (m.method != .Personal && m.method != .Eth_Sign && m.method != .Typed && m.method != .Send_Tx))
		if m.method == .Switch { e.switches += 1 }
		delete(act.result, e.alloc)
		fuzz_remove_model(e, m, act, nil)
	case .Cancelled:
		fuzz_remove_model(e, m, act, nil)
	case .Unknown:
		fuzz_expect(e, m.raw_begun && act.tx_hash != (types.Hash{}))
		fuzz_remove_model(e, m, act, nil)
	}
}

@(private)
fuzz_reply_for :: proc(e: ^Fuzz_Env, m: ^Fuzz_Model) -> (string, rpc.Error) {
	if int(fuzz_rand(e) % 24) == 0 {
		return "", rpc.Rpc_Error{code = -32000, message = "fuzz error"}
	}
	switch m.action.method {
	case "eth_chainId":
		if int(fuzz_rand(e) % 8) == 0 {
			return `"0x89"` if e.chain == 1 else `"0x1"`, nil
		}
		return `"0x89"` if e.chain == 0x89 else `"0x1"`, nil
	case "eth_feeHistory":
		return `{"oldestBlock":"0x1","baseFeePerGas":["0x64","0x64"],"gasUsedRatio":[0.5]}`, nil
	case "eth_getTransactionCount":
		return `"0x2"`, nil
	case "eth_estimateGas":
		return `"0x5208"`, nil
	case "eth_maxPriorityFeePerGas":
		return `"0x2"`, nil
	case "eth_gasPrice":
		return `"0x1"`, nil
	case "eth_sendRawTransaction":
		return `"0x` + `abababababababababababababababababababababababababababababababab` + `"`, nil
	}
	return `"0x1"`, nil
}

@(private)
fuzz_step_model :: proc(e: ^Fuzz_Env, m: ^Fuzz_Model) {
	switch m.phase {
	case .Sending:
		if int(fuzz_rand(e) % 10) == 0 {
			// Begin failure: raw not begun -> normal failure.
			act, err := async_wallet_table_on_send_failed(&e.c, &e.table, m.id, m.action, rpc.Transport_Error.Custom_Failed)
			fuzz_handle_action(e, m, act, err)
			return
		}
		rid, body, berr := async_wallet_table_begin_rpc(&e.c, &e.table, m.id, m.action, &e.session, e.alloc)
		if len(body) > 0 { delete(body, e.alloc) }
		if berr != nil {
			fuzz_free_client_error(e, berr)
			act, err := async_wallet_table_on_send_failed(&e.c, &e.table, m.id, m.action, rpc.Transport_Error.Custom_Failed)
			fuzz_handle_action(e, m, act, err)
			return
		}
		if serr := async_wallet_table_on_sent(&e.table, m.id, m.action, rid); serr != nil {
			fuzz_free_client_error(e, serr)
			return
		}
		m.host_id = rid
		m.phase = .Awaiting_Reply
		if m.action.method == "eth_sendRawTransaction" {
			m.raw_begun = true
			m.raw_count += 1
			e.raw_sends += 1
			fuzz_expect(e, m.raw_count <= 1 && m.approved)
		}
	case .Awaiting_Reply:
		if int(fuzz_rand(e) % 12) == 0 {
			// Stale / duplicate reply must be ignored.
			stale := m.host_id + 1000
			e.stale += 1
			act, err := async_wallet_table_on_reply(&e.c, &e.table, m.id, Async_Wallet_Reply{request_id = stale})
			fuzz_expect(e, act.kind == .None && err == nil)
			return
		}
		res, rerr := fuzz_reply_for(e, m)
		act, err := async_wallet_table_on_reply(&e.c, &e.table, m.id, Async_Wallet_Reply{
			request_id = m.host_id, result = res, err = rerr,
		})
		fuzz_handle_action(e, m, act, err)
	case .Awaiting_Approval:
		choice := int(fuzz_rand(e) % 10)
		if choice == 0 {
			e.wrong_tok += 1
			// Wrong token must not change state.
			act, err := async_wallet_table_approve(&e.c, &e.table, m.id, m.action.approval_token + 77, true)
			fuzz_expect(e, act.kind == .None && err != nil)
			fuzz_free_client_error(e, err)
			return
		}
		if choice == 1 {
			act, err := async_wallet_table_cancel(&e.table, m.id)
			fuzz_handle_action(e, m, act, err)
			return
		}
		approved := choice >= 3
		if approved {
			m.approved = true
			e.approvals += 1
		}
		act, err := async_wallet_table_approve(&e.c, &e.table, m.id, m.action.approval_token, approved)
		fuzz_handle_action(e, m, act, err)
	case .Prepare:
		// Non-recovery fuzz never reaches Prepare; cancel it.
		act, err := async_wallet_table_cancel(&e.table, m.id)
		fuzz_handle_action(e, m, act, err)
	}
}

@(private)
fuzz_fail :: proc(e: ^Fuzz_Env, origin_filter: int) {
	if fuzz_active_count(e) == 0 { return }
	outcomes: [8]Async_Wallet_Request_Outcome
	n := int(fuzz_rand(e) % 5)
	if origin_filter < 0 {
		e.locks += 1
		n = async_wallet_table_fail_all(&e.table, outcomes[:n])
	} else {
		origin := ORIGIN_A if origin_filter == 0 else ORIGIN_B
		n = async_wallet_table_fail_origin(&e.table, origin, outcomes[:n])
	}
	for i in 0 ..< n {
		out := outcomes[i]
		fuzz_expect(e, out.id != 0)
		m := fuzz_find(e, out.id)
		fuzz_expect(e, m != nil)
		if m == nil { continue }
		if m.raw_begun {
			fuzz_expect(e, out.kind == .Unknown && out.tx_hash != (types.Hash{}))
		} else {
			fuzz_expect(e, out.kind == .Cancelled)
		}
		fuzz_remove_model(e, m, Async_Wallet_Action{
			kind = out.kind == .Unknown ? .Unknown : .Cancelled,
			tx_hash = out.tx_hash,
		}, nil)
	}
}

@(private)
fuzz_cleanup_all :: proc(e: ^Fuzz_Env) {
	outcomes: [8]Async_Wallet_Request_Outcome
	for fuzz_active_count(e) > 0 {
		n := async_wallet_table_fail_all(&e.table, outcomes[:])
		fuzz_expect(e, n > 0)
		if n == 0 { break }
		for i in 0 ..< n {
			m := fuzz_find(e, outcomes[i].id)
			if m != nil {
				fuzz_remove_model(e, m, Async_Wallet_Action{
					kind = .Unknown if outcomes[i].kind == .Unknown else .Cancelled,
					tx_hash = outcomes[i].tx_hash,
				}, nil)
			}
		}
	}
}

@(test)
test_r3_randomized_state_machine_200k :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	e: Fuzz_Env
	e.alloc = ta
	e.rng = 0x9e3779b97f4a7c15
	local, lerr := signer.from_hex(ANVIL0_KEY)
	testing.expect_value(t, lerr, signer.Error.None)
	sg: signer.Signer = local
	e.c = client_init(rpc.client_init(rpc.Mock_Transport{}), sg, ta)
	e.has_client = true
	e.perms = origin_permissions_init(ta)
	e.has_perms = true
	testing.expect(t, origin_permissions_grant(&e.perms, ORIGIN_A, must_addr(ANVIL0_HEX)) == nil)
	testing.expect(t, origin_permissions_grant(&e.perms, ORIGIN_B, must_addr(ANVIL0_HEX)) == nil)
	e.caller_a = Wallet_Caller{origin = ORIGIN_A, permissions = &e.perms}
	e.caller_b = Wallet_Caller{origin = ORIGIN_B, permissions = &e.perms}
	e.c.allow_eth_sign = true
	e.c.switch_chain_enabled = true
	client_set_switch_chain_provider(&e.c, &e, fuzz_provider)
	e.fail = R3_Fail_Alloc_State{backing = ta}
	e.alloc = r3_fail_allocator(&e.fail)
	testing.expect(t, async_wallet_table_init(&e.table, 6, e.alloc) == nil)
	e.has_table = true
	sess, serr := rpc.async_session_init(16, ta)
	testing.expect(t, serr == nil)
	e.session = sess
	e.has_session = true
	base_live := track.current_memory_allocated

	for _ in 0 ..< 200000 {
		e.steps += 1
		if e.steps < 0 { break }
		// Random allocation failure injection on 1/40 steps.
		if int(fuzz_rand(&e) % 40) == 0 {
			e.ooms += 1
			e.fail.fail_next = true
			e.fail.exact = 0
			e.fail.min_size = 0
			e.fail.skip = int(fuzz_rand(&e) % 3)
		}
		op := int(fuzz_rand(&e) % 20)
		if op < 4 {
			_ = fuzz_begin(&e)
		} else if op == 4 {
			fuzz_fail(&e, -1)
		} else if op == 5 {
			fuzz_fail(&e, int(fuzz_rand(&e) % 2))
		} else {
			active_idxs := [8]int{0, 0, 0, 0, 0, 0, 0, 0}
			ac := 0
			for m, idx in e.models {
				if m.used { active_idxs[ac] = idx; ac += 1 }
			}
			if ac == 0 {
				_ = fuzz_begin(&e)
			} else {
				m := &e.models[active_idxs[int(fuzz_rand(&e) % u64(ac))]]
				fuzz_step_model(&e, m)
			}
		}
		e.fail.fail_next = false
		e.fail.skip = 0
		testing.expect(t, len(track.bad_free_array) == 0)
		fuzz_expect(&e, track.current_memory_allocated >= 0)
		if fuzz_active_count(&e) == 0 {
			testing.expect(t, track.current_memory_allocated == base_live)
		}
		if e.steps < 0 { break }
	}
	fuzz_cleanup_all(&e)
	testing.expect(t, fuzz_active_count(&e) == 0)
	e.fail.fail_next = false
	if e.has_table {
		outcomes: [8]Async_Wallet_Request_Outcome
		n := async_wallet_table_destroy(&e.table, outcomes[:])
		testing.expect(t, n == 0)
		e.has_table = false
	}
	if e.has_session {
		rpc.async_session_destroy(&e.session)
		e.has_session = false
	}
	if e.has_perms { origin_permissions_destroy(&e.perms); e.has_perms = false }
	if e.has_client { client_destroy(&e.c); e.has_client = false }
	testing.expect_value(t, e.fail_line, 0)
	testing.expect_value(t, e.fail_step, 0)
	testing.expectf(t, e.switches > 0 && e.raw_sends > 0 && e.approvals > 0 && e.locks > 0,
		"coverage switches=%d raw=%d approvals=%d locks=%d began_tx=%d began_sw=%d raw_acts=%d",
		e.switches, e.raw_sends, e.approvals, e.locks, e.began_tx, e.began_sw, e.raw_acts)
	testing.expectf(t, e.stale > 0 && e.wrong_tok > 0 && e.ooms > 0,
		"coverage stale=%d wrong=%d ooms=%d", e.stale, e.wrong_tok, e.ooms)
	testing.expect(t, e.steps > 0)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
}

@(test)
test_r3_async_precedence_refuses_before_large_parse :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	defer aw_expect_clean(t, &track)
	c := r3_make_client(t, ta)
	defer client_destroy(&c)
	perms := origin_permissions_init(ta)
	defer origin_permissions_destroy(&perms)
	caller := Wallet_Caller{origin = ORIGIN_B, permissions = &perms}
	st: Async_Wallet_State
	defer async_wallet_destroy(&st)

	check_err := proc(t: ^testing.T, err: Error, code: i64) {
		aw_expect_code(t, err, code)
	}
	_, e1 := async_wallet_start(&c, &st, caller, "personal_sign", `["0xzz","` + ANVIL0_HEX + `"]`, ta)
	check_err(t, e1, EIP1193_UNAUTHORIZED)
	_, e2 := async_wallet_start(&c, &st, caller, "eth_sign", `["` + ANVIL0_HEX + `","0xzz"]`, ta)
	check_err(t, e2, 4200) // eth_sign disabled default, like sync router
	c.allow_eth_sign = true
	_, e3 := async_wallet_start(&c, &st, caller, "eth_sign", `["` + ANVIL0_HEX + `","0xzz"]`, ta)
	check_err(t, e3, EIP1193_UNAUTHORIZED)
	_, e4 := async_wallet_start(&c, &st, caller, "eth_signTypedData_v4", `["` + ANVIL0_HEX + `","not-json"]`, ta)
	check_err(t, e4, EIP1193_UNAUTHORIZED)
	_, e5 := async_wallet_start(&c, &st, caller, "eth_sendTransaction", `[{"to":123}]`, ta)
	check_err(t, e5, EIP1193_UNAUTHORIZED)
	// Large hostile typed payload without grant is refused before parsing.
	huge := strings_builder_huge_json(ta)
	// huge is already a full params array with address and large JSON string.
	_, e6 := async_wallet_start(&c, &st, caller, "eth_signTypedData_v4", huge, ta)
	check_err(t, e6, EIP1193_UNAUTHORIZED)
	delete(huge, ta)
	_, e7 := async_wallet_start(&c, &st, caller, "personal_sign", `not-json`, ta)
	check_err(t, e7, EIP1193_INVALID_PARAMS)
	_, e8 := async_wallet_start(&c, &st, caller, "eth_sendTransaction", `[]`, ta)
	check_err(t, e8, EIP1193_INVALID_PARAMS)
}

@(private)
strings_builder_huge_json :: proc(allocator: runtime.Allocator) -> string {
	b := strings.builder_make(allocator)
	strings.write_string(&b, `["` + ANVIL0_HEX + `","`)
	for _ in 0 ..< 4096 { strings.write_string(&b, "aaaa") }
	strings.write_string(&b, `"]`)
	return strings.to_string(b)
}
