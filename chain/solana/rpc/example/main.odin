package main

import "core:fmt"
import "core:strings"
import core "onaz:chain/solana/core"
import rpc "onaz:chain/solana/rpc"

BLOCKHASH_BASE58 :: "4wBqpZM9xaSheZzJSMawUKKwhdpChKbZ5eu5ky4Vigw"
RECIPIENT_BASE58 :: "AqynRZwvVqUPRwRJXvm6odUb3t93fDjnWe3p6BeuUFxD"
SIGNATURE_BASE58 :: "2NWBnh9cm5Zdyn9rfu2XWupZG6m5upHmVQTybNX8ywXabKDnkUBN34kuR3sHytyMMoB6Kvg5tgSkxk6QFS7YzTC5"

send_low_level :: proc(
	c: ^rpc.Client,
	wire: []u8,
	opts: rpc.Send_Transaction_Options,
	high_sig: core.Signature,
) {
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	rpc.param_array_begin(&b)
	rpc.param_base64_bytes(&b, wire)
	rpc.param_send_transaction_config(&b, opts)
	rpc.param_array_end(&b)
	raw, call_err := rpc.client_call_raw(c, "sendTransaction", strings.to_string(b))
	if call_err != nil {
		fmt.eprintln("low-level call failed")
		return
	}
	defer delete(raw)
	low_sig, decode_err := rpc.decode_result_signature(raw)
	if decode_err != nil {
		fmt.eprintln("decode_result_signature failed")
		return
	}
	low_text := core.signature_to_base58(low_sig)
	defer delete(low_text)
	fmt.printfln("low:  signature=%s matches=%v", low_text, low_sig == high_sig)
}

main :: proc() {
	mock := rpc.Mock_Transport{
		entries = []rpc.Mock_Entry{
			{
				method   = "getLatestBlockhash",
				params   = `[{"commitment":"finalized"}]`,
				response = `{"jsonrpc":"2.0","id":0,"result":{"context":{"slot":341198745},"value":{"blockhash":"4wBqpZM9xaSheZzJSMawUKKwhdpChKbZ5eu5ky4Vigw","lastValidBlockHeight":329781234}}}`,
			},
			{
				method   = "sendTransaction",
				params   = "",
				response = `{"jsonrpc":"2.0","id":0,"result":"` + SIGNATURE_BASE58 + `"}`,
			},
		},
	}
	// Live HTTP alternative:
	//   c := rpc.client_init(rpc.http_transport_init(rpc.DEVNET_URL))
	c := rpc.client_init(mock)
	defer rpc.client_destroy(&c)

	kp, kerr := core.keypair_from_mnemonic(
		"test test test test test test test test test test test junk", "", 0,
	)
	if kerr != .None {
		fmt.eprintln("keypair derivation failed")
		return
	}
	defer core.keypair_destroy(&kp)
	recipient, rerr := core.pubkey_from_base58(RECIPIENT_BASE58)
	if rerr != .None {
		fmt.eprintln("recipient parse failed")
		return
	}

	// High-level: fetch a blockhash, build and sign a transfer, send it.
	bh, bh_err := rpc.get_latest_blockhash(&c)
	if bh_err != nil {
		fmt.eprintln("get_latest_blockhash failed")
		return
	}
	fmt.printfln(
		"high: slot=%d blockhash=%s lastValidBlockHeight=%d",
		bh.ctx.slot, BLOCKHASH_BASE58, bh.value.last_valid_block_height,
	)
	ix, ix_err := core.system_transfer(kp.pubkey, recipient, 1_000_000)
	if ix_err != .None {
		fmt.eprintln("system_transfer failed")
		return
	}
	defer core.instruction_destroy(&ix)
	instructions := [1]core.Instruction{ix}
	tx, tx_err := core.transaction_new(instructions[:], kp.pubkey, bh.value.blockhash)
	if tx_err != .None {
		fmt.eprintln("transaction_new failed")
		return
	}
	defer core.transaction_destroy(&tx)
	keypairs := [1]core.Keypair{kp}
	defer core.keypair_destroy(&keypairs[0])
	if sign_err := core.transaction_sign(&tx, keypairs[:]); sign_err != .None {
		fmt.eprintln("transaction_sign failed")
		return
	}
	wire, wire_err := core.transaction_serialize(tx)
	if wire_err != .None {
		fmt.eprintln("transaction_serialize failed")
		return
	}
	defer delete(wire)
	opts := rpc.Send_Transaction_Options{skip_preflight = true}
	sig, send_err := rpc.send_transaction(&c, tx, opts)
	if send_err != nil {
		fmt.eprintln("send_transaction failed")
		return
	}
	sig_text := core.signature_to_base58(sig)
	defer delete(sig_text)
	fmt.printfln("high: sent wire=%d bytes signature=%s", len(wire), sig_text)
	send_low_level(&c, wire, opts, sig)
}
