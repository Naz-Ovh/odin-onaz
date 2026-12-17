package sol_rpc

import "base:runtime"
import "core:strings"
import "core:testing"
import core "onaz:chain/solana/core"

ACCOUNT_NOTIFICATION :: `{"jsonrpc":"2.0","method":"accountNotification","params":{"result":{"context":{"slot":341198745},"value":{"data":["AQIDBA==","base64"],"executable":false,"lamports":2039280,"owner":"TokenkegQfeZyiNwAJbNbGKPFXCWuBvf9Ss623VQ5DA","rentEpoch":18446744073709551615,"space":165}},"subscription":23784}}`

SIGNATURE_NOTIFICATION :: `{"jsonrpc":"2.0","method":"signatureNotification","params":{"result":{"context":{"slot":341198745},"value":{"err":null}},"subscription":23785}}`

LOGS_NOTIFICATION :: `{"jsonrpc":"2.0","method":"logsNotification","params":{"result":{"context":{"slot":341198745},"value":{"signature":"2NWBnh9cm5Zdyn9rfu2XWupZG6m5upHmVQTybNX8ywXabKDnkUBN34kuR3sHytyMMoB6Kvg5tgSkxk6QFS7YzTC5","err":null,"logs":["Program 11111111111111111111111111111111 invoke [1]","Program 11111111111111111111111111111111 success"]}},"subscription":23786}}`

SLOT_NOTIFICATION :: `{"jsonrpc":"2.0","method":"slotNotification","params":{"result":{"context":{"slot":341198745},"value":341198745},"subscription":23787}}`

@(private)
Scripted_Frames :: struct {
	sent:     [dynamic]string,
	incoming: []string,
	next_in:  int,
}

@(private)
scripted_send :: proc(user: rawptr, text: string) -> Error {
	frames := (^Scripted_Frames)(user)
	cloned, cer := strings.clone(text, context.allocator)
	if cer != nil {
		return Decode_Error.Allocation_Failed
	}
	if _, aerr := append(&frames.sent, cloned); aerr != nil {
		delete(cloned, context.allocator)
		return Decode_Error.Allocation_Failed
	}
	return nil
}

@(private)
scripted_recv :: proc(user: rawptr, allocator: runtime.Allocator) -> ([]u8, Error) {
	frames := (^Scripted_Frames)(user)
	if frames.next_in >= len(frames.incoming) {
		return nil, Transport_Error.Ws_Failed
	}
	frame := frames.incoming[frames.next_in]
	frames.next_in += 1
	out, aerr := make([]u8, len(frame), allocator)
	if aerr != nil {
		return nil, Decode_Error.Allocation_Failed
	}
	copy(out, transmute([]u8)frame)
	return out, nil
}

@(private)
scripted_source :: proc(frames: ^Scripted_Frames) -> Ws_Frame_Source {
	return Ws_Frame_Source{
		user      = rawptr(frames),
		send_text = scripted_send,
		recv_text = scripted_recv,
	}
}

@(private)
scripted_frames_destroy :: proc(frames: ^Scripted_Frames) {
	for s in frames.sent {
		delete(s)
	}
	delete(frames.sent)
	frames.sent = nil
}

@(test)
test_account_subscription_notification :: proc(t: ^testing.T) {
	frames := Scripted_Frames{
		incoming = []string{
			`{"jsonrpc":"2.0","id":1,"result":23784}`,
			ACCOUNT_NOTIFICATION,
			`{"jsonrpc":"2.0","id":2,"result":true}`,
		},
	}
	defer scripted_frames_destroy(&frames)
	wt := ws_transport_init_frames(scripted_source(&frames))
	c := client_init(wt)
	defer client_destroy(&c)

	sub, e0 := account_subscribe(&c, test_pubkey(TEST_PAYER))
	testing.expect(t, e0 == nil)
	testing.expect_value(t, sub.id, "23784")
	testing.expect(t, sub.kind == .Account && sub.active)
	update, e1 := account_next(&c, &sub)
	testing.expect(t, e1 == nil)
	testing.expect_value(t, update.ctx.slot, u64(341198745))
	testing.expect_value(t, len(update.value.data), 4)
	testing.expect_value(t, update.value.lamports, u64(2039280))
	account_update_destroy(&update)
	testing.expect(t, unsubscribe(&c, &sub) == nil)
	testing.expect(t, !sub.active)
	subscription_destroy(&sub)
	testing.expect_value(t, len(frames.sent), 2)
	testing.expect(t, strings.contains(frames.sent[0], `"method":"accountSubscribe"`))
	testing.expect(t, strings.contains(frames.sent[0], TEST_PAYER))
	testing.expect(t, strings.contains(frames.sent[1], `"method":"accountUnsubscribe"`))
	testing.expect(t, strings.contains(frames.sent[1], "23784"))
}

@(test)
test_signature_subscription_notification :: proc(t: ^testing.T) {
	frames := Scripted_Frames{
		incoming = []string{
			`{"jsonrpc":"2.0","id":1,"result":23785}`,
			SIGNATURE_NOTIFICATION,
			`{"jsonrpc":"2.0","id":2,"result":true}`,
		},
	}
	defer scripted_frames_destroy(&frames)
	wt := ws_transport_init_frames(scripted_source(&frames))
	c := client_init(wt)
	defer client_destroy(&c)

	sub, e0 := signature_subscribe(&c, test_signature(TEST_SIGNATURE), .Confirmed)
	testing.expect(t, e0 == nil)
	testing.expect_value(t, sub.id, "23785")
	testing.expect(t, sub.kind == .Signature && sub.active)
	update, e1 := signature_next(&c, &sub)
	testing.expect(t, e1 == nil)
	testing.expect_value(t, update.ctx.slot, u64(341198745))
	_, has_err := update.err.?
	testing.expect(t, !has_err)
	signature_update_destroy(&update)
	testing.expect(t, unsubscribe(&c, &sub) == nil)
	subscription_destroy(&sub)
	testing.expect_value(t, len(frames.sent), 2)
	testing.expect(t, strings.contains(frames.sent[0], `"method":"signatureSubscribe"`))
	testing.expect(t, strings.contains(frames.sent[0], `"confirmed"`))
	testing.expect(t, strings.contains(frames.sent[1], `"method":"signatureUnsubscribe"`))
}

@(test)
test_logs_subscription_notification :: proc(t: ^testing.T) {
	frames := Scripted_Frames{
		incoming = []string{
			`{"jsonrpc":"2.0","id":1,"result":23786}`,
			LOGS_NOTIFICATION,
			`{"jsonrpc":"2.0","id":2,"result":true}`,
		},
	}
	defer scripted_frames_destroy(&frames)
	wt := ws_transport_init_frames(scripted_source(&frames))
	c := client_init(wt)
	defer client_destroy(&c)

	filter := Logs_Filter{kind = .Mentions, mentions = []core.Pubkey{test_pubkey(TEST_PAYER)}}
	sub, e0 := logs_subscribe(&c, filter)
	testing.expect(t, e0 == nil)
	testing.expect_value(t, sub.id, "23786")
	testing.expect(t, sub.kind == .Logs && sub.active)
	update, e1 := logs_next(&c, &sub)
	testing.expect(t, e1 == nil)
	testing.expect_value(t, update.ctx.slot, u64(341198745))
	sig, has_sig := update.signature.?
	testing.expect(t, has_sig && sig == test_signature(TEST_SIGNATURE))
	_, has_err := update.err.?
	testing.expect(t, !has_err)
	testing.expect_value(t, len(update.logs), 2)
	logs_update_destroy(&update)
	testing.expect(t, unsubscribe(&c, &sub) == nil)
	subscription_destroy(&sub)
	testing.expect_value(t, len(frames.sent), 2)
	testing.expect(t, strings.contains(frames.sent[0], `"method":"logsSubscribe"`))
	testing.expect(t, strings.contains(frames.sent[0], `"mentions"`))
	testing.expect(t, strings.contains(frames.sent[1], `"method":"logsUnsubscribe"`))
}

@(test)
test_slot_subscription_notification :: proc(t: ^testing.T) {
	frames := Scripted_Frames{
		incoming = []string{
			`{"jsonrpc":"2.0","id":1,"result":23787}`,
			SLOT_NOTIFICATION,
			`{"jsonrpc":"2.0","id":2,"result":true}`,
		},
	}
	defer scripted_frames_destroy(&frames)
	wt := ws_transport_init_frames(scripted_source(&frames))
	c := client_init(wt)
	defer client_destroy(&c)

	sub, e0 := slot_subscribe(&c)
	testing.expect(t, e0 == nil)
	testing.expect_value(t, sub.id, "23787")
	testing.expect(t, sub.kind == .Slot && sub.active)
	update, e1 := slot_next(&c, &sub)
	testing.expect(t, e1 == nil)
	testing.expect_value(t, update.ctx.slot, u64(341198745))
	testing.expect_value(t, update.slot, u64(341198745))
	testing.expect(t, unsubscribe(&c, &sub) == nil)
	subscription_destroy(&sub)
	testing.expect_value(t, len(frames.sent), 2)
	testing.expect(t, strings.contains(frames.sent[0], `"method":"slotSubscribe"`))
	testing.expect(t, strings.contains(frames.sent[0], `"params":[]`))
	testing.expect(t, strings.contains(frames.sent[1], `"method":"slotUnsubscribe"`))
}

@(test)
test_parse_subscription_notifications :: proc(t: ^testing.T) {
	raws := []string{ACCOUNT_NOTIFICATION, SIGNATURE_NOTIFICATION, LOGS_NOTIFICATION, SLOT_NOTIFICATION}
	methods := []string{"accountNotification", "signatureNotification", "logsNotification", "slotNotification"}
	want_ids := []string{"23784", "23785", "23786", "23787"}
	for raw, i in raws {
		id, result, err := parse_subscription_notification(raw, methods[i])
		testing.expect(t, err == nil)
		testing.expect_value(t, id, want_ids[i])
		testing.expect(t, len(result) > 0)
		delete(id)
		delete(result)
	}
	id_bad, result_bad, bad_err := parse_subscription_notification(ACCOUNT_NOTIFICATION, "logsNotification")
	testing.expect(t, bad_err != nil)
	testing.expect_value(t, id_bad, "")
	testing.expect_value(t, result_bad, "")
}
