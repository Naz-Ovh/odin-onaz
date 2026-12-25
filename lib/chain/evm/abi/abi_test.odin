package abi

import "core:strings"
import "core:testing"
import types "onaz:chain/evm/types"

// Shared test helpers. parse_types/make_test_params results own
// their type allocations (release with destroy_test_types /
// destroy_test_params); parameter names in specs are literals and
// are never freed. Hand-built Abi_Values in tests borrow literal
// strings and slices and must not be passed to value_destroy.

bytes_eq_test :: proc(a, b: []u8) -> bool {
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

hex_to_bytes_test :: proc(t: ^testing.T, s: string) -> []u8 {
	out := make([]u8, len(s) / 2)
	_, err := types.hex_decode_buf(s, out)
	testing.expect_value(t, err, types.Error.None)
	return out
}

put_word_test :: proc(dst: []u8, pos: int, v: u64) {
	w := types.u256_to_be_bytes(types.u256_from_u64(v))
	copy(dst[pos:pos + 32], w[:])
}

put_bytes_test :: proc(dst: []u8, pos: int, src: []u8) {
	copy(dst[pos:], src)
}

parse_types_test :: proc(t: ^testing.T, sigs: ..string) -> []Abi_Type {
	out := make([]Abi_Type, len(sigs))
	for i in 0 ..< len(sigs) {
		parsed, err := parse_type(sigs[i])
		testing.expect_value(t, err, Error.None)
		out[i] = parsed
	}
	return out
}

destroy_types_test :: proc(param_types: []Abi_Type) {
	for i in 0 ..< len(param_types) {
		type_destroy(&param_types[i])
	}
	delete(param_types)
}

Test_Param_Spec :: struct {
	name:    string,
	sig:     string,
	indexed: bool,
}

make_test_params :: proc(t: ^testing.T, specs: []Test_Param_Spec) -> []Abi_Param {
	out := make([]Abi_Param, len(specs))
	for i in 0 ..< len(specs) {
		parsed, err := parse_type(specs[i].sig)
		testing.expect_value(t, err, Error.None)
		out[i] = Abi_Param{name = specs[i].name, type = parsed, indexed = specs[i].indexed}
	}
	return out
}

destroy_test_params :: proc(params: []Abi_Param) {
	for i in 0 ..< len(params) {
		type_destroy(&params[i].type)
	}
	delete(params)
}

fixed_bytes_test :: proc(s: string) -> Val_Fixed_Bytes {
	v: Val_Fixed_Bytes
	copy(v.data[:], transmute([]u8)s)
	v.len = u8(len(s))
	return v
}

address_fill_test :: proc(b: u8) -> types.Address {
	addr: types.Address
	for i in 0 ..< 20 {
		addr[i] = b
	}
	return addr
}

@(test)
test_parse_type_canonical :: proc(t: ^testing.T) {
	cases := [12]struct {
		input, want: string,
	}{
		{"uint", "uint256"},
		{"int", "int256"},
		{"uint8", "uint8"},
		{"address", "address"},
		{"bytes", "bytes"},
		{"bytes32", "bytes32"},
		{"string", "string"},
		{"bool", "bool"},
		{"uint256[2][]", "uint256[2][]"},
		{"bytes3[2]", "bytes3[2]"},
		{"(address,(uint256,bytes)[])", "(address,(uint256,bytes)[])"},
		{"(uint256,bool)[]", "(uint256,bool)[]"},
	}
	for c in cases {
		parsed, err := parse_type(c.input)
		testing.expect_value(t, err, Error.None)
		canon, cerr := type_canonical(parsed)
		testing.expect_value(t, cerr, Error.None)
		testing.expect_value(t, canon, c.want)
		if len(canon) > 0 {
			delete(canon)
		}
		type_destroy(&parsed)
	}
	// uint256[2][] is a dynamic array of fixed [2] arrays.
	outer_t, oerr := parse_type("uint256[2][]")
	testing.expect_value(t, oerr, Error.None)
	outer, ok_outer := outer_t.(Type_Array)
	testing.expect(t, ok_outer)
	if ok_outer {
		inner, ok_inner := outer.elem^.(Type_Fixed_Array)
		testing.expect(t, ok_inner)
		if ok_inner {
			testing.expect_value(t, inner.len, 2)
			elem, ok_elem := inner.elem^.(Type_Uint)
			testing.expect(t, ok_elem && elem.bits == 256)
		}
	}
	type_destroy(&outer_t)
}

@(test)
test_parse_type_invalid :: proc(t: ^testing.T) {
	inputs := []string{
		"",
		"uint7",
		"uint264",
		"uint0",
		"bytes0",
		"bytes33",
		"foo",
		"fixed128x18",
		"uint256[",
		"uint256[abc]",
		"uint256[]]",
		"(uint256",
		"(uint256,)",
		"uint256]x",
		"123",
	}
	for input in inputs {
		parsed, err := parse_type(input)
		testing.expect(t, err != Error.None)
		type_destroy(&parsed)
	}
}

@(test)
test_parse_type_depth :: proc(t: ^testing.T) {
	make_nested := proc(count: int) -> string {
		buf: [512]u8
		n := copy(buf[:], transmute([]u8)string("uint256"))
		for _ in 0 ..< count {
			n += copy(buf[n:], transmute([]u8)string("[]"))
		}
		s, _ := strings.clone(string(buf[:n]))
		return s
	}
	ok_sig := make_nested(32)
	defer delete(ok_sig)
	ok_t, ok_err := parse_type(ok_sig)
	testing.expect_value(t, ok_err, Error.None)
	type_destroy(&ok_t)
	bad_sig := make_nested(33)
	defer delete(bad_sig)
	bad_t, bad_err := parse_type(bad_sig)
	testing.expect_value(t, bad_err, Error.Max_Depth_Exceeded)
	type_destroy(&bad_t)
}

@(test)
test_parse_type_tuple_suffix_depth_tracks_validate :: proc(t: ^testing.T) {
	make_nested := proc(count: int) -> string {
		inner := strings.builder_make()
		strings.write_string(&inner, "uint256")
		for _ in 0 ..< count {
			next := strings.builder_make()
			strings.write_byte(&next, '(')
			strings.write_string(&next, strings.to_string(inner))
			strings.write_string(&next, ")[]")
			strings.builder_destroy(&inner)
			inner = next
		}
		s, _ := strings.clone(strings.to_string(inner))
		strings.builder_destroy(&inner)
		return s
	}
	// Each (X)[] layer is an array plus a tuple, so 16 layers reach
	// depth 32 (the documented limit) and 17 layers reach depth 34.
	ok_sig := make_nested(16)
	defer delete(ok_sig)
	ok_t, ok_err := parse_type(ok_sig)
	testing.expect_value(t, ok_err, Error.None)
	if ok_err == Error.None {
		testing.expect_value(t, validate_type(ok_t), Error.None)
		type_destroy(&ok_t)
	}
	bad_sig := make_nested(17)
	defer delete(bad_sig)
	bad_t, bad_err := parse_type(bad_sig)
	testing.expect_value(t, bad_err, Error.Max_Depth_Exceeded)
	type_destroy(&bad_t)
}

@(test)
test_type_dynamic_head_words :: proc(t: ^testing.T) {
	cases := [11]struct {
		sig:     string,
		is_dyn:  bool,
		words:   int,
	}{
		{"uint256", false, 1},
		{"address", false, 1},
		{"bytes", true, 1},
		{"string", true, 1},
		{"uint256[0]", false, 0},
		{"bytes[0]", false, 0},
		{"uint256[2]", false, 2},
		{"bytes[2]", true, 1},
		{"(uint16,bytes2)", false, 2},
		{"(uint256,bytes)", true, 1},
		{"uint256[2][]", true, 1},
	}
	for c in cases {
		parsed, err := parse_type(c.sig)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, type_is_dynamic(parsed), c.is_dyn)
		testing.expect_value(t, type_head_words(parsed), c.words)
		type_destroy(&parsed)
	}
}

@(test)
test_selector_and_topic :: proc(t: ^testing.T) {
	sel := function_selector("transfer(address,uint256)")
	testing.expect(t, sel == [4]u8{0xa9, 0x05, 0x9c, 0xbb})
	sel2 := function_selector("baz(uint32,bool)")
	testing.expect(t, sel2 == [4]u8{0xcd, 0xcd, 0x77, 0xc0})
	topic := event_topic("Transfer(address,address,uint256)")
	want := hex_to_bytes_test(t, "ddf252ad1be2c89b69c2b068fc378daa952ba7f163c4a11628f55a4df523b3ef")
	defer delete(want)
	testing.expect(t, bytes_eq_test(topic[:], want))
}

@(test)
test_function_event_sig_from_abi :: proc(t: ^testing.T) {
	fn_params := make_test_params(t, {
		{"to", "address", false},
		{"amount", "uint256", false},
	})
	defer destroy_test_params(fn_params)
	fn := Abi_Function{name = "transfer", inputs = fn_params}
	sig, serr := function_canonical_sig(fn)
	testing.expect_value(t, serr, Error.None)
	testing.expect_value(t, sig, "transfer(address,uint256)")
	sel, selerr := function_selector_from_abi(fn)
	testing.expect_value(t, selerr, Error.None)
	testing.expect(t, sel == [4]u8{0xa9, 0x05, 0x9c, 0xbb})
	if len(sig) > 0 {
		delete(sig)
	}
	ev_params := make_test_params(t, {
		{"from", "address", true},
		{"to", "address", true},
		{"value", "uint256", false},
	})
	defer destroy_test_params(ev_params)
	ev := Abi_Event{name = "Transfer", inputs = ev_params}
	esig, eerr := event_canonical_sig(ev)
	testing.expect_value(t, eerr, Error.None)
	testing.expect_value(t, esig, "Transfer(address,address,uint256)")
	if len(esig) > 0 {
		delete(esig)
	}
	bad := Abi_Function{name = "not a name"}
	_, berr := function_canonical_sig(bad)
	testing.expect_value(t, berr, Error.Invalid_Signature)
}

@(test)
test_encode_transfer_exact_and_roundtrip :: proc(t: ^testing.T) {
	param_types := parse_types_test(t, "address", "uint256")
	defer destroy_types_test(param_types)
	addr := address_fill_test(0x11)
	values := []Abi_Value{
		Val_Address{value = addr},
		Val_Uint{value = types.u256_from_u64(1000)},
	}
	encoded, err := encode_call("transfer(address,uint256)", param_types, values)
	testing.expect_value(t, err, Error.None)
	defer delete(encoded)
	want := make([]u8, 68)
	defer delete(want)
	want[0] = 0xa9
	want[1] = 0x05
	want[2] = 0x9c
	want[3] = 0xbb
	for i in 0 ..< 20 {
		want[16 + i] = 0x11
	}
	put_word_test(want, 36, 1000)
	testing.expect(t, bytes_eq_test(encoded, want))
	decoded, derr := decode_call(function_selector("transfer(address,uint256)"), param_types, encoded)
	testing.expect_value(t, derr, Error.None)
	defer values_destroy(decoded)
	testing.expect_value(t, len(decoded), 2)
	if len(decoded) == 2 {
		a0, ok0 := decoded[0].(Val_Address)
		testing.expect(t, ok0 && a0.value == addr)
		a1, ok1 := decoded[1].(Val_Uint)
		testing.expect(t, ok1 && a1.value == types.u256_from_u64(1000))
	}
	_, merr := decode_call([4]u8{0xde, 0xad, 0xbe, 0xef}, param_types, encoded)
	testing.expect_value(t, merr, Error.Selector_Mismatch)
}

@(test)
test_spec_bar_baz :: proc(t: ^testing.T) {
	{
		param_types := parse_types_test(t, "bytes3[2]")
		defer destroy_types_test(param_types)
		values := []Abi_Value{
			Val_Array{items = []Abi_Value{
				Val_Fixed_Bytes{data = fixed_bytes_test("abc").data, len = 3},
				Val_Fixed_Bytes{data = fixed_bytes_test("def").data, len = 3},
			}},
		}
		encoded, err := encode_call("bar(bytes3[2])", param_types, values)
		testing.expect_value(t, err, Error.None)
		defer delete(encoded)
		want := make([]u8, 68)
		defer delete(want)
		copy(want[:4], []u8{0xfc, 0xe3, 0x53, 0xf6})
		copy(want[4:], transmute([]u8)string("abc"))
		copy(want[36:], transmute([]u8)string("def"))
		testing.expect(t, bytes_eq_test(encoded, want))
	}
	{
		param_types := parse_types_test(t, "uint32", "bool")
		defer destroy_types_test(param_types)
		values := []Abi_Value{
			Val_Uint{value = types.u256_from_u64(69)},
			Val_Bool{value = true},
		}
		encoded, err := encode_call("baz(uint32,bool)", param_types, values)
		testing.expect_value(t, err, Error.None)
		defer delete(encoded)
		want := make([]u8, 68)
		defer delete(want)
		copy(want[:4], []u8{0xcd, 0xcd, 0x77, 0xc0})
		put_word_test(want, 4, 69)
		put_word_test(want, 36, 1)
		testing.expect(t, bytes_eq_test(encoded, want))
	}
}

@(test)
test_spec_sam :: proc(t: ^testing.T) {
	param_types := parse_types_test(t, "bytes", "bool", "uint256[]")
	defer destroy_types_test(param_types)
	values := []Abi_Value{
		Val_Bytes{data = transmute([]u8)string("dave")},
		Val_Bool{value = true},
		Val_Array{items = []Abi_Value{
			Val_Uint{value = types.u256_from_u64(1)},
			Val_Uint{value = types.u256_from_u64(2)},
			Val_Uint{value = types.u256_from_u64(3)},
		}},
	}
	encoded, err := encode_call("sam(bytes,bool,uint256[])", param_types, values)
	testing.expect_value(t, err, Error.None)
	defer delete(encoded)
	want := make([]u8, 292)
	defer delete(want)
	copy(want[:4], []u8{0xa5, 0x64, 0x3b, 0xf2})
	put_word_test(want, 4, 0x60)
	put_word_test(want, 36, 1)
	put_word_test(want, 68, 0xa0)
	put_word_test(want, 100, 4)
	put_bytes_test(want, 132, transmute([]u8)string("dave"))
	put_word_test(want, 164, 3)
	put_word_test(want, 196, 1)
	put_word_test(want, 228, 2)
	put_word_test(want, 260, 3)
	testing.expect(t, bytes_eq_test(encoded, want))
	decoded, derr := decode_call(function_selector("sam(bytes,bool,uint256[])"), param_types, encoded)
	testing.expect_value(t, derr, Error.None)
	defer values_destroy(decoded)
	testing.expect_value(t, len(decoded), 3)
	if len(decoded) == 3 {
		s0, ok0 := decoded[0].(Val_Bytes)
		testing.expect(t, ok0 && string(s0.data) == "dave")
		b1, ok1 := decoded[1].(Val_Bool)
		testing.expect(t, ok1 && b1.value)
		a2, ok2 := decoded[2].(Val_Array)
		testing.expect(t, ok2 && len(a2.items) == 3)
	}
}

@(test)
test_spec_f :: proc(t: ^testing.T) {
	param_types := parse_types_test(t, "uint256", "uint32[]", "bytes10", "bytes")
	defer destroy_types_test(param_types)
	values := []Abi_Value{
		Val_Uint{value = types.u256_from_u64(0x123)},
		Val_Array{items = []Abi_Value{
			Val_Uint{value = types.u256_from_u64(0x456)},
			Val_Uint{value = types.u256_from_u64(0x789)},
		}},
		Val_Fixed_Bytes{data = fixed_bytes_test("1234567890").data, len = 10},
		Val_Bytes{data = transmute([]u8)string("Hello, world!")},
	}
	encoded, err := encode_call("f(uint256,uint32[],bytes10,bytes)", param_types, values)
	testing.expect_value(t, err, Error.None)
	defer delete(encoded)
	want := make([]u8, 292)
	defer delete(want)
	copy(want[:4], []u8{0x8b, 0xe6, 0x52, 0x46})
	put_word_test(want, 4, 0x123)
	put_word_test(want, 36, 0x80)
	put_bytes_test(want, 68, transmute([]u8)string("1234567890"))
	put_word_test(want, 100, 0xe0)
	put_word_test(want, 132, 2)
	put_word_test(want, 164, 0x456)
	put_word_test(want, 196, 0x789)
	put_word_test(want, 228, 13)
	put_bytes_test(want, 260, transmute([]u8)string("Hello, world!"))
	testing.expect(t, bytes_eq_test(encoded, want))
	decoded, derr := decode_call(function_selector("f(uint256,uint32[],bytes10,bytes)"), param_types, encoded)
	testing.expect_value(t, derr, Error.None)
	defer values_destroy(decoded)
	testing.expect_value(t, len(decoded), 4)
	if len(decoded) == 4 {
		b3, ok3 := decoded[3].(Val_Bytes)
		testing.expect(t, ok3 && string(b3.data) == "Hello, world!")
		f2, ok2 := decoded[2].(Val_Fixed_Bytes)
		testing.expect(t, ok2 && f2.len == 10 && bytes_eq_test(f2.data[:10], transmute([]u8)string("1234567890")))
	}
}

@(test)
test_nested_dynamic_tuple_roundtrip :: proc(t: ^testing.T) {
	param_types := parse_types_test(t, "(address,string,(uint256,bytes)[])[]")
	defer destroy_types_test(param_types)
	inner1_fields := []Abi_Value{Val_Uint{value = types.u256_from_u64(10)}, Val_Bytes{data = []u8{1, 2, 3}}}
	inner1 := Val_Tuple{fields = inner1_fields}
	inner2_fields := []Abi_Value{Val_Uint{value = types.u256_from_u64(20)}, Val_Bytes{data = []u8{}}}
	inner2 := Val_Tuple{fields = inner2_fields}
	inner3_fields := []Abi_Value{Val_Uint{value = types.u256_from_u64(30)}, Val_Bytes{data = []u8{9}}}
	inner3 := Val_Tuple{fields = inner3_fields}
	inner_items1 := []Abi_Value{inner1, inner2}
	inner_items2 := []Abi_Value{inner3}
	tup1_fields := []Abi_Value{Val_Address{value = address_fill_test(0xAA)}, Val_String{value = "alpha"}, Val_Array{items = inner_items1}}
	tup1 := Val_Tuple{fields = tup1_fields}
	tup2_fields := []Abi_Value{Val_Address{value = address_fill_test(0xBB)}, Val_String{value = "beta!"}, Val_Array{items = inner_items2}}
	tup2 := Val_Tuple{fields = tup2_fields}
	values := []Abi_Value{Val_Array{items = []Abi_Value{tup1, tup2}}}
	encoded, err := encode_params(param_types, values)
	testing.expect_value(t, err, Error.None)
	defer delete(encoded)
	decoded, derr := decode_params(param_types, encoded)
	testing.expect_value(t, derr, Error.None)
	defer values_destroy(decoded)
	testing.expect_value(t, len(decoded), 1)
	if len(decoded) != 1 {
		return
	}
	arr, ok_arr := decoded[0].(Val_Array)
	testing.expect(t, ok_arr && len(arr.items) == 2)
	if !ok_arr || len(arr.items) != 2 {
		return
	}
	first, ok_first := arr.items[0].(Val_Tuple)
	testing.expect(t, ok_first && len(first.fields) == 3)
	if !ok_first || len(first.fields) != 3 {
		return
	}
	s1, ok_s1 := first.fields[1].(Val_String)
	testing.expect(t, ok_s1 && s1.value == "alpha")
	inner_arr, ok_ia := first.fields[2].(Val_Array)
	testing.expect(t, ok_ia && len(inner_arr.items) == 2)
	if ok_ia && len(inner_arr.items) == 2 {
		inner0, ok_i0 := inner_arr.items[0].(Val_Tuple)
		testing.expect(t, ok_i0 && len(inner0.fields) == 2)
		if ok_i0 && len(inner0.fields) == 2 {
			b0, ok_b0 := inner0.fields[1].(Val_Bytes)
			testing.expect(t, ok_b0 && bytes_eq_test(b0.data, []u8{1, 2, 3}))
		}
		inner1_dec, ok_i1 := inner_arr.items[1].(Val_Tuple)
		if ok_i1 && len(inner1_dec.fields) == 2 {
			b1, ok_b1 := inner1_dec.fields[1].(Val_Bytes)
			testing.expect(t, ok_b1 && len(b1.data) == 0)
		}
	}
	second, ok_second := arr.items[1].(Val_Tuple)
	if ok_second && len(second.fields) == 3 {
		s2, ok_s2 := second.fields[1].(Val_String)
		testing.expect(t, ok_s2 && s2.value == "beta!")
	}
}

@(test)
test_signed_bounds :: proc(t: ^testing.T) {
	{
		param_types := parse_types_test(t, "int8")
		defer destroy_types_test(param_types)
		values := []Abi_Value{Val_Int{value = types.I256_NEG_ONE}}
		encoded, err := encode_params(param_types, values)
		testing.expect_value(t, err, Error.None)
		defer delete(encoded)
		all_ff := true
		for b in encoded {
			if b != 0xFF {
				all_ff = false
			}
		}
		testing.expect(t, all_ff && len(encoded) == 32)
		decoded, derr := decode_params(param_types, encoded)
		testing.expect_value(t, derr, Error.None)
		defer values_destroy(decoded)
		if len(decoded) == 1 {
			iv, ok := decoded[0].(Val_Int)
			testing.expect(t, ok && iv.value == types.I256_NEG_ONE)
		}
	}
	{
		// bytes1(0xff) is right-padded, unlike int8(-1).
		param_types := parse_types_test(t, "bytes1")
		defer destroy_types_test(param_types)
		fb := fixed_bytes_test("")
		fb.data[0] = 0xFF
		fb.len = 1
		values := []Abi_Value{Val_Fixed_Bytes{data = fb.data, len = 1}}
		encoded, err := encode_params(param_types, values)
		testing.expect_value(t, err, Error.None)
		defer delete(encoded)
		testing.expect(t, len(encoded) == 32 && encoded[0] == 0xFF && encoded[1] == 0 && encoded[31] == 0)
	}
	{
		param_types := parse_types_test(t, "int256")
		defer destroy_types_test(param_types)
		want_values := []types.I256{types.I256_MIN, types.I256_MAX}
		for want in want_values {
			values := []Abi_Value{Val_Int{value = want}}
			encoded, err := encode_params(param_types, values)
			testing.expect_value(t, err, Error.None)
			decoded, derr := decode_params(param_types, encoded)
			testing.expect_value(t, derr, Error.None)
			if len(decoded) == 1 {
				iv, ok := decoded[0].(Val_Int)
				testing.expect(t, ok && iv.value == want)
			}
			values_destroy(decoded)
			delete(encoded)
		}
	}
	{
		param_types := parse_types_test(t, "uint8")
		defer destroy_types_test(param_types)
		values := []Abi_Value{Val_Uint{value = types.u256_from_u64(256)}}
		_, err := encode_params(param_types, values)
		testing.expect_value(t, err, Error.Out_Of_Range)
	}
	{
		param_types := parse_types_test(t, "int8")
		defer destroy_types_test(param_types)
		over := []Abi_Value{Val_Int{value = types.i256_from_i64(128)}}
		_, err1 := encode_params(param_types, over)
		testing.expect_value(t, err1, Error.Out_Of_Range)
		under := []Abi_Value{Val_Int{value = types.i256_from_i64(-129)}}
		_, err2 := encode_params(param_types, under)
		testing.expect_value(t, err2, Error.Out_Of_Range)
		ok_vals := []Abi_Value{Val_Int{value = types.i256_from_i64(127)}}
		enc, err3 := encode_params(param_types, ok_vals)
		testing.expect_value(t, err3, Error.None)
		delete(enc)
	}
}

@(test)
test_encode_mismatches :: proc(t: ^testing.T) {
	{
		param_types := parse_types_test(t, "uint8")
		defer destroy_types_test(param_types)
		values := []Abi_Value{Val_Int{value = types.i256_from_i64(1)}}
		_, err := encode_params(param_types, values)
		testing.expect_value(t, err, Error.Type_Mismatch)
		_, err2 := encode_params(param_types, []Abi_Value{})
		testing.expect_value(t, err2, Error.Type_Mismatch)
	}
	{
		param_types := parse_types_test(t, "bytes4")
		defer destroy_types_test(param_types)
		fb := fixed_bytes_test("abc")
		values := []Abi_Value{Val_Fixed_Bytes{data = fb.data, len = fb.len}}
		_, err := encode_params(param_types, values)
		testing.expect_value(t, err, Error.Invalid_Length)
	}
	{
		param_types := parse_types_test(t, "uint256[2]")
		defer destroy_types_test(param_types)
		values := []Abi_Value{Val_Array{items = []Abi_Value{Val_Uint{value = types.u256_from_u64(1)}}}}
		_, err := encode_params(param_types, values)
		testing.expect_value(t, err, Error.Invalid_Length)
	}
	{
		param_types := parse_types_test(t, "int16")
		defer destroy_types_test(param_types)
		values := []Abi_Value{Val_Int{value = types.i256_from_i64(40000)}}
		_, err := encode_params(param_types, values)
		testing.expect_value(t, err, Error.Out_Of_Range)
	}
	{
		// Hand-built invalid type (uint7) is rejected, not encoded.
		param_types := []Abi_Type{Type_Uint{bits = 7}}
		values := []Abi_Value{Val_Uint{value = types.u256_from_u64(1)}}
		_, err := encode_params(param_types, values)
		testing.expect_value(t, err, Error.Invalid_Type)
	}
}

@(test)
test_zero_length_fixed_array :: proc(t: ^testing.T) {
	param_types := parse_types_test(t, "bytes[0]", "uint256")
	defer destroy_types_test(param_types)
	values := []Abi_Value{
		Val_Array{items = nil},
		Val_Uint{value = types.u256_from_u64(7)},
	}
	encoded, err := encode_params(param_types, values)
	testing.expect_value(t, err, Error.None)
	defer delete(encoded)
	testing.expect_value(t, len(encoded), 32)
	decoded, derr := decode_params(param_types, encoded)
	testing.expect_value(t, derr, Error.None)
	defer values_destroy(decoded)
	testing.expect_value(t, len(decoded), 2)
	if len(decoded) == 2 {
		a0, ok0 := decoded[0].(Val_Array)
		testing.expect(t, ok0 && len(a0.items) == 0)
		u1, ok1 := decoded[1].(Val_Uint)
		testing.expect(t, ok1 && u1.value == types.u256_from_u64(7))
	}
}

@(test)
test_encode_packed_vectors :: proc(t: ^testing.T) {
	{
		// Solidity docs example: int16(-1), bytes1(0x42), uint16(3),
		// string("Hello, world!").
		param_types := parse_types_test(t, "int16", "bytes1", "uint16", "string")
		defer destroy_types_test(param_types)
		fb := fixed_bytes_test("")
		fb.data[0] = 0x42
		fb.len = 1
		values := []Abi_Value{
			Val_Int{value = types.I256_NEG_ONE},
			Val_Fixed_Bytes{data = fb.data, len = 1},
			Val_Uint{value = types.u256_from_u64(3)},
			Val_String{value = "Hello, world!"},
		}
		packed, err := encode_packed(param_types, values)
		testing.expect_value(t, err, Error.None)
		defer delete(packed)
		want := hex_to_bytes_test(t, "ffff42000348656c6c6f2c20776f726c6421")
		defer delete(want)
		testing.expect(t, bytes_eq_test(packed, want))
	}
	{
		param_types := parse_types_test(t, "uint8", "bool", "address", "bytes3")
		defer destroy_types_test(param_types)
		values := []Abi_Value{
			Val_Uint{value = types.u256_from_u64(0x12)},
			Val_Bool{value = true},
			Val_Address{value = address_fill_test(0xAB)},
			Val_Fixed_Bytes{data = fixed_bytes_test("abc").data, len = 3},
		}
		packed, err := encode_packed(param_types, values)
		testing.expect_value(t, err, Error.None)
		defer delete(packed)
		testing.expect_value(t, len(packed), 1 + 1 + 20 + 3)
		if len(packed) == 25 {
			testing.expect(t, packed[0] == 0x12 && packed[1] == 1 && packed[2] == 0xAB && packed[24] == 'c')
		}
	}
	{
		// Array elements are padded to full 32-byte words.
		param_types := parse_types_test(t, "uint16[]")
		defer destroy_types_test(param_types)
		values := []Abi_Value{Val_Array{items = []Abi_Value{
			Val_Uint{value = types.u256_from_u64(1)},
			Val_Uint{value = types.u256_from_u64(2)},
		}}}
		packed, err := encode_packed(param_types, values)
		testing.expect_value(t, err, Error.None)
		defer delete(packed)
		testing.expect_value(t, len(packed), 64)
		if len(packed) == 64 {
			testing.expect(t, packed[31] == 1 && packed[63] == 2 && packed[0] == 0 && packed[32] == 0)
		}
	}
	{
		param_types := parse_types_test(t, "(uint256,bool)")
		defer destroy_types_test(param_types)
		values := []Abi_Value{Val_Tuple{fields = []Abi_Value{
			Val_Uint{value = types.u256_from_u64(1)},
			Val_Bool{value = true},
		}}}
		_, err := encode_packed(param_types, values)
		testing.expect_value(t, err, Error.Invalid_Type)
	}
	{
		param_types := parse_types_test(t, "uint256[][]")
		defer destroy_types_test(param_types)
		values := []Abi_Value{Val_Array{items = []Abi_Value{Val_Array{items = nil}}}}
		_, err := encode_packed(param_types, values)
		testing.expect_value(t, err, Error.Invalid_Type)
	}
}
