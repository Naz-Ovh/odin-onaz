#+build js
package main

import browser "onaz:chain/evm/rpc/browser"
import client "onaz:chain/evm/client"
import rpc "onaz:chain/evm/rpc"
import tx "onaz:chain/evm/tx"
import types "onaz:chain/evm/types"
import wallet_browser "onaz:chain/wallet/browser"

tx_host_begin :: proc(
	user: rawptr,
	method: string,
	params_user: rawptr,
	params_build: rpc.Async_Params_Builder,
) -> (u64, rpc.Error) {
	s := (^Sample)(user)
	return browser.fetch_adapter_begin_builder(&s.fetch, method, params_user, params_build)
}

process_action :: proc(s: ^Sample, act: client.Async_Tx_Action) {
	if s == nil || s.done {
		return
	}
	if s.phase != 1 {
		fail(s, .Phase2ActionAttempt)
		return
	}
	switch act.kind {
	case .Send:
		if act.method == "eth_sendRawTransaction" && !s.armed {
			fail(s, .DispatchBeforeCommit)
			return
		}
		id, berr := client.async_tx_begin_host(&s.tx, act, tx_host_begin, s)
		if berr != nil {
			cleanup_err := client.async_tx_on_send_failed(&s.tx, act, nil)
			destroy_client_error(cleanup_err, s.allocator)
			destroy_client_error(berr, s.allocator)
			fail(s, .TxActionError)
			return
		}
		serr := client.async_tx_on_sent(&s.tx, act, id)
		if serr != nil {
			destroy_client_error(serr, s.allocator)
			fail(s, .TxActionError)
			return
		}
		s.tx_request_id = id
		s.tx_active = true
		if act.method == "eth_sendRawTransaction" {
			signal_phase1_handoff(s)
		}
	case .Approve:
		next, aerr := client.async_tx_approve(&s.evm_client, &s.tx, act.approval_token, true)
		if aerr != nil {
			destroy_client_error(aerr, s.allocator)
			fail(s, .TxActionError)
			return
		}
		process_action(s, next)
	case .Submitted, .Cancelled, .None:
		fail(s, .UnsupportedAction)
	}
}

handle_recovery_event :: proc(s: ^Sample, ev: client.Async_Tx_Recovery_Event) {
	if s == nil || s.done {
		return
	}
	switch ev.kind {
	case .Prepare:
		if len(ev.record) == 0 || len(ev.record) > len(s.record_buf) {
			fail(s, .PrepareEvent)
			return
		}
		if ev.attempt.hash != s.expected_hash || ev.prepare_generation == 0 {
			fail(s, .PrepareHash)
			return
		}
		copy(s.record_buf[:len(ev.record)], ev.record)
		s.record_len = len(ev.record)
		s.attempt_hash = ev.attempt.hash
		s.prepare_generation = ev.prepare_generation
		op_id, status := wallet_browser.wallet_storage_save(
			&s.storage,
			s.record_buf[:s.record_len],
			0,
		)
		if status != .Ok {
			fail(s, .PrepareSaveStart)
			return
		}
		s.save_op_id = op_id
		s.step = .Phase1StorageSave
		save := client.Async_Tx_Recovery_Save{
			prepare_generation = ev.prepare_generation,
			storage_session    = s.session_token,
			op_id              = op_id,
			next_revision      = 1,
		}
		rerr := client.async_tx_recovery_register_save(&s.evm_client, &s.recovery, s.caller, save)
		if rerr != nil {
			destroy_client_error(rerr, s.allocator)
			fail(s, .SaveRegister)
			return
		}
		ok_check(s)
	case .Action:
		process_action(s, ev.action)
	case .None, .Submitted, .Unknown:
		fail(s, .TxRecoveryReply)
	}
}

phase1_initial_load_not_found :: proc(s: ^Sample, event: wallet_browser.Wallet_Storage_Event) {
	if event.revision != 0 || len(event.bytes) != 0 {
		fail(s, .InitialLoadEvent)
		return
	}
	ok_check(s)
	s.phase = 1
	s.step = .Phase1Running
	act, terr := client.async_tx_start(
		&s.evm_client,
		&s.tx,
		client.Tx_Request{
			to    = s.recipient,
			value = types.u256_from_u64(1),
			kind  = tx.Tx_Type.Eip_1559,
		},
		s.allocator,
	)
	if terr != nil {
		destroy_client_error(terr, s.allocator)
		fail(s, .TxStart)
		return
	}
	process_action(s, act)
}

reject_bad_commits :: proc(s: ^Sample, commit: client.Async_Tx_Recovery_Commit) -> bool {
	bad := [4]client.Async_Tx_Recovery_Commit{commit, commit, commit, commit}
	bad[0].storage_session += 1
	bad[1].op_id += 1
	bad[2].prepare_generation += 1
	bad[3].revision += 1
	for candidate in bad {
		_, err := client.async_tx_recovery_arm(&s.evm_client, &s.recovery, s.caller, candidate)
		if err == nil {
			fail(s, .BadCommitAccepted)
			return false
		}
		destroy_client_error(err, s.allocator)
	}
	return true
}

phase1_storage_save_event :: proc(s: ^Sample, event: wallet_browser.Wallet_Storage_Event) {
	if event.operation != .Save || event.op_id != s.save_op_id ||
		event.status != .Ok || event.revision != 1 || len(event.bytes) != 0 {
		fail(s, .StorageSaveEvent)
		return
	}
	ok_check(s)
	commit := client.Async_Tx_Recovery_Commit{
		prepare_generation = s.prepare_generation,
		storage_session    = s.session_token,
		op_id              = event.op_id,
		revision           = event.revision,
		record             = s.record_buf[:s.record_len],
	}
	if !reject_bad_commits(s, commit) {
		return
	}
	act, aerr := client.async_tx_recovery_arm(&s.evm_client, &s.recovery, s.caller, commit)
	if aerr != nil {
		destroy_client_error(aerr, s.allocator)
		fail(s, .ArmCorrect)
		return
	}
	if act.kind != .Send || act.method != "eth_sendRawTransaction" {
		fail(s, .ArmAction)
		return
	}
	s.armed = true
	s.step = .Phase1Running
	process_action(s, act)
}
