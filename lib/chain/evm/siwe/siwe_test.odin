package siwe

import "core:strings"
import "core:testing"
import "core:time"
import signer "onaz:chain/evm/signer"
import types "onaz:chain/evm/types"

ANVIL0_KEY :: "ac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80"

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

@(private)
expect_parse_error_after_replace :: proc(
	t: ^testing.T,
	base, old, new: string,
	want: Error,
) {
	mutated, allocated := strings.replace(base, old, new, 1)
	testing.expect(t, allocated, "replacement did not match")
	if allocated {
		defer delete(mutated, context.allocator)
	}
	msg, err := parse(mutated, context.allocator)
	testing.expect_value(t, err, want)
	if err == .None {
		message_destroy(&msg, context.allocator)
	}
}

@(test)
test_spec_example_parse_and_format :: proc(t: ^testing.T) {
	msg, err := parse(SPEC_EXAMPLE, context.allocator)
	testing.expect_value(t, err, Error.None)
	if err != .None {
		return
	}
	defer message_destroy(&msg, context.allocator)
	testing.expect(t, msg.scheme == nil)
	testing.expect_value(t, msg.domain, "example.com")
	want_addr, _ := types.address_from_hex("0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2")
	testing.expect_value(t, msg.address, want_addr)
	stmt, stmt_ok := msg.statement.?
	testing.expect(t, stmt_ok && stmt == "I accept the ExampleOrg Terms of Service: https://example.com/tos")
	testing.expect_value(t, msg.uri, "https://example.com/login")
	testing.expect_value(t, msg.version, "1")
	testing.expect_value(t, msg.chain_id, u64(1))
	testing.expect_value(t, msg.nonce, "32891756")
	testing.expect_value(t, msg.issued_at, "2021-09-30T16:25:24Z")
	resources, res_ok := msg.resources.?
	testing.expect(t, res_ok && len(resources) == 2)
	if res_ok && len(resources) == 2 {
		testing.expect_value(t, resources[0], "ipfs://bafybeiemxf5abjwjbikoz4mc3a3dla6ual3jsgpdr4cjr3oz3evfyavhwq/")
		testing.expect_value(t, resources[1], "https://example.com/my-web2-claim.json")
	}
	formatted, ferr := format(msg, context.allocator)
	testing.expect_value(t, ferr, Error.None)
	defer delete(formatted, context.allocator)
	testing.expect_value(t, formatted, SPEC_EXAMPLE)
}

@(test)
test_scheme_and_port_examples :: proc(t: ^testing.T) {
	with_scheme, a1 := strings.replace(SPEC_EXAMPLE, "example.com wants", "https://example.com wants", 1)
	testing.expect(t, a1)
	defer delete(with_scheme, context.allocator)
	msg, err := parse(with_scheme, context.allocator)
	testing.expect_value(t, err, Error.None)
	if err == .None {
		scheme, ok := msg.scheme.?
		testing.expect(t, ok && scheme == "https")
		formatted, ferr := format(msg, context.allocator)
		testing.expect_value(t, ferr, Error.None)
		testing.expect_value(t, formatted, with_scheme)
		delete(formatted, context.allocator)
		message_destroy(&msg, context.allocator)
	}
	with_port, a2 := strings.replace(SPEC_EXAMPLE, "example.com wants", "example.com:3388 wants", 1)
	testing.expect(t, a2)
	defer delete(with_port, context.allocator)
	msg2, err2 := parse(with_port, context.allocator)
	testing.expect_value(t, err2, Error.None)
	if err2 == .None {
		testing.expect_value(t, msg2.domain, "example.com:3388")
		formatted2, ferr2 := format(msg2, context.allocator)
		testing.expect_value(t, ferr2, Error.None)
		testing.expect_value(t, formatted2, with_port)
		delete(formatted2, context.allocator)
		message_destroy(&msg2, context.allocator)
	}
}

@(test)
test_optional_fields_and_statement_presence :: proc(t: ^testing.T) {
	addr, _ := types.address_from_hex("0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2")
	base := Message{
		domain    = "example.com",
		address   = addr,
		uri       = "https://example.com/login",
		version   = "1",
		chain_id  = 1,
		nonce     = "32891756",
		issued_at = "2021-09-30T18:25:24+02:00",
	}
	text, err := format(base, context.allocator)
	testing.expect_value(t, err, Error.None)
	defer delete(text, context.allocator)
	testing.expect(t, !strings.contains(text, "\n\n\n\n"))
	msg, perr := parse(text, context.allocator)
	testing.expect_value(t, perr, Error.None)
	if perr == .None {
		testing.expect(t, msg.statement == nil)
		testing.expect(t, msg.expiration_time == nil)
		testing.expect(t, msg.not_before == nil)
		testing.expect(t, msg.request_id == nil)
		testing.expect(t, msg.resources == nil)
		message_destroy(&msg, context.allocator)
	}

	full := base
	full.scheme = "https"
	full.statement = "Accept terms"
	full.expiration_time = "2021-10-01T00:00:00Z"
	full.not_before = "2021-09-30T17:00:00Z"
	full.request_id = "req-123%20ok"
	full.resources = []string{"https://example.com/a", "ipfs://bafy/"}
	full_text, ferr := format(full, context.allocator)
	testing.expect_value(t, ferr, Error.None)
	defer delete(full_text, context.allocator)
	full_msg, fperr := parse(full_text, context.allocator)
	testing.expect_value(t, fperr, Error.None)
	if fperr == .None {
		got_text, gerr := format(full_msg, context.allocator)
		testing.expect_value(t, gerr, Error.None)
		testing.expect_value(t, got_text, full_text)
		delete(got_text, context.allocator)
		message_destroy(&full_msg, context.allocator)
	}

	empty_stmt := base
	empty_stmt.statement = string("")
	empty_text, eerr := format(empty_stmt, context.allocator)
	testing.expect_value(t, eerr, Error.None)
	defer delete(empty_text, context.allocator)
	parsed_empty, peerr := parse(empty_text, context.allocator)
	testing.expect_value(t, peerr, Error.None)
	if peerr == .None {
		st, has := parsed_empty.statement.?
		testing.expect(t, has && len(st) == 0)
		out, oerr := format(parsed_empty, context.allocator)
		testing.expect_value(t, oerr, Error.None)
		testing.expect_value(t, out, empty_text)
		delete(out, context.allocator)
		message_destroy(&parsed_empty, context.allocator)
	}
}

@(test)
test_parse_errors :: proc(t: ^testing.T) {
	_, empty_err := parse("", context.allocator)
	testing.expect_value(t, empty_err, .Empty_Message)
	expect_parse_error_after_replace(t, SPEC_EXAMPLE, "0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2", "0xc02aaa39b223fe8d0a0e5c4f27ead9083c756cc2", .Invalid_Address)
	expect_parse_error_after_replace(t, SPEC_EXAMPLE, "Version: 1", "Version: 2", .Invalid_Version)
	expect_parse_error_after_replace(t, SPEC_EXAMPLE, "Nonce: 32891756", "Nonce: 1234567", .Invalid_Nonce)
	expect_parse_error_after_replace(t, SPEC_EXAMPLE, "Nonce: 32891756", "Nonce: 3289-756", .Invalid_Nonce)
	expect_parse_error_after_replace(t, SPEC_EXAMPLE, "Chain ID: 1", "Chain ID: 0x1", .Invalid_Chain_Id)
	expect_parse_error_after_replace(t, SPEC_EXAMPLE, "URI: https://example.com/login", "URI: not a uri", .Invalid_Uri)
	expect_parse_error_after_replace(t, SPEC_EXAMPLE, "2021-09-30T16:25:24Z", "2021-13-30T16:25:24Z", .Invalid_Time_Format)
	expect_parse_error_after_replace(t, SPEC_EXAMPLE, "2021-09-30T16:25:24Z", "2021-09-30", .Invalid_Time_Format)
	expect_parse_error_after_replace(t, SPEC_EXAMPLE, "example.com wants", "example .com wants", .Invalid_Domain)
	expect_parse_error_after_replace(t, SPEC_EXAMPLE, "I accept the ExampleOrg Terms of Service: https://example.com/tos", `I accept "quoted"`, .Invalid_Statement)
	expect_parse_error_after_replace(t, SPEC_EXAMPLE, "- https://example.com/my-web2-claim.json", "- not a uri", .Invalid_Resource)
	expect_parse_error_after_replace(t, SPEC_EXAMPLE, "Issued At: ", "Issued At:  extra", .Invalid_Time_Format)

	// Trailing data and unknown optional fields are rejected.
	trailing := strings.concatenate({SPEC_EXAMPLE, "\n"})
	defer delete(trailing, context.allocator)
	msg, terr := parse(trailing, context.allocator)
	testing.expect_value(t, terr, .Trailing_Data)
	if terr == .None {
		message_destroy(&msg, context.allocator)
	}
	unknown := strings.concatenate({SPEC_EXAMPLE, "\nUnknown: x"})
	defer delete(unknown, context.allocator)
	msg2, uerr := parse(unknown, context.allocator)
	testing.expect_value(t, uerr, .Invalid_Resource)
	if uerr == .None {
		message_destroy(&msg2, context.allocator)
	}
	spec := SPEC_EXAMPLE
	res_idx := strings.index(spec, "\nResources:")
	testing.expect(t, res_idx > 0)
	if res_idx > 0 {
		no_res := strings.concatenate({spec[:res_idx], "\nUnknown: x"})
		defer delete(no_res, context.allocator)
		msg3, ferr := parse(no_res, context.allocator)
		testing.expect_value(t, ferr, .Invalid_Field)
		if ferr == .None {
			message_destroy(&msg3, context.allocator)
		}
	}
}

@(private, require_results)
anvil_message :: proc(t: ^testing.T) -> (Message, types.Address) {
	addr, aerr := types.address_from_hex("0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266")
	testing.expect_value(t, aerr, types.Error.None)
	msg := Message{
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
make_anvil_signer :: proc(t: ^testing.T) -> signer.Signer {
	local, err := signer.from_hex(ANVIL0_KEY)
	testing.expect_value(t, err, signer.Error.None)
	s: signer.Signer = local
	return s
}

@(test)
test_anvil_sign_verify_and_mismatches :: proc(t: ^testing.T) {
	msg, addr := anvil_message(t)
	text, ferr := format(msg, context.allocator)
	testing.expect_value(t, ferr, Error.None)
	defer delete(text, context.allocator)
	s := make_anvil_signer(t)
	defer signer.signer_destroy(&s)
	sig, serr := sign(&s, msg, context.allocator)
	testing.expect_value(t, serr, Error.None)
	if serr != .None {
		return
	}
	now := time.unix(1633019124, 0)
	opts := Verify_Options{domain = "example.com", nonce = "32891756", scheme = "https", chain_id = 1, address = addr}
	verr := verify(text, sig, now, opts, context.allocator)
	testing.expect_value(t, verr, Error.None)

	wrong_domain := opts
	wrong_domain.domain = "evil.example"
	testing.expect_value(t, verify(text, sig, now, wrong_domain, context.allocator), .Domain_Mismatch)
	wrong_nonce := opts
	wrong_nonce.nonce = "11111111"
	testing.expect_value(t, verify(text, sig, now, wrong_nonce, context.allocator), .Nonce_Mismatch)
	wrong_scheme := opts
	wrong_scheme.scheme = "http"
	testing.expect_value(t, verify(text, sig, now, wrong_scheme, context.allocator), .Scheme_Mismatch)
	wrong_chain := opts
	wrong_chain.chain_id = 10
	testing.expect_value(t, verify(text, sig, now, wrong_chain, context.allocator), .Chain_Id_Mismatch)
	wrong_addr := opts
	wrong_addr.address, _ = types.address_from_hex("0x70997970C51812dc3A010C7d01b50e0d17dc79C8")
	testing.expect_value(t, verify(text, sig, now, wrong_addr, context.allocator), .Address_Mismatch)

	expired_now := time.unix(1633022724, 0) // 2021-09-30T17:25:24Z, equal to expiry
	testing.expect_value(t, verify(text, sig, expired_now, opts, context.allocator), .Expired)

	early := Message{
		scheme     = "https",
		domain     = "example.com",
		address    = addr,
		statement  = "Sign in to the test app.",
		uri        = "https://example.com/login",
		version    = "1",
		chain_id   = 1,
		nonce      = "32891756",
		issued_at  = "2021-09-30T16:25:24Z",
		not_before = "2021-09-30T17:00:00Z",
	}
	early_text, eferr := format(early, context.allocator)
	testing.expect_value(t, eferr, Error.None)
	defer delete(early_text, context.allocator)
	early_sig, eserr := sign(&s, early, context.allocator)
	testing.expect_value(t, eserr, Error.None)
	testing.expect_value(t, verify(early_text, early_sig, now, opts, context.allocator), .Not_Yet_Valid)

	tampered := sig
	tampered.r.limbs[0] ~= 1
	terr := verify(text, tampered, now, opts, context.allocator)
	testing.expect(t, terr == .Invalid_Signature || terr == .Signature_Mismatch)

	changed, was_alloc := strings.replace(text, "Sign in to the test app.", "Sign in to the test app!", 1)
	testing.expect(t, was_alloc)
	defer delete(changed, context.allocator)
	changed_err := verify(changed, sig, now, opts, context.allocator)
	testing.expect(t, changed_err == .Invalid_Signature || changed_err == .Signature_Mismatch)
}

@(test)
test_generate_nonce_and_signing_hash :: proc(t: ^testing.T) {
	n1, e1 := generate_nonce(context.allocator)
	testing.expect_value(t, e1, Error.None)
	defer delete(n1, context.allocator)
	n2, e2 := generate_nonce(context.allocator)
	testing.expect_value(t, e2, Error.None)
	defer delete(n2, context.allocator)
	testing.expect(t, len(n1) >= 8 && valid_nonce(n1))
	testing.expect(t, len(n2) >= 8 && valid_nonce(n2))
	testing.expect(t, n1 != n2)
	h := signing_hash(SPEC_EXAMPLE)
	testing.expect(t, h != types.HASH_ZERO)
}
