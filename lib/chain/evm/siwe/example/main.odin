package main

import "core:fmt"
import "core:time"
import abi "onaz:chain/evm/abi"
import client "onaz:chain/evm/client"
import rpc "onaz:chain/evm/rpc"
import signer "onaz:chain/evm/signer"
import siwe "onaz:chain/evm/siwe"
import types "onaz:chain/evm/types"

ANVIL0_KEY :: "ac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80"
CONTRACT_ADDRESS :: "0x5aAeb6053F3E94C9b9A09f33669435E7Ef1BeAed"

main :: proc() {
	addr, aerr := types.address_from_hex("0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266")
	if aerr != .None {
		return
	}
	msg := siwe.Message{
		scheme    = "https",
		domain    = "example.com",
		address   = addr,
		statement = "Sign in to the example app.",
		uri       = "https://example.com/login",
		version   = "1",
		chain_id  = 1,
		nonce     = "32891756",
		issued_at = "2021-09-30T16:25:24Z",
	}
	text, ferr := siwe.format(msg, context.allocator)
	if ferr != .None {
		return
	}
	defer delete(text, context.allocator)

	local, lerr := signer.from_hex(ANVIL0_KEY)
	if lerr != .None {
		return
	}
	s: signer.Signer = local
	defer signer.signer_destroy(&s)
	sig, serr := siwe.sign(&s, msg, context.allocator)
	if serr != .None {
		return
	}
	now := time.unix(1633019124, 0)
	opts := siwe.Verify_Options{domain = "example.com", nonce = "32891756"}
	fmt.println("verify (high-level):", siwe.verify(text, sig, now, opts, context.allocator) == .None)

	// Low-level: strict parse -> byte-exact format, and EIP-191 recovery.
	parsed, perr := siwe.parse(text, context.allocator)
	if perr != .None {
		return
	}
	defer siwe.message_destroy(&parsed, context.allocator)
	roundtrip, rerr := siwe.format(parsed, context.allocator)
	if rerr != .None {
		return
	}
	defer delete(roundtrip, context.allocator)
	recovered, rverr := siwe.recover_address(text, sig)
	fmt.println("parse/format round-trip:", roundtrip == text)
	fmt.println("recover_address matches:", rverr == .None && recovered == addr)

	nonce, nerr := siwe.generate_nonce(context.allocator)
	if nerr == .None {
		defer delete(nonce, context.allocator)
		fmt.println("generated nonce length:", len(nonce))
	}

	// EIP-1271 contract wallet, offline through a mocked RPC.
	contract_addr, cerr := types.address_from_hex(CONTRACT_ADDRESS)
	if cerr != .None {
		return
	}
	contract_msg := msg
	contract_msg.address = contract_addr
	contract_text, cferr := siwe.format(contract_msg, context.allocator)
	if cferr != .None {
		return
	}
	defer delete(contract_text, context.allocator)
	contract_sig, cserr := siwe.sign(&s, contract_msg, context.allocator)
	if cserr != .None {
		return
	}
	mock := rpc.Mock_Transport{entries = []rpc.Mock_Entry{
		{
			method   = "eth_getCode",
			params   = "",
			response = `{"jsonrpc":"2.0","id":1,"result":"0x6080604052"}`,
		},
		{
			method   = "eth_call",
			params   = "",
			response = `{"jsonrpc":"2.0","id":1,"result":"0x1626ba7e00000000000000000000000000000000000000000000000000000000"}`,
		},
	}}
	c := client.client_init(rpc.client_init(mock))
	defer client.client_destroy(&c)
	low_sig := types.signature_to_bytes65(contract_sig, legacy_v = true)
	fmt.println(
		"verify_with_client (EIP-1271):",
		siwe.verify_with_client(&c, contract_text, low_sig[:], now, opts, context.allocator) == .None,
	)
	low_hash := siwe.signing_hash(contract_text)
	fmt.println(
		"verify_eip1271 (low-level):",
		siwe.verify_eip1271(&c, contract_addr, low_hash, low_sig[:], context.allocator) == .None,
	)

	// ERC-6492 counterfactual wallet, offline through a mocked RPC.
	wrap_types := [3]abi.Abi_Type{
		abi.Type_Address{},
		abi.Type_Bytes{},
		abi.Type_Bytes{},
	}
	calldata := []u8{0xde, 0xad, 0xbe, 0xef}
	wrap_values := [3]abi.Abi_Value{
		abi.Val_Address{value = contract_addr},
		abi.Val_Bytes{data = calldata},
		abi.Val_Bytes{data = low_sig[:]},
	}
	encoded_wrap, ew_err := abi.encode_params(wrap_types[:], wrap_values[:], context.allocator)
	if ew_err == .None {
		defer delete(encoded_wrap, context.allocator)
		magic := siwe.ERC6492_MAGIC_SUFFIX
		wrapped := make([]u8, len(encoded_wrap) + len(magic), context.allocator)
		defer delete(wrapped, context.allocator)
		copy(wrapped, encoded_wrap)
		copy(wrapped[len(encoded_wrap):], magic[:])
		mock6492 := rpc.Mock_Transport{entries = []rpc.Mock_Entry{
			{
				method   = "eth_call",
				params   = "",
				response = `{"jsonrpc":"2.0","id":1,"result":"0x01"}`,
			},
		}}
		c6492 := client.client_init(rpc.client_init(mock6492))
		defer client.client_destroy(&c6492)
		fmt.println(
			"verify_with_client (ERC-6492):",
			siwe.verify_with_client(&c6492, contract_text, wrapped, now, opts, context.allocator) == .None,
		)
		fmt.println(
			"verify_erc6492 (low-level):",
			siwe.verify_erc6492(&c6492, contract_addr, low_hash, wrapped, context.allocator) == .None,
		)
		got_factory, got_calldata, got_inner, uerr := siwe.unwrap_erc6492(wrapped, context.allocator)
		if uerr == .None {
			defer delete(got_calldata, context.allocator)
			defer delete(got_inner, context.allocator)
			fmt.println(
				"is_erc6492_signature/unwrap:",
				siwe.is_erc6492_signature(wrapped) &&
				got_factory == contract_addr &&
				len(got_calldata) == len(calldata) &&
				len(got_inner) == len(low_sig),
			)
		}
	}
}
