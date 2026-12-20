package tx

import "core:testing"
import types "onaz:chain/evm/types"

@(private)
enc_kat_hex :: proc(t: ^testing.T, s: string) -> []u8 {
	out := make([]u8, len(s) / 2)
	n, err := types.hex_decode_buf(s, out)
	testing.expect_value(t, err, types.Error.None)
	testing.expect_value(t, n, len(out))
	return out
}

@(private)
Enc_Kat_Unsigned :: struct {
	name: string,
	hex:  string,
	tx:   Tx,
}

@(private)
Enc_Kat_Signed :: struct {
	name: string,
	hex:  string,
	stx:  Signed_Tx,
}

// Independent hand-derived typed wire fixtures (not produced by the
// encoder under test). Tiny fields make every RLP byte easy to check:
//   0 -> 80, 1 -> 01, 2 -> 02, 21000 -> 82 52 08,
//   empty bytes -> 80, empty list -> c0.
// EIP-2930 unsigned has payload 10 bytes -> ca:
//   01 || ca [01 80 80 82 52 08 80 80 80 c0].
// EIP-2930 signed appends parity=0,r=1,s=2 (80 01 02), payload 13 -> cd.
// EIP-1559 unsigned has payload 11 bytes -> cb:
//   02 || cb [01 80 80 80 82 52 08 80 80 80 c0].
// EIP-1559 signed appends parity=1,r=1,s=2 (01 01 02), payload 14 -> ce.
// EIP-7702 uses to = 20 zero bytes (94 || 20*00) and one authorization
//   tuple [chain=0, address=20*00, nonce=0, parity=0, r=1, s=2]:
//   item payload 26 bytes -> da; outer auth list payload 27 -> db.
//   Main unsigned payload 59 bytes -> long list header f8 3b;
//   signed appends parity=1,r=1,s=2, payload 62 -> f8 3e.
// Provenance: EIP-2718 type prefix and Yellow Paper RLP rules, derived
// by hand from the field layouts in tx.odin.
@(test)
test_encode_typed_known_answer_wire :: proc(t: ^testing.T) {
	zero_addr: types.Address
	auth := Signed_Authorization{
		auth = Authorization{
			chain_id = types.U256_ZERO,
			address = zero_addr,
			nonce = 0,
		},
		signature = types.Signature{
			r = types.u256_from_u64(1),
			s = types.u256_from_u64(2),
			y_parity = 0,
		},
	}
	auth_list := []Signed_Authorization{auth}
	unsigned_cases := []Enc_Kat_Unsigned{
		{
			name = "EIP-2930 unsigned",
			hex  = "01ca018080825208808080c0",
			tx   = Eip2930_Tx{chain_id = 1, gas_limit = 21000},
		},
		{
			name = "EIP-1559 unsigned",
			hex  = "02cb01808080825208808080c0",
			tx   = Eip1559_Tx{chain_id = 1, gas_limit = 21000},
		},
		{
			name = "EIP-7702 unsigned",
			hex  = "04f83b018080808252089400000000000000000000000000000000000000008080c0dbda8094000000000000000000000000000000000000000080800102",
			tx   = Eip7702_Tx{
				chain_id = 1,
				gas_limit = 21000,
				to = zero_addr,
				authorization_list = auth_list,
			},
		},
	}
	signed_cases := []Enc_Kat_Signed{
		{
			name = "EIP-2930 signed",
			hex  = "01cd018080825208808080c0800102",
			stx  = Signed_Tx{
				tx = Eip2930_Tx{chain_id = 1, gas_limit = 21000},
				signature = types.Signature{
					r = types.u256_from_u64(1),
					s = types.u256_from_u64(2),
					y_parity = 0,
				},
			},
		},
		{
			name = "EIP-1559 signed",
			hex  = "02ce01808080825208808080c0010102",
			stx  = Signed_Tx{
				tx = Eip1559_Tx{chain_id = 1, gas_limit = 21000},
				signature = types.Signature{
					r = types.u256_from_u64(1),
					s = types.u256_from_u64(2),
					y_parity = 1,
				},
			},
		},
		{
			name = "EIP-7702 signed",
			hex  = "04f83e018080808252089400000000000000000000000000000000000000008080c0dbda8094000000000000000000000000000000000000000080800102010102",
			stx  = Signed_Tx{
				tx = Eip7702_Tx{
					chain_id = 1,
					gas_limit = 21000,
					to = zero_addr,
					authorization_list = auth_list,
				},
				signature = types.Signature{
					r = types.u256_from_u64(1),
					s = types.u256_from_u64(2),
					y_parity = 1,
				},
			},
		},
	}

	buf: [128]u8
	for c in unsigned_cases {
		want := enc_kat_hex(t, c.hex)
		defer delete(want)
		owned, err := tx_encode_unsigned(c.tx)
		testing.expect_value(t, err, Error.None)
		testing.expectf(t, enc_bytes_eq(owned, want), "%s: owned wire mismatch", c.name)
		for i in 0 ..< len(buf) {
			buf[i] = 0xCC
		}
		written, berr := tx_encode_unsigned_buf(c.tx, buf[:])
		testing.expect_value(t, berr, Error.None)
		testing.expectf(t, enc_bytes_eq(written, want), "%s: buf wire mismatch", c.name)
		testing.expect(t, enc_all_sentinel(buf[len(want):], 0xCC))
		delete(owned)
	}
	for c in signed_cases {
		want := enc_kat_hex(t, c.hex)
		defer delete(want)
		owned, err := signed_tx_encode(c.stx)
		testing.expect_value(t, err, Error.None)
		testing.expectf(t, enc_bytes_eq(owned, want), "%s: owned wire mismatch", c.name)
		for i in 0 ..< len(buf) {
			buf[i] = 0xCC
		}
		written, berr := signed_tx_encode_buf(c.stx, buf[:])
		testing.expect_value(t, berr, Error.None)
		testing.expectf(t, enc_bytes_eq(written, want), "%s: buf wire mismatch", c.name)
		testing.expect(t, enc_all_sentinel(buf[len(want):], 0xCC))
		delete(owned)
		decoded, derr := signed_tx_decode(want)
		testing.expect_value(t, derr, Error.None)
		raw, rerr := signed_tx_encode(decoded)
		testing.expect_value(t, rerr, Error.None)
		testing.expectf(t, enc_bytes_eq(raw, want), "%s: decode/re-encode mismatch", c.name)
		delete(raw)
		signed_tx_destroy(&decoded)
	}
}

// Contract test for the _buf disjointness requirement: destination starts
// immediately after the borrowed calldata slice inside one backing array.
// The slices are adjacent but never overlap, so encoding is well-defined
// and must preserve the calldata bytes while writing the wire prefix.
@(test)
test_encode_buf_adjacent_disjoint_backing :: proc(t: ^testing.T) {
	calldata_src := [68]u8{
		0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88,
		0x99, 0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0xff, 0x00,
		0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08,
		0x09, 0x0a, 0x0b, 0x0c, 0x0d, 0x0e, 0x0f, 0x10,
		0x81, 0x82, 0x83, 0x84, 0x85, 0x86, 0x87, 0x88,
		0x89, 0x8a, 0x8b, 0x8c, 0x8d, 0x8e, 0x8f, 0x90,
		0x91, 0x92, 0x93, 0x94, 0x95, 0x96, 0x97, 0x98,
		0x99, 0x9a, 0x9b, 0x9c, 0x9d, 0x9e, 0x9f, 0xa0,
		0xf1, 0xf2, 0xf3, 0xf4,
	}
	backing := make([]u8, len(calldata_src) + 256)
	defer delete(backing)
	input := backing[:len(calldata_src)]
	copy(input, calldata_src[:])
	dst := backing[len(calldata_src):]
	for i in 0 ..< len(dst) {
		dst[i] = 0xA5
	}
	body := Eip1559_Tx{
		chain_id = 1,
		nonce = 7,
		max_priority_fee_per_gas = types.u256_from_u64(1),
		max_fee_per_gas = types.u256_from_u64(2),
		gas_limit = 21000,
		to = enc_addr(0x55),
		value = types.u256_from_u64(3),
		input = input,
	}
	stx := Signed_Tx{
		tx = body,
		signature = types.Signature{
			r = types.u256_from_u64(1),
			s = types.u256_from_u64(2),
			y_parity = 1,
		},
	}
	want_signed := enc_ref_signed(stx)
	defer delete(want_signed)
	out, err := signed_tx_encode_buf(stx, dst)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, enc_bytes_eq(out, want_signed))
	testing.expect(t, enc_bytes_eq(input, calldata_src[:]))
	testing.expect(t, enc_all_sentinel(dst[len(want_signed):], 0xA5))

	for i in 0 ..< len(dst) {
		dst[i] = 0xA5
	}
	unsigned_body: Tx = body
	want_unsigned := enc_ref_unsigned(unsigned_body)
	defer delete(want_unsigned)
	out_u, uerr := tx_encode_unsigned_buf(unsigned_body, dst)
	testing.expect_value(t, uerr, Error.None)
	testing.expect(t, enc_bytes_eq(out_u, want_unsigned))
	testing.expect(t, enc_bytes_eq(input, calldata_src[:]))
	testing.expect(t, enc_all_sentinel(dst[len(want_unsigned):], 0xA5))
}
