package siwe

import "core:testing"
import abi "onaz:chain/evm/abi"

@(test)
test_siwe_selector_and_magic_constants :: proc(t: ^testing.T) {
	sel := abi.function_selector("isValidSignature(bytes32,bytes)")
	testing.expect_value(t, EIP1271_IS_VALID_SIGNATURE_SELECTOR, sel)
	testing.expect_value(t, EIP1271_MAGIC_VALUE, sel)
	want: [32]u8
	for i in 0 ..< 16 {
		want[2 * i] = 0x64
		want[2 * i + 1] = 0x92
	}
	testing.expect_value(t, ERC6492_MAGIC_SUFFIX, want)
}
