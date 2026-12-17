package sol_rpc

import "base:runtime"
import "core:strconv"
import "core:strings"
import "core:testing"
import "core:time"
import core "onaz:chain/solana/core"
import "onaz:net/jsonrpc"

@(private)
Confirm_Mode :: enum {
	Poll,
	Timeout,
	Failed,
}

@(private)
Confirm_Script :: struct {
	mode:  Confirm_Mode,
	calls: int,
}

@(private, require_results)
extract_request_id :: proc(request: string) -> u64 {
	start := jsonrpc.skip_ws(request, 0)
	span, has_id := jsonrpc.find_field_span(request, start, "id")
	if !has_id {
		return 0
	}
	id, ok := jsonrpc.parse_u64_raw(request[span.start:span.end])
	if !ok {
		return 0
	}
	return id
}

@(private)
confirm_transport_send :: proc(
	user: rawptr,
	request: []u8,
	allocator: runtime.Allocator,
) -> ([]u8, jsonrpc.Error) {
	script := (^Confirm_Script)(user)
	text := string(request)
	id := extract_request_id(text)
	result: string
	if strings.contains(text, `"method":"sendTransaction"`) {
		result = `"` + TEST_SIGNATURE + `"`
	} else {
		script.calls += 1
		switch script.mode {
		case .Poll:
			if script.calls == 1 {
				result = `{"context":{"slot":100},"value":[null]}`
			} else {
				result = `{"context":{"slot":100},"value":[{"slot":100,"confirmations":null,"err":null,"confirmationStatus":"finalized"}]}`
			}
		case .Timeout:
			result = `{"context":{"slot":100},"value":[null]}`
		case .Failed:
			result = `{"context":{"slot":100},"value":[{"slot":100,"confirmations":1,"err":{"InstructionError":[0,{"Custom":1}]},"confirmationStatus":"confirmed"}]}`
		}
	}
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	strings.write_string(&b, `{"jsonrpc":"2.0","id":`)
	buf: [24]u8
	id_text, _ := strconv.write_uint(buf[:], id, 10)
	strings.write_string(&b, id_text)
	strings.write_string(&b, `,"result":`)
	strings.write_string(&b, result)
	strings.write_byte(&b, '}')
	response := strings.to_string(b)
	out, aerr := make([]u8, len(response), allocator)
	if aerr != nil {
		return nil, jsonrpc.Decode_Error.Allocation_Failed
	}
	copy(out, transmute([]u8)response)
	return out, nil
}

@(test)
test_confirm_transaction_polls_until_finalized :: proc(t: ^testing.T) {
	script := Confirm_Script{mode = .Poll}
	c := client_init(Custom_Transport{user = &script, send = confirm_transport_send})
	defer client_destroy(&c)
	err := confirm_transaction(
		&c,
		test_signature(TEST_SIGNATURE),
		.Finalized,
		2 * time.Second,
		1 * time.Millisecond,
	)
	testing.expect(t, err == nil)
	testing.expect_value(t, script.calls, 2)
}

@(test)
test_confirm_transaction_timeout :: proc(t: ^testing.T) {
	script := Confirm_Script{mode = .Timeout}
	c := client_init(Custom_Transport{user = &script, send = confirm_transport_send})
	defer client_destroy(&c)
	err := confirm_transaction(
		&c,
		test_signature(TEST_SIGNATURE),
		.Finalized,
		15 * time.Millisecond,
		2 * time.Millisecond,
	)
	testing.expect(t, err == Confirm_Error.Timeout)
	testing.expect(t, script.calls > 1)
}

@(test)
test_confirm_transaction_failed :: proc(t: ^testing.T) {
	script := Confirm_Script{mode = .Failed}
	c := client_init(Custom_Transport{user = &script, send = confirm_transport_send})
	defer client_destroy(&c)
	err := confirm_transaction(
		&c,
		test_signature(TEST_SIGNATURE),
		.Confirmed,
		100 * time.Millisecond,
		1 * time.Millisecond,
	)
	testing.expect(t, err == Confirm_Error.Transaction_Failed)
	testing.expect_value(t, script.calls, 1)
}

@(test)
test_send_and_confirm :: proc(t: ^testing.T) {
	script := Confirm_Script{mode = .Poll}
	c := client_init(Custom_Transport{user = &script, send = confirm_transport_send})
	defer client_destroy(&c)

	kp, kerr := core.keypair_from_mnemonic(TEST_MNEMONIC, "", 0)
	testing.expect_value(t, kerr, core.Error.None)
	defer core.keypair_destroy(&kp)
	ix, ix_err := core.system_transfer(kp.pubkey, test_pubkey(TEST_RECIPIENT), 1_000_000)
	testing.expect_value(t, ix_err, core.Error.None)
	defer core.instruction_destroy(&ix)
	instructions := [1]core.Instruction{ix}
	tx, tx_err := core.transaction_new(instructions[:], kp.pubkey, test_hash(TEST_BLOCKHASH))
	testing.expect_value(t, tx_err, core.Error.None)
	defer core.transaction_destroy(&tx)
	keypairs := [1]core.Keypair{kp}
	defer core.keypair_destroy(&keypairs[0])
	testing.expect_value(t, core.transaction_sign(&tx, keypairs[:]), core.Error.None)

	sig, err := send_and_confirm(
		&c,
		tx,
		Send_Transaction_Options{skip_preflight = true},
		.Finalized,
		2 * time.Second,
		1 * time.Millisecond,
	)
	testing.expect(t, err == nil)
	testing.expect(t, sig == test_signature(TEST_SIGNATURE))
	testing.expect_value(t, script.calls, 2)
}
