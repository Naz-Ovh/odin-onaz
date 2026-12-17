package evm_rpc

import "core:testing"
import "core:time"

// Optional live WebSocket check: run with
// -define:EVM_WS_URL=wss://... (or ws://127.0.0.1:8546). Skipped when empty.
EVM_WS_URL :: #config(EVM_WS_URL, "")

@(test)
test_live_ws_subscription_smoke :: proc(t: ^testing.T) {
	if EVM_WS_URL == "" {
		return
	}
	opts := WS_TRANSPORT_DEFAULT
	opts.connect.connect_timeout = 10 * time.Second
	opts.connect.read_timeout = 10 * time.Second
	opts.connect.write_timeout = 10 * time.Second
	wt := ws_transport_init(EVM_WS_URL, opts)
	c := client_init(wt)
	defer client_destroy(&c)
	id, e0 := chain_id(&c)
	if e0 != nil {
		testing.expect(t, false, "live ws chain_id failed")
		return
	}
	testing.expect(t, id > 0)
	sub, e1 := subscribe_new_heads(&c)
	if e1 != nil {
		testing.expect(t, false, "live ws subscribe_new_heads failed")
		return
	}
	defer subscription_destroy(&sub)
	event, e2 := subscription_next(&c, &sub)
	if e2 != nil {
		testing.expect(t, false, "live ws subscription_next failed")
		return
	}
	defer subscription_event_destroy(&event)
	header, ok := event.(Block_Header)
	testing.expect(t, ok)
	if ok {
		_, has_number := header.number.?
		testing.expect(t, has_number)
	}
	testing.expect(t, unsubscribe(&c, &sub) == nil, "live ws unsubscribe failed")
}
