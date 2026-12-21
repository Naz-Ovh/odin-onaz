#+build js
package main

import browser "onaz:chain/evm/rpc/browser"
import client "onaz:chain/evm/client"

tx_fetch_event :: proc(user: rawptr, event: browser.Adapter_Event) {
	s := (^Sample)(user)
	if s == nil || s.done {
		return
	}
	if s.phase == 1 && s.tx_active && event.id == s.tx_request_id {
		s.tx_active = false
		s.tx_request_id = 0
		reply := client.Async_Tx_Reply{
			request_id = event.id,
			result     = event.result,
			err        = event.err,
		}
		ev, rerr := client.async_tx_recovery_on_reply(
			&s.evm_client,
			&s.recovery,
			s.caller,
			reply,
		)
		if rerr != nil {
			destroy_client_error(rerr, s.allocator)
			fail(s, .TxRecoveryReply)
			return
		}
		handle_recovery_event(s, ev)
		return
	}
	if s.phase == 2 && s.step == .Phase2ChainCheck && event.id == s.chain_request_id {
		handle_chain_reply(s, event)
		return
	}
	if s.phase == 2 && s.step == .Phase2ReceiptWait && event.id == s.receipt_request_id {
		handle_receipt_reply(s, event)
		return
	}
	fail(s, .UnexpectedFetchEvent)
}
