package main

import "base:runtime"
import "core:fmt"
import "core:strings"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

NEW_HEADS_NOTIFICATION :: `{"jsonrpc":"2.0","method":"eth_subscription","params":{"subscription":"0xcd0c3e8af590364c09d0fa6a1210faf5","result":{"baseFeePerGas":"0x3b9aca00","gasLimit":"0x1c9c380","gasUsed":"0x5208","hash":"0x88e96d4537bea4d9c05d12549907b32561d3bf31f45aae734cdc119f13406cb6","miner":"0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266","number":"0x103a8b7","parentHash":"0x5c504ed432cb51138bcf09aa5e8a410dd4a1e204ef84bfed1be16dfba1b22060","timestamp":"0x66f0c0a0"}}}`

Frames :: struct {
	incoming: []string,
	next_in:  int,
}

frames_send :: proc(user: rawptr, text: string) -> rpc.Error {
	_ = user
	_ = text
	return nil
}

frames_recv :: proc(user: rawptr, allocator: runtime.Allocator) -> ([]u8, rpc.Error) {
	f := (^Frames)(user)
	if f.next_in >= len(f.incoming) {
		return nil, rpc.Transport_Error.Ws_Failed
	}
	s := f.incoming[f.next_in]
	f.next_in += 1
	out, aerr := make([]u8, len(s), allocator)
	if aerr != nil {
		return nil, rpc.Decode_Error.Allocation_Failed
	}
	copy(out, transmute([]u8)s)
	return out, nil
}

main :: proc() {
	// Offline mock transport with recorded-style geth/anvil responses.
	mock := rpc.Mock_Transport{
		entries = []rpc.Mock_Entry{
			{
				method   = "eth_chainId",
				params   = "[]",
				response = `{"jsonrpc":"2.0","id":1,"result":"0x1"}`,
			},
			{
				method   = "eth_getBalance",
				params   = `["0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266","latest"]`,
				response = `{"jsonrpc":"2.0","id":2,"result":"0x1bc16d674ec80000"}`,
			},
		},
	}
	// Live HTTP construction (uncomment to use a real endpoint):
	//   ht := rpc.http_transport_init("https://eth.llamarpc.com")
	//   c := rpc.client_init(ht)
	//   defer rpc.client_destroy(&c)
	c := rpc.client_init(mock)
	defer rpc.client_destroy(&c)

	// High-level: one call per JSON-RPC method.
	cid, err := rpc.chain_id(&c)
	if err != nil {
		fmt.eprintln("chain_id failed")
		return
	}
	fmt.println("chain_id:", cid)

	addr, aerr := rpc.parse_data_address("0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266")
	if aerr != nil {
		fmt.eprintln("bad address")
		return
	}
	bal, berr := rpc.get_balance(&c, addr, rpc.Block_Tag_Name.Latest)
	if berr != nil {
		fmt.eprintln("get_balance failed")
		return
	}
	bal_hex := types.u256_to_hex_string(bal)
	defer delete(bal_hex)
	fmt.println("balance:", bal_hex)

	// Low-level: build the same request, send it and inspect raw JSON.
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	rpc.request_begin(&b, 7, "eth_getBalance")
	rpc.param_address(&b, addr)
	rpc.param_block_tag(&b, rpc.Block_Tag_Name.Latest)
	rpc.request_end(&b)
	raw_response, terr := rpc.transport_send(c.transport, transmute([]u8)strings.to_string(b))
	if terr != nil {
		fmt.eprintln("transport_send failed")
		return
	}
	defer delete(raw_response)
	resp, perr := rpc.parse_response(string(raw_response))
	if perr != nil {
		fmt.eprintln("parse_response failed")
		return
	}
	defer rpc.rpc_response_destroy(&resp)
	if _, has_err := resp.error.?; has_err {
		fmt.eprintln("rpc error")
		return
	}
	fmt.println("raw result:", resp.result)

	// WebSocket pub/sub through an in-memory frame source (no sockets).
	// Live alternative:
	//   ws_client := rpc.client_init(rpc.ws_transport_init("wss://..."))
	frames := Frames{
		incoming = []string{
			`{"jsonrpc":"2.0","id":1,"result":"0xcd0c3e8af590364c09d0fa6a1210faf5"}`,
			NEW_HEADS_NOTIFICATION,
			`{"jsonrpc":"2.0","id":2,"result":true}`,
		},
	}
	ws_transport := rpc.ws_transport_init_frames(rpc.Ws_Frame_Source{
		user      = rawptr(&frames),
		send_text = frames_send,
		recv_text = frames_recv,
	})
	ws_client := rpc.client_init(ws_transport)
	defer rpc.client_destroy(&ws_client)

	// High-level subscription: subscribe, receive one event, unsubscribe.
	sub, sub_err := rpc.subscribe_new_heads(&ws_client)
	if sub_err != nil {
		fmt.eprintln("subscribe_new_heads failed")
		return
	}
	defer rpc.subscription_destroy(&sub)
	event, next_err := rpc.subscription_next(&ws_client, &sub)
	if next_err != nil {
		fmt.eprintln("subscription_next failed")
		return
	}
	if header, ok := event.(rpc.Block_Header); ok {
		if number, has_number := header.number.?; has_number {
			fmt.printf("new head number: 0x%x\n", number)
		}
	}
	rpc.subscription_event_destroy(&event)
	if unsub_err := rpc.unsubscribe(&ws_client, &sub); unsub_err != nil {
		fmt.eprintln("unsubscribe failed")
		return
	}
	fmt.println("unsubscribed:", !sub.active)

	// Low-level: parse the same notification and round-trip it through the
	// bounded queue type.
	sub_id, result_raw, parse_err := rpc.parse_subscription_notification(NEW_HEADS_NOTIFICATION)
	if parse_err != nil {
		fmt.eprintln("parse_subscription_notification failed")
		return
	}
	q := rpc.subscription_queue_init(2)
	defer rpc.subscription_queue_destroy(&q)
	note := rpc.Subscription_Notification{sub_id = sub_id, result_raw = result_raw}
	if push_err := rpc.subscription_queue_push(&q, note); push_err != nil {
		delete(sub_id)
		delete(result_raw)
		fmt.eprintln("subscription_queue_push failed")
		return
	}
	popped, popped_ok := rpc.subscription_queue_pop(&q)
	if popped_ok {
		fmt.println("queued subscription:", popped.sub_id)
		fmt.println("queued result:", popped.result_raw)
		rpc.subscription_notification_destroy(&popped)
	}
}
