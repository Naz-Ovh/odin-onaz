package siwe

import "base:runtime"
import "core:strings"
import "core:testing"
import "core:time"
import abi "onaz:chain/evm/abi"
import client "onaz:chain/evm/client"
import rpc "onaz:chain/evm/rpc"
import signer "onaz:chain/evm/signer"
import types "onaz:chain/evm/types"

@(private, require_results)
bytes_same :: proc(a, b: []u8) -> bool {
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

// make_wrapped builds concat(abi.encode(address, bytes, bytes), suffix).
@(private, require_results)
make_wrapped :: proc(
	t: ^testing.T,
	factory: types.Address,
	calldata: []u8,
	inner_sig: []u8,
	allocator := context.allocator,
) -> []u8 {
	param_types := [3]abi.Abi_Type{
		abi.Type_Address{},
		abi.Type_Bytes{},
		abi.Type_Bytes{},
	}
	values := [3]abi.Abi_Value{
		abi.Val_Address{value = factory},
		abi.Val_Bytes{data = calldata},
		abi.Val_Bytes{data = inner_sig},
	}
	encoded, eerr := abi.encode_params(param_types[:], values[:], allocator)
	testing.expect_value(t, eerr, abi.Error.None)
	if eerr != .None {
		return nil
	}
	defer delete(encoded, allocator)
	out, aerr := make([]u8, len(encoded) + len(ERC6492_MAGIC_SUFFIX), allocator)
	testing.expect(t, aerr == nil)
	if aerr != nil {
		return nil
	}
	magic := ERC6492_MAGIC_SUFFIX
	copy(out, encoded)
	copy(out[len(encoded):], magic[:])
	return out
}

@(test)
test_erc6492_suffix_detection :: proc(t: ^testing.T) {
	plain: [65]u8
	suffix := ERC6492_MAGIC_SUFFIX
	testing.expect(t, !is_erc6492_signature(plain[:]))
	testing.expect(t, !is_erc6492_signature(nil))
	testing.expect(t, !is_erc6492_signature(suffix[:31]))
	testing.expect(t, is_erc6492_signature(suffix[:]))

	wrong := ERC6492_MAGIC_SUFFIX
	wrong[31] = 0x93
	testing.expect(t, !is_erc6492_signature(wrong[:]))

	buf := make([]u8, 10 + len(suffix))
	defer delete(buf)
	copy(buf[10:], suffix[:])
	testing.expect(t, is_erc6492_signature(buf))
	buf[9] = 1
	testing.expect(t, is_erc6492_signature(buf))
}

@(test)
test_erc6492_unwrap_round_trip :: proc(t: ^testing.T) {
	factory, ferr := types.address_from_hex(CONTRACT_ADDRESS_HEX)
	testing.expect_value(t, ferr, types.Error.None)
	calldata := []u8{0xde, 0xad, 0xbe, 0xef, 0x01, 0x02, 0x03}
	inner_sig := []u8{0x11, 0x22, 0x33, 0x44, 0x55}
	wrapped := make_wrapped(t, factory, calldata, inner_sig)
	defer delete(wrapped)

	got_factory, got_calldata, got_inner, uerr := unwrap_erc6492(wrapped)
	testing.expect_value(t, uerr, Error.None)
	defer delete(got_calldata)
	defer delete(got_inner)
	testing.expect_value(t, got_factory, factory)
	testing.expect(t, bytes_same(got_calldata, calldata))
	testing.expect(t, bytes_same(got_inner, inner_sig))

	// A plain (unwrapped) signature has no suffix and is rejected.
	_, _, _, plain_err := unwrap_erc6492(inner_sig)
	testing.expect_value(t, plain_err, .Invalid_Signature)
}

@(test)
test_erc6492_malformed_wrapper_rejected :: proc(t: ^testing.T) {
	factory, ferr := types.address_from_hex(CONTRACT_ADDRESS_HEX)
	testing.expect_value(t, ferr, types.Error.None)
	calldata := []u8{0xde, 0xad, 0xbe, 0xef}
	inner_sig := []u8{0x01, 0x02}
	wrapped := make_wrapped(t, factory, calldata, inner_sig)
	defer delete(wrapped)

	// Suffix only, empty payload.
	suffix := ERC6492_MAGIC_SUFFIX
	_, _, _, e0 := unwrap_erc6492(suffix[:])
	testing.expect_value(t, e0, .Invalid_Signature)

	// Offset word pointing outside the payload.
	bad_offset := make([]u8, len(wrapped))
	defer delete(bad_offset)
	copy(bad_offset, wrapped)
	for i in 32 ..< 64 {
		bad_offset[i] = 0xff
	}
	_, _, _, e1 := unwrap_erc6492(bad_offset)
	testing.expect_value(t, e1, .Invalid_Signature)

	// First bytes length word claiming a huge slice.
	bad_length := make([]u8, len(wrapped))
	defer delete(bad_length)
	copy(bad_length, wrapped)
	for i in 0x60 ..< 0x80 {
		bad_length[i] = 0xff
	}
	_, _, _, e2 := unwrap_erc6492(bad_length)
	testing.expect_value(t, e2, .Invalid_Signature)

	// Non-zero padding in the address head word.
	bad_addr := make([]u8, len(wrapped))
	defer delete(bad_addr)
	copy(bad_addr, wrapped)
	bad_addr[0] = 1
	_, _, _, e3 := unwrap_erc6492(bad_addr)
	testing.expect_value(t, e3, .Invalid_Signature)

	// Truncated payload before the suffix (suffix kept intact).
	truncated := make([]u8, len(wrapped) - 1)
	defer delete(truncated)
	truncated_payload_len := len(truncated) - len(suffix)
	copy(truncated[:truncated_payload_len], wrapped[:truncated_payload_len])
	copy(truncated[truncated_payload_len:], suffix[:])
	_, _, _, e4 := unwrap_erc6492(truncated)
	testing.expect_value(t, e4, .Invalid_Signature)

	// High-level path rejects a malformed wrapped signature before any RPC.
	msg, _ := contract_message(t)
	text, ferr2 := format(msg, context.allocator)
	testing.expect_value(t, ferr2, Error.None)
	defer delete(text, context.allocator)
	c := client.client_init(rpc.client_init(rpc.Mock_Transport{}))
	defer client.client_destroy(&c)
	now := time.unix(1633019124, 0)
	opts := Verify_Options{domain = "example.com", nonce = "32891756"}
	testing.expect_value(
		t,
		verify_with_client(&c, text, truncated, now, opts, context.allocator),
		Error.Invalid_Signature,
	)
}

@(test)
test_erc6492_validator_ok_and_invalid :: proc(t: ^testing.T) {
	msg, addr := contract_message(t)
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
	inner70 := types.signature_to_bytes65(sig, legacy_v = true)
	factory, aerr := types.address_from_hex(CONTRACT_ADDRESS_HEX)
	testing.expect_value(t, aerr, types.Error.None)
	calldata := []u8{0xde, 0xad, 0xbe, 0xef}
	wrapped := make_wrapped(t, factory, calldata, inner70[:])
	defer delete(wrapped)

	// Validator returns 0x01 -> valid. Only eth_call is mocked: a preceding
	// eth_getCode would fail with .Rpc_Error, proving the 6492 suffix path
	// runs first.
	mock_ok := rpc.Mock_Transport{entries = []rpc.Mock_Entry{
		{
			method   = "eth_call",
			params   = "",
			response = `{"jsonrpc":"2.0","id":1,"result":"0x01"}`,
		},
	}}
	c_ok := client.client_init(rpc.client_init(mock_ok))
	defer client.client_destroy(&c_ok)
	now := time.unix(1633019124, 0)
	opts := Verify_Options{domain = "example.com", nonce = "32891756"}
	hash := signing_hash(text)
	testing.expect_value(t, verify_erc6492(&c_ok, addr, hash, wrapped, context.allocator), Error.None)
	testing.expect_value(
		t,
		verify_with_client(&c_ok, text, wrapped, now, opts, context.allocator),
		Error.None,
	)
	// Claim checks still run before the validator RPC call.
	bad_opts := opts
	bad_opts.domain = "evil.example"
	testing.expect_value(
		t,
		verify_with_client(&c_ok, text, wrapped, now, bad_opts, context.allocator),
		Error.Domain_Mismatch,
	)

	// Validator returns 0x00 -> invalid.
	mock_bad := rpc.Mock_Transport{entries = []rpc.Mock_Entry{
		{
			method   = "eth_call",
			params   = "",
			response = `{"jsonrpc":"2.0","id":1,"result":"0x00"}`,
		},
	}}
	c_bad := client.client_init(rpc.client_init(mock_bad))
	defer client.client_destroy(&c_bad)
	testing.expect_value(t, verify_erc6492(&c_bad, addr, hash, wrapped, context.allocator), .Invalid_Signature)
	testing.expect_value(
		t,
		verify_with_client(&c_bad, text, wrapped, now, opts, context.allocator),
		.Invalid_Signature,
	)
	// A signature without the 6492 suffix is rejected locally without RPC.
	testing.expect_value(t, verify_erc6492(&c_bad, addr, hash, wrapped[:len(wrapped) - 32], context.allocator), .Invalid_Signature)
}

@(private)
Request_Capture :: struct {
	saw_to:       bool,
	saw_bytecode: bool,
	saw_data:     bool,
}

@(private)
capture_validator_send :: proc(user: rawptr, request: []u8, allocator: runtime.Allocator) -> ([]u8, rpc.Error) {
	capture := cast(^Request_Capture)user
	text := string(request)
	capture.saw_to = strings.contains(text, "\"to\":")
	capture.saw_data = strings.contains(text, "\"data\":")
	capture.saw_bytecode = strings.contains(text, ERC6492_VALIDATOR_BYTECODE_HEX)
	resp := "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":\"0x01\"}"
	out, aerr := make([]u8, len(resp), allocator)
	if aerr != nil {
		return nil, rpc.Decode_Error.Allocation_Failed
	}
	copy(out, transmute([]u8)resp)
	return out, nil
}

@(test)
test_erc6492_sync_and_async_acceptance_parity :: proc(t: ^testing.T) {
	factory, ferr := types.address_from_hex(CONTRACT_ADDRESS_HEX)
	testing.expect_value(t, ferr, types.Error.None)
	base := make_wrapped(t, factory, []u8{0xde, 0xad}, []u8{1, 2, 3})
	defer delete(base)
	trail_zero := make([]u8, len(base) + 1)
	defer delete(trail_zero)
	copy(trail_zero, base)
	trail_word := make([]u8, len(base) + 32)
	defer delete(trail_word)
	copy(trail_word, base)
	trail_ff := make([]u8, len(base) + 1)
	defer delete(trail_ff)
	copy(trail_ff, base)
	trail_ff[len(base)] = 0xff
	bad_offset := make([]u8, len(base))
	defer delete(bad_offset)
	copy(bad_offset, base)
	for i in 32 ..< 64 {
		bad_offset[i] = 0xff
	}
	bad_pad := make([]u8, len(base))
	defer delete(bad_pad)
	copy(bad_pad, base)
	bad_pad[195] = 0xff // first padding byte after the three-byte inner signature
	cases := [?][]u8{
		base,
		trail_zero,
		trail_word,
		trail_ff,
		bad_offset,
		bad_pad,
		base[:len(base) - 1],
		base[:len(base) - 33],
	}
	for sig in cases {
		q := Async_ERC6492_Query{
			signer    = factory,
			block     = rpc.Block_Tag_Name.Latest,
			digest    = {},
			signature = sig,
		}
		async_ok := async_erc6492_request(&q).method != ""
		_, cd, inner, uerr := unwrap_erc6492(sig)
		if uerr == .None {
			if len(cd) > 0 {
				delete(cd)
			}
			if len(inner) > 0 {
				delete(inner)
			}
		}
		testing.expect_value(t, async_ok, uerr == .None)
	}
}

@(test)
test_erc6492_call_has_no_to_and_embeds_bytecode :: proc(t: ^testing.T) {
	msg, addr := contract_message(t)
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
	inner65 := types.signature_to_bytes65(sig, legacy_v = true)
	factory, aerr := types.address_from_hex(CONTRACT_ADDRESS_HEX)
	testing.expect_value(t, aerr, types.Error.None)
	payload := make_wrapped(t, factory, []u8{0xde, 0xad, 0xbe, 0xef}, inner65[:])
	defer delete(payload)
	capture: Request_Capture
	ct := rpc.Custom_Transport{user = &capture, send = capture_validator_send}
	c := client.client_init(rpc.client_init(ct))
	defer client.client_destroy(&c)
	hash := signing_hash(text)
	testing.expect_value(t, verify_erc6492(&c, addr, hash, payload, context.allocator), Error.None)
	testing.expect(t, !capture.saw_to)
	testing.expect(t, capture.saw_data)
	testing.expect(t, capture.saw_bytecode)
}
