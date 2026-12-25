package ens

import "core:testing"
import abi "onaz:chain/evm/abi"

@(test)
test_ens_selector_constants_match_signatures :: proc(t: ^testing.T) {
	testing.expect_value(t, ENS_RESOLVER_SELECTOR, abi.function_selector("resolver(bytes32)"))
	testing.expect_value(t, ENS_ADDR_SELECTOR, abi.function_selector("addr(bytes32)"))
	testing.expect_value(t, ENS_ADDR_MULTICHAIN_SELECTOR, abi.function_selector("addr(bytes32,uint256)"))
	testing.expect_value(t, ENS_TEXT_SELECTOR, abi.function_selector("text(bytes32,string)"))
	testing.expect_value(t, ENS_CONTENTHASH_SELECTOR, abi.function_selector("contenthash(bytes32)"))
	testing.expect_value(t, ENS_NAME_SELECTOR, abi.function_selector("name(bytes32)"))
	testing.expect_value(t, ENS_RESOLVE_SELECTOR, abi.function_selector("resolve(bytes,bytes)"))
	testing.expect_value(t, ENS_REVERSE_SELECTOR, abi.function_selector("reverse(bytes)"))
	testing.expect_value(t, ENS_REVERSE_COIN_SELECTOR, abi.function_selector("reverse(bytes,uint256)"))
}
