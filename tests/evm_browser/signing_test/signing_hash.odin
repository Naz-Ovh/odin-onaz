#+build js
package main

import eip712 "onaz:chain/evm/eip712"
import signer "onaz:chain/evm/signer"
import types "onaz:chain/evm/types"
import secp "onaz:crypto/secp256k1"

// Official EIP-712 Mail/Person spec vectors, mirrored from
// lib/chain/evm/eip712/eip712_test.odin.
MAIL_JSON :: `{"types":{"EIP712Domain":[{"name":"name","type":"string"},{"name":"version","type":"string"},{"name":"chainId","type":"uint256"},{"name":"verifyingContract","type":"address"}],"Person":[{"name":"name","type":"string"},{"name":"wallet","type":"address"}],"Mail":[{"name":"from","type":"Person"},{"name":"to","type":"Person"},{"name":"contents","type":"string"}]},"primaryType":"Mail","domain":{"name":"Ether Mail","version":"1","chainId":1,"verifyingContract":"0xCcCCccccCCCCcCCCCCCcCcCccCcCCCcCcccccccC"},"message":{"from":{"name":"Cow","wallet":"0xCD2a3d9F938E13CD947Ec05AbC7FE734Df8DD826"},"to":{"name":"Bob","wallet":"0xbBbBBBBbbBBBbbbBbbBbbbbBBbBbbbbBbBbbBBbB"},"contents":"Hello, Bob!"}}`

MAIL_DEFS :: []eip712.Struct_Def{
	{
		name = "EIP712Domain",
		fields = []eip712.Field{
			{name = "name", type = "string"},
			{name = "version", type = "string"},
			{name = "chainId", type = "uint256"},
			{name = "verifyingContract", type = "address"},
		},
	},
	{
		name = "Person",
		fields = []eip712.Field{
			{name = "name", type = "string"},
			{name = "wallet", type = "address"},
		},
	},
	{
		name = "Mail",
		fields = []eip712.Field{
			{name = "from", type = "Person"},
			{name = "to", type = "Person"},
			{name = "contents", type = "string"},
		},
	},
}

@(export, link_name="signing_test_personal_hello")
test_personal_hello :: proc() -> i32 {
	h := eip712.personal_sign_hash(transmute([]u8)string("Hello, world!"))
	report_bytes(1, 0, h[:])
	return 0
}

@(export, link_name="signing_test_personal_hello_world")
test_personal_hello_world :: proc() -> i32 {
	h := eip712.personal_sign_hash(transmute([]u8)string("hello world"))
	report_bytes(2, 0, h[:])
	return 0
}

@(export, link_name="signing_test_validator_hash")
test_validator_hash :: proc() -> i32 {
	addr := addr_from_hex("0x1111111111111111111111111111111111111111")
	h := eip712.eip191_validator_hash(addr, transmute([]u8)string("validator-data"))
	report_bytes(3, 0, h[:])
	return 0
}

@(export, link_name="signing_test_eip712_manual")
test_eip712_manual :: proc() -> i32 {
	defs := MAIL_DEFS
	enc, eerr := eip712.encode_type(defs, "Mail", context.allocator)
	if eerr != .None {
		report_error(11, 10)
		return 1
	}
	report_string(11, 0, enc)
	delete(enc, context.allocator)

	domain := eip712.Domain{
		name               = "Ether Mail",
		version            = "1",
		chain_id           = types.u256_from_u64(1),
		verifying_contract = addr_from_hex("0xCcCCccccCCCCcCCCCCCcCcCccCcCCCcCcccccccC"),
	}
	ds, derr := eip712.domain_separator(domain, context.allocator)
	if derr != .None {
		report_error(12, 11)
		return 2
	}
	report_bytes(12, 0, ds[:])

	cow := addr_from_hex("0xCD2a3d9F938E13CD947Ec05AbC7FE734Df8DD826")
	bob := addr_from_hex("0xbBbBBBBbbBBBbbbBbbBbbbbBBbBbbbbBbBbbBBbB")
	from_fields := []eip712.Named_Value{
		{name = "name", value = eip712.Val_String{value = "Cow"}},
		{name = "wallet", value = eip712.Val_Address{value = cow}},
	}
	to_fields := []eip712.Named_Value{
		{name = "name", value = eip712.Val_String{value = "Bob"}},
		{name = "wallet", value = eip712.Val_Address{value = bob}},
	}
	mail := eip712.Val_Struct{
		fields = []eip712.Named_Value{
			{name = "from", value = eip712.Val_Struct{fields = from_fields}},
			{name = "to", value = eip712.Val_Struct{fields = to_fields}},
			{name = "contents", value = eip712.Val_String{value = "Hello, Bob!"}},
		},
	}
	sh, sherr := eip712.hash_struct(defs, "Mail", mail, context.allocator)
	if sherr != .None {
		report_error(13, 12)
		return 3
	}
	report_bytes(13, 0, sh[:])

	sig_hash, herr := eip712.signing_hash_with_domain(domain, defs, "Mail", mail, context.allocator)
	if herr != .None {
		report_error(14, 13)
		return 4
	}
	report_bytes(14, 0, sig_hash[:])
	return 0
}

@(export, link_name="signing_test_eip712_json_sign")
test_eip712_json_sign :: proc() -> i32 {
	td, err := eip712.parse_typed_data_json(transmute([]u8)string(MAIL_JSON), context.allocator)
	if err != .None {
		report_error(15, 10)
		report_error(16, 10)
		return 1
	}
	defer eip712.typed_data_destroy(&td, context.allocator)

	h, herr := eip712.typed_data_signing_hash(td, context.allocator)
	if herr != .None {
		report_error(15, 11)
		return 2
	}
	report_bytes(15, 0, h[:])

	local, lerr := signer.from_hex(ANVIL_KEY_HEX)
	if lerr != signer.Error.None {
		report_error(16, 12)
		return 3
	}
	s: signer.Signer = local
	defer signer.signer_destroy(&s)
	sig, serr := signer.signer_sign_typed_data(&s, &td, context.allocator)
	if serr != signer.Error.None || !signature_canonical(sig) {
		report_error(16, 13)
		return 4
	}
	report_signature(16, sig)
	return 0
}

@(export, link_name="signing_test_eip191_sign")
test_eip191_sign :: proc() -> i32 {
	local, lerr := signer.from_hex(ANVIL_KEY_HEX)
	if lerr != signer.Error.None {
		report_error(21, 10)
		return 1
	}
	s: signer.Signer = local
	defer signer.signer_destroy(&s)
	msg := transmute([]u8)string("hello world")
	sig, serr := signer.signer_sign_message(&s, msg)
	if serr != signer.Error.None || !signature_canonical(sig) {
		report_error(21, 11)
		return 2
	}
	report_signature(21, sig)

	ctx, cerr := secp.context_create()
	if cerr != secp.Error.None {
		return 3
	}
	defer secp.context_destroy(&ctx)
	rs := secp.Recoverable_Signature{
		r             = types.u256_to_be_bytes(sig.r),
		s             = types.u256_to_be_bytes(sig.s),
		recovery_id   = sig.y_parity,
	}
	xy, rerr := secp.recover_xy(&ctx, eip712.personal_sign_hash(msg), rs)
	if rerr != secp.Error.None {
		return 4
	}
	pub64: [64]u8
	copy(pub64[:], xy[:])
	recovered := types.address_from_uncompressed_pubkey(pub64)
	want := addr_from_hex(ANVIL_ADDR_HEX)
	if recovered != want {
		return 5
	}
	return 0
}
