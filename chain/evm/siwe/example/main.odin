package main

import "core:fmt"
import "core:time"
import signer "onaz:chain/evm/signer"
import siwe "onaz:chain/evm/siwe"
import types "onaz:chain/evm/types"

ANVIL0_KEY :: "ac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80"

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
}
