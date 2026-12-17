package evm_rpc

import "base:runtime"
import "core:strings"
import "core:testing"
import types "onaz:chain/evm/types"

SUB_NEW_HEADS_ID :: "0xcd0c3e8af590364c09d0fa6a1210faf5"
SUB_LOGS_ID :: "0xcd0c3e8af590364c09d0fa6a1210faf6"
SUB_PENDING_ID :: "0xcd0c3e8af590364c09d0fa6a1210faf7"

// Recorded-style geth eth_subscription notifications.
NEW_HEADS_NOTIFICATION_A :: `{"jsonrpc":"2.0","method":"eth_subscription","params":{"subscription":"0xcd0c3e8af590364c09d0fa6a1210faf5","result":{"baseFeePerGas":"0x3b9aca00","difficulty":"0x0","extraData":"0x","gasLimit":"0x1c9c380","gasUsed":"0x5208","hash":"0x88e96d4537bea4d9c05d12549907b32561d3bf31f45aae734cdc119f13406cb6","logsBloom":"0x00","miner":"0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266","nonce":"0x0000000000000000","number":"0x103a8b7","parentHash":"0x5c504ed432cb51138bcf09aa5e8a410dd4a1e204ef84bfed1be16dfba1b22060","receiptsRoot":"0x5c504ed432cb51138bcf09aa5e8a410dd4a1e204ef84bfed1be16dfba1b22060","sha3Uncles":"0x5c504ed432cb51138bcf09aa5e8a410dd4a1e204ef84bfed1be16dfba1b22060","size":"0x21c","stateRoot":"0x5c504ed432cb51138bcf09aa5e8a410dd4a1e204ef84bfed1be16dfba1b22060","timestamp":"0x66f0c0a0","transactionsRoot":"0x5c504ed432cb51138bcf09aa5e8a410dd4a1e204ef84bfed1be16dfba1b22060","uncles":[]}}}`

NEW_HEADS_NOTIFICATION_B :: `{"jsonrpc":"2.0","method":"eth_subscription","params":{"subscription":"0xcd0c3e8af590364c09d0fa6a1210faf5","result":{"baseFeePerGas":"0x3b9aca00","difficulty":"0x0","extraData":"0x","gasLimit":"0x1c9c380","gasUsed":"0x5208","hash":"0x88e96d4537bea4d9c05d12549907b32561d3bf31f45aae734cdc119f13406cb6","logsBloom":"0x00","miner":"0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266","nonce":"0x0000000000000000","number":"0x103a8b8","parentHash":"0x5c504ed432cb51138bcf09aa5e8a410dd4a1e204ef84bfed1be16dfba1b22060","receiptsRoot":"0x5c504ed432cb51138bcf09aa5e8a410dd4a1e204ef84bfed1be16dfba1b22060","sha3Uncles":"0x5c504ed432cb51138bcf09aa5e8a410dd4a1e204ef84bfed1be16dfba1b22060","size":"0x21c","stateRoot":"0x5c504ed432cb51138bcf09aa5e8a410dd4a1e204ef84bfed1be16dfba1b22060","timestamp":"0x66f0c0a0","transactionsRoot":"0x5c504ed432cb51138bcf09aa5e8a410dd4a1e204ef84bfed1be16dfba1b22060","uncles":[]}}}`

LOGS_NOTIFICATION :: `{"jsonrpc":"2.0","method":"eth_subscription","params":{"subscription":"0xcd0c3e8af590364c09d0fa6a1210faf6","result":{"address":"0x70997970c51812dc3a010c7d01b50e0d17dc79c8","topics":["0x5c504ed432cb51138bcf09aa5e8a410dd4a1e204ef84bfed1be16dfba1b22060"],"data":"0x0000000000000000000000000000000000000000000000000000000000000001","blockNumber":"0x103a8b7","transactionHash":"0x5c504ed432cb51138bcf09aa5e8a410dd4a1e204ef84bfed1be16dfba1b22060","transactionIndex":"0x0","blockHash":"0x88e96d4537bea4d9c05d12549907b32561d3bf31f45aae734cdc119f13406cb6","logIndex":"0x0","removed":false}}}`

PENDING_TX_NOTIFICATION :: `{"jsonrpc":"2.0","method":"eth_subscription","params":{"result":"0x5c504ed432cb51138bcf09aa5e8a410dd4a1e204ef84bfed1be16dfba1b22060","subscription":"0xcd0c3e8af590364c09d0fa6a1210faf7"}}`

WS_RESP_CHAIN_ID :: `{"jsonrpc":"2.0","id":1,"result":"0x1"}`
WS_RESP_SUB_NEW_HEADS :: `{"jsonrpc":"2.0","id":2,"result":"0xcd0c3e8af590364c09d0fa6a1210faf5"}`
WS_RESP_UNSUB_3 :: `{"jsonrpc":"2.0","id":3,"result":true}`

@(private)
Scripted_Frames :: struct {
	sent:     [dynamic]string,
	incoming: []string,
	next_in:  int,
}

@(private)
scripted_send :: proc(user: rawptr, text: string) -> Error {
	f := (^Scripted_Frames)(user)
	cloned, cerr := strings.clone(text, context.allocator)
	if cerr != nil {
		return Decode_Error.Allocation_Failed
	}
	if _, aerr := append(&f.sent, cloned); aerr != nil {
		delete(cloned, context.allocator)
		return Decode_Error.Allocation_Failed
	}
	return nil
}

@(private)
scripted_recv :: proc(user: rawptr, allocator: runtime.Allocator) -> ([]u8, Error) {
	f := (^Scripted_Frames)(user)
	if f.next_in >= len(f.incoming) {
		return nil, Transport_Error.Ws_Failed
	}
	s := f.incoming[f.next_in]
	f.next_in += 1
	out, aerr := make([]u8, len(s), allocator)
	if aerr != nil {
		return nil, Decode_Error.Allocation_Failed
	}
	copy(out, transmute([]u8)s)
	return out, nil
}

@(private)
scripted_source :: proc(f: ^Scripted_Frames) -> Ws_Frame_Source {
	return Ws_Frame_Source{
		user      = rawptr(f),
		send_text = scripted_send,
		recv_text = scripted_recv,
	}
}

@(private)
scripted_frames_destroy :: proc(f: ^Scripted_Frames) {
	for s in f.sent {
		delete(s, context.allocator)
	}
	delete(f.sent)
	f.sent = nil
}

@(private, require_results)
fake_notification :: proc(sub_id, result_raw: string) -> Subscription_Notification {
	s, _ := strings.clone(sub_id, context.allocator)
	r, _ := strings.clone(result_raw, context.allocator)
	return Subscription_Notification{sub_id = s, result_raw = r}
}

@(test)
test_parse_subscription_notifications :: proc(t: ^testing.T) {
	id1, raw1, e1 := parse_subscription_notification(NEW_HEADS_NOTIFICATION_A)
	testing.expect(t, e1 == nil)
	testing.expect_value(t, id1, SUB_NEW_HEADS_ID)
	testing.expect(t, strings.has_prefix(raw1, `{"baseFeePerGas":`))
	testing.expect(t, strings.has_suffix(raw1, `"uncles":[]}`))
	delete(id1)
	delete(raw1)

	id2, raw2, e2 := parse_subscription_notification(LOGS_NOTIFICATION)
	testing.expect(t, e2 == nil)
	testing.expect_value(t, id2, SUB_LOGS_ID)
	testing.expect(t, strings.has_prefix(raw2, `{"address":`))
	testing.expect(t, strings.has_suffix(raw2, `"removed":false}`))
	delete(id2)
	delete(raw2)

	id3, raw3, e3 := parse_subscription_notification(PENDING_TX_NOTIFICATION)
	testing.expect(t, e3 == nil)
	testing.expect_value(t, id3, SUB_PENDING_ID)
	testing.expect_value(t, raw3, `"0x5c504ed432cb51138bcf09aa5e8a410dd4a1e204ef84bfed1be16dfba1b22060"`)
	delete(id3)
	delete(raw3)

	bad := []string{
		`not json`,
		`{"jsonrpc":"2.0","id":1,"result":"0x1"}`,
		`{"jsonrpc":"1.0","method":"eth_subscription","params":{"subscription":"0x1","result":{}}}`,
		`{"jsonrpc":"2.0","method":"eth_newHeads","params":{"subscription":"0x1","result":{}}}`,
		`{"jsonrpc":"2.0","method":"eth_subscription","params":{"subscription":"0x1"}}`,
		`{"jsonrpc":"2.0","method":"eth_subscription","params":{"result":{}}}`,
		`{"jsonrpc":"2.0","method":"eth_subscription","params":[]}`,
	}
	for raw in bad {
		sid, res, err := parse_subscription_notification(raw)
		testing.expect(t, err != nil)
		testing.expect_value(t, sid, "")
		testing.expect_value(t, res, "")
	}
}

@(test)
test_subscription_queue_bounded :: proc(t: ^testing.T) {
	q0: Subscription_Queue
	testing.expect_value(t, subscription_queue_len(&q0), 0)
	_, empty_ok := subscription_queue_pop(&q0)
	testing.expect(t, !empty_ok)
	subscription_queue_destroy(&q0)

	q := subscription_queue_init(2)
	defer subscription_queue_destroy(&q)
	n1 := fake_notification("0x1", `{"a":1}`)
	n2 := fake_notification("0x2", `{"a":2}`)
	n3 := fake_notification("0x3", `{"a":3}`)
	testing.expect(t, subscription_queue_push(&q, n1) == nil)
	testing.expect(t, subscription_queue_push(&q, n2) == nil)
	overflow := subscription_queue_push(&q, n3)
	testing.expect(t, overflow == Transport_Error.Subscription_Queue_Full)
	testing.expect_value(t, subscription_queue_len(&q), 2)
	subscription_notification_destroy(&n3)
	got, ok := subscription_queue_pop(&q)
	testing.expect(t, ok)
	testing.expect_value(t, got.sub_id, "0x1")
	testing.expect_value(t, got.result_raw, `{"a":1}`)
	subscription_notification_destroy(&got)
	testing.expect_value(t, subscription_queue_len(&q), 1)
}

@(test)
test_ws_interleaved_response_and_notifications :: proc(t: ^testing.T) {
	frames := Scripted_Frames{
		incoming = []string{
			NEW_HEADS_NOTIFICATION_A,
			NEW_HEADS_NOTIFICATION_B,
			WS_RESP_CHAIN_ID,
			WS_RESP_SUB_NEW_HEADS,
			WS_RESP_UNSUB_3,
		},
	}
	defer scripted_frames_destroy(&frames)
	wt := ws_transport_init_frames(scripted_source(&frames))
	c := client_init(wt)
	defer client_destroy(&c)

	cid, e0 := chain_id(&c)
	testing.expect(t, e0 == nil && cid == 1)
	sub, e1 := subscribe_new_heads(&c)
	testing.expect(t, e1 == nil)
	testing.expect_value(t, sub.id, SUB_NEW_HEADS_ID)
	testing.expect(t, sub.kind == .New_Heads && sub.active)

	ev1, e2 := subscription_next(&c, &sub)
	testing.expect(t, e2 == nil)
	h1, ok1 := ev1.(Block_Header)
	testing.expect(t, ok1)
	if ok1 {
		testing.expect_value(t, h1.number.(u64), u64(0x103a8b7))
		testing.expect(t, h1.hash.(types.Hash) == test_hash(TEST_BLOCK_HASH_HEX))
		testing.expect(t, h1.parent_hash == test_hash(TEST_TX_HASH_HEX))
		testing.expect_value(t, h1.timestamp, u64(0x66f0c0a0))
		testing.expect(t, types.u256_eq(h1.base_fee_per_gas.(types.U256), types.u256_from_u64(0x3b9aca00)))
	}
	subscription_event_destroy(&ev1)

	ev2, e3 := subscription_next(&c, &sub)
	testing.expect(t, e3 == nil)
	h2, ok2 := ev2.(Block_Header)
	testing.expect(t, ok2)
	if ok2 {
		testing.expect_value(t, h2.number.(u64), u64(0x103a8b8))
	}
	subscription_event_destroy(&ev2)

	ue := unsubscribe(&c, &sub)
	testing.expect(t, ue == nil)
	testing.expect(t, !sub.active)
	subscription_destroy(&sub)

	testing.expect_value(t, len(frames.sent), 3)
	testing.expect(t, strings.contains(frames.sent[0], `"method":"eth_chainId"`))
	testing.expect(t, strings.contains(frames.sent[1], `"method":"eth_subscribe"`))
	testing.expect(t, strings.contains(frames.sent[1], `"newHeads"`))
	testing.expect(t, strings.contains(frames.sent[2], `"method":"eth_unsubscribe"`))
	testing.expect(t, strings.contains(frames.sent[2], SUB_NEW_HEADS_ID))
}

@(test)
test_ws_subscription_logs_and_pending :: proc(t: ^testing.T) {
	frames := Scripted_Frames{
		incoming = []string{
			`{"jsonrpc":"2.0","id":1,"result":"0xcd0c3e8af590364c09d0fa6a1210faf6"}`,
			LOGS_NOTIFICATION,
			`{"jsonrpc":"2.0","id":2,"result":true}`,
			`{"jsonrpc":"2.0","id":3,"result":"0xcd0c3e8af590364c09d0fa6a1210faf7"}`,
			PENDING_TX_NOTIFICATION,
			`{"jsonrpc":"2.0","id":4,"result":true}`,
		},
	}
	defer scripted_frames_destroy(&frames)
	wt := ws_transport_init_frames(scripted_source(&frames))
	c := client_init(wt)
	defer client_destroy(&c)

	to := test_addr(ADDR_TO)
	topic := test_hash(TEST_TX_HASH_HEX)
	filter := Log_Filter{
		from_block = u64(0),
		to_block   = Block_Tag_Name.Latest,
		address    = to,
		topics     = []Maybe(types.Hash){topic},
	}
	log_sub, e0 := subscribe_logs(&c, filter)
	testing.expect(t, e0 == nil)
	testing.expect_value(t, log_sub.id, SUB_LOGS_ID)
	testing.expect(t, log_sub.kind == .Logs && log_sub.active)
	lev, e1 := subscription_next(&c, &log_sub)
	testing.expect(t, e1 == nil)
	log_val, log_ok := lev.(Log)
	testing.expect(t, log_ok)
	if log_ok {
		testing.expect(t, log_val.address == to)
		testing.expect_value(t, len(log_val.topics), 1)
		testing.expect(t, log_val.topics[0] == topic)
		testing.expect_value(t, len(log_val.data), 32)
		testing.expect_value(t, log_val.block_number.(u64), u64(0x103a8b7))
		testing.expect(t, !log_val.removed)
	}
	subscription_event_destroy(&lev)
	testing.expect(t, unsubscribe(&c, &log_sub) == nil)
	testing.expect(t, !log_sub.active)
	subscription_destroy(&log_sub)

	pending_sub, e2 := subscribe_pending_txs(&c)
	testing.expect(t, e2 == nil)
	testing.expect_value(t, pending_sub.id, SUB_PENDING_ID)
	testing.expect(t, pending_sub.kind == .New_Pending_Transactions && pending_sub.active)
	pev, e3 := subscription_next(&c, &pending_sub)
	testing.expect(t, e3 == nil)
	got_hash, hash_ok := pev.(types.Hash)
	testing.expect(t, hash_ok && got_hash == test_hash(TEST_TX_HASH_HEX))
	subscription_event_destroy(&pev)
	testing.expect(t, unsubscribe(&c, &pending_sub) == nil)
	subscription_destroy(&pending_sub)

	testing.expect_value(t, len(frames.sent), 4)
	testing.expect(t, strings.contains(frames.sent[0], `"method":"eth_subscribe"`))
	testing.expect(t, strings.contains(frames.sent[0], `"logs"`))
	testing.expect(t, strings.contains(frames.sent[0], ADDR_TO))
	testing.expect(t, strings.contains(frames.sent[2], `"method":"eth_subscribe"`))
	testing.expect(t, strings.contains(frames.sent[2], `"newPendingTransactions"`))
}

@(test)
test_ws_transport_queue_overflow_error :: proc(t: ^testing.T) {
	frames := Scripted_Frames{
		incoming = []string{
			NEW_HEADS_NOTIFICATION_A,
			NEW_HEADS_NOTIFICATION_B,
			NEW_HEADS_NOTIFICATION_A,
			WS_RESP_CHAIN_ID,
		},
	}
	defer scripted_frames_destroy(&frames)
	opts := Ws_Transport_Options{queue_capacity = 2}
	wt := ws_transport_init_frames(scripted_source(&frames), opts)
	c := client_init(wt)
	defer client_destroy(&c)

	_, err := chain_id(&c)
	testing.expect(t, err == Transport_Error.Subscription_Queue_Full)
}

@(test)
test_ws_subscription_errors_and_unsubscribe_false :: proc(t: ^testing.T) {
	frames := Scripted_Frames{
		incoming = []string{
			`{"jsonrpc":"2.0","id":1,"result":"0xsub1"}`,
			`{"jsonrpc":"2.0","id":2,"result":false}`,
			`{"jsonrpc":"2.0","id":3,"result":"0xsub2"}`,
			WS_RESP_CHAIN_ID,
		},
	}
	defer scripted_frames_destroy(&frames)
	wt := ws_transport_init_frames(scripted_source(&frames))
	c := client_init(wt)
	defer client_destroy(&c)

	sub, e0 := subscribe_new_heads(&c)
	testing.expect(t, e0 == nil)
	false_unsub := unsubscribe(&c, &sub)
	testing.expect(t, false_unsub == Transport_Error.Subscription_Not_Found)
	testing.expect(t, sub.active)
	subscription_destroy(&sub)

	sub2, e1 := subscribe_new_heads(&c)
	testing.expect(t, e1 == nil)
	// Waiting for a notification while a response frame arrives is invalid.
	_, next_err := subscription_next(&c, &sub2)
	testing.expect(t, next_err == Decode_Error.Invalid_Envelope)
	subscription_destroy(&sub2)
}
