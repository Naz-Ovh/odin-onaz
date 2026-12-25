package eip5792

import "base:runtime"
import "core:mem"
import "core:testing"
import types "onaz:chain/evm/types"

@(private)
WH_ORIGIN_A :: "https://a.example"
@(private)
WH_ORIGIN_B :: "https://b.example"
@(private)
WH_ORIGIN_EVIL :: "https://evil.example"

@(private)
WH_TEST_CALLS: [1]Call

@(private)
wh_req :: proc(chain_id: u64, atomic_required: bool) -> Send_Calls_Params {
	WH_TEST_CALLS[0] = Call{to = calls_addr(CALLS_ADDR_B)}
	return Send_Calls_Params{
		id = "b1",
		from = calls_addr(CALLS_ADDR_A),
		chain_id = chain_id,
		atomic_required = atomic_required,
		calls = WH_TEST_CALLS[:],
	}
}

@(private)
wh_approval :: proc(
	t: ^testing.T,
	params: Send_Calls_Params,
	origin: string,
	allocator: runtime.Allocator,
) -> Batch_Approval {
	approval, err := batch_approval_create(params, origin, true, allocator)
	testing.expect_value(t, err, Error.None)
	return approval
}

@(private)
wh_send_batch :: proc(
	t: ^testing.T,
	h: ^Wallet_Calls_Handler,
	origin: string,
	id: string,
	chain_id: u64,
	allocator: runtime.Allocator,
) -> Send_Calls_Result {
	req := wh_req(chain_id, true)
	req.id = id
	approval := wh_approval(t, req, origin, allocator)
	res, err := handle_send_calls(h, origin, req, approval, allocator)
	testing.expect_value(t, err, Error.None)
	return res
}

@(private)
wh_drop_result :: proc(res: ^Send_Calls_Result, allocator: runtime.Allocator) {
	send_calls_result_destroy(res, allocator)
}

@(test)
test_wallet_capabilities_auth_and_disclosure :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	addr_a := calls_addr(CALLS_ADDR_A)
	addr_b := calls_addr(CALLS_ADDR_B)
	chains := []Wallet_Chain_Config{
		{chain_id = 1, atomic = .Supported, supported_capabilities = []string{"paymasterService"}},
		{chain_id = 2, atomic = .Unsupported},
		{chain_id = 3, atomic = .Ready, supported_capabilities = []string{"sponsor"}},
	}
	auths := []Wallet_Authorization{
		{origin = WH_ORIGIN_A, account = addr_a},
		{origin = WH_ORIGIN_B, account = addr_b},
	}
	h: Wallet_Calls_Handler
	testing.expect_value(t, wallet_handler_init(&h, chains, auths, 4, ta), Error.None)

	_, err := handle_get_capabilities(&h, WH_ORIGIN_EVIL, addr_a, nil, ta)
	testing.expect_value(t, err, Error.Unauthorized)
	_, err = handle_get_capabilities(&h, WH_ORIGIN_A, addr_b, nil, ta)
	testing.expect_value(t, err, Error.Unauthorized)
	_, err = handle_get_capabilities(&h, WH_ORIGIN_EVIL, addr_a, []u64{99}, ta)
	testing.expect_value(t, err, Error.Unauthorized)

	out, oerr := handle_get_capabilities(&h, WH_ORIGIN_A, addr_a, nil, ta)
	testing.expect_value(t, oerr, Error.None)
	want := `{"0x1":{"atomic":{"status":"supported"},"paymasterService":{"supported":true}},` +
		`"0x2":{},"0x3":{"atomic":{"status":"ready"},"sponsor":{"supported":true}}}`
	testing.expect_value(t, out, want)
	delete(out, ta)

	filtered, ferr := handle_get_capabilities(&h, WH_ORIGIN_A, addr_a, []u64{1}, ta)
	testing.expect_value(t, ferr, Error.None)
	testing.expect_value(
		t, filtered,
		`{"0x1":{"atomic":{"status":"supported"},"paymasterService":{"supported":true}}}`,
	)
	delete(filtered, ta)
	_, err = handle_get_capabilities(&h, WH_ORIGIN_A, addr_a, []u64{2, 99}, ta)
	testing.expect_value(t, err, Error.Unsupported_Chain)
	_, err = handle_get_capabilities(&h, WH_ORIGIN_A, addr_a, []u64{0}, ta)
	testing.expect_value(t, err, Error.Unsupported_Chain)
	wallet_handler_destroy(&h, ta)
	test_track_clean(t, &track)
}

@(test)
test_wallet_send_calls_policy_gates :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	chains := []Wallet_Chain_Config{
		{chain_id = 1, atomic = .Supported, supported_capabilities = []string{"paymaster"}},
		{chain_id = 2, atomic = .Unsupported},
		{chain_id = 3, atomic = .Ready},
		{chain_id = 4, atomic = .Ready, atomic_upgrade_approved = true},
	}
	auths := []Wallet_Authorization{{origin = WH_ORIGIN_A, account = calls_addr(CALLS_ADDR_A)}}
	h: Wallet_Calls_Handler
	testing.expect_value(t, wallet_handler_init(&h, chains, auths, 8, ta), Error.None)

	req := wh_req(1, true)
	_, err := handle_send_calls(&h, WH_ORIGIN_EVIL, req, {}, ta)
	testing.expect_value(t, err, Error.Unauthorized)
	wrong_from := req
	wrong_from.from = calls_addr(CALLS_ADDR_B)
	_, err = handle_send_calls(&h, WH_ORIGIN_A, wrong_from, {}, ta)
	testing.expect_value(t, err, Error.Unauthorized)
	zero_from := req
	zero_from.from = types.Address{}
	_, err = handle_send_calls(&h, WH_ORIGIN_A, zero_from, {}, ta)
	testing.expect_value(t, err, Error.Invalid_Address)
	unknown_chain := req
	unknown_chain.chain_id = 99
	_, err = handle_send_calls(&h, WH_ORIGIN_A, unknown_chain, {}, ta)
	testing.expect_value(t, err, Error.Unsupported_Chain)
	unsupported_cap := req
	unsupported_cap.capabilities = []Capability{{name = "other"}}
	_, err = handle_send_calls(&h, WH_ORIGIN_A, unsupported_cap, {}, ta)
	testing.expect_value(t, err, Error.Unsupported_Capability)
	atomic_unsupported := wh_req(2, true)
	_, err = handle_send_calls(&h, WH_ORIGIN_A, atomic_unsupported, {}, ta)
	testing.expect_value(t, err, Error.Atomicity_Unsupported)
	upgrade_rejected := wh_req(3, true)
	_, err = handle_send_calls(&h, WH_ORIGIN_A, upgrade_rejected, {}, ta)
	testing.expect_value(t, err, Error.Atomic_Upgrade_Rejected)
	upgrade_approved := wh_req(4, true)
	_, err = handle_send_calls(&h, WH_ORIGIN_A, upgrade_approved, {}, ta)
	testing.expect_value(t, err, Error.User_Rejected)
	testing.expect_value(t, h.registry.length, 0)
	testing.expect_value(t, h.batch_count, 0)
	wallet_handler_destroy(&h, ta)
	test_track_clean(t, &track)
}

@(test)
test_wallet_send_calls_exact_approval :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	chains := []Wallet_Chain_Config{{chain_id = 1, atomic = .Supported}}
	auths := []Wallet_Authorization{{origin = WH_ORIGIN_A, account = calls_addr(CALLS_ADDR_A)}}
	h: Wallet_Calls_Handler
	testing.expect_value(t, wallet_handler_init(&h, chains, auths, 4, ta), Error.None)
	req := wh_req(1, true)
	refused, rerr := batch_approval_create(req, WH_ORIGIN_A, false, ta)
	testing.expect_value(t, rerr, Error.None)
	_, err := handle_send_calls(&h, WH_ORIGIN_A, req, refused, ta)
	testing.expect_value(t, err, Error.User_Rejected)

	approval := wh_approval(t, req, WH_ORIGIN_A, ta)
	bad := approval
	bad.origin = WH_ORIGIN_B
	_, err = handle_send_calls(&h, WH_ORIGIN_A, req, bad, ta)
	testing.expect_value(t, err, Error.Invalid_Request)
	bad = approval
	bad.chain_id = 2
	_, err = handle_send_calls(&h, WH_ORIGIN_A, req, bad, ta)
	testing.expect_value(t, err, Error.Invalid_Request)
	bad = approval
	bad.call_count += 1
	_, err = handle_send_calls(&h, WH_ORIGIN_A, req, bad, ta)
	testing.expect_value(t, err, Error.Invalid_Request)
	bad = approval
	bad.from = calls_addr(CALLS_ADDR_B)
	_, err = handle_send_calls(&h, WH_ORIGIN_A, req, bad, ta)
	testing.expect_value(t, err, Error.Invalid_Request)
	bad = approval
	bad.fingerprint[0] ~= 1
	_, err = handle_send_calls(&h, WH_ORIGIN_A, req, bad, ta)
	testing.expect_value(t, err, Error.Invalid_Request)
	changed := req
	changed.calls = []Call{{to = calls_addr(CALLS_ADDR_B), value = types.u256_from_u64(1)}}
	_, err = handle_send_calls(&h, WH_ORIGIN_A, changed, approval, ta)
	testing.expect_value(t, err, Error.Invalid_Request)
	testing.expect_value(t, h.batch_count, 0)
	testing.expect_value(t, h.registry.length, 0)
	wallet_handler_destroy(&h, ta)
	test_track_clean(t, &track)
}

@(test)
test_wallet_send_calls_registration_duplicate_bounds :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	chains := []Wallet_Chain_Config{{chain_id = 1, atomic = .Supported}}
	auths := []Wallet_Authorization{
		{origin = WH_ORIGIN_A, account = calls_addr(CALLS_ADDR_A)},
		{origin = WH_ORIGIN_A, account = calls_addr(CALLS_ADDR_B)},
	}
	h: Wallet_Calls_Handler
	testing.expect_value(t, wallet_handler_init(&h, chains, auths, 2, ta), Error.None)
	req := wh_req(1, true)
	approval := wh_approval(t, req, WH_ORIGIN_A, ta)
	res, err := handle_send_calls(&h, WH_ORIGIN_A, req, approval, ta)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, res.id, "b1")
	send_calls_result_destroy(&res, ta)
	status, serr := handle_get_calls_status(&h, WH_ORIGIN_A, "b1", ta)
	testing.expect_value(t, serr, Error.None)
	testing.expect_value(t, status.status, Calls_Status_Code.Pending)
	testing.expect(t, status.atomic && !status.has_receipts && len(status.receipts) == 0)
	calls_status_result_destroy(&status, ta)

	_, err = handle_send_calls(&h, WH_ORIGIN_A, req, approval, ta)
	testing.expect_value(t, err, Error.Duplicate_Id)
	other_from := req
	other_from.from = calls_addr(CALLS_ADDR_B)
	other_approval := wh_approval(t, other_from, WH_ORIGIN_A, ta)
	_, dup_other := handle_send_calls(&h, WH_ORIGIN_A, other_from, other_approval, ta)
	testing.expect_value(t, dup_other, Error.Duplicate_Id)
	other_ok := other_from
	other_ok.id = "b2"
	ok_approval := wh_approval(t, other_ok, WH_ORIGIN_A, ta)
	res2, err2 := handle_send_calls(&h, WH_ORIGIN_A, other_ok, ok_approval, ta)
	testing.expect_value(t, err2, Error.None)
	send_calls_result_destroy(&res2, ta)
	third := req
	third.id = "b3"
	third_approval := wh_approval(t, third, WH_ORIGIN_A, ta)
	_, err = handle_send_calls(&h, WH_ORIGIN_A, third, third_approval, ta)
	testing.expect_value(t, err, Error.Bundle_Too_Large)
	testing.expect_value(t, h.registry.length, 2)
	wallet_handler_destroy(&h, ta)
	test_track_clean(t, &track)
}

@(test)
test_wallet_send_calls_generated_from_atomic :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	chains := []Wallet_Chain_Config{
		{chain_id = 1, atomic = .Supported},
		{chain_id = 2, atomic = .Unsupported},
	}
	auths := []Wallet_Authorization{{origin = WH_ORIGIN_A, account = calls_addr(CALLS_ADDR_A)}}
	h: Wallet_Calls_Handler
	testing.expect_value(t, wallet_handler_init(&h, chains, auths, 6, ta), Error.None)

	gen_req := Send_Calls_Params{
		from = calls_addr(CALLS_ADDR_A),
		chain_id = 1,
		atomic_required = false,
		calls = []Call{{to = calls_addr(CALLS_ADDR_B)}},
	}
	gen_approval := wh_approval(t, gen_req, WH_ORIGIN_A, ta)
	first, ferr := handle_send_calls(&h, WH_ORIGIN_A, gen_req, gen_approval, ta)
	testing.expect_value(t, ferr, Error.None)
	second, serr := handle_send_calls(&h, WH_ORIGIN_A, gen_req, gen_approval, ta)
	testing.expect_value(t, serr, Error.None)
	testing.expect(t, len(first.id) > 0 && len(second.id) > 0 && first.id != second.id)
	send_calls_result_destroy(&first, ta)
	send_calls_result_destroy(&second, ta)

	omitted := gen_req
	omitted.from = nil
	omitted.id = "omitted"
	omit_approval := wh_approval(t, omitted, WH_ORIGIN_A, ta)
	omit_res, oerr := handle_send_calls(&h, WH_ORIGIN_A, omitted, omit_approval, ta)
	testing.expect_value(t, oerr, Error.None)
	entry, lerr := batch_registry_lookup(
		&h.registry, WH_ORIGIN_A, calls_addr(CALLS_ADDR_A), 1, "omitted",
	)
	testing.expect_value(t, lerr, Error.None)
	testing.expect(t, entry.from == calls_addr(CALLS_ADDR_A))
	send_calls_result_destroy(&omit_res, ta)

	non_atomic := gen_req
	non_atomic.chain_id = 2
	non_atomic.id = "non-atomic"
	na_approval := wh_approval(t, non_atomic, WH_ORIGIN_A, ta)
	na_res, na_err := handle_send_calls(&h, WH_ORIGIN_A, non_atomic, na_approval, ta)
	testing.expect_value(t, na_err, Error.None)
	send_calls_result_destroy(&na_res, ta)
	st, st_err := handle_get_calls_status(&h, WH_ORIGIN_A, "non-atomic", ta)
	testing.expect_value(t, st_err, Error.None)
	testing.expect(t, !st.atomic && st.status == .Pending)
	calls_status_result_destroy(&st, ta)
	atomic_actual := gen_req
	atomic_actual.id = "atomic-actual"
	aa_approval := wh_approval(t, atomic_actual, WH_ORIGIN_A, ta)
	aa_res, aa_err := handle_send_calls(&h, WH_ORIGIN_A, atomic_actual, aa_approval, ta)
	testing.expect_value(t, aa_err, Error.None)
	send_calls_result_destroy(&aa_res, ta)
	st2, st2_err := handle_get_calls_status(&h, WH_ORIGIN_A, "atomic-actual", ta)
	testing.expect_value(t, st2_err, Error.None)
	testing.expect(t, st2.atomic)
	calls_status_result_destroy(&st2, ta)

	ambiguous_chains := []Wallet_Chain_Config{{chain_id = 1, atomic = .Supported}}
	ambiguous_auths := []Wallet_Authorization{
		{origin = WH_ORIGIN_A, account = calls_addr(CALLS_ADDR_A)},
		{origin = WH_ORIGIN_A, account = calls_addr(CALLS_ADDR_B)},
	}
	ah: Wallet_Calls_Handler
	testing.expect_value(
		t, wallet_handler_init(&ah, ambiguous_chains, ambiguous_auths, 2, ta), Error.None,
	)
	amb := gen_req
	amb.from = nil
	amb.id = "amb"
	amb_approval := wh_approval(t, amb, WH_ORIGIN_A, ta)
	_, err := handle_send_calls(&ah, WH_ORIGIN_A, amb, amb_approval, ta)
	testing.expect_value(t, err, Error.Invalid_Address)
	wallet_handler_destroy(&h, ta)
	wallet_handler_destroy(&ah, ta)
	test_track_clean(t, &track)
}

@(test)
test_wallet_status_origin_binding_and_confirm :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	chains := []Wallet_Chain_Config{{chain_id = 1, atomic = .Supported}}
	auths := []Wallet_Authorization{
		{origin = WH_ORIGIN_A, account = calls_addr(CALLS_ADDR_A)},
		{origin = WH_ORIGIN_B, account = calls_addr(CALLS_ADDR_B)},
	}
	h: Wallet_Calls_Handler
	testing.expect_value(t, wallet_handler_init(&h, chains, auths, 4, ta), Error.None)
	res := wh_send_batch(t, &h, WH_ORIGIN_A, "b1", 1, ta)
	wh_drop_result(&res, ta)

	pending, perr := handle_get_calls_status(&h, WH_ORIGIN_A, "b1", ta)
	testing.expect_value(t, perr, Error.None)
	testing.expect_value(t, pending.status, Calls_Status_Code.Pending)
	testing.expect(t, pending.atomic && !pending.has_receipts)
	calls_status_result_destroy(&pending, ta)
	shown, shrerr := handle_show_calls_status(&h, WH_ORIGIN_A, "b1", ta)
	testing.expect_value(t, shrerr, Error.None)
	testing.expect(t, shown.status == .Pending && shown.id == "b1")
	calls_status_result_destroy(&shown, ta)

	_, err := handle_get_calls_status(&h, WH_ORIGIN_B, "b1", ta)
	testing.expect_value(t, err, Error.Unknown_Bundle_Id)
	_, err = handle_show_calls_status(&h, WH_ORIGIN_B, "b1", ta)
	testing.expect_value(t, err, Error.Unknown_Bundle_Id)
	_, err = handle_get_calls_status(&h, WH_ORIGIN_A, "missing", ta)
	testing.expect_value(t, err, Error.Unknown_Bundle_Id)
	_, err = handle_get_calls_status(&h, WH_ORIGIN_A, "", ta)
	testing.expect_value(t, err, Error.Unknown_Bundle_Id)
	_, err = handle_get_calls_status(&h, WH_ORIGIN_EVIL, "b1", ta)
	testing.expect_value(t, err, Error.Unauthorized)

	testing.expect_value(t, mark_confirmed(&h, WH_ORIGIN_A, "b1", nil, ta), Error.Invalid_Status)
	testing.expect_value(t, mark_failed(&h, WH_ORIGIN_B, "b1"), Error.Unknown_Bundle_Id)
	topics: [1]types.Hash
	topics[0][0] = 0x11
	data := [2]u8{0xde, 0xad}
	logs := [1]Call_Log{{address = calls_addr(CALLS_ADDR_B), topics = topics[:], data = data[:]}}
	receipts := [1]Call_Receipt{{
		logs = logs[:], status = 1, block_number = 7, gas_used = 21000,
	}}
	testing.expect_value(
		t, mark_confirmed(&h, WH_ORIGIN_A, "b1", receipts[:], ta), Error.None,
	)
	data[0] = 0x00
	topics[0][0] = 0x99
	confirmed, cerr := handle_get_calls_status(&h, WH_ORIGIN_A, "b1", ta)
	testing.expect_value(t, cerr, Error.None)
	testing.expect_value(t, confirmed.status, Calls_Status_Code.Confirmed)
	testing.expect(t, confirmed.atomic && confirmed.has_receipts && len(confirmed.receipts) == 1)
	if len(confirmed.receipts) == 1 && len(confirmed.receipts[0].logs) == 1 {
		cloned_log := confirmed.receipts[0].logs[0]
		testing.expect(t, len(cloned_log.data) == 2 && cloned_log.data[0] == 0xde)
		testing.expect(t, len(cloned_log.topics) == 1 && cloned_log.topics[0][0] == 0x11)
	}
	calls_status_result_destroy(&confirmed, ta)
	testing.expect_value(
		t, mark_confirmed(&h, WH_ORIGIN_A, "b1", receipts[:], ta), Error.Invalid_Status,
	)
	testing.expect_value(t, mark_failed(&h, WH_ORIGIN_A, "b1"), Error.Invalid_Status)
	testing.expect_value(
		t, mark_reverted(&h, WH_ORIGIN_A, "b1", receipts[:], ta), Error.Invalid_Status,
	)
	wallet_handler_destroy(&h, ta)
	test_track_clean(t, &track)
}

@(test)
test_wallet_status_failed_reverted_partial :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	chains := []Wallet_Chain_Config{{chain_id = 1, atomic = .Supported}}
	auths := []Wallet_Authorization{{origin = WH_ORIGIN_A, account = calls_addr(CALLS_ADDR_A)}}
	h: Wallet_Calls_Handler
	testing.expect_value(t, wallet_handler_init(&h, chains, auths, 4, ta), Error.None)
	for id in ([?]string{"b2", "b3", "b4"}) {
		res := wh_send_batch(t, &h, WH_ORIGIN_A, id, 1, ta)
		wh_drop_result(&res, ta)
	}
	testing.expect_value(t, mark_failed(&h, WH_ORIGIN_A, "b2"), Error.None)
	failed, ferr := handle_get_calls_status(&h, WH_ORIGIN_A, "b2", ta)
	testing.expect_value(t, ferr, Error.None)
	testing.expect(t, failed.status == .Failed && !failed.has_receipts)
	calls_status_result_destroy(&failed, ta)
	testing.expect_value(t, mark_failed(&h, WH_ORIGIN_A, "b2"), Error.Invalid_Status)

	topics: [1]types.Hash
	topics[0][0] = 0x22
	data := [1]u8{0xab}
	logs := [1]Call_Log{{address = calls_addr(CALLS_ADDR_B), topics = topics[:], data = data[:]}}
	receipts := [1]Call_Receipt{{
		logs = logs[:], status = 0, block_number = 8, gas_used = 21000,
	}}
	testing.expect_value(t, mark_reverted(&h, WH_ORIGIN_A, "b3", nil, ta), Error.Invalid_Status)
	testing.expect_value(t, mark_reverted(&h, WH_ORIGIN_A, "b3", receipts[:], ta), Error.None)
	reverted, rerr := handle_show_calls_status(&h, WH_ORIGIN_A, "b3", ta)
	testing.expect_value(t, rerr, Error.None)
	testing.expect(t, reverted.status == .Reverted && reverted.has_receipts && len(reverted.receipts) == 1)
	calls_status_result_destroy(&reverted, ta)
	testing.expect_value(t, mark_partial_revert(&h, WH_ORIGIN_A, "b4", receipts[:], ta), Error.None)
	partial, perr := handle_get_calls_status(&h, WH_ORIGIN_A, "b4", ta)
	testing.expect_value(t, perr, Error.None)
	testing.expect(t, partial.status == .Partial_Revert && len(partial.receipts) == 1)
	calls_status_result_destroy(&partial, ta)
	wallet_handler_destroy(&h, ta)
	test_track_clean(t, &track)
}

@(test)
test_wallet_recovery_roundtrip :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	chains := []Wallet_Chain_Config{
		{chain_id = 1, atomic = .Supported, supported_capabilities = []string{"paymasterService"}},
		{chain_id = 2, atomic = .Ready},
	}
	auths := []Wallet_Authorization{
		{origin = WH_ORIGIN_A, account = calls_addr(CALLS_ADDR_A)},
		{origin = WH_ORIGIN_B, account = calls_addr(CALLS_ADDR_B)},
	}
	h: Wallet_Calls_Handler
	testing.expect_value(t, wallet_handler_init(&h, chains, auths, 4, ta), Error.None)
	res := wh_send_batch(t, &h, WH_ORIGIN_A, "p1", 1, ta)
	wh_drop_result(&res, ta)
	res2 := wh_send_batch(t, &h, WH_ORIGIN_A, "c1", 1, ta)
	wh_drop_result(&res2, ta)
	topics: [1]types.Hash
	topics[0][0] = 0x33
	data := [2]u8{0xbe, 0xef}
	logs := [1]Call_Log{{address = calls_addr(CALLS_ADDR_B), topics = topics[:], data = data[:]}}
	receipts := [1]Call_Receipt{{
		logs = logs[:], status = 1, block_number = 9, gas_used = 42000,
	}}
	testing.expect_value(t, mark_confirmed(&h, WH_ORIGIN_A, "c1", receipts[:], ta), Error.None)
	snap1, e1 := export_recovery(&h, ta)
	testing.expect_value(t, e1, Error.None)
	snap2, e2 := export_recovery(&h, ta)
	testing.expect_value(t, e2, Error.None)
	testing.expect(t, string(snap1) == string(snap2))

	restored: Wallet_Calls_Handler
	testing.expect_value(t, import_recovery(&restored, snap1, ta), Error.None)
	orig_caps, oc_err := handle_get_capabilities(&h, WH_ORIGIN_A, calls_addr(CALLS_ADDR_A), nil, ta)
	rest_caps, rc_err := handle_get_capabilities(&restored, WH_ORIGIN_A, calls_addr(CALLS_ADDR_A), nil, ta)
	testing.expect_value(t, oc_err, Error.None)
	testing.expect_value(t, rc_err, Error.None)
	testing.expect(t, orig_caps == rest_caps)
	delete(orig_caps, ta)
	delete(rest_caps, ta)

	pending, perr := handle_get_calls_status(&restored, WH_ORIGIN_A, "p1", ta)
	testing.expect_value(t, perr, Error.None)
	testing.expect(t, pending.status == .Pending && pending.atomic && !pending.has_receipts)
	calls_status_result_destroy(&pending, ta)
	confirmed, cerr := handle_get_calls_status(&restored, WH_ORIGIN_A, "c1", ta)
	testing.expect_value(t, cerr, Error.None)
	testing.expect(t, confirmed.status == .Confirmed && len(confirmed.receipts) == 1)
	if len(confirmed.receipts) == 1 && len(confirmed.receipts[0].logs) == 1 {
		cloned := confirmed.receipts[0].logs[0]
		testing.expect(t, len(cloned.data) == 2 && cloned.data[0] == 0xbe)
		testing.expect(t, len(cloned.topics) == 1 && cloned.topics[0][0] == 0x33)
	}
	calls_status_result_destroy(&confirmed, ta)

	dup_res := wh_req(1, true)
	dup_res.id = "p1"
	dup_approval := wh_approval(t, dup_res, WH_ORIGIN_A, ta)
	_, dup_err := handle_send_calls(&restored, WH_ORIGIN_A, dup_res, dup_approval, ta)
	testing.expect_value(t, dup_err, Error.Duplicate_Id)
	snap3, e3 := export_recovery(&restored, ta)
	testing.expect_value(t, e3, Error.None)
	testing.expect(t, string(snap3) == string(snap1))
	delete(snap1, ta)
	delete(snap2, ta)
	delete(snap3, ta)
	wallet_handler_destroy(&restored, ta)
	wallet_handler_destroy(&h, ta)
	test_track_clean(t, &track)
}

@(test)
test_wallet_recovery_corrupt_preserves_state :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	chains := []Wallet_Chain_Config{{chain_id = 1, atomic = .Supported}}
	auths := []Wallet_Authorization{{origin = WH_ORIGIN_A, account = calls_addr(CALLS_ADDR_A)}}
	h: Wallet_Calls_Handler
	testing.expect_value(t, wallet_handler_init(&h, chains, auths, 2, ta), Error.None)
	res := wh_send_batch(t, &h, WH_ORIGIN_A, "b1", 1, ta)
	wh_drop_result(&res, ta)
	snap, e1 := export_recovery(&h, ta)
	testing.expect_value(t, e1, Error.None)

	_, empty_err := export_recovery(nil, ta)
	testing.expect_value(t, empty_err, Error.Invalid_Request)
	testing.expect_value(t, import_recovery(&h, []u8{}, ta), Error.Invalid_Size)
	testing.expect_value(t, import_recovery(nil, snap, ta), Error.Invalid_Request)

	bad_magic, merr := make([]u8, len(snap), ta)
	testing.expect(t, merr == nil)
	if merr == nil {
		copy(bad_magic, snap)
		bad_magic[0] = 'X'
		target: Wallet_Calls_Handler
		testing.expect_value(
			t, import_recovery(&target, bad_magic, ta), Error.Invalid_Request,
		)
		testing.expect_value(t, target.batch_count, 0)
		wallet_handler_destroy(&target, ta)
		delete(bad_magic, ta)
	}
	truncated_err := import_recovery(&h, snap[:len(snap) - 1], ta)
	testing.expect(t, truncated_err != Error.None)
	trailing, terr := make([]u8, len(snap) + 1, ta)
	testing.expect(t, terr == nil)
	if terr == nil {
		copy(trailing, snap)
		trailing[len(snap)] = 0
		testing.expect_value(t, import_recovery(&h, trailing, ta), Error.Invalid_Request)
		delete(trailing, ta)
	}
	status, serr := handle_get_calls_status(&h, WH_ORIGIN_A, "b1", ta)
	testing.expect_value(t, serr, Error.None)
	testing.expect(t, status.status == .Pending && status.id == "b1")
	calls_status_result_destroy(&status, ta)
	delete(snap, ta)
	wallet_handler_destroy(&h, ta)
	test_track_clean(t, &track)
}
