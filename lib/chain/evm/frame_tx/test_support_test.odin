package evm_frame_tx

import "core:testing"
import secp256k1 "onaz:crypto/secp256k1"
import types "onaz:chain/evm/types"

@(private)
secp256k1_supported_for_test :: proc() -> bool {
	return secp256k1.SECP256K1_SUPPORTED
}

@(private)
test_secp_context :: proc() -> (secp256k1.Context, secp256k1.Error) {
	return secp256k1.context_create()
}

@(private)
test_secp_destroy :: proc(ctx: ^secp256k1.Context) {
	secp256k1.context_destroy(ctx)
}

@(private)
test_hex :: proc(s: string, allocator := context.allocator) -> []u8 {
	hex := s
	if len(hex) >= 2 && hex[:2] == "0x" {
		hex = hex[2:]
	}
	out, oerr := make([]u8, len(hex) / 2, allocator)
	if oerr != nil {
		return nil
	}
	_, derr := types.hex_decode_buf(hex, out)
	if derr != .None {
		delete(out, allocator)
		return nil
	}
	return out
}

@(private)
expect_bytes :: proc(t: ^testing.T, got, want: []u8, label: string) {
	if len(got) != len(want) {
		testing.expectf(t, false, "%s: length %d != %d", label, len(got), len(want))
		return
	}
	for i in 0 ..< len(got) {
		if got[i] != want[i] {
			testing.expectf(t, false, "%s: byte %d %02x != %02x", label, i, got[i], want[i])
			return
		}
	}
}

@(private)
expect_hex :: proc(t: ^testing.T, got: []u8, hex: string, label: string) {
	want := test_hex(hex)
	defer delete(want)
	expect_bytes(t, got, want, label)
}
