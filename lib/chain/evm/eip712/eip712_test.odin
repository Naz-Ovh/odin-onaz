package eip712

import "core:strings"
import "core:testing"
import types "onaz:chain/evm/types"

// Expected official EIP-712 spec vectors (Mail/Person example).
MAIL_DOMAIN_SEPARATOR :: "0xf2cee375fa42b42143804025fc449deafd50cc031ca257e0b194a650a912090f"
MAIL_STRUCT_HASH :: "0xc52c0ee5d84264471806290a3f2c4cecfc5490626bf912d01f240d7a274b371e"
MAIL_SIGNING_HASH :: "0xbe609aee343fb3c4b28e1df9e632fca64fcfaede20f02e86244efddf30957bd2"
MAIL_ENCODE_TYPE :: "Mail(Person from,Person to,string contents)Person(string name,address wallet)"

MAIL_JSON_HEAD :: `{"types":{"EIP712Domain":[{"name":"name","type":"string"},{"name":"version","type":"string"},{"name":"chainId","type":"uint256"},{"name":"verifyingContract","type":"address"}],"Person":[{"name":"name","type":"string"},{"name":"wallet","type":"address"}],"Mail":[{"name":"from","type":"Person"},{"name":"to","type":"Person"},{"name":"contents","type":"string"}]},"primaryType":"Mail","domain":{"name":"Ether Mail","version":"1","chainId":`
MAIL_JSON_TAIL :: `,"verifyingContract":"0xCcCCccccCCCCcCCCCCCcCcCccCcCCCcCcccccccC"},"message":{"from":{"name":"Cow","wallet":"0xCD2a3d9F938E13CD947Ec05AbC7FE734Df8DD826"},"to":{"name":"Bob","wallet":"0xbBbBBBBbbBBBbbbBbbBbbbbBBbBbbbbBbBbbBBbB"},"contents":"Hello, Bob!"}}`

expect_hash_hex :: proc(t: ^testing.T, h: types.Hash, want: string) {
	got := types.hash_to_hex(h)
	defer delete(got)
	testing.expect_value(t, got, want)
}

must_addr :: proc(t: ^testing.T, s: string) -> types.Address {
	addr, err := types.address_from_hex(s)
	testing.expect_value(t, err, types.Error.None)
	return addr
}

MAIL_DEFS := []Struct_Def{
	{name = "EIP712Domain", fields = []Field{{name = "name", type = "string"}, {name = "version", type = "string"}, {name = "chainId", type = "uint256"}, {name = "verifyingContract", type = "address"}}},
	{name = "Person", fields = []Field{{name = "name", type = "string"}, {name = "wallet", type = "address"}}},
	{name = "Mail", fields = []Field{{name = "from", type = "Person"}, {name = "to", type = "Person"}, {name = "contents", type = "string"}}},
}

mail_domain :: proc(t: ^testing.T) -> Domain {
	return Domain{name = "Ether Mail", version = "1", chain_id = types.u256_from_u64(1), verifying_contract = must_addr(t, "0xCcCCccccCCCCcCCCCCCcCcCccCcCCCcCcccccccC")}
}

fixed_bytes_2 :: proc(a: u8, b: u8, n: u8) -> Val_Fixed_Bytes {
	v: Val_Fixed_Bytes
	v.data[0] = a
	v.data[1] = b
	v.len = n
	return v
}

must_u256_dec :: proc(t: ^testing.T, s: string) -> types.U256 {
	v, err := types.u256_from_dec(s)
	testing.expect_value(t, err, types.Error.None)
	return v
}

@(test)
test_eip191_personal_sign :: proc(t: ^testing.T) {
	hello := transmute([]u8)string("Hello, world!")
	expect_hash_hex(t, personal_sign_hash(hello), "0xb453bd4e271eed985cbab8231da609c4ce0a9cf1f763b6c1594e76315510e0f1")
	// 0xd9eb... is the personal_sign hash of "hello world" (11 bytes).
	expect_hash_hex(t, personal_sign_hash(transmute([]u8)string("hello world")), "0xd9eba16ed0ecae432b71fe008c98cc872bb4cc214d3220a36f365326cf807d68")
	direct := types.keccak256_multi(transmute([]u8)string("\x19"), transmute([]u8)string("Ethereum Signed Message:\n13Hello, world!"))
	testing.expect(t, personal_sign_hash(hello) == direct)
	empty_want := types.keccak256_multi(transmute([]u8)string("\x19"), transmute([]u8)string("Ethereum Signed Message:\n0"))
	testing.expect(t, personal_sign_hash({}) == empty_want)
	long_msg: [100]u8
	for i in 0 ..< 100 {
		long_msg[i] = 'a'
	}
	long_want := types.keccak256_multi(transmute([]u8)string("\x19"), transmute([]u8)string("Ethereum Signed Message:\n"), transmute([]u8)string("100"), long_msg[:])
	testing.expect(t, personal_sign_hash(long_msg[:]) == long_want)
}

@(test)
test_eip191_validator_hash :: proc(t: ^testing.T) {
	addr := must_addr(t, "0x1111111111111111111111111111111111111111")
	data := transmute([]u8)string("validator-data")
	prefix := [2]u8{0x19, 0x00}
	addr_copy := addr
	want := types.keccak256_multi(prefix[:], addr_copy[:], data)
	testing.expect(t, eip191_validator_hash(addr, data) == want)
	testing.expect(t, eip191_validator_hash(addr, {}) == types.keccak256_multi(prefix[:], addr_copy[:], transmute([]u8)string("")))
}

@(test)
test_eip712_official_mail_vector :: proc(t: ^testing.T) {
	defs := MAIL_DEFS
	cow_addr := must_addr(t, "0xCD2a3d9F938E13CD947Ec05AbC7FE734Df8DD826")
	bob_addr := must_addr(t, "0xbBbBBBBbbBBBbbbBbbBbbbbBBbBbbbbBbBbbBBbB")
	from_fields := []Named_Value{{name = "name", value = Val_String{value = "Cow"}}, {name = "wallet", value = Val_Address{value = cow_addr}}}
	to_fields := []Named_Value{{name = "name", value = Val_String{value = "Bob"}}, {name = "wallet", value = Val_Address{value = bob_addr}}}
	mail_fields := []Named_Value{
		{name = "from", value = Val_Struct{fields = from_fields}},
		{name = "to", value = Val_Struct{fields = to_fields}},
		{name = "contents", value = Val_String{value = "Hello, Bob!"}},
	}
	mail := Val_Struct{fields = mail_fields}
	enc, eerr := encode_type(defs, "Mail")
	testing.expect_value(t, eerr, Error.None)
	defer delete(enc)
	testing.expect_value(t, enc, MAIL_ENCODE_TYPE)
	th, terr := type_hash(defs, "Mail")
	testing.expect_value(t, terr, Error.None)
	testing.expect(t, th == types.keccak256(transmute([]u8)string(MAIL_ENCODE_TYPE)))
	ds, derr := domain_separator(mail_domain(t))
	testing.expect_value(t, derr, Error.None)
	expect_hash_hex(t, ds, MAIL_DOMAIN_SEPARATOR)
	mh, merr := hash_struct(defs, "Mail", mail)
	testing.expect_value(t, merr, Error.None)
	expect_hash_hex(t, mh, MAIL_STRUCT_HASH)
	sh, serr := signing_hash_with_domain(mail_domain(t), defs, "Mail", mail)
	testing.expect_value(t, serr, Error.None)
	expect_hash_hex(t, sh, MAIL_SIGNING_HASH)
	dom_fields := []Named_Value{
		{name = "name", value = Val_String{value = "Ether Mail"}},
		{name = "version", value = Val_String{value = "1"}},
		{name = "chainId", value = Val_Uint{value = types.u256_from_u64(1)}},
		{name = "verifyingContract", value = Val_Address{value = must_addr(t, "0xCcCCccccCCCCcCCCCCCcCcCccCcCCCcCcccccccC")}},
	}
	dom_v := Val_Struct{fields = dom_fields}
	td := Typed_Data{types = defs, primary_type = "Mail", domain = dom_v, message = mail}
	fh, ferr := typed_data_signing_hash(td)
	testing.expect_value(t, ferr, Error.None)
	expect_hash_hex(t, fh, MAIL_SIGNING_HASH)
}

@(test)
test_eip712_json_mail_chain_variants :: proc(t: ^testing.T) {
	variants := []string{"1", "\"1\"", "\"0x1\""}
	for variant in variants {
		payload, perr := strings.concatenate([]string{MAIL_JSON_HEAD, variant, MAIL_JSON_TAIL})
		testing.expect(t, perr == nil)
		td, err := parse_typed_data_json(transmute([]u8)payload)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, td.primary_type, "Mail")
		h, herr := typed_data_signing_hash(td)
		testing.expect_value(t, herr, Error.None)
		expect_hash_hex(t, h, MAIL_SIGNING_HASH)
		typed_data_destroy(&td)
		delete(payload)
	}
}

@(test)
test_eip712_domain_empty_and_salt :: proc(t: ^testing.T) {
	empty_hash, eerr := domain_separator(Domain{})
	testing.expect_value(t, eerr, Error.None)
	th := types.keccak256(transmute([]u8)string("EIP712Domain()"))
	testing.expect(t, empty_hash == types.keccak256_multi(th[:]))
	salt: types.Hash
	for i in 0 ..< 32 {
		salt[i] = 0x11
	}
	with_salt, serr := domain_separator(Domain{name = "Ether Mail", version = "1", chain_id = types.u256_from_u64(1), salt = salt})
	testing.expect_value(t, serr, Error.None)
	without_salt, werr := domain_separator(Domain{name = "Ether Mail", version = "1", chain_id = types.u256_from_u64(1)})
	testing.expect_value(t, werr, Error.None)
	testing.expect(t, with_salt != without_salt)
}

PERMIT_JSON :: `{"types":{"EIP712Domain":[{"name":"name","type":"string"},{"name":"version","type":"string"},{"name":"chainId","type":"uint256"},{"name":"verifyingContract","type":"address"},{"name":"salt","type":"bytes32"}],"Permit":[{"name":"owner","type":"address"},{"name":"spender","type":"address"},{"name":"value","type":"uint256"},{"name":"nonce","type":"uint256"},{"name":"deadline","type":"uint256"}]},"primaryType":"Permit","domain":{"name":"USD Coin","version":"2","chainId":8453,"verifyingContract":"0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913","salt":"0x1111111111111111111111111111111111111111111111111111111111111111"},"message":{"owner":"0x1111111111111111111111111111111111111111","spender":"0x2222222222222222222222222222222222222222","value":"1000000000000000000000","nonce":0,"deadline":"0xFFFFFFFF"}}`

@(test)
test_eip712_json_permit_matches_manual :: proc(t: ^testing.T) {
	permit_json := PERMIT_JSON
	td, err := parse_typed_data_json(transmute([]u8)permit_json)
	defer typed_data_destroy(&td)
	testing.expect_value(t, err, Error.None)
	json_hash, jherr := typed_data_signing_hash(td)
	testing.expect_value(t, jherr, Error.None)
	salt: types.Hash
	for i in 0 ..< 32 {
		salt[i] = 0x11
	}
	dom := Domain{name = "USD Coin", version = "2", chain_id = types.u256_from_u64(8453), verifying_contract = must_addr(t, "0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913"), salt = salt}
	msg := Val_Struct{fields = []Named_Value{
		{name = "owner", value = Val_Address{value = must_addr(t, "0x1111111111111111111111111111111111111111")}},
		{name = "spender", value = Val_Address{value = must_addr(t, "0x2222222222222222222222222222222222222222")}},
		{name = "value", value = Val_Uint{value = must_u256_dec(t, "1000000000000000000000")}},
		{name = "nonce", value = Val_Uint{value = types.u256_from_u64(0)}},
		{name = "deadline", value = Val_Uint{value = types.u256_from_u64(0xFFFFFFFF)}},
	}}
	manual_hash, mherr := signing_hash_with_domain(dom, td.types, "Permit", msg)
	testing.expect_value(t, mherr, Error.None)
	testing.expect(t, json_hash == manual_hash)
}

BATCH_JSON :: `{"types":{"EIP712Domain":[{"name":"chainId","type":"uint256"}],"Person":[{"name":"name","type":"string"},{"name":"wallet","type":"address"}],"Batch":[{"name":"people","type":"Person[]"},{"name":"scores","type":"uint256[2]"},{"name":"matrix","type":"uint256[][]"},{"name":"pairs","type":"Person[2][]"},{"name":"blob","type":"bytes"},{"name":"digest","type":"bytes32"},{"name":"delta","type":"int256"},{"name":"ok","type":"bool"}]},"primaryType":"Batch","domain":{"chainId":1},"message":{"people":[{"name":"Cow","wallet":"0xCD2a3d9F938E13CD947Ec05AbC7FE734Df8DD826"}],"scores":[1,2],"matrix":[[1,2],[],[3]],"pairs":[[{"name":"Bob","wallet":"0xbBbBBBBbbBBBbbbBbbBbbbbBBbBbbbbBbBbbBBbB"},{"name":"Cow","wallet":"0xCD2a3d9F938E13CD947Ec05AbC7FE734Df8DD826"}]],"blob":"0xdeadbeef","digest":"0x000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f","delta":-42,"ok":true}}`

@(test)
test_eip712_json_arrays_and_scalars :: proc(t: ^testing.T) {
	batch_json := BATCH_JSON
	td, err := parse_typed_data_json(transmute([]u8)batch_json)
	defer typed_data_destroy(&td)
	testing.expect_value(t, err, Error.None)
	h, herr := hash_struct(td.types, "Batch", td.message)
	testing.expect_value(t, herr, Error.None)
	testing.expect(t, h != types.Hash{})
	enc, eerr := encode_type(td.types, "Batch")
	testing.expect_value(t, eerr, Error.None)
	defer delete(enc)
	testing.expect_value(t, enc, "Batch(Person[] people,uint256[2] scores,uint256[][] matrix,Person[2][] pairs,bytes blob,bytes32 digest,int256 delta,bool ok)Person(string name,address wallet)")
	bad_idx := strings.index(batch_json, "\"scores\":[1,2]")
	testing.expect(t, bad_idx >= 0)
	bad_payload, _ := strings.concatenate([]string{batch_json[:bad_idx], "\"scores\":[1]", batch_json[bad_idx + len("\"scores\":[1,2]"):]})
	defer delete(bad_payload)
	_, berr := parse_typed_data_json(transmute([]u8)bad_payload)
	testing.expect_value(t, berr, Error.Type_Mismatch)
}

@(test)
test_eip712_alphabetical_deps :: proc(t: ^testing.T) {
	defs := []Struct_Def{
		{name = "Zebra", fields = []Field{{name = "v", type = "uint256"}}},
		{name = "apple", fields = []Field{{name = "v", type = "uint256"}}},
		{name = "Banana", fields = []Field{{name = "v", type = "uint256"}}},
		{name = "Primary", fields = []Field{{name = "z", type = "Zebra"}, {name = "a", type = "apple"}, {name = "b", type = "Banana"}, {name = "many", type = "apple[]"}}},
	}
	enc, err := encode_type(defs, "Primary")
	testing.expect_value(t, err, Error.None)
	defer delete(enc)
	testing.expect_value(t, enc, "Primary(Zebra z,apple a,Banana b,apple[] many)Banana(uint256 v)Zebra(uint256 v)apple(uint256 v)")
}

@(test)
test_eip712_recursive_types :: proc(t: ^testing.T) {
	node_defs := []Struct_Def{{name = "Node", fields = []Field{{name = "child", type = "Node"}, {name = "v", type = "uint256"}}}}
	enc, eerr := encode_type(node_defs, "Node")
	testing.expect_value(t, eerr, Error.None)
	defer delete(enc)
	testing.expect_value(t, enc, "Node(Node child,uint256 v)")
	leaf := Val_Struct{fields = []Named_Value{{name = "v", value = Val_Uint{value = types.u256_from_u64(1)}}}}
	mid := Val_Struct{fields = []Named_Value{{name = "child", value = Val_Struct{fields = leaf.fields}}, {name = "v", value = Val_Uint{value = types.u256_from_u64(2)}}}}
	root := Val_Struct{fields = []Named_Value{{name = "child", value = Val_Struct{fields = mid.fields}}, {name = "v", value = Val_Uint{value = types.u256_from_u64(3)}}}}
	_, herr := hash_struct(node_defs, "Node", root)
	testing.expect_value(t, herr, Error.Cyclic_Type)
	tree_defs := []Struct_Def{{name = "Tree", fields = []Field{{name = "children", type = "Tree[]"}, {name = "v", type = "uint256"}}}}
	enc2, eerr2 := encode_type(tree_defs, "Tree")
	testing.expect_value(t, eerr2, Error.None)
	defer delete(enc2)
	testing.expect_value(t, enc2, "Tree(Tree[] children,uint256 v)")
	leaf2 := Val_Struct{fields = []Named_Value{{name = "children", value = Val_Array{}}, {name = "v", value = Val_Uint{value = types.u256_from_u64(2)}}}}
	root2 := Val_Struct{fields = []Named_Value{{name = "children", value = Val_Array{items = []Value{leaf2}}}, {name = "v", value = Val_Uint{value = types.u256_from_u64(1)}}}}
	th, terr := hash_struct(tree_defs, "Tree", root2)
	testing.expect_value(t, terr, Error.None)
	testing.expect(t, th != types.Hash{})
}

@(test)
test_eip712_manual_error_paths :: proc(t: ^testing.T) {
	defs := []Struct_Def{{name = "W", fields = []Field{{name = "v", type = "uint8"}, {name = "s", type = "int8"}, {name = "b", type = "bytes2"}}}}
	_, e1 := encode_type(defs, "Nope")
	testing.expect_value(t, e1, Error.Unknown_Type)
	ghost := []Struct_Def{{name = "W", fields = []Field{{name = "g", type = "Ghost"}}}}
	_, e2 := encode_type(ghost, "W")
	testing.expect_value(t, e2, Error.Unknown_Type)
	badtype := []Struct_Def{{name = "W", fields = []Field{{name = "v", type = "uint7"}}}}
	_, e3 := encode_type(badtype, "W")
	testing.expect_value(t, e3, Error.Invalid_Type)
	ok_val := Val_Struct{fields = []Named_Value{{name = "v", value = Val_Uint{value = types.u256_from_u64(255)}}, {name = "s", value = Val_Int{value = types.i256_from_i64(-128)}}, {name = "b", value = fixed_bytes_2(1, 2, 2)}}}
	_, eok := hash_struct(defs, "W", ok_val)
	testing.expect_value(t, eok, Error.None)
	missing := Val_Struct{fields = []Named_Value{{name = "v", value = Val_Uint{value = types.u256_from_u64(1)}}}}
	_, e4 := hash_struct(defs, "W", missing)
	testing.expect_value(t, e4, Error.Missing_Field)
	big := Val_Struct{fields = []Named_Value{{name = "v", value = Val_Uint{value = types.u256_from_u64(256)}}, {name = "s", value = Val_Int{value = types.i256_from_i64(0)}}, {name = "b", value = fixed_bytes_2(1, 2, 2)}}}
	_, e5 := hash_struct(defs, "W", big)
	testing.expect_value(t, e5, Error.Out_Of_Range)
	big_s := Val_Struct{fields = []Named_Value{{name = "v", value = Val_Uint{value = types.u256_from_u64(1)}}, {name = "s", value = Val_Int{value = types.i256_from_i64(128)}}, {name = "b", value = fixed_bytes_2(1, 2, 2)}}}
	_, e6 := hash_struct(defs, "W", big_s)
	testing.expect_value(t, e6, Error.Out_Of_Range)
	neg_s := Val_Struct{fields = []Named_Value{{name = "v", value = Val_Uint{value = types.u256_from_u64(1)}}, {name = "s", value = Val_Int{value = types.i256_from_i64(-129)}}, {name = "b", value = fixed_bytes_2(1, 2, 2)}}}
	_, e7 := hash_struct(defs, "W", neg_s)
	testing.expect_value(t, e7, Error.Out_Of_Range)
	wrong_len := Val_Struct{fields = []Named_Value{{name = "v", value = Val_Uint{value = types.u256_from_u64(1)}}, {name = "s", value = Val_Int{value = types.i256_from_i64(0)}}, {name = "b", value = fixed_bytes_2(1, 2, 3)}}}
	_, e8 := hash_struct(defs, "W", wrong_len)
	testing.expect_value(t, e8, Error.Type_Mismatch)
	wrong_kind := Val_Struct{fields = []Named_Value{{name = "v", value = Val_String{value = "x"}}, {name = "s", value = Val_Int{value = types.i256_from_i64(0)}}, {name = "b", value = fixed_bytes_2(1, 2, 2)}}}
	_, e9 := hash_struct(defs, "W", wrong_kind)
	testing.expect_value(t, e9, Error.Type_Mismatch)
}

@(test)
test_eip712_typed_data_domain_required :: proc(t: ^testing.T) {
	defs_no_domain := []Struct_Def{{name = "Mail", fields = []Field{{name = "contents", type = "string"}}}}
	td := Typed_Data{types = defs_no_domain, primary_type = "Mail", message = Val_Struct{fields = []Named_Value{{name = "contents", value = Val_String{value = "hi"}}}}}
	_, e1 := typed_data_signing_hash(td)
	testing.expect_value(t, e1, Error.Unknown_Type)
	dom_fields2 := []Named_Value{
		{name = "name", value = Val_String{value = "Ether Mail"}},
		{name = "version", value = Val_String{value = "1"}},
		{name = "chainId", value = Val_Uint{value = types.u256_from_u64(1)}},
		{name = "verifyingContract", value = Val_Address{value = must_addr(t, "0xCcCCccccCCCCcCCCCCCcCcCccCcCCCcCcccccccC")}},
	}
	dom_v2 := Val_Struct{fields = dom_fields2}
	td2 := Typed_Data{types = MAIL_DEFS, primary_type = "EIP712Domain", domain = dom_v2}
	h, herr := typed_data_signing_hash(td2)
	testing.expect_value(t, herr, Error.None)
	dh, derr := domain_separator(mail_domain(t))
	testing.expect_value(t, derr, Error.None)
	prefix := [2]u8{0x19, 0x01}
	dh_copy := dh
	testing.expect(t, h == types.keccak256_multi(prefix[:], dh_copy[:]))
}

@(test)
test_eip712_depth_exceeded_manual :: proc(t: ^testing.T) {
	suffix, _ := strings.repeat("[]", 40)
	defer delete(suffix)
	deep_type, _ := strings.concatenate([]string{"uint256", suffix})
	defer delete(deep_type)
	defs := []Struct_Def{{name = "W", fields = []Field{{name = "data", type = deep_type}}}}
	cur: Value = Val_Uint{value = types.u256_from_u64(1)}
	for _ in 0 ..< 40 {
		items, merr := make([]Value, 1)
		testing.expect(t, merr == nil)
		items[0] = cur
		cur = Val_Array{items = items}
	}
	root := Val_Struct{fields = []Named_Value{{name = "data", value = cur}}}
	_, herr := hash_struct(defs, "W", root)
	testing.expect_value(t, herr, Error.Max_Depth_Exceeded)
	root_copy := root
	value_destroy(&root_copy.fields[0].value)
	_, e2 := encode_type(defs, "W")
	testing.expect_value(t, e2, Error.Max_Depth_Exceeded)
}

json_payload_head :: `{"types":{"EIP712Domain":[{"name":"chainId","type":"uint256"}],`

@(test)
test_eip712_json_error_paths :: proc(t: ^testing.T) {
	_, e0 := parse_typed_data_json(transmute([]u8)string("{"))
	testing.expect_value(t, e0, Error.Invalid_Json)
	float_payload := json_payload_head + `"W":[{"name":"v","type":"uint256"}]},"primaryType":"W","domain":{"chainId":1},"message":{"v":1.5}}`
	_, e1 := parse_typed_data_json(transmute([]u8)float_payload)
	testing.expect_value(t, e1, Error.Type_Mismatch)
	missing_payload := json_payload_head + `"W":[{"name":"v","type":"uint256"}]},"primaryType":"W","domain":{"chainId":1},"message":{}}`
	_, e2 := parse_typed_data_json(transmute([]u8)missing_payload)
	testing.expect_value(t, e2, Error.Missing_Field)
	unknown_payload := json_payload_head + `"W":[{"name":"v","type":"uint256"}]},"primaryType":"Nope","domain":{"chainId":1},"message":{"v":1}}`
	_, e3 := parse_typed_data_json(transmute([]u8)unknown_payload)
	testing.expect_value(t, e3, Error.Unknown_Type)
	bad_addr := json_payload_head + `"A":[{"name":"a","type":"address"}]},"primaryType":"A","domain":{"chainId":1},"message":{"a":"0x1234"}}`
	_, e4 := parse_typed_data_json(transmute([]u8)bad_addr)
	testing.expect_value(t, e4, Error.Invalid_Hex)
	bad_bytes := json_payload_head + `"B":[{"name":"d","type":"bytes32"}]},"primaryType":"B","domain":{"chainId":1},"message":{"d":"0x1234"}}`
	_, e5 := parse_typed_data_json(transmute([]u8)bad_bytes)
	testing.expect_value(t, e5, Error.Type_Mismatch)
	bad_int := json_payload_head + `"I":[{"name":"v","type":"int8"}]},"primaryType":"I","domain":{"chainId":1},"message":{"v":200}}`
	_, e6 := parse_typed_data_json(transmute([]u8)bad_int)
	testing.expect_value(t, e6, Error.Out_Of_Range)
	neg_uint := json_payload_head + `"W":[{"name":"v","type":"uint256"}]},"primaryType":"W","domain":{"chainId":1},"message":{"v":-1}}`
	_, e7 := parse_typed_data_json(transmute([]u8)neg_uint)
	testing.expect_value(t, e7, Error.Out_Of_Range)
	bad_bool := json_payload_head + `"W":[{"name":"flag","type":"bool"}]},"primaryType":"W","domain":{"chainId":1},"message":{"flag":"yes"}}`
	_, e8 := parse_typed_data_json(transmute([]u8)bad_bool)
	testing.expect_value(t, e8, Error.Type_Mismatch)
	bad_hex_bytes := json_payload_head + `"W":[{"name":"b","type":"bytes"}]},"primaryType":"W","domain":{"chainId":1},"message":{"b":"0xzz"}}`
	_, e9 := parse_typed_data_json(transmute([]u8)bad_hex_bytes)
	testing.expect_value(t, e9, Error.Invalid_Hex)
}

@(test)
test_eip712_json_numeric_encodings_equivalent :: proc(t: ^testing.T) {
	make_payload :: proc(v_json: string, s_json: string) -> string {
		head := json_payload_head + `"W":[{"name":"v","type":"uint256"},{"name":"s","type":"int256"}]},"primaryType":"W","domain":{"chainId":1},"message":{"v":`
		mid := `,"s":`
		tail := `}}`
		out, _ := strings.concatenate([]string{head, v_json, mid, s_json, tail})
		return out
	}
	p1 := make_payload("1000", "-42")
	defer delete(p1)
	p2 := make_payload(`"1000"`, `"-42"`)
	defer delete(p2)
	p3 := make_payload(`"0x3e8"`, `"-0x2a"`)
	defer delete(p3)
	td1, e1 := parse_typed_data_json(transmute([]u8)p1)
	testing.expect_value(t, e1, Error.None)
	defer typed_data_destroy(&td1)
	td2, e2 := parse_typed_data_json(transmute([]u8)p2)
	testing.expect_value(t, e2, Error.None)
	defer typed_data_destroy(&td2)
	td3, e3 := parse_typed_data_json(transmute([]u8)p3)
	testing.expect_value(t, e3, Error.None)
	defer typed_data_destroy(&td3)
	h1, _ := hash_struct(td1.types, "W", td1.message)
	h2, _ := hash_struct(td2.types, "W", td2.message)
	h3, _ := hash_struct(td3.types, "W", td3.message)
	testing.expect(t, h1 == h2 && h2 == h3)
}

@(test)
test_eip712_json_depth_exceeded :: proc(t: ^testing.T) {
	b, berr := strings.builder_make()
	testing.expect(t, berr == nil)
	_, _ = strings.write_string(&b, json_payload_head)
	_, _ = strings.write_string(&b, `"W":[{"name":"data","type":"uint256`)
	for _ in 0 ..< 40 {
		_, _ = strings.write_string(&b, "[]")
	}
	_, _ = strings.write_string(&b, `"}]},"primaryType":"W","domain":{"chainId":1},"message":{"data":`)
	for _ in 0 ..< 40 {
		_, _ = strings.write_string(&b, "[")
	}
	_, _ = strings.write_string(&b, "1")
	for _ in 0 ..< 40 {
		_, _ = strings.write_string(&b, "]")
	}
	_, _ = strings.write_string(&b, "}}")
	payload := strings.to_string(b)
	defer delete(payload)
	_, err := parse_typed_data_json(transmute([]u8)payload)
	testing.expect_value(t, err, Error.Max_Depth_Exceeded)
}

@(test)
test_eip712_manual_batch_matches_json :: proc(t: ^testing.T) {
	batch_json := BATCH_JSON
	td, err := parse_typed_data_json(transmute([]u8)batch_json)
	defer typed_data_destroy(&td)
	testing.expect_value(t, err, Error.None)
	json_hash, jerr := hash_struct(td.types, "Batch", td.message)
	testing.expect_value(t, jerr, Error.None)
	cow := Val_Struct{fields = []Named_Value{{name = "name", value = Val_String{value = "Cow"}}, {name = "wallet", value = Val_Address{value = must_addr(t, "0xCD2a3d9F938E13CD947Ec05AbC7FE734Df8DD826")}}}}
	bob := Val_Struct{fields = []Named_Value{{name = "name", value = Val_String{value = "Bob"}}, {name = "wallet", value = Val_Address{value = must_addr(t, "0xbBbBBBBbbBBBbbbBbbBbbbbBBbBbbbbBbBbbBBbB")}}}}
	digest: [32]u8
	for i in 0 ..< 32 {
		digest[i] = u8(i)
	}
	msg := Val_Struct{fields = []Named_Value{
		{name = "people", value = Val_Array{items = []Value{cow}}},
		{name = "scores", value = Val_Array{items = []Value{Val_Uint{value = types.u256_from_u64(1)}, Val_Uint{value = types.u256_from_u64(2)}}}},
		{name = "matrix", value = Val_Array{items = []Value{Val_Array{items = []Value{Val_Uint{value = types.u256_from_u64(1)}, Val_Uint{value = types.u256_from_u64(2)}}}, Val_Array{}, Val_Array{items = []Value{Val_Uint{value = types.u256_from_u64(3)}}}}}},
		{name = "pairs", value = Val_Array{items = []Value{Val_Array{items = []Value{bob, cow}}}}},
		{name = "blob", value = Val_Bytes{data = []u8{0xDE, 0xAD, 0xBE, 0xEF}}},
		{name = "digest", value = Val_Fixed_Bytes{data = digest, len = 32}},
		{name = "delta", value = Val_Int{value = types.i256_from_i64(-42)}},
		{name = "ok", value = Val_Bool{value = true}},
	}}
	manual_hash, merr := hash_struct(td.types, "Batch", msg)
	testing.expect_value(t, merr, Error.None)
	testing.expect(t, json_hash == manual_hash)
}
@(test)
test_eip712_fixed_array_length_bounds :: proc(t: ^testing.T) {
	bad_lens := []string{"2147483648", "4294967296", "18446744073709551615"}
	for n in bad_lens {
		type_str := strings.concatenate([]string{"uint256[", n, "]"})
		defer delete(type_str)
		_, fixed_len, is_array, err := strip_outer_array(type_str)
		testing.expect_value(t, err, Error.Out_Of_Range)
		testing.expect_value(t, is_array, false)
		testing.expect_value(t, fixed_len, -1)
		_, _, serr := split_type(type_str)
		testing.expect_value(t, serr, Error.Out_Of_Range)
	}

	elem, fixed_len, is_array, err := strip_outer_array("uint256[2]")
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, elem, "uint256")
	testing.expect_value(t, fixed_len, 2)
	testing.expect_value(t, is_array, true)

	base, dims, serr := split_type("uint256[2][3][]")
	testing.expect_value(t, serr, Error.None)
	testing.expect_value(t, base, "uint256")
	testing.expect_value(t, dims, 3)

	_, max_len, _, max_err := strip_outer_array("uint256[2147483647]")
	testing.expect_value(t, max_err, Error.None)
	testing.expect_value(t, max_len, 2147483647)
}
