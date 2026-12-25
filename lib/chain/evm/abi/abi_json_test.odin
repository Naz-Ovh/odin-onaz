package abi

import "core:strings"
import "core:testing"
import types "onaz:chain/evm/types"

ERC20_JSON: string = `[
{"type":"constructor","inputs":[{"name":"initialOwner","type":"address"}],"stateMutability":"nonpayable"},
{"type":"function","name":"transfer","inputs":[{"name":"to","type":"address"},{"name":"amount","type":"uint256"}],"outputs":[{"name":"","type":"bool"}],"stateMutability":"nonpayable"},
{"type":"function","name":"balanceOf","inputs":[{"name":"account","type":"address"}],"outputs":[{"name":"","type":"uint256"}],"stateMutability":"view"},
{"type":"function","name":"approve","inputs":[{"name":"spender","type":"address"},{"name":"amount","type":"uint256"}],"outputs":[{"name":"","type":"bool"}],"stateMutability":"nonpayable"},
{"type":"event","name":"Transfer","inputs":[{"name":"from","type":"address","indexed":true},{"name":"to","type":"address","indexed":true},{"name":"value","type":"uint256","indexed":false}],"anonymous":false},
{"type":"event","name":"Approval","inputs":[{"name":"owner","type":"address","indexed":true},{"name":"spender","type":"address","indexed":true},{"name":"value","type":"uint256","indexed":false}],"anonymous":false},
{"type":"error","name":"InsufficientBalance","inputs":[{"name":"available","type":"uint256"},{"name":"required","type":"uint256"}]},
{"type":"fallback","stateMutability":"payable"}
]`

NESTED_JSON: string = `[{"name":"setItems","type":"function","stateMutability":"nonpayable","inputs":[{"name":"items","type":"tuple[]","components":[{"name":"who","type":"address"},{"name":"amount","type":"uint256"}]},{"name":"note","type":"string"}],"outputs":[]},{"name":"setPair","type":"function","stateMutability":"payable","inputs":[{"name":"pair","type":"tuple[2]","components":[{"name":"flag","type":"bool"},{"name":"n","type":"uint8"}]}],"outputs":[{"name":"ok","type":"bool"}]}]`

@(test)
test_parse_json_erc20 :: proc(t: ^testing.T) {
	contract, err := parse_json_abi(transmute([]u8)ERC20_JSON)
	testing.expect_value(t, err, Error.None)
	defer contract_abi_destroy(&contract)
	testing.expect_value(t, len(contract.functions), 3)
	testing.expect_value(t, len(contract.events), 2)
	testing.expect_value(t, len(contract.errors), 1)
	cons, has_cons := contract.constructor.?
	testing.expect(t, has_cons && len(cons.inputs) == 1)
	fn, found := contract_abi_find_function(&contract, "transfer")
	testing.expect(t, found)
	if !found {
		return
	}
	testing.expect_value(t, fn.state_mutability, State_Mutability.Non_Payable)
	sig, serr := function_canonical_sig(fn^)
	testing.expect_value(t, serr, Error.None)
	testing.expect_value(t, sig, "transfer(address,uint256)")
	sel, selerr := function_selector_from_abi(fn^)
	testing.expect_value(t, selerr, Error.None)
	testing.expect(t, sel == [4]u8{0xa9, 0x05, 0x9c, 0xbb})
	balance_fn, bfound := contract_abi_find_function(&contract, "balanceOf")
	testing.expect(t, bfound && balance_fn.state_mutability == .View)
	input_types, terr := types_from_params(fn.inputs)
	testing.expect_value(t, terr, Error.None)
	defer delete(input_types)
	addr := address_fill_test(0x35)
	values := []Abi_Value{
		Val_Address{value = addr},
		Val_Uint{value = types.u256_from_u64(12345)},
	}
	encoded, eerr := encode_call(sig, input_types, values)
	testing.expect_value(t, eerr, Error.None)
	defer delete(encoded)
	if len(sig) > 0 {
		delete(sig)
	}
	decoded, derr := decode_call(sel, input_types, encoded)
	testing.expect_value(t, derr, Error.None)
	defer values_destroy(decoded)
	testing.expect_value(t, len(decoded), 2)
	if len(decoded) == 2 {
		a0, ok0 := decoded[0].(Val_Address)
		testing.expect(t, ok0 && a0.value == addr)
		u1, ok1 := decoded[1].(Val_Uint)
		testing.expect(t, ok1 && u1.value == types.u256_from_u64(12345))
	}
	ev, efound := contract_abi_find_event(&contract, "Transfer")
	testing.expect(t, efound && !ev.anonymous && len(ev.inputs) == 3)
	if efound {
		topic, tokerr := event_topic_from_abi(ev^)
		testing.expect_value(t, tokerr, Error.None)
		want := hex_to_bytes_test(t, "ddf252ad1be2c89b69c2b068fc378daa952ba7f163c4a11628f55a4df523b3ef")
		defer delete(want)
		testing.expect(t, bytes_eq_test(topic[:], want))
	}
	er, rfound := contract_abi_find_error(&contract, "InsufficientBalance")
	testing.expect(t, rfound && len(er.inputs) == 2)
	_, mfound := contract_abi_find_function(&contract, "missing")
	testing.expect(t, !mfound)
}

@(test)
test_parse_json_nested_tuple :: proc(t: ^testing.T) {
	contract, err := parse_json_abi(transmute([]u8)NESTED_JSON)
	testing.expect_value(t, err, Error.None)
	defer contract_abi_destroy(&contract)
	fn, found := contract_abi_find_function(&contract, "setItems")
	testing.expect(t, found)
	if !found {
		return
	}
	sig, serr := function_canonical_sig(fn^)
	testing.expect_value(t, serr, Error.None)
	testing.expect_value(t, sig, "setItems((address,uint256)[],string)")
	input_types, terr := types_from_params(fn.inputs)
	testing.expect_value(t, terr, Error.None)
	defer delete(input_types)
	tup1_fields := []Abi_Value{Val_Address{value = address_fill_test(0x01)}, Val_Uint{value = types.u256_from_u64(5)}}
	tup2_fields := []Abi_Value{Val_Address{value = address_fill_test(0x02)}, Val_Uint{value = types.u256_from_u64(6)}}
	items := []Abi_Value{Val_Tuple{fields = tup1_fields}, Val_Tuple{fields = tup2_fields}}
	values := []Abi_Value{Val_Array{items = items}, Val_String{value = "hello"}}
	encoded, eerr := encode_params(input_types, values)
	testing.expect_value(t, eerr, Error.None)
	defer delete(encoded)
	if len(sig) > 0 {
		delete(sig)
	}
	decoded, derr := decode_params(input_types, encoded)
	testing.expect_value(t, derr, Error.None)
	defer values_destroy(decoded)
	testing.expect_value(t, len(decoded), 2)
	if len(decoded) == 2 {
		arr, ok_arr := decoded[0].(Val_Array)
		testing.expect(t, ok_arr && len(arr.items) == 2)
		if ok_arr && len(arr.items) == 2 {
			tup, ok_tup := arr.items[1].(Val_Tuple)
			testing.expect(t, ok_tup && len(tup.fields) == 2)
			if ok_tup && len(tup.fields) == 2 {
				u1, ok_u := tup.fields[1].(Val_Uint)
				testing.expect(t, ok_u && u1.value == types.u256_from_u64(6))
			}
		}
		s1, ok_s := decoded[1].(Val_String)
		testing.expect(t, ok_s && s1.value == "hello")
	}
	pair_fn, pfound := contract_abi_find_function(&contract, "setPair")
	testing.expect(t, pfound && pair_fn.state_mutability == .Payable)
	if pfound {
		psig, perr := function_canonical_sig(pair_fn^)
		testing.expect_value(t, perr, Error.None)
		testing.expect_value(t, psig, "setPair((bool,uint8)[2])")
		if len(psig) > 0 {
			delete(psig)
		}
	}
}

@(test)
test_parse_json_abi_depth_tracks_tuple_suffixes :: proc(t: ^testing.T) {
	make_nested_abi := proc(layers: int, leaf_type: string) -> string {
		inner, _ := strings.concatenate({
			`{"name":"leaf","type":"`, leaf_type, `"}`,
		})
		for _ in 0 ..< layers {
			next, _ := strings.concatenate({
				`{"name":"x","type":"tuple[]","components":[`, inner, `]}`,
			})
			delete(inner)
			inner = next
		}
		doc, _ := strings.concatenate({
			`[{"type":"function","name":"f","inputs":[`, inner, `],"outputs":[]}]`,
		})
		delete(inner)
		return doc
	}
	ok_doc := make_nested_abi(16, "uint256")
	defer delete(ok_doc)
	ok_contract, ok_err := parse_json_abi(transmute([]u8)ok_doc)
	testing.expect_value(t, ok_err, Error.None)
	if ok_err == Error.None {
		defer contract_abi_destroy(&ok_contract)
		testing.expect(t, len(ok_contract.functions) == 1)
		if len(ok_contract.functions) == 1 {
			testing.expect_value(t, validate_type(ok_contract.functions[0].inputs[0].type), Error.None)
		}
	}
	bad_doc := make_nested_abi(17, "uint256")
	defer delete(bad_doc)
	bad_contract, bad_err := parse_json_abi(transmute([]u8)bad_doc)
	testing.expect_value(t, bad_err, Error.Max_Depth_Exceeded)
	contract_abi_destroy(&bad_contract)

	// Non-tuple types in JSON must also count the tuple depth they sit under.
	deep_ok := make_nested_abi(15, "uint256[][]")
	defer delete(deep_ok)
	deep_ok_contract, deep_ok_err := parse_json_abi(transmute([]u8)deep_ok)
	testing.expect_value(t, deep_ok_err, Error.None)
	contract_abi_destroy(&deep_ok_contract)
	deep_bad := make_nested_abi(15, "uint256[][][]")
	defer delete(deep_bad)
	deep_bad_contract, deep_bad_err := parse_json_abi(transmute([]u8)deep_bad)
	testing.expect_value(t, deep_bad_err, Error.Max_Depth_Exceeded)
	contract_abi_destroy(&deep_bad_contract)
}

@(test)
test_parse_json_invalid :: proc(t: ^testing.T) {
	cases := [7]struct {
		json: string,
		want: Error,
	}{
		{`{}`, .Invalid_Json},
		{`[]`, .None},
		{`[{"type":"wat"}]`, .Invalid_Json},
		{`[{"type":"function","name":"f","stateMutability":"bogus"}]`, .Invalid_Json},
		{"not json", .Invalid_Json},
		{`[{"type":"function"}]`, .Invalid_Json},
		{`[`, .Invalid_Json},
	}
	for c in cases {
		contract, err := parse_json_abi(transmute([]u8)c.json)
		testing.expect_value(t, err, c.want)
		contract_abi_destroy(&contract)
	}
}

@(test)
test_json_abi_type_spacing_and_empty_type :: proc(t: ^testing.T) {
	spaced, spaced_err := parse_json_type("uint256[2] ", nil)
	testing.expect_value(t, spaced_err, Error.None)
	type_destroy(&spaced)
	for bad in ([3]string{"", " ", "uint256 x"}) {
		_, err := parse_json_type(bad, nil)
		testing.expect_value(t, err, Error.Invalid_Json)
	}
}
