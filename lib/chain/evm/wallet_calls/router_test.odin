package wallet_calls

import "base:runtime"
import "core:mem"
import "core:strconv"
import "core:strings"
import "core:testing"
import client "onaz:chain/evm/client"
import eip5792 "onaz:chain/evm/eip5792"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

@(private)
WC_ADDR_A :: "0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266"
@(private)
WC_ADDR_B :: "0x70997970c51812dc3a010c7d01b50e0d17dc79c8"
@(private)
WC_ADDR_C :: "0x90f79bf6eb2c4f870365e785982e1f101e93b906"
@(private)
WC_ORIGIN_A :: "https://a.example"
@(private)
WC_ORIGIN_B :: "https://b.example"
@(private)
WC_ORIGIN_EVIL :: "https://evil.example"

@(private)
wc_addr :: proc(hex: string) -> types.Address {
	a, err := types.address_from_hex(hex)
	if err != types.Error.None { panic("bad test address") }
	return a
}

@(private)
wc_grant :: proc(t: ^testing.T, perms: ^client.Origin_Permissions, origin: string, account: types.Address) {
	err := client.origin_permissions_grant(perms, origin, account)
	testing.expect(t, err == nil)
	if err != nil { client.error_destroy(&err) }
}

@(private)
wc_expect_code :: proc(t: ^testing.T, err: client.Error, code: i64) {
	testing.expect(t, err != nil)
	if err != nil {
		testing.expect_value(t, client.error_code(err), code)
		e := err
		client.error_destroy(&e)
	}
}

@(private)
wc_track_clean :: proc(t: ^testing.T, track: ^mem.Tracking_Allocator) {
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(private)
wc_free_result :: proc(result: string, allocator := context.allocator) {
	if len(result) > 0 { delete(result, allocator) }
}

@(private)
WC_Action :: enum u8 {
	None,
	Revoke_Permission,
	Change_Chain,
	Insert_Duplicate,
}

@(private)
WC_Hook_State :: struct {
	approve_ok:            bool,
	approve_count:         int,
	action:                WC_Action,
	perms:                 ^client.Origin_Permissions,
	handler:               ^eip5792.Wallet_Calls_Handler,
	allocator:             runtime.Allocator,
	dup_id:                string,
	dup_from:              types.Address,
	dup_chain_id:          u64,
	dup_calls:             [1]eip5792.Call,
	dup_err:               eip5792.Error,
	seen_origin:           string,
	seen_account:          types.Address,
	seen_chain:            u64,
	seen_atomic_required:  bool,
	seen_call_count:       int,
	seen_caps_count:       int,
	seen_value:            types.U256,
	seen_data_len:         int,
	seen_call_cap_name:    string,
	seen_call_cap_payload: string,
	submit_result:         Submit_Result,
	submit_count:          int,
	submit_matches_approve: bool,
	submit_origin:         string,
	submit_account:        types.Address,
	submit_chain:          u64,
	submit_call_count:     int,
	submit_id:             [128]u8,
	submit_id_len:         int,
	show_count:            int,
	show_origin:           string,
	show_id:               [128]u8,
	show_id_len:           int,
}

@(private)
wc_copy_id :: proc(dst: ^[128]u8, src: string) -> int {
	n := min(len(src), len(dst))
	copy(dst[:n], transmute([]u8)src[:n])
	return n
}

@(private)
wc_state_submit_id :: proc(st: ^WC_Hook_State) -> string {
	return string(st.submit_id[:st.submit_id_len])
}

@(private)
wc_insert_duplicate :: proc(st: ^WC_Hook_State, origin: string) {
	req := eip5792.Send_Calls_Params{
		id = st.dup_id,
		from = st.dup_from,
		chain_id = st.dup_chain_id,
		atomic_required = true,
		calls = st.dup_calls[:],
	}
	approval, aerr := eip5792.batch_approval_create(req, origin, true, st.allocator)
	if aerr != .None { st.dup_err = aerr; return }
	res, err := eip5792.handle_send_calls(st.handler, origin, req, approval, st.allocator)
	st.dup_err = err
	if err == .None { eip5792.send_calls_result_destroy(&res, st.allocator) }
}

@(private)
wc_approve_hook :: proc(user: rawptr, batch: Batch_View) -> bool {
	st := cast(^WC_Hook_State)user
	st.approve_count += 1
	st.seen_origin = batch.origin
	st.seen_account = batch.account
	st.seen_chain = batch.chain_id
	st.seen_atomic_required = batch.atomic_required
	st.seen_call_count = len(batch.calls)
	st.seen_caps_count = len(batch.capabilities)
	if len(batch.calls) > 0 {
		call := batch.calls[0]
		if data, has := call.data.?; has { st.seen_data_len = len(data) }
		if value, has := call.value.?; has { st.seen_value = value }
		if len(call.capabilities) > 0 {
			st.seen_call_cap_name = call.capabilities[0].name
			if payload, has := call.capabilities[0].payload_json.?; has {
				st.seen_call_cap_payload = payload
			}
		}
	}
	switch st.action {
	case .None:
	case .Revoke_Permission:
		_ = client.origin_permissions_revoke(st.perms, batch.origin)
	case .Change_Chain:
		if st.handler != nil && st.handler.chain_count > 0 {
			st.handler.chains[0].chain_id = 2
		}
	case .Insert_Duplicate:
		wc_insert_duplicate(st, batch.origin)
	}
	return st.approve_ok
}

@(private)
wc_submit_hook :: proc(user: rawptr, batch: Batch_View, id: string) -> Submit_Result {
	st := cast(^WC_Hook_State)user
	st.submit_count += 1
	st.submit_origin = batch.origin
	st.submit_account = batch.account
	st.submit_chain = batch.chain_id
	st.submit_call_count = len(batch.calls)
	st.submit_id_len = wc_copy_id(&st.submit_id, id)
	st.submit_matches_approve = batch.origin == st.seen_origin &&
		batch.account == st.seen_account && batch.chain_id == st.seen_chain &&
		batch.atomic_required == st.seen_atomic_required &&
		len(batch.calls) == st.seen_call_count &&
		len(batch.capabilities) == st.seen_caps_count
	if st.submit_matches_approve && len(batch.calls) > 0 {
		call0 := batch.calls[0]
		data0, has_d := call0.data.?
		value0, has_v := call0.value.?
		cap0 := eip5792.Capability{}
		if len(call0.capabilities) > 0 { cap0 = call0.capabilities[0] }
		payload0 := ""
		if p, has := cap0.payload_json.?; has { payload0 = p }
		st.submit_matches_approve = has_d && has_v && len(data0) == st.seen_data_len &&
			value0 == st.seen_value && cap0.name == st.seen_call_cap_name &&
			payload0 == st.seen_call_cap_payload
	}
	return st.submit_result
}

@(private)
wc_show_hook :: proc(user: rawptr, origin: string, id: string) {
	st := cast(^WC_Hook_State)user
	st.show_count += 1
	st.show_origin = origin
	st.show_id_len = wc_copy_id(&st.show_id, id)
}

@(private)
wc_make_send :: proc(
	id: string,
	from: string,
	chain_id: u64,
	atomic_required: bool,
	calls_json: string,
	caps_json := "",
) -> string {
	b := strings.builder_make(context.allocator)
	defer strings.builder_destroy(&b)
	strings.write_string(&b, `[{"version":"2.0.0"`)
	if len(id) > 0 {
		strings.write_string(&b, `,"id":"`)
		strings.write_string(&b, id)
		strings.write_byte(&b, '"')
	}
	if len(from) > 0 {
		strings.write_string(&b, `,"from":"`)
		strings.write_string(&b, from)
		strings.write_byte(&b, '"')
	}
	strings.write_string(&b, `,"chainId":"0x`)
	nb: [24]u8
	hex, _ := strconv.write_uint(nb[:], chain_id, 16)
	strings.write_string(&b, string(hex))
	strings.write_string(&b, `","atomicRequired":`)
	if atomic_required {
		strings.write_string(&b, "true")
	} else {
		strings.write_string(&b, "false")
	}
	strings.write_string(&b, `,"calls":`)
	strings.write_string(&b, calls_json)
	if len(caps_json) > 0 {
		strings.write_string(&b, `,"capabilities":`)
		strings.write_string(&b, caps_json)
	}
	strings.write_string(&b, `}]`)
	return strings.clone(strings.to_string(b), context.allocator)
}

@(private)
WC_ONE_CALL :: `[{"to":"` + WC_ADDR_B +
	`","data":"0xdeadbeef","value":"0x2a","capabilities":{"paymaster":{"url":"https://pay","optional":true}}}]`

@(test)
test_wallet_calls_get_capabilities_auth_filter_and_malformed :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	defer wc_track_clean(t, &track)
	c := client.client_init(rpc.client_init(rpc.Mock_Transport{}), nil, ta)
	defer client.client_destroy(&c)
	chains := []eip5792.Wallet_Chain_Config{
		{chain_id = 1, atomic = .Supported, supported_capabilities = []string{"paymaster"}},
		{chain_id = 2, atomic = .Unsupported},
		{chain_id = 3, atomic = .Ready},
	}
	auths := []eip5792.Wallet_Authorization{
		{origin = WC_ORIGIN_A, account = wc_addr(WC_ADDR_A)},
		{origin = WC_ORIGIN_B, account = wc_addr(WC_ADDR_B)},
	}
	h: eip5792.Wallet_Calls_Handler
	testing.expect_value(t, eip5792.wallet_handler_init(&h, chains, auths, 4, ta), eip5792.Error.None)
	defer eip5792.wallet_handler_destroy(&h, ta)
	perms := client.origin_permissions_init(ta)
	defer client.origin_permissions_destroy(&perms)
	wc_grant(t, &perms, WC_ORIGIN_A, wc_addr(WC_ADDR_A))
	caller_a := client.Wallet_Caller{origin = WC_ORIGIN_A, permissions = &perms}
	router := router_init(&c, &h)

	out, err := handle_request_from(
		&router, caller_a, client.WALLET_GET_CAPABILITIES_METHOD,
		`["` + WC_ADDR_A + `"]`, ta,
	)
	testing.expect(t, err == nil)
	want := `{"0x1":{"atomic":{"status":"supported"},"paymaster":{"supported":true}},` +
		`"0x2":{},"0x3":{"atomic":{"status":"ready"}}}`
	testing.expect_value(t, out, want)
	wc_free_result(out, ta)

	out2, err2 := handle_request_from(
		&router, caller_a, client.WALLET_GET_CAPABILITIES_METHOD,
		`["` + WC_ADDR_A + `",["0x1"]]`, ta,
	)
	testing.expect(t, err2 == nil)
	testing.expect_value(
		t, out2,
		`{"0x1":{"atomic":{"status":"supported"},"paymaster":{"supported":true}}}`,
	)
	wc_free_result(out2, ta)

	out3, err3 := handle_request_from(
		&router, caller_a, client.WALLET_GET_CAPABILITIES_METHOD,
		`["` + WC_ADDR_A + `",["0x2","0x63"]]`, ta,
	)
	testing.expect(t, err3 == nil)
	testing.expect_value(t, out3, `{"0x2":{}}`)
	wc_free_result(out3, ta)

	out4, err4 := handle_request_from(
		&router, caller_a, client.WALLET_GET_CAPABILITIES_METHOD,
		`["` + WC_ADDR_A + `",["0x63"]]`, ta,
	)
	testing.expect(t, err4 == nil)
	testing.expect_value(t, out4, `{}`)
	wc_free_result(out4, ta)

	// Caller grant mismatch and handler authorization gap each deny.
	_, mis_addr := handle_request_from(
		&router, caller_a, client.WALLET_GET_CAPABILITIES_METHOD,
		`["` + WC_ADDR_B + `"]`, ta,
	)
	wc_expect_code(t, mis_addr, client.EIP1193_UNAUTHORIZED)
	wc_grant(t, &perms, WC_ORIGIN_B, wc_addr(WC_ADDR_B))
	caller_b := client.Wallet_Caller{origin = WC_ORIGIN_B, permissions = &perms}
	wc_grant(t, &perms, WC_ORIGIN_EVIL, wc_addr(WC_ADDR_B))
	_, mis_handler := handle_request_from(
		&router, client.Wallet_Caller{origin = WC_ORIGIN_EVIL, permissions = &perms},
		client.WALLET_GET_CAPABILITIES_METHOD, `["` + WC_ADDR_B + `"]`, ta,
	)
	wc_expect_code(t, mis_handler, client.EIP1193_UNAUTHORIZED)
	_, bad_caller := handle_request_from(
		&router, client.Wallet_Caller{origin = "", permissions = &perms},
		client.WALLET_GET_CAPABILITIES_METHOD, `["` + WC_ADDR_B + `"]`, ta,
	)
	wc_expect_code(t, bad_caller, client.EIP1193_UNAUTHORIZED)
	_, malformed := handle_request_from(
		&router, caller_b, client.WALLET_GET_CAPABILITIES_METHOD, `[]`, ta,
	)
	wc_expect_code(t, malformed, client.EIP1193_INVALID_PARAMS)
}

@(test)
test_wallet_calls_send_submit_modes :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	defer wc_track_clean(t, &track)
	c := client.client_init(rpc.client_init(rpc.Mock_Transport{}), nil, ta)
	defer client.client_destroy(&c)
	chains := []eip5792.Wallet_Chain_Config{
		{chain_id = 1, atomic = .Supported, supported_capabilities = []string{"paymaster"}},
	}
	auths := []eip5792.Wallet_Authorization{
		{origin = WC_ORIGIN_A, account = wc_addr(WC_ADDR_A)},
	}
	h: eip5792.Wallet_Calls_Handler
	testing.expect_value(t, eip5792.wallet_handler_init(&h, chains, auths, 8, ta), eip5792.Error.None)
	defer eip5792.wallet_handler_destroy(&h, ta)
	perms := client.origin_permissions_init(ta)
	defer client.origin_permissions_destroy(&perms)
	wc_grant(t, &perms, WC_ORIGIN_A, wc_addr(WC_ADDR_A))
	caller := client.Wallet_Caller{origin = WC_ORIGIN_A, permissions = &perms}
	router := router_init(&c, &h)
	st := WC_Hook_State{
		approve_ok = true,
		perms = &perms,
		handler = &h,
		allocator = ta,
		submit_result = .Submitted,
	}
	router.approve_user = &st
	router.approve = wc_approve_hook
	router.submit_user = &st
	router.submit = wc_submit_hook

	run := proc(
		t: ^testing.T, router: ^Router, caller: client.Wallet_Caller, st: ^WC_Hook_State,
		id: string, from: string, chain_id: u64, want_submit: Submit_Result, ta: runtime.Allocator,
	) {
		st.submit_result = want_submit
		st.approve_count = 0
		st.submit_count = 0
		raw := wc_make_send(id, from, chain_id, true, WC_ONE_CALL, `{"paymaster":{"optional":true}}`)
		defer delete(raw, context.allocator)
		out, err := handle_request_from(
			router, caller, eip5792.WALLET_SEND_CALLS_METHOD, raw, ta,
		)
		testing.expect_value(t, st.approve_count, 1)
		testing.expect_value(t, st.submit_count, 1)
		testing.expect(t, st.submit_matches_approve)
		testing.expect(t, st.seen_origin == WC_ORIGIN_A)
		testing.expect(t, st.seen_account == wc_addr(WC_ADDR_A))
		testing.expect_value(t, st.seen_chain, chain_id)
		testing.expect(t, st.seen_atomic_required && st.seen_call_count == 1)
		testing.expect(t, st.seen_caps_count == 1 && st.seen_data_len == 4)
		testing.expect_value(t, st.seen_value, types.u256_from_u64(0x2a))
		testing.expect_value(t, st.seen_call_cap_name, "paymaster")
		testing.expect_value(t, st.seen_call_cap_payload, `{"url":"https://pay"}`)
		if want_submit == .Not_Sent {
			wc_expect_code(t, err, client.EIP1193_INTERNAL_ERROR)
			testing.expect_value(t, len(out), 0)
		} else {
			testing.expect(t, err == nil)
			if err != nil { client.error_destroy(&err) }
			wc_expect_id_json(t, out, id)
			testing.expect_value(t, wc_state_submit_id(st), id)
			wc_free_result(out, ta)
		}
	}

	run(t, &router, caller, &st, "b1", WC_ADDR_A, 1, .Submitted, ta)
	status1, s1err := eip5792.handle_get_calls_status(&h, WC_ORIGIN_A, "b1", ta)
	testing.expect_value(t, s1err, eip5792.Error.None)
	if s1err == eip5792.Error.None {
		testing.expect_value(t, status1.status, eip5792.Calls_Status_Code.Pending)
		eip5792.calls_status_result_destroy(&status1, ta)
	}
	run(t, &router, caller, &st, "b2", "", 1, .Unknown, ta)
	status2, s2err := eip5792.handle_get_calls_status(&h, WC_ORIGIN_A, "b2", ta)
	testing.expect_value(t, s2err, eip5792.Error.None)
	if s2err == eip5792.Error.None {
		testing.expect_value(t, status2.status, eip5792.Calls_Status_Code.Pending)
		eip5792.calls_status_result_destroy(&status2, ta)
	}
	run(t, &router, caller, &st, "b3", "", 1, .Not_Sent, ta)
	status3, s3err := eip5792.handle_get_calls_status(&h, WC_ORIGIN_A, "b3", ta)
	testing.expect_value(t, s3err, eip5792.Error.None)
	if s3err == eip5792.Error.None {
		testing.expect_value(t, status3.status, eip5792.Calls_Status_Code.Failed)
		testing.expect(t, status3.atomic)
		eip5792.calls_status_result_destroy(&status3, ta)
	}
}
