package ens

import "core:strings"
import "core:testing"
import abi "onaz:chain/evm/abi"
import client "onaz:chain/evm/client"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

VITALIK_ADDRESS :: "0xd8da6bf26964af9d7eed9e03e53415d37aa96045"

VITALIK_RESOLVE_RESULT :: "0x0000000000000000000000000000000000000000000000000000000000000040000000000000000000000000394d8eb4a4fdf599384deab25f31d111d755c3980000000000000000000000000000000000000000000000000000000000000020000000000000000000000000d8da6bf26964af9d7eed9e03e53415d37aa96045"

VITALIK_REVERSE_RESULT :: "0x0000000000000000000000000000000000000000000000000000000000000060000000000000000000000000394d8eb4a4fdf599384deab25f31d111d755c398000000000000000000000000394d8eb4a4fdf599384deab25f31d111d755c398000000000000000000000000000000000000000000000000000000000000000b766974616c696b2e657468000000000000000000000000000000000000000000"

VITALIK_RESOLVE_CALL :: "0x9061b92300000000000000000000000000000000000000000000000000000000000000400000000000000000000000000000000000000000000000000000000000000080000000000000000000000000000000000000000000000000000000000000000d07766974616c696b03657468000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000243b3b57deee6c4522aab0003e8d14cd40a6af439055fd2577951148c14b6cea9a5347583500000000000000000000000000000000000000000000000000000000"

VITALIK_REVERSE_CALL :: "0x5d78a2170000000000000000000000000000000000000000000000000000000000000040000000000000000000000000000000000000000000000000000000000000003c0000000000000000000000000000000000000000000000000000000000000014d8da6bf26964af9d7eed9e03e53415d37aa96045000000000000000000000000"

@(private)
expect_namehash :: proc(t: ^testing.T, name, hex: string) {
	want, werr := types.hash_from_hex(hex)
	testing.expect_value(t, werr, types.Error.None)
	got, err := namehash(name)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, got, want)
}

@(test)
test_namehash_eip137_vectors :: proc(t: ^testing.T) {
	expect_namehash(t, "", "0x0000000000000000000000000000000000000000000000000000000000000000")
	expect_namehash(t, "eth", "0x93cdeb708b7545dc668eb9280176169d1c33cfd8ed6f04690a0bcc88a93fc4ae")
	expect_namehash(t, "foo.eth", "0xde9b09fd7c5f901e23a3f19fecc54828e9c848539801e86591bd9801b019f84f")
	expect_namehash(t, "vitalik.eth", "0xee6c4522aab0003e8d14cd40a6af439055fd2577951148c14b6cea9a53475835")
	expect_namehash(t, "ens.eth", "0x4e34d3a81dc3a20f71bbdf2160492ddaa17ee7e5523757d47153379c13cb46df")
	expect_namehash(t, "VITALIK.ETH", "0xee6c4522aab0003e8d14cd40a6af439055fd2577951148c14b6cea9a53475835")
	// labelhash vector from the ENS docs.
	lh, lerr := labelhash("eth")
	testing.expect_value(t, lerr, Error.None)
	want_lh, _ := types.hash_from_hex("0x4f5b812789fc606be1b3b16908db13fc7a9adf7ca72641f84d75b47069d3d7f0")
	testing.expect_value(t, lh, want_lh)
}

@(test)
test_namehash_rejects_invalid_labels :: proc(t: ^testing.T) {
	bad := []struct {
		name: string,
		err:  Error,
	}{
		{".eth", .Empty_Label},
		{"eth.", .Empty_Label},
		{"foo..eth", .Empty_Label},
		{"foo bar.eth", .Invalid_Label_Character},
		{"foo_bar.eth", .Invalid_Underscore_Position},
		{"ab--cd.eth", .Invalid_Hyphen_Position},
		{"\xff.eth", .Non_Ascii_Unsupported},
	}
	for tc in bad {
		_, err := namehash(tc.name)
		testing.expect_value(t, err, tc.err)
	}
	long := strings.repeat("a", 256, context.allocator)
	defer delete(long)
	_, lerr := namehash(long)
	testing.expect_value(t, lerr, .Label_Too_Long)
}

@(private, require_results)
encode_hex :: proc(data: []u8) -> string {
	b := strings.builder_make()
	strings.write_string(&b, "0x")
	digits := "0123456789abcdef"
	for c in data {
		strings.write_byte(&b, digits[c >> 4])
		strings.write_byte(&b, digits[c & 0x0f])
	}
	return strings.to_string(b)
}

@(test)
test_dns_encode_vectors :: proc(t: ^testing.T) {
	cases := []struct {
		name: string,
		hex:  string,
	}{
		{"", "0x00"},
		{"eth", "0x0365746800"},
		{"vitalik.eth", "0x07766974616c696b0365746800"},
		{"integration-tests.eth", "0x11696e746567726174696f6e2d74657374730365746800"},
		{"My.Name.eth", "0x026d79046e616d650365746800"},
	}
	for tc in cases {
		out, err := dns_encode(tc.name, context.allocator)
		testing.expect_value(t, err, Error.None)
		got_hex := encode_hex(out)
		testing.expect_value(t, got_hex, tc.hex)
		delete(got_hex, context.allocator)
		delete(out, context.allocator)
	}
	_, err := dns_encode("foo..eth", context.allocator)
	testing.expect_value(t, err, .Empty_Label)
	long := strings.repeat("a", 256, context.allocator)
	defer delete(long)
	_, lerr := dns_encode(long, context.allocator)
	testing.expect_value(t, lerr, .Label_Too_Long)
}

@(test)
test_calldata_builders_and_decoders :: proc(t: ^testing.T) {
	node, _ := namehash("vitalik.eth")
	// Registry resolver(bytes32).
	cal, err := resolver_calldata(node, context.allocator)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, len(cal), 36)
	sel := abi.function_selector("resolver(bytes32)")
	testing.expect_value(t, [4]u8{cal[0], cal[1], cal[2], cal[3]}, sel)
	delete(cal, context.allocator)

	// addr(bytes32).
	cal, err = addr_calldata(node, context.allocator)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, [4]u8{cal[0], cal[1], cal[2], cal[3]}, [4]u8{0x3b, 0x3b, 0x57, 0xde})
	delete(cal, context.allocator)

	// addr(bytes32,uint256).
	cal, err = addr_multichain_calldata(node, 60, context.allocator)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, [4]u8{cal[0], cal[1], cal[2], cal[3]}, [4]u8{0xf1, 0xcb, 0x7e, 0x06})
	pts := [2]abi.Abi_Type{abi.Type_Fixed_Bytes{len = 32}, abi.Type_Uint{bits = 256}}
	vals, derr := abi.decode_call([4]u8{0xf1, 0xcb, 0x7e, 0x06}, pts[:], cal, context.allocator)
	testing.expect_value(t, derr, abi.Error.None)
	if derr == .None {
		u, ok := vals[1].(abi.Val_Uint)
		testing.expect(t, ok && types.u256_eq(u.value, types.u256_from_u64(60)))
		abi.values_destroy(vals, context.allocator)
	}
	delete(cal, context.allocator)

	// text(bytes32,string).
	cal, err = text_calldata(node, "com.twitter", context.allocator)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, [4]u8{cal[0], cal[1], cal[2], cal[3]}, [4]u8{0x59, 0xd1, 0xd4, 0x3c})
	delete(cal, context.allocator)

	// contenthash and name selectors.
	cal, err = contenthash_calldata(node, context.allocator)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, [4]u8{cal[0], cal[1], cal[2], cal[3]}, [4]u8{0xbc, 0x1c, 0x58, 0xd1})
	delete(cal, context.allocator)
	cal, err = name_calldata(node, context.allocator)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, [4]u8{cal[0], cal[1], cal[2], cal[3]}, [4]u8{0x69, 0x1f, 0x34, 0x31})
	delete(cal, context.allocator)

	// UniversalResolver resolve(bytes,bytes) and reverse variants.
	dns, _ := dns_encode("vitalik.eth", context.allocator)
	defer delete(dns, context.allocator)
	inner, _ := addr_calldata(node, context.allocator)
	defer delete(inner, context.allocator)
	outer, oerr := resolve_calldata(dns, inner, context.allocator)
	testing.expect_value(t, oerr, Error.None)
	testing.expect_value(t, [4]u8{outer[0], outer[1], outer[2], outer[3]}, [4]u8{0x90, 0x61, 0xb9, 0x23})
	delete(outer, context.allocator)

	legacy, lerr := reverse_calldata(dns, context.allocator)
	testing.expect_value(t, lerr, Error.None)
	testing.expect_value(t, [4]u8{legacy[0], legacy[1], legacy[2], legacy[3]}, [4]u8{0xec, 0x11, 0xc8, 0x23})
	delete(legacy, context.allocator)
	rev, rerr := reverse_coin_calldata(dns, 60, context.allocator)
	testing.expect_value(t, rerr, Error.None)
	testing.expect_value(t, [4]u8{rev[0], rev[1], rev[2], rev[3]}, [4]u8{0x5d, 0x78, 0xa2, 0x17})
	delete(rev, context.allocator)

	// Decoders round-trip ABI-encoded return data.
	addr, _ := types.address_from_hex(VITALIK_ADDRESS)
	addr_vals := [1]abi.Abi_Value{abi.Val_Address{value = addr}}
	addr_types := [1]abi.Abi_Type{abi.Type_Address{}}
	encoded, _ := abi.encode_params(addr_types[:], addr_vals[:], context.allocator)
	defer delete(encoded, context.allocator)
	got_addr, aerr := decode_addr_result(encoded, context.allocator)
	testing.expect_value(t, aerr, Error.None)
	testing.expect_value(t, got_addr, addr)

	str_vals := [1]abi.Abi_Value{abi.Val_String{value = "hello"}}
	str_types := [1]abi.Abi_Type{abi.Type_String{}}
	encoded_str, _ := abi.encode_params(str_types[:], str_vals[:], context.allocator)
	defer delete(encoded_str, context.allocator)
	got_str, serr := decode_text_result(encoded_str, context.allocator)
	testing.expect_value(t, serr, Error.None)
	testing.expect_value(t, got_str, "hello")
	delete(got_str, context.allocator)

	bytes_vals := [1]abi.Abi_Value{abi.Val_Bytes{data = dns}}
	bytes_types := [1]abi.Abi_Type{abi.Type_Bytes{}}
	encoded_bytes, _ := abi.encode_params(bytes_types[:], bytes_vals[:], context.allocator)
	defer delete(encoded_bytes, context.allocator)
	got_bytes, berr := decode_addr_multichain_result(encoded_bytes, context.allocator)
	testing.expect_value(t, berr, Error.None)
	testing.expect_value(t, string(got_bytes), string(dns))
	delete(got_bytes, context.allocator)

	res_types := [2]abi.Abi_Type{abi.Type_Bytes{}, abi.Type_Address{}}
	res_vals := [2]abi.Abi_Value{abi.Val_Bytes{data = encoded}, abi.Val_Address{value = addr}}
	encoded_res, _ := abi.encode_params(res_types[:], res_vals[:], context.allocator)
	defer delete(encoded_res, context.allocator)
	res, rderr := decode_resolve_result(encoded_res, context.allocator)
	testing.expect_value(t, rderr, Error.None)
	if rderr == .None {
		testing.expect_value(t, res.resolver, addr)
		testing.expect_value(t, len(res.result), len(encoded))
		delete(res.result, context.allocator)
	}
}

@(private, require_results)
call_params :: proc(calldata_hex: string) -> string {
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	strings.write_string(&b, `[{"to":"0xeeeeeeee14d718c2b47d9923deab1335e144eeee","data":"`)
	strings.write_string(&b, calldata_hex)
	strings.write_string(&b, `"},"latest"]`)
	out, _ := strings.clone(strings.to_string(b))
	return out
}

@(test)
test_resolve_address_recorded_rpc :: proc(t: ^testing.T) {
	response := strings.concatenate({
		`{"jsonrpc":"2.0","id":1,"result":"`,
		VITALIK_RESOLVE_RESULT,
		`"}`,
	})
	defer delete(response)
	mock := rpc.Mock_Transport{entries = []rpc.Mock_Entry{{
		method   = "eth_call",
		params   = "",
		response = response,
	}}}
	c := client.client_init(rpc.client_init(mock))
	defer client.client_destroy(&c)

	addr, err := resolve_address(&c, "vitalik.eth")
	testing.expect_value(t, err, Error.None)
	want, _ := types.address_from_hex(VITALIK_ADDRESS)
	testing.expect_value(t, addr, want)

	// get_text uses text(bytes32,string); reuse the recorded resolve payload
	// by checking it decodes as a text result is not valid, so verify text
	// failure is reported rather than silently ignored.
	_, terr := get_text(&c, "vitalik.eth", "com.twitter")
	testing.expect(t, terr != .None)

	// Invalid name never touches the transport.
	_, nerr := resolve_address(&c, "bad name.eth")
	testing.expect_value(t, nerr, .Invalid_Label_Character)
}

@(test)
test_lookup_address_and_forward_mismatch :: proc(t: ^testing.T) {
	rev_params := call_params(VITALIK_REVERSE_CALL)
	defer delete(rev_params)
	fwd_params := call_params(VITALIK_RESOLVE_CALL)
	defer delete(fwd_params)

	rev_response := strings.concatenate({
		`{"jsonrpc":"2.0","id":1,"result":"`,
		VITALIK_REVERSE_RESULT,
		`"}`,
	})
	defer delete(rev_response)
	good_response := strings.concatenate({
		`{"jsonrpc":"2.0","id":1,"result":"`,
		VITALIK_RESOLVE_RESULT,
		`"}`,
	})
	defer delete(good_response)

	mock := rpc.Mock_Transport{entries = []rpc.Mock_Entry{
		{method = "eth_call", params = rev_params, response = rev_response},
		{method = "eth_call", params = fwd_params, response = good_response},
	}}
	c := client.client_init(rpc.client_init(mock))
	defer client.client_destroy(&c)
	addr, _ := types.address_from_hex(VITALIK_ADDRESS)
	name, err := lookup_address(&c, addr)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, name, "vitalik.eth")
	delete(name, context.allocator)

	// Same reverse record, but forward resolution returns another address.
	bad_hex, _ := strings.replace(
		VITALIK_RESOLVE_RESULT,
		"d8da6bf26964af9d7eed9e03e53415d37aa96045",
		"f39fd6e51aad88f6f4ce6ab8827279cfffb92266",
		1,
	)
	defer delete(bad_hex)
	bad_response := strings.concatenate({
		`{"jsonrpc":"2.0","id":1,"result":"`,
		bad_hex,
		`"}`,
	})
	defer delete(bad_response)
	mock_bad := rpc.Mock_Transport{entries = []rpc.Mock_Entry{
		{method = "eth_call", params = rev_params, response = rev_response},
		{method = "eth_call", params = fwd_params, response = bad_response},
	}}
	c_bad := client.client_init(rpc.client_init(mock_bad))
	defer client.client_destroy(&c_bad)
	_, bad_err := lookup_address(&c_bad, addr)
	testing.expect_value(t, bad_err, .Forward_Mismatch)
}

@(test)
test_coin_type_helpers :: proc(t: ^testing.T) {
	v, ok := coin_type_evm_chain(1)
	testing.expect(t, ok && v == 60)
	v, ok = coin_type_evm_chain(10)
	testing.expect(t, ok && v == 0x8000000a)
	_, ok = coin_type_evm_chain(0x80000000)
	testing.expect(t, !ok)
}
