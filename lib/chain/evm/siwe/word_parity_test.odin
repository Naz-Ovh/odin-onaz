package siwe

import "base:runtime"
import "core:strings"
import "core:testing"
import abi "onaz:chain/evm/abi"
import client "onaz:chain/evm/client"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

// R2 differential tests for the SIWE word-level ABI changes.

@(private)
sw_ref_result_status :: proc(raw: []u8) -> EIP1271_Result_Status {
	if len(raw) != 32 {
		return .Invalid_Length
	}
	for i in len(EIP1271_MAGIC_VALUE) ..< len(raw) {
		if raw[i] != 0 {
			return .Invalid_Padding
		}
	}
	magic := EIP1271_MAGIC_VALUE
	for i in 0 ..< len(magic) {
		if raw[i] != magic[i] {
			return .Invalid_Signature
		}
	}
	return .Valid
}

@(private)
sw_next :: proc(state: ^u64) -> u64 {
	x := state^
	x ~= x << 13
	x ~= x >> 7
	x ~= x << 17
	state^ = x
	return x
}

@(private)
sw_mutate :: proc(src: []u8, rng: ^u64) -> []u8 {
	if len(src) == 0 {
		return make([]u8, 0)
	}
	r := sw_next(rng)
	out := make([]u8, len(src))
	copy(out, src)
	switch r % 4 {
	case 0:
		return out[:int((r >> 8) % u64(len(out) + 1))]
	case 1:
		out[int((r >> 8) % u64(len(out)))] = u8(r >> 32)
	case 2:
		for &b in out {
			b = 0xFF
		}
	case 3:
		out[int((r >> 8) % u64(len(out)))] = 0
	}
	return out
}

@(test)
test_r2_siwe_eip1271_word_parity :: proc(t: ^testing.T) {
	hash_data: types.Hash
	for i in 0 ..< 32 {
		hash_data[i] = u8(i + 1)
	}
	types_arr := [2]abi.Abi_Type{abi.Type_Fixed_Bytes{len = 32}, abi.Type_Bytes{}}
	sig_lens := [?]int{0, 1, 32, 65, 100}
	for n in sig_lens {
		sig := make([]u8, n)
		defer delete(sig)
		for i in 0 ..< n {
			sig[i] = u8(i * 3 + 7)
		}
		values := [2]abi.Abi_Value{
			abi.Val_Fixed_Bytes{data = hash_data, len = 32},
			abi.Val_Bytes{data = sig},
		}
		ref, rerr := abi.encode_call_selector(
			EIP1271_IS_VALID_SIGNATURE_SELECTOR, types_arr[:], values[:], context.allocator,
		)
		testing.expect_value(t, rerr, abi.Error.None)
		if rerr != .None {
			continue
		}
		buf: [512]u8
		got, gerr := eip1271_calldata_buf(hash_data, sig, buf[:])
		testing.expect(t, gerr == .None && len(got) == len(ref))
		for i in 0 ..< min(len(got), len(ref)) {
			testing.expect_value(t, got[i], ref[i])
		}
		delete(ref, context.allocator)
	}

	valid_buf: [32]u8
	magic := EIP1271_MAGIC_VALUE
	copy(valid_buf[:4], magic[:])
	testing.expect_value(t, eip1271_decode_result_bytes(valid_buf[:]), sw_ref_result_status(valid_buf[:]))
	for i in 0 ..< 32 {
		for bit in 0 ..< 8 {
			mut := valid_buf
			mut[i] ~= u8(1 << uint(bit))
			testing.expect_value(
				t, eip1271_decode_result_bytes(mut[:]), sw_ref_result_status(mut[:]),
			)
		}
	}
	rng: u64 = 0x501
	for _ in 0 ..< 24 {
		mut := sw_mutate(valid_buf[:], &rng)
		testing.expect_value(
			t, eip1271_decode_result_bytes(mut), sw_ref_result_status(mut),
		)
		delete(mut)
		rng = sw_next(&rng)
	}
}

@(private, require_results)
sw_expected_wrapped :: proc(factory: types.Address, calldata, inner: []u8) -> []u8 {
	types_arr := [3]abi.Abi_Type{abi.Type_Address{}, abi.Type_Bytes{}, abi.Type_Bytes{}}
	values := [3]abi.Abi_Value{
		abi.Val_Address{value = factory},
		abi.Val_Bytes{data = calldata},
		abi.Val_Bytes{data = inner},
	}
	encoded, err := abi.encode_params(types_arr[:], values[:], context.allocator)
	if err != .None {
		return nil
	}
	defer delete(encoded, context.allocator)
	out, aerr := make([]u8, len(encoded) + len(ERC6492_MAGIC_SUFFIX), context.allocator)
	if aerr != nil {
		return nil
	}
	copy(out, encoded)
	suffix := ERC6492_MAGIC_SUFFIX
	copy(out[len(encoded):], suffix[:])
	return out
}

@(private)
sw_expect_unwrap_parity :: proc(t: ^testing.T, sig: []u8) {
	types_arr := [3]abi.Abi_Type{abi.Type_Address{}, abi.Type_Bytes{}, abi.Type_Bytes{}}
	if !is_erc6492_signature(sig) {
		_, _, _, err := unwrap_erc6492(sig, context.allocator)
		testing.expect_value(t, err, .Invalid_Signature)
		return
	}
	payload := sig[:len(sig) - len(ERC6492_MAGIC_SUFFIX)]
	old, old_err := abi.decode_params(types_arr[:], payload, context.allocator)
	addr, cd, inner, uerr := unwrap_erc6492(sig, context.allocator)
	if old_err != .None {
		if old_err == .Alloc_Failed {
			testing.expect_value(t, uerr, .Alloc_Failed)
		} else {
			testing.expect_value(t, uerr, .Invalid_Signature)
		}
		return
	}
	testing.expect_value(t, uerr, Error.None)
	if uerr == .None {
		testing.expect_value(t, addr, old[0].(abi.Val_Address).value)
		old_cd := old[1].(abi.Val_Bytes).data
		old_inner := old[2].(abi.Val_Bytes).data
		testing.expect(t, len(cd) == len(old_cd))
		for i in 0 ..< min(len(cd), len(old_cd)) {
			testing.expect_value(t, cd[i], old_cd[i])
		}
		testing.expect(t, len(inner) == len(old_inner))
		for i in 0 ..< min(len(inner), len(old_inner)) {
			testing.expect_value(t, inner[i], old_inner[i])
		}
	}
	if len(cd) > 0 {
		delete(cd, context.allocator)
	}
	if len(inner) > 0 {
		delete(inner, context.allocator)
	}
	if old_err == .None {
		abi.values_destroy(old, context.allocator)
	}
}

@(test)
test_r2_siwe_erc6492_word_parity :: proc(t: ^testing.T) {
	factory := types.Address{}
	for i in 0 ..< len(factory) {
		factory[i] = u8(0x30 + i)
	}
	inner_cases := [?][]u8{nil, []u8{1}, []u8{1, 2, 3}, make([]u8, 33)}
	defer delete(inner_cases[3])
	for inner in inner_cases {
		wrapped := sw_expected_wrapped(factory, []u8{0xde, 0xad}, inner)
		if wrapped == nil {
			continue
		}
		sw_expect_unwrap_parity(t, wrapped)
		rng: u64 = 0x502 + u64(len(inner))
		for _ in 0 ..< 24 {
			mut := sw_mutate(wrapped, &rng)
			sw_expect_unwrap_parity(t, mut)
			delete(mut)
			rng = sw_next(&rng)
		}
		delete(wrapped, context.allocator)
	}
	// Non-suffix inputs.
	sw_expect_unwrap_parity(t, nil)
	sw_expect_unwrap_parity(t, []u8{1, 2, 3})
	suffix := ERC6492_MAGIC_SUFFIX
	sw_expect_unwrap_parity(t, suffix[:])
	sw_expect_unwrap_parity(t, suffix[:31])
}

@(private)
Sw_Capture :: struct {
	data: []u8,
}

@(private)
sw_capture_send :: proc(user: rawptr, request: []u8, allocator: runtime.Allocator) -> ([]u8, rpc.Error) {
	cap := cast(^Sw_Capture)user
	text := string(request)
	key := `"data":"0x`
	idx := strings.index(text, key)
	if idx >= 0 {
		start := idx + len(key)
		rest := text[start:]
		end := strings.index_byte(rest, '"')
		if end >= 0 {
			hexpart := rest[:end]
			buf, aerr := make([]u8, len(hexpart) / 2, context.allocator)
			if aerr == nil {
				if _, herr := types.hex_decode_buf(hexpart, buf); herr == .None {
					if cap.data != nil {
						delete(cap.data, context.allocator)
					}
					cap.data = buf
				} else {
					delete(buf, context.allocator)
				}
			}
		}
	}
	resp := `{"jsonrpc":"2.0","id":1,"result":"0x01"}`
	out, oerr := make([]u8, len(resp), allocator)
	if oerr != nil {
		return nil, rpc.Decode_Error.Allocation_Failed
	}
	copy(out, transmute([]u8)resp)
	return out, nil
}

@(test)
test_r2_siwe_erc6492_validator_request_parity :: proc(t: ^testing.T) {
	factory := types.Address{}
	factory[0] = 0x11
	calldata := []u8{0xde, 0xad, 0xbe, 0xef}
	inner := []u8{1, 2, 3, 4, 5}
	wrapped := sw_expected_wrapped(factory, calldata, inner)
	defer delete(wrapped, context.allocator)
	types_arr := [3]abi.Abi_Type{
		abi.Type_Address{},
		abi.Type_Fixed_Bytes{len = 32},
		abi.Type_Bytes{},
	}
	hash_data: types.Hash
	hash_data[0] = 0x22
	values := [3]abi.Abi_Value{
		abi.Val_Address{value = factory},
		abi.Val_Fixed_Bytes{data = hash_data, len = 32},
		abi.Val_Bytes{data = wrapped},
	}
	ref, rerr := abi.encode_params(types_arr[:], values[:], context.allocator)
	testing.expect_value(t, rerr, abi.Error.None)
	if rerr != .None {
		return
	}
	defer delete(ref, context.allocator)
	capture: Sw_Capture
	ct := rpc.Custom_Transport{user = &capture, send = sw_capture_send}
	c := client.client_init(rpc.client_init(ct))
	defer client.client_destroy(&c)
	err := verify_erc6492(&c, factory, hash_data, wrapped, context.allocator)
	testing.expect_value(t, err, Error.None)
	if capture.data == nil {
		return
	}
	defer delete(capture.data, context.allocator)
	bytecode_len := ERC6492_VALIDATOR_BYTECODE_LEN
	testing.expect_value(t, len(capture.data), bytecode_len + len(ref))
	if len(capture.data) == bytecode_len + len(ref) {
		for i in 0 ..< len(ref) {
			testing.expect_value(t, capture.data[bytecode_len + i], ref[i])
		}
	}
}
