#+build js
package main

import "core:strings"
import "core:time"
import signer "onaz:chain/evm/signer"
import siwe "onaz:chain/evm/siwe"
import types "onaz:chain/evm/types"

// Official EIP-4361 example message, mirrored from
// lib/chain/evm/siwe/siwe_test.odin.
SPEC_EXAMPLE :: `example.com wants you to sign in with your Ethereum account:
0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2

I accept the ExampleOrg Terms of Service: https://example.com/tos

URI: https://example.com/login
Version: 1
Chain ID: 1
Nonce: 32891756
Issued At: 2021-09-30T16:25:24Z
Resources:
- ipfs://bafybeiemxf5abjwjbikoz4mc3a3dla6ual3jsgpdr4cjr3oz3evfyavhwq/
- https://example.com/my-web2-claim.json`

@(private, require_results)
anvil_message :: proc() -> (msg: siwe.Message, addr: types.Address) {
	addr = addr_from_hex(ANVIL_ADDR_HEX)
	msg = siwe.Message{
		scheme          = "https",
		domain          = "example.com",
		address         = addr,
		statement       = "Sign in to the test app.",
		uri             = "https://example.com/login",
		version         = "1",
		chain_id        = 1,
		nonce           = "32891756",
		issued_at       = "2021-09-30T16:25:24Z",
		expiration_time = "2021-09-30T17:25:24Z",
	}
	return msg, addr
}

@(private, require_results)
make_anvil_signer :: proc() -> (s: signer.Signer, ok: bool) {
	local, lerr := signer.from_hex(ANVIL_KEY_HEX)
	if lerr != signer.Error.None {
		return nil, false
	}
	return signer.Signer(local), true
}

@(export, link_name="signing_test_siwe_spec")
test_siwe_spec :: proc() -> i32 {
	msg, perr := siwe.parse(SPEC_EXAMPLE, context.allocator)
	if perr != siwe.Error.None {
		report_error(301, 10)
		report_error(302, 10)
		return 1
	}
	defer siwe.message_destroy(&msg, context.allocator)
	formatted, ferr := siwe.format(msg, context.allocator)
	if ferr != siwe.Error.None {
		report_error(301, 11)
		report_error(302, 11)
		return 2
	}
	report_string(301, 0, formatted)
	delete(formatted, context.allocator)
	h := siwe.signing_hash(SPEC_EXAMPLE)
	report_bytes(302, 0, h[:])
	return 0
}

@(private, require_results)
parse_rejects :: proc(base, old, new: string, want: siwe.Error) -> bool {
	mutated, allocated := strings.replace(base, old, new, 1)
	if !allocated {
		return false
	}
	defer delete(mutated, context.allocator)
	msg, err := siwe.parse(mutated, context.allocator)
	if err == siwe.Error.None {
		siwe.message_destroy(&msg, context.allocator)
	}
	return err == want
}

@(export, link_name="signing_test_siwe_parse_errors")
test_siwe_parse_errors :: proc() -> i32 {
	_, empty_err := siwe.parse("", context.allocator)
	if empty_err != .Empty_Message {
		return 1
	}
	if !parse_rejects(
		SPEC_EXAMPLE,
		"0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2",
		"0xc02aaa39b223fe8d0a0e5c4f27ead9083c756cc2",
		.Invalid_Address,
	) {
		return 2
	}
	if !parse_rejects(SPEC_EXAMPLE, "Version: 1", "Version: 2", .Invalid_Version) {
		return 3
	}
	if !parse_rejects(SPEC_EXAMPLE, "Nonce: 32891756", "Nonce: 1234567", .Invalid_Nonce) {
		return 4
	}
	if !parse_rejects(SPEC_EXAMPLE, "Chain ID: 1", "Chain ID: 0x1", .Invalid_Chain_Id) {
		return 5
	}
	if !parse_rejects(
		SPEC_EXAMPLE,
		"URI: https://example.com/login",
		"URI: not a uri",
		.Invalid_Uri,
	) {
		return 6
	}
	if !parse_rejects(
		SPEC_EXAMPLE,
		"2021-09-30T16:25:24Z",
		"2021-13-30T16:25:24Z",
		.Invalid_Time_Format,
	) {
		return 7
	}
	if !parse_rejects(
		SPEC_EXAMPLE,
		"I accept the ExampleOrg Terms of Service: https://example.com/tos",
		`I accept "quoted"`,
		.Invalid_Statement,
	) {
		return 8
	}
	if !parse_rejects(
		SPEC_EXAMPLE,
		"- https://example.com/my-web2-claim.json",
		"- not a uri",
		.Invalid_Resource,
	) {
		return 9
	}
	trailing := strings.concatenate({SPEC_EXAMPLE, "\n"}, context.allocator)
	defer delete(trailing, context.allocator)
	msg, terr := siwe.parse(trailing, context.allocator)
	if terr == siwe.Error.None {
		siwe.message_destroy(&msg, context.allocator)
	}
	if terr != .Trailing_Data {
		return 10
	}
	return 0
}

@(export, link_name="signing_test_siwe_sign")
test_siwe_sign :: proc() -> i32 {
	msg, addr := anvil_message()
	text, ferr := siwe.format(msg, context.allocator)
	if ferr != siwe.Error.None {
		report_error(303, 10)
		report_error(304, 10)
		return 1
	}
	report_string(303, 0, text)
	defer delete(text, context.allocator)

	s, ok := make_anvil_signer()
	if !ok {
		report_error(304, 11)
		return 2
	}
	defer signer.signer_destroy(&s)
	sig, serr := siwe.sign(&s, msg, context.allocator)
	if serr != siwe.Error.None || !signature_canonical(sig) {
		report_error(304, 12)
		return 3
	}
	report_signature(304, sig)
	recovered, rerr := siwe.recover_address(text, sig)
	if rerr != siwe.Error.None || recovered != addr {
		return 4
	}
	return 0
}

@(private, require_results)
verify_is :: proc(
	text: string,
	sig: types.Signature,
	now: time.Time,
	opts: siwe.Verify_Options,
	want: siwe.Error,
) -> bool {
	return siwe.verify(text, sig, now, opts, context.allocator) == want
}

@(export, link_name="signing_test_siwe_verify")
test_siwe_verify :: proc() -> i32 {
	msg, addr := anvil_message()
	text, ferr := siwe.format(msg, context.allocator)
	if ferr != siwe.Error.None {
		return 1
	}
	defer delete(text, context.allocator)
	s, ok := make_anvil_signer()
	if !ok {
		return 2
	}
	defer signer.signer_destroy(&s)
	sig, serr := siwe.sign(&s, msg, context.allocator)
	if serr != siwe.Error.None {
		return 3
	}
	now := time.unix(1633019124, 0)
	opts := siwe.Verify_Options{
		domain   = "example.com",
		nonce    = "32891756",
		scheme   = "https",
		chain_id = 1,
		address  = addr,
	}
	if !verify_is(text, sig, now, opts, .None) {
		return 4
	}
	wrong := opts
	wrong.domain = "evil.example"
	if !verify_is(text, sig, now, wrong, .Domain_Mismatch) {
		return 5
	}
	wrong = opts
	wrong.nonce = "11111111"
	if !verify_is(text, sig, now, wrong, .Nonce_Mismatch) {
		return 6
	}
	wrong = opts
	wrong.scheme = "http"
	if !verify_is(text, sig, now, wrong, .Scheme_Mismatch) {
		return 7
	}
	wrong = opts
	wrong.chain_id = 10
	if !verify_is(text, sig, now, wrong, .Chain_Id_Mismatch) {
		return 8
	}
	wrong = opts
	wrong.address = addr_from_hex("0x70997970C51812dc3A010C7d01b50e0d17dc79C8")
	if !verify_is(text, sig, now, wrong, .Address_Mismatch) {
		return 9
	}
	expired_now := time.unix(1633022724, 0)
	if !verify_is(text, sig, expired_now, opts, .Expired) {
		return 10
	}
	tampered, allocated := strings.replace(text, "Sign in to the test app.", "Sign in to the test app!", 1)
	if !allocated {
		return 11
	}
	defer delete(tampered, context.allocator)
	if !verify_is(tampered, sig, now, opts, .Signature_Mismatch) {
		return 12
	}
	return 0
}
