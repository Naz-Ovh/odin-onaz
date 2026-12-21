package client

import "core:mem"
import "core:testing"
import abi "onaz:chain/evm/abi"
import types "onaz:chain/evm/types"

@(private)
E20P_TEST_PERMIT_WANT :: "d505accf" +
	"000000000000000000000000f39fd6e51aad88f6f4ce6ab8827279cfffb92266" +
	"00000000000000000000000070997970c51812dc3a010c7d01b50e0d17dc79c8" +
	"00000000000000000000000000000000000000000000000000000000000f4240" +
	"0000000000000000000000000000000000000000000000000000000077359400" +
	"000000000000000000000000000000000000000000000000000000000000001b" +
	"1111111111111111111111111111111111111111111111111111111111111111" +
	"2222222222222222222222222222222222222222222222222222222222222222"

@(private)
e20p_test_hash :: proc(byte: u8) -> types.Hash {
	h: types.Hash
	for i in 0 ..< len(h) {
		h[i] = byte
	}
	return h
}

@(private)
e20p_test_hex :: proc(data: []u8, buf: []u8) -> string {
	n, err := types.hex_encode_buf(data, buf)
	assert(err == types.Error.None)
	return string(buf[:n])
}

@(private)
e20p_test_expect_abi_error :: proc(t: ^testing.T, err: Error, want: abi.Error) {
	testing.expect(t, err != nil)
	if err == nil {
		return
	}
	got, ok := err.(abi.Error)
	testing.expect(t, ok)
	if ok {
		testing.expect_value(t, got, want)
	}
}

@(private)
e20p_test_unchanged :: proc(t: ^testing.T, data: []u8, fill: u8) {
	for b in data {
		testing.expect_value(t, b, fill)
	}
}

@(private, require_results)
e20p_test_abi_permit :: proc(
	owner, spender: types.Address,
	value, deadline: types.U256,
	v: u8,
	r, s: types.Hash,
	dst: []u8,
) -> ([]u8, abi.Error) {
	param_types := [7]abi.Abi_Type{
		abi.Type_Address{},
		abi.Type_Address{},
		abi.Type_Uint{bits = 256},
		abi.Type_Uint{bits = 256},
		abi.Type_Uint{bits = 8},
		abi.Type_Fixed_Bytes{len = 32},
		abi.Type_Fixed_Bytes{len = 32},
	}
	r_data := r
	s_data := s
	values := [7]abi.Abi_Value{
		abi.Abi_Value(abi.Val_Address{value = owner}),
		abi.Abi_Value(abi.Val_Address{value = spender}),
		abi.Abi_Value(abi.Val_Uint{value = value}),
		abi.Abi_Value(abi.Val_Uint{value = deadline}),
		abi.Abi_Value(abi.Val_Uint{value = types.u256_from_u64(u64(v))}),
		abi.Abi_Value(abi.Val_Fixed_Bytes{data = r_data, len = 32}),
		abi.Abi_Value(abi.Val_Fixed_Bytes{data = s_data, len = 32}),
	}
	return abi.encode_call_buf(
		"permit(address,address,uint256,uint256,uint8,bytes32,bytes32)",
		param_types[:],
		values[:],
		dst,
	)
}

@(test)
test_erc20_permit_calldata_known_vectors_and_abi_parity :: proc(t: ^testing.T) {
	owner := must_addr(ANVIL0_HEX)
	spender := must_addr(ANVIL1_HEX)
	r := e20p_test_hash(0x11)
	s := e20p_test_hash(0x22)
	dst: [256]u8
	hex_buf: [512]u8

	out, err := erc20_permit_calldata_buf(
		owner, spender, types.u256_from_u64(1_000_000), types.u256_from_u64(2_000_000_000),
		27, r, s, dst[:],
	)
	testing.expect(t, err == nil)
	testing.expect_value(t, len(out), ERC20_PERMIT_CALLDATA_BYTES)
	testing.expect_value(t, e20p_test_hex(out, hex_buf[:]), E20P_TEST_PERMIT_WANT)
	testing.expect_value(t, out[0], u8(0xd5))

	ref_buf: [256]u8
	ref, rerr := e20p_test_abi_permit(
		owner, spender, types.u256_from_u64(1_000_000), types.u256_from_u64(2_000_000_000),
		27, r, s, ref_buf[:],
	)
	testing.expect_value(t, rerr, abi.Error.None)
	testing.expect_value(t, string(out), string(ref))

	// Exhaustive scalar and bytes32 values keep explicit v/r/s verbatim.
	max_out, max_err := erc20_permit_calldata_buf(
		owner, spender, types.U256_MAX, types.U256_MAX, 255, e20p_test_hash(0xaa),
		e20p_test_hash(0xbb), dst[:],
	)
	testing.expect(t, max_err == nil)
	ref2, rerr2 := e20p_test_abi_permit(
		owner, spender, types.U256_MAX, types.U256_MAX, 255, e20p_test_hash(0xaa),
		e20p_test_hash(0xbb), ref_buf[:],
	)
	testing.expect_value(t, rerr2, abi.Error.None)
	testing.expect_value(t, string(max_out), string(ref2))
	testing.expect_value(t, max_out[4 + 4 * 32 + 31], u8(255))

	nonces, nerr := erc20_nonces_calldata_buf(owner, dst[:])
	testing.expect(t, nerr == nil)
	testing.expect_value(t, len(nonces), ERC20_NONCES_CALLDATA_BYTES)
	testing.expect_value(t, e20p_test_hex(nonces, hex_buf[:]),
		"7ecebe00" + "000000000000000000000000f39fd6e51aad88f6f4ce6ab8827279cfffb92266")
	testing.expect_value(t, nonces[0], u8(0x7e))
	nonces_types := [1]abi.Abi_Type{abi.Type_Address{}}
	nonces_values := [1]abi.Abi_Value{abi.Abi_Value(abi.Val_Address{value = owner})}
	nonces_ref, nref_err := abi.encode_call_buf(
		"nonces(address)", nonces_types[:], nonces_values[:], ref_buf[:],
	)
	testing.expect_value(t, nref_err, abi.Error.None)
	testing.expect_value(t, string(nonces), string(nonces_ref))

	domain, derr := erc20_domain_separator_calldata_buf(dst[:])
	testing.expect(t, derr == nil)
	testing.expect_value(t, len(domain), ERC20_DOMAIN_SEPARATOR_CALLDATA_BYTES)
	testing.expect_value(t, e20p_test_hex(domain, hex_buf[:]), "3644e515")
	selector := abi.function_selector("DOMAIN_SEPARATOR()")
	testing.expect_value(t, string(domain), string(selector[:]))
	// Standard EIP-2612 selector only; DAI's alternative is not emitted.
	testing.expect_value(t, domain[0], u8(0x36))
}

@(test)
test_erc20_permit_wire_bounds_atomicity_and_no_heap :: proc(t: ^testing.T) {
	owner := must_addr(ANVIL0_HEX)
	spender := must_addr(ANVIL1_HEX)
	value := types.u256_from_u64(7)
	deadline := types.u256_from_u64(9)
	r := e20p_test_hash(1)
	s := e20p_test_hash(2)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	defer context.allocator = old

	sentinel: [256]u8
	for i in 0 ..< len(sentinel) {
		sentinel[i] = 0xa5
	}
	short_cases := [?]struct {
		limit: int,
	}{
		{ERC20_PERMIT_CALLDATA_BYTES - 1},
		{ERC20_NONCES_CALLDATA_BYTES - 1},
		{ERC20_DOMAIN_SEPARATOR_CALLDATA_BYTES - 1},
	}
	for c in short_cases {
		for i in 0 ..< len(sentinel) {
			sentinel[i] = 0xa5
		}
		switch c.limit {
		case ERC20_PERMIT_CALLDATA_BYTES - 1:
			out, err := erc20_permit_calldata_buf(owner, spender, value, deadline, 27, r, s, sentinel[:c.limit])
			testing.expect(t, out == nil)
			e20p_test_expect_abi_error(t, err, .Buffer_Too_Small)
		case ERC20_NONCES_CALLDATA_BYTES - 1:
			out, err := erc20_nonces_calldata_buf(owner, sentinel[:c.limit])
			testing.expect(t, out == nil)
			e20p_test_expect_abi_error(t, err, .Buffer_Too_Small)
		case ERC20_DOMAIN_SEPARATOR_CALLDATA_BYTES - 1:
			out, err := erc20_domain_separator_calldata_buf(sentinel[:c.limit])
			testing.expect(t, out == nil)
			e20p_test_expect_abi_error(t, err, .Buffer_Too_Small)
		}
		e20p_test_unchanged(t, sentinel[:], 0xa5)
	}

	// Successful writes only touch the returned prefix; trailing capacity stays.
	for i in 0 ..< len(sentinel) {
		sentinel[i] = 0xa5
	}
	permit_out, permit_err := erc20_permit_calldata_buf(
		owner, spender, value, deadline, 27, r, s, sentinel[:],
	)
	testing.expect(t, permit_err == nil && len(permit_out) == ERC20_PERMIT_CALLDATA_BYTES)
	e20p_test_unchanged(t, sentinel[ERC20_PERMIT_CALLDATA_BYTES:], 0xa5)

	for i in 0 ..< len(sentinel) {
		sentinel[i] = 0xa5
	}
	nonces_out, nonces_err := erc20_nonces_calldata_buf(owner, sentinel[:])
	testing.expect(t, nonces_err == nil && len(nonces_out) == ERC20_NONCES_CALLDATA_BYTES)
	e20p_test_unchanged(t, sentinel[ERC20_NONCES_CALLDATA_BYTES:], 0xa5)

	for i in 0 ..< len(sentinel) {
		sentinel[i] = 0xa5
	}
	domain_out, domain_err := erc20_domain_separator_calldata_buf(sentinel[:])
	testing.expect(t, domain_err == nil && len(domain_out) == ERC20_DOMAIN_SEPARATOR_CALLDATA_BYTES)
	e20p_test_unchanged(t, sentinel[ERC20_DOMAIN_SEPARATOR_CALLDATA_BYTES:], 0xa5)

	// Strict decoders allocate nothing.
	word: [32]u8
	word[31] = 42
	nonces_value, decode_err := erc20_decode_nonces(word[:])
	testing.expect(t, decode_err == nil)
	testing.expect(t, types.u256_eq(nonces_value, types.u256_from_u64(42)))
	domain_value, domain_decode_err := erc20_decode_domain_separator(word[:])
	testing.expect(t, domain_decode_err == nil)
	testing.expect_value(t, domain_value, types.Hash(word))
	testing.expect_value(t, track.total_allocation_count, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
}

@(test)
test_erc20_permit_result_decoders_strict_lengths :: proc(t: ^testing.T) {
	word: [32]u8
	for i in 0 ..< len(word) {
		word[i] = u8(0x80 + i)
	}
	got_nonces, nerr := erc20_decode_nonces(word[:])
	testing.expect(t, nerr == nil)
	testing.expect(t, types.u256_eq(got_nonces, types.u256_from_be_bytes(word)))
	got_domain, derr := erc20_decode_domain_separator(word[:])
	testing.expect(t, derr == nil)
	testing.expect_value(t, got_domain, types.Hash(word))

	short: [31]u8
	for i in 0 ..< len(short) {
		short[i] = word[i]
	}
	long: [33]u8
	copy(long[:32], word[:])
	long[32] = 0
	_, nshort := erc20_decode_nonces(short[:])
	e20p_test_expect_abi_error(t, nshort, .Input_Too_Short)
	_, nlong := erc20_decode_nonces(long[:])
	e20p_test_expect_abi_error(t, nlong, .Invalid_Length)
	_, nempty := erc20_decode_nonces(nil)
	e20p_test_expect_abi_error(t, nempty, .Input_Too_Short)

	_, dshort := erc20_decode_domain_separator(short[:])
	e20p_test_expect_abi_error(t, dshort, .Input_Too_Short)
	_, dlong := erc20_decode_domain_separator(long[:])
	e20p_test_expect_abi_error(t, dlong, .Invalid_Length)
	_, dempty := erc20_decode_domain_separator(nil)
	e20p_test_expect_abi_error(t, dempty, .Input_Too_Short)

	// Partial lengths and exactly one short/trailing byte do not leak values.
	zero_word: [32]u8
	zero_value, zerr := erc20_decode_nonces(zero_word[:])
	testing.expect(t, zerr == nil && types.u256_is_zero(zero_value))
	zero_hash, zherr := erc20_decode_domain_separator(zero_word[:])
	testing.expect(t, zherr == nil && zero_hash == types.HASH_ZERO)
}
