package tx

import "core:testing"
import types "onaz:chain/evm/types"
import rlp "onaz:encoding/rlp"
import secp256k1 "onaz:crypto/secp256k1"

ANVIL_KEY_HEX :: "ac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80"
ANVIL_ADDR_HEX :: "f39fd6e51aad88f6f4ce6ab8827279cfffb92266"

@(private)
hex_nibble :: proc(c: u8) -> (u8, bool) {
	switch c {
	case '0' ..= '9':
		return c - '0', true
	case 'a' ..= 'f':
		return c - 'a' + 10, true
	case 'A' ..= 'F':
		return c - 'A' + 10, true
	case:
		return 0, false
	}
}

@(private)
fill_hex :: proc(dst: []u8, s: string) -> bool {
	if len(s) != 2 * len(dst) {
		return false
	}
	for i in 0 ..< len(dst) {
		hi, ok_hi := hex_nibble(s[2 * i])
		lo, ok_lo := hex_nibble(s[2 * i + 1])
		if !ok_hi || !ok_lo {
			return false
		}
		dst[i] = hi << 4 | lo
	}
	return true
}

@(private)
hex_to_bytes :: proc(t: ^testing.T, s: string) -> []u8 {
	testing.expect(t, len(s) % 2 == 0)
	out := make([]u8, len(s) / 2)
	testing.expect(t, fill_hex(out, s))
	return out
}

@(private)
bytes_eq :: proc(a, b: []u8) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

@(private)
anvil_key :: proc() -> secp256k1.Secret_Key {
	key: secp256k1.Secret_Key
	_ = fill_hex(key[:], ANVIL_KEY_HEX)
	return key
}

@(private)
anvil_address :: proc(t: ^testing.T) -> types.Address {
	addr, err := types.address_from_hex(ANVIL_ADDR_HEX)
	testing.expect_value(t, err, types.Error.None)
	return addr
}

@(private)
addr_byte :: proc(b: u8) -> types.Address {
	addr: types.Address
	for i in 0 ..< 20 {
		addr[i] = b
	}
	return addr
}

@(private)
hash_byte :: proc(b: u8) -> types.Hash {
	h: types.Hash
	for i in 0 ..< 32 {
		h[i] = b + u8(i)
	}
	return h
}

@(private)
test_ctx :: proc(t: ^testing.T) -> (secp256k1.Context, bool) {
	if !secp256k1.SECP256K1_SUPPORTED {
		return {}, false
	}
	ctx, err := secp256k1.context_create()
	testing.expect_value(t, err, secp256k1.Error.None)
	return ctx, err == .None
}

@(private)
clone_bytes_owned :: proc(data: []u8) -> []u8 {
	if len(data) == 0 {
		return nil
	}
	out := make([]u8, len(data))
	copy(out, data)
	return out
}

@(private)
clone_access_owned :: proc(items: []Access_List_Item) -> []Access_List_Item {
	if len(items) == 0 {
		return nil
	}
	out := make([]Access_List_Item, len(items))
	for item, i in items {
		out[i].address = item.address
		if len(item.storage_keys) > 0 {
			keys := make([]types.Hash, len(item.storage_keys))
			copy(keys, item.storage_keys)
			out[i].storage_keys = keys
		}
	}
	return out
}

@(private)
clone_auth_owned :: proc(items: []Signed_Authorization) -> []Signed_Authorization {
	if len(items) == 0 {
		return nil
	}
	out := make([]Signed_Authorization, len(items))
	copy(out, items)
	return out
}

@(private)
owned_tx_clone :: proc(t: Tx) -> Tx {
	switch v in t {
	case Legacy_Tx:
		vv := v
		vv.input = clone_bytes_owned(v.input)
		return vv
	case Eip2930_Tx:
		vv := v
		vv.input = clone_bytes_owned(v.input)
		vv.access_list = clone_access_owned(v.access_list)
		return vv
	case Eip1559_Tx:
		vv := v
		vv.input = clone_bytes_owned(v.input)
		vv.access_list = clone_access_owned(v.access_list)
		return vv
	case Eip7702_Tx:
		vv := v
		vv.input = clone_bytes_owned(v.input)
		vv.access_list = clone_access_owned(v.access_list)
		vv.authorization_list = clone_auth_owned(v.authorization_list)
		return vv
	}
	return t
}

// roundtrip_owned signs owned (destroying it), encodes, decodes, and
// returns the decoded tx plus raw bytes; caller destroys both.
@(private)
roundtrip_owned :: proc(t: ^testing.T, ctx: ^secp256k1.Context, owned: Tx) -> (Signed_Tx, []u8) {
	owned_var := owned
	signed, serr := tx_sign(ctx, owned_var, anvil_key())
	testing.expect_value(t, serr, Error.None)
	raw, rerr := signed_tx_encode(signed)
	testing.expect_value(t, rerr, Error.None)
	tx_destroy(&owned_var)
	decoded, derr := signed_tx_decode(raw)
	testing.expect_value(t, derr, Error.None)
	return decoded, raw
}

@(private)
encoder_owned_bytes :: proc(e: ^rlp.Encoder) -> []u8 {
	src := rlp.encoder_bytes(e)
	out := make([]u8, len(src))
	copy(out, src)
	return out
}

@(private)
prepend_byte_owned :: proc(data: []u8, b: u8) -> []u8 {
	out := make([]u8, len(data) + 1)
	out[0] = b
	copy(out[1:], data)
	delete(data)
	return out
}

@(private)
craft_legacy_raw :: proc(v: u64) -> []u8 {
	e: rlp.Encoder
	_ = rlp.encoder_init(&e)
	defer rlp.encoder_destroy(&e)
	mark := rlp.list_begin(&e)
	_ = rlp.encode_u64(&e, 0)
	_ = rlp.encode_u256_limbs(&e, {})
	_ = rlp.encode_u64(&e, 21000)
	addr := addr_byte(0x35)
	_ = rlp.encode_bytes(&e, addr[:])
	_ = rlp.encode_u256_limbs(&e, {})
	_ = rlp.encode_bytes(&e, nil)
	_ = rlp.encode_u64(&e, v)
	_ = rlp.encode_u256_limbs(&e, types.u256_from_u64(1).limbs)
	_ = rlp.encode_u256_limbs(&e, types.u256_from_u64(1).limbs)
	_ = rlp.list_end(&e, mark)
	return encoder_owned_bytes(&e)
}

@(private)
craft_1559_raw :: proc(parity: u64, to_payload: []u8, r_val: u64, s_val: u64) -> []u8 {
	e: rlp.Encoder
	_ = rlp.encoder_init(&e)
	defer rlp.encoder_destroy(&e)
	mark := rlp.list_begin(&e)
	_ = rlp.encode_u64(&e, 1)
	_ = rlp.encode_u64(&e, 0)
	_ = rlp.encode_u256_limbs(&e, {})
	_ = rlp.encode_u256_limbs(&e, {})
	_ = rlp.encode_u64(&e, 21000)
	_ = rlp.encode_bytes(&e, to_payload)
	_ = rlp.encode_u256_limbs(&e, {})
	_ = rlp.encode_bytes(&e, nil)
	amark := rlp.list_begin(&e)
	_ = rlp.list_end(&e, amark)
	_ = rlp.encode_u64(&e, parity)
	_ = rlp.encode_u256_limbs(&e, types.u256_from_u64(r_val).limbs)
	_ = rlp.encode_u256_limbs(&e, types.u256_from_u64(s_val).limbs)
	_ = rlp.list_end(&e, mark)
	body := encoder_owned_bytes(&e)
	return prepend_byte_owned(body, 0x02)
}

@(private)
craft_7702_raw :: proc(to_payload: []u8, include_auth: bool) -> []u8 {
	e: rlp.Encoder
	_ = rlp.encoder_init(&e)
	defer rlp.encoder_destroy(&e)
	mark := rlp.list_begin(&e)
	_ = rlp.encode_u64(&e, 1)
	_ = rlp.encode_u64(&e, 0)
	_ = rlp.encode_u256_limbs(&e, {})
	_ = rlp.encode_u256_limbs(&e, {})
	_ = rlp.encode_u64(&e, 21000)
	_ = rlp.encode_bytes(&e, to_payload)
	_ = rlp.encode_u256_limbs(&e, {})
	_ = rlp.encode_bytes(&e, nil)
	amark := rlp.list_begin(&e)
	_ = rlp.list_end(&e, amark)
	umark := rlp.list_begin(&e)
	if include_auth {
		imark := rlp.list_begin(&e)
		_ = rlp.encode_u256_limbs(&e, types.u256_from_u64(1).limbs)
		dep := addr_byte(0x11)
		_ = rlp.encode_bytes(&e, dep[:])
		_ = rlp.encode_u64(&e, 3)
		_ = rlp.encode_u64(&e, 0)
		_ = rlp.encode_u256_limbs(&e, types.u256_from_u64(1).limbs)
		_ = rlp.encode_u256_limbs(&e, types.u256_from_u64(1).limbs)
		_ = rlp.list_end(&e, imark)
	}
	_ = rlp.list_end(&e, umark)
	_ = rlp.encode_u64(&e, 0)
	_ = rlp.encode_u256_limbs(&e, types.u256_from_u64(1).limbs)
	_ = rlp.encode_u256_limbs(&e, types.u256_from_u64(1).limbs)
	_ = rlp.list_end(&e, mark)
	body := encoder_owned_bytes(&e)
	return prepend_byte_owned(body, 0x04)
}

@(test)
test_eip155_official_vector :: proc(t: ^testing.T) {
	to_addr := addr_byte(0x35)
	txv := Legacy_Tx{
		chain_id = 1,
		nonce = 9,
		gas_price = types.u256_from_u64(20_000_000_000),
		gas_limit = 21000,
		to = to_addr,
		value = types.u256_from_u64(1_000_000_000_000_000_000),
		input = nil,
	}
	unsig, err := tx_encode_unsigned(txv)
	testing.expect_value(t, err, Error.None)
	want := hex_to_bytes(t, "ec098504a817c800825208943535353535353535353535353535353535353535880de0b6b3a764000080018080")
	testing.expect(t, bytes_eq(unsig, want))
	delete(unsig)
	delete(want)
	h, herr := tx_signing_hash(txv)
	testing.expect_value(t, herr, Error.None)
	want_hash: types.Hash
	testing.expect(t, fill_hex(want_hash[:], "daf5a779ae972f972197303d7b574746c7ef83eadac0f2791ad23db92e4c8e53"))
	testing.expect_value(t, h, want_hash)
}

@(test)
test_legacy_unsigned_zero_variants :: proc(t: ^testing.T) {
	pre := Legacy_Tx{gas_limit = 21000}
	got_pre, err_pre := tx_encode_unsigned(pre)
	testing.expect_value(t, err_pre, Error.None)
	want_pre := hex_to_bytes(t, "c88080825208808080")
	testing.expect(t, bytes_eq(got_pre, want_pre))
	delete(got_pre)
	delete(want_pre)
	eip155 := Legacy_Tx{chain_id = 1, gas_limit = 21000}
	got_155, err_155 := tx_encode_unsigned(eip155)
	testing.expect_value(t, err_155, Error.None)
	want_155 := hex_to_bytes(t, "cb8080825208808080018080")
	testing.expect(t, bytes_eq(got_155, want_155))
	delete(got_155)
	delete(want_155)
}

@(test)
test_legacy_sign_decode_recover :: proc(t: ^testing.T) {
	ctx, ok := test_ctx(t)
	if !ok {
		return
	}
	defer secp256k1.context_destroy(&ctx)
	want_addr := anvil_address(t)
	create_in := []u8{0x60, 0x80}
	create_tx := Legacy_Tx{
		nonce = 3,
		gas_price = types.u256_from_u64(1_000_000_000),
		gas_limit = 53000,
		value = types.u256_from_u64(5),
		input = create_in,
	}
	decoded_create, raw_create := roundtrip_owned(t, &ctx, owned_tx_clone(create_tx))
	testing.expect(t, raw_create[0] >= 0xc0)
	if cl, is_legacy := decoded_create.tx.(Legacy_Tx); is_legacy {
		_, has_chain := cl.chain_id.?
		testing.expect(t, !has_chain)
		_, has_to := cl.to.?
		testing.expect(t, !has_to)
		testing.expect(t, bytes_eq(cl.input, create_in))
	} else {
		testing.expect(t, false)
	}
	sender_create, serr_c := signed_tx_recover_sender(&ctx, decoded_create)
	testing.expect_value(t, serr_c, Error.None)
	testing.expect_value(t, sender_create, want_addr)
	signed_tx_destroy(&decoded_create)
	delete(raw_create)
	recip := addr_byte(0x35)
	pay_tx := Legacy_Tx{
		chain_id = 1,
		nonce = 9,
		gas_price = types.u256_from_u64(20_000_000_000),
		gas_limit = 21000,
		to = recip,
		value = types.u256_from_u64(1_000_000_000_000_000_000),
	}
	decoded_pay, raw_pay := roundtrip_owned(t, &ctx, owned_tx_clone(pay_tx))
	if pl, is_legacy2 := decoded_pay.tx.(Legacy_Tx); is_legacy2 {
		cid, has_chain2 := pl.chain_id.?
		testing.expect(t, has_chain2)
		testing.expect_value(t, cid, u64(1))
		to2, has_to2 := pl.to.?
		testing.expect(t, has_to2)
		testing.expect_value(t, to2, recip)
		testing.expect_value(t, pl.nonce, u64(9))
	} else {
		testing.expect(t, false)
	}
	sender_pay, serr_p := signed_tx_recover_sender(&ctx, decoded_pay)
	testing.expect_value(t, serr_p, Error.None)
	testing.expect_value(t, sender_pay, want_addr)
	pay_hash, pherr := signed_tx_hash(decoded_pay)
	testing.expect_value(t, pherr, Error.None)
	testing.expect_value(t, pay_hash, types.keccak256(raw_pay))
	signed_tx_destroy(&decoded_pay)
	delete(raw_pay)
}

@(test)
test_eip2930_roundtrip :: proc(t: ^testing.T) {
	ctx, ok := test_ctx(t)
	if !ok {
		return
	}
	defer secp256k1.context_destroy(&ctx)
	recip := addr_byte(0x22)
	key1 := hash_byte(0xa0)
	key2 := hash_byte(0xb0)
	access := []Access_List_Item{
		{address = addr_byte(0x33), storage_keys = []types.Hash{key1, key2}},
		{address = addr_byte(0x44)},
	}
	typed := Eip2930_Tx{
		chain_id = 31337,
		nonce = 2,
		gas_price = types.u256_from_u64(2_000_000_000),
		gas_limit = 50000,
		to = recip,
		value = types.u256_from_u64(12345),
		input = []u8{0x01, 0xff, 0x80},
		access_list = access,
	}
	decoded, raw := roundtrip_owned(t, &ctx, owned_tx_clone(typed))
	testing.expect_value(t, raw[0], u8(0x01))
	testing.expect_value(t, tx_type(decoded.tx), Tx_Type.Eip_2930)
	if etx, is_2930 := decoded.tx.(Eip2930_Tx); is_2930 {
		testing.expect_value(t, etx.chain_id, u64(31337))
		testing.expect_value(t, etx.gas_limit, u64(50000))
		testing.expect(t, bytes_eq(etx.input, []u8{0x01, 0xff, 0x80}))
		testing.expect_value(t, len(etx.access_list), 2)
		if len(etx.access_list) == 2 {
			testing.expect_value(t, etx.access_list[0].address, addr_byte(0x33))
			testing.expect_value(t, len(etx.access_list[0].storage_keys), 2)
			testing.expect_value(t, etx.access_list[0].storage_keys[0], key1)
			testing.expect_value(t, etx.access_list[0].storage_keys[1], key2)
			testing.expect_value(t, etx.access_list[1].address, addr_byte(0x44))
			testing.expect_value(t, len(etx.access_list[1].storage_keys), 0)
		}
	} else {
		testing.expect(t, false)
	}
	sender, serr := signed_tx_recover_sender(&ctx, decoded)
	testing.expect_value(t, serr, Error.None)
	testing.expect_value(t, sender, anvil_address(t))
	signed_tx_destroy(&decoded)
	delete(raw)
}

@(test)
test_eip1559_roundtrip_and_zero_creation :: proc(t: ^testing.T) {
	ctx, ok := test_ctx(t)
	if !ok {
		return
	}
	defer secp256k1.context_destroy(&ctx)
	recip := addr_byte(0x55)
	access := []Access_List_Item{{address = addr_byte(0x66), storage_keys = []types.Hash{hash_byte(0xc0)}}}
	typed := Eip1559_Tx{
		chain_id = 1,
		nonce = 4,
		max_priority_fee_per_gas = types.u256_from_u64(1_500_000_000),
		max_fee_per_gas = types.u256_from_u64(30_000_000_000),
		gas_limit = 60000,
		to = recip,
		value = types.u256_from_u64(777),
		input = []u8{0xde, 0xad},
		access_list = access,
	}
	decoded, raw := roundtrip_owned(t, &ctx, owned_tx_clone(typed))
	testing.expect_value(t, raw[0], u8(0x02))
	testing.expect_value(t, tx_type(decoded.tx), Tx_Type.Eip_1559)
	if etx, is_1559 := decoded.tx.(Eip1559_Tx); is_1559 {
		testing.expect_value(t, etx.max_fee_per_gas, types.u256_from_u64(30_000_000_000))
		testing.expect_value(t, etx.max_priority_fee_per_gas, types.u256_from_u64(1_500_000_000))
		testing.expect_value(t, len(etx.access_list), 1)
		testing.expect(t, bytes_eq(etx.input, []u8{0xde, 0xad}))
		to2, has_to := etx.to.?
		testing.expect(t, has_to)
		testing.expect_value(t, to2, recip)
	} else {
		testing.expect(t, false)
	}
	sender, serr := signed_tx_recover_sender(&ctx, decoded)
	testing.expect_value(t, serr, Error.None)
	testing.expect_value(t, sender, anvil_address(t))
	txh, therr := signed_tx_hash(decoded)
	testing.expect_value(t, therr, Error.None)
	testing.expect_value(t, txh, types.keccak256(raw))
	signed_tx_destroy(&decoded)
	delete(raw)
	zero_tx := Eip1559_Tx{chain_id = 1, gas_limit = 21000}
	decoded_zero, raw_zero := roundtrip_owned(t, &ctx, owned_tx_clone(zero_tx))
	testing.expect_value(t, raw_zero[0], u8(0x02))
	if ztx, is_z := decoded_zero.tx.(Eip1559_Tx); is_z {
		_, has_to_z := ztx.to.?
		testing.expect(t, !has_to_z)
		testing.expect_value(t, len(ztx.access_list), 0)
		testing.expect_value(t, len(ztx.input), 0)
		testing.expect(t, types.u256_is_zero(ztx.value))
		testing.expect(t, types.u256_is_zero(ztx.max_fee_per_gas))
		testing.expect(t, types.u256_is_zero(ztx.max_priority_fee_per_gas))
	} else {
		testing.expect(t, false)
	}
	sender_z, serr_z := signed_tx_recover_sender(&ctx, decoded_zero)
	testing.expect_value(t, serr_z, Error.None)
	testing.expect_value(t, sender_z, anvil_address(t))
	signed_tx_destroy(&decoded_zero)
	delete(raw_zero)
}

@(test)
test_eip7702_authorization_and_tx :: proc(t: ^testing.T) {
	ctx, ok := test_ctx(t)
	if !ok {
		return
	}
	defer secp256k1.context_destroy(&ctx)
	dep_addr := addr_byte(0x11)
	auth := Authorization{chain_id = types.u256_from_u64(31337), address = dep_addr, nonce = 7}
	// Independent expected signing hash: 0x05 || rlp([chain,addr,nonce]).
	e: rlp.Encoder
	testing.expect_value(t, rlp.encoder_init(&e), rlp.Error.None)
	mark := rlp.list_begin(&e)
	testing.expect_value(t, rlp.encode_u256_limbs(&e, auth.chain_id.limbs), rlp.Error.None)
	testing.expect_value(t, rlp.encode_bytes(&e, dep_addr[:]), rlp.Error.None)
	testing.expect_value(t, rlp.encode_u64(&e, auth.nonce), rlp.Error.None)
	testing.expect_value(t, rlp.list_end(&e, mark), rlp.Error.None)
	body := encoder_owned_bytes(&e)
	rlp.encoder_destroy(&e)
	preimage := prepend_byte_owned(body, 0x05)
	want_hash := types.keccak256(preimage)
	delete(preimage)
	got_hash, gherr := authorization_signing_hash(auth)
	testing.expect_value(t, gherr, Error.None)
	testing.expect_value(t, got_hash, want_hash)
	sa, saerr := authorization_sign(&ctx, auth, anvil_key())
	testing.expect_value(t, saerr, Error.None)
	testing.expect(t, types.signature_is_valid(sa.signature))
	testing.expect(t, types.signature_is_low_s(sa.signature))
	authority, aerr := authorization_recover_authority(&ctx, sa)
	testing.expect_value(t, aerr, Error.None)
	testing.expect_value(t, authority, anvil_address(t))
	sa_high := sa
	ns, nserr := types.u256_checked_sub(types.SECP256K1_N, sa.signature.s)
	testing.expect_value(t, nserr, types.Error.None)
	sa_high.signature.s = ns
	sa_high.signature.y_parity ~= 1
	_, herr := authorization_recover_authority(&ctx, sa_high)
	testing.expect_value(t, herr, Error.High_S)
	recip := addr_byte(0x22)
	access := []Access_List_Item{{address = addr_byte(0x77), storage_keys = []types.Hash{hash_byte(0xd0)}}}
	typed := Eip7702_Tx{
		chain_id = 31337,
		nonce = 1,
		max_priority_fee_per_gas = types.u256_from_u64(1_000_000_000),
		max_fee_per_gas = types.u256_from_u64(20_000_000_000),
		gas_limit = 80000,
		to = recip,
		value = types.u256_from_u64(42),
		input = []u8{0x01},
		access_list = access,
		authorization_list = []Signed_Authorization{sa},
	}
	decoded, raw := roundtrip_owned(t, &ctx, owned_tx_clone(typed))
	testing.expect_value(t, raw[0], u8(0x04))
	testing.expect_value(t, tx_type(decoded.tx), Tx_Type.Eip_7702)
	if etx, is_7702 := decoded.tx.(Eip7702_Tx); is_7702 {
		testing.expect_value(t, etx.to, recip)
		testing.expect_value(t, len(etx.authorization_list), 1)
		testing.expect_value(t, len(etx.access_list), 1)
		if len(etx.authorization_list) == 1 {
			dauth := etx.authorization_list[0]
			testing.expect_value(t, dauth.auth.chain_id, auth.chain_id)
			testing.expect_value(t, dauth.auth.address, dep_addr)
			testing.expect_value(t, dauth.auth.nonce, u64(7))
			testing.expect_value(t, dauth.signature, sa.signature)
			dauthority, derr := authorization_recover_authority(&ctx, dauth)
			testing.expect_value(t, derr, Error.None)
			testing.expect_value(t, dauthority, anvil_address(t))
		}
	} else {
		testing.expect(t, false)
	}
	sender, serr := signed_tx_recover_sender(&ctx, decoded)
	testing.expect_value(t, serr, Error.None)
	testing.expect_value(t, sender, anvil_address(t))
	signed_tx_destroy(&decoded)
	delete(raw)
}

@(test)
test_decode_rejections :: proc(t: ^testing.T) {
	_, e1 := signed_tx_decode([]u8{0x03, 0xc0})
	testing.expect_value(t, e1, Error.Unsupported_Tx_Type)
	_, e2 := signed_tx_decode([]u8{0x7f})
	testing.expect_value(t, e2, Error.Unsupported_Tx_Type)
	_, e3 := signed_tx_decode([]u8{0x05, 0xc0})
	testing.expect_value(t, e3, Error.Unsupported_Tx_Type)
	_, e4 := signed_tx_decode(nil)
	testing.expect_value(t, e4, Error.Invalid_Rlp)
	_, e5 := signed_tx_decode([]u8{0x02})
	testing.expect_value(t, e5, Error.Invalid_Rlp)
	good_to := addr_byte(0x55)
	base_raw := craft_1559_raw(0, good_to[:], 1, 1)
	_, e6 := signed_tx_decode(base_raw[:len(base_raw) - 1])
	testing.expect_value(t, e6, Error.Invalid_Rlp)
	trailing := make([]u8, len(base_raw) + 1)
	copy(trailing, base_raw)
	trailing[len(base_raw)] = 0x00
	_, e7 := signed_tx_decode(trailing)
	testing.expect_value(t, e7, Error.Trailing_Bytes)
	delete(trailing)
	bad_parity := craft_1559_raw(27, good_to[:], 1, 1)
	_, e8 := signed_tx_decode(bad_parity)
	testing.expect_value(t, e8, Error.Invalid_V)
	delete(bad_parity)
	bad_parity2 := craft_1559_raw(2, good_to[:], 1, 1)
	_, e9 := signed_tx_decode(bad_parity2)
	testing.expect_value(t, e9, Error.Invalid_V)
	delete(bad_parity2)
	to19: [19]u8
	raw19 := craft_1559_raw(0, to19[:], 1, 1)
	_, e10 := signed_tx_decode(raw19)
	testing.expect_value(t, e10, Error.Invalid_Address)
	delete(raw19)
	to21: [21]u8
	raw21 := craft_1559_raw(0, to21[:], 1, 1)
	_, e11 := signed_tx_decode(raw21)
	testing.expect_value(t, e11, Error.Invalid_Address)
	delete(raw21)
	raw_r0 := craft_1559_raw(0, good_to[:], 0, 1)
	_, e12 := signed_tx_decode(raw_r0)
	testing.expect_value(t, e12, Error.Invalid_Signature)
	delete(raw_r0)
	bad_vs := [3]u64{2, 29, 34}
	for v_bad in bad_vs {
		raw_v := craft_legacy_raw(v_bad)
		_, ev := signed_tx_decode(raw_v)
		testing.expect_value(t, ev, Error.Invalid_V)
		delete(raw_v)
	}
	raw7702_empty_to := craft_7702_raw(nil, true)
	_, e13 := signed_tx_decode(raw7702_empty_to)
	testing.expect_value(t, e13, Error.Empty_To_Disallowed)
	delete(raw7702_empty_to)
	raw7702_empty_auth := craft_7702_raw(good_to[:], false)
	_, e14 := signed_tx_decode(raw7702_empty_auth)
	testing.expect_value(t, e14, Error.Invalid_Auth_List)
	delete(raw7702_empty_auth)
	delete(base_raw)
}

@(test)
test_high_s_recover :: proc(t: ^testing.T) {
	ctx, ok := test_ctx(t)
	if !ok {
		return
	}
	defer secp256k1.context_destroy(&ctx)
	typed := Eip1559_Tx{chain_id = 1, gas_limit = 21000, to = addr_byte(0x55)}
	owned := owned_tx_clone(typed)
	signed, serr := tx_sign(&ctx, owned, anvil_key())
	testing.expect_value(t, serr, Error.None)
	high := signed
	ns, nserr := types.u256_checked_sub(types.SECP256K1_N, signed.signature.s)
	testing.expect_value(t, nserr, types.Error.None)
	high.signature.s = ns
	high.signature.y_parity ~= 1
	_, herr := signed_tx_recover_sender(&ctx, high)
	testing.expect_value(t, herr, Error.High_S)
	addr_ok, aerr := signed_tx_recover_sender(&ctx, high, context.allocator, false)
	testing.expect_value(t, aerr, Error.None)
	testing.expect_value(t, addr_ok, anvil_address(t))
	owned_var := owned
	tx_destroy(&owned_var)
}

@(test)
test_tx_type_and_zero_destroy :: proc(t: ^testing.T) {
	testing.expect_value(t, tx_type(Legacy_Tx{}), Tx_Type.Legacy)
	testing.expect_value(t, tx_type(Eip2930_Tx{}), Tx_Type.Eip_2930)
	testing.expect_value(t, tx_type(Eip1559_Tx{}), Tx_Type.Eip_1559)
	testing.expect_value(t, tx_type(Eip7702_Tx{}), Tx_Type.Eip_7702)
	zero_signed: Signed_Tx
	signed_tx_destroy(&zero_signed)
	signed_tx_destroy(&zero_signed)
	zero_tx: Tx
	tx_destroy(&zero_tx)
	tx_destroy(&zero_tx)
	signed_tx_destroy(nil)
	tx_destroy(nil)
}

@(test)
test_sign_and_encode_rejections :: proc(t: ^testing.T) {
	ctx, ok := test_ctx(t)
	if !ok {
		return
	}
	defer secp256k1.context_destroy(&ctx)
	plain := Legacy_Tx{gas_limit = 21000, to = addr_byte(0x35)}
	_, serr := tx_sign(&ctx, plain, secp256k1.Secret_Key{})
	testing.expect_value(t, serr, Error.Sign_Failed)
	bad_sig := types.Signature{r = types.u256_from_u64(1), s = types.u256_from_u64(1), y_parity = 2}
	typed_bad := Signed_Tx{tx = Eip1559_Tx{chain_id = 1, gas_limit = 21000}, signature = bad_sig}
	_, eerr := signed_tx_encode(typed_bad)
	testing.expect_value(t, eerr, Error.Invalid_V)
	legacy_bad := Signed_Tx{tx = plain, signature = bad_sig}
	_, lerr := signed_tx_encode(legacy_bad)
	testing.expect_value(t, lerr, Error.Invalid_V)
	_, rerr := signed_tx_recover_sender(&ctx, typed_bad)
	testing.expect_value(t, rerr, Error.Invalid_Signature)
	huge := Legacy_Tx{chain_id = max(u64), gas_limit = 21000}
	huge_signed, herr := tx_sign(&ctx, huge, anvil_key())
	testing.expect_value(t, herr, Error.None)
	_, verr := signed_tx_encode(huge_signed)
	testing.expect_value(t, verr, Error.Invalid_Chain_Id)
}