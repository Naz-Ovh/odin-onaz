package client

import "core:crypto/legacy/keccak"
import "core:testing"
import abi "onaz:chain/evm/abi"
import types "onaz:chain/evm/types"

@(private)
legacy_keccak :: proc(data: []u8) -> [32]u8 {
	ctx: keccak.Context
	keccak.init_256(&ctx)
	keccak.update(&ctx, data)
	out: [32]u8
	keccak.final(&ctx, out[:])
	return out
}

@(test)
test_constant_abi_selectors_match_signatures :: proc(t: ^testing.T) {
	// ERC-20
	testing.expect_value(t, E20_NAME_SELECTOR, abi.function_selector("name()"))
	testing.expect_value(t, E20_SYMBOL_SELECTOR, abi.function_selector("symbol()"))
	testing.expect_value(t, E20_DECIMALS_SELECTOR, abi.function_selector("decimals()"))
	testing.expect_value(t, E20_TOTAL_SUPPLY_SELECTOR, abi.function_selector("totalSupply()"))
	testing.expect_value(t, E20_BALANCE_OF_SELECTOR, abi.function_selector("balanceOf(address)"))
	testing.expect_value(t, E20_ALLOWANCE_SELECTOR, abi.function_selector("allowance(address,address)"))
	testing.expect_value(t, E20_TRANSFER_SELECTOR, abi.function_selector("transfer(address,uint256)"))
	testing.expect_value(t, E20_APPROVE_SELECTOR, abi.function_selector("approve(address,uint256)"))
	testing.expect_value(t, E20_TRANSFER_FROM_SELECTOR, abi.function_selector("transferFrom(address,address,uint256)"))
	// ERC-721
	testing.expect_value(t, ERC721_OWNER_OF_SELECTOR, abi.function_selector("ownerOf(uint256)"))
	testing.expect_value(t, ERC721_BALANCE_OF_SELECTOR, abi.function_selector("balanceOf(address)"))
	testing.expect_value(t, ERC721_TOKEN_URI_SELECTOR, abi.function_selector("tokenURI(uint256)"))
	testing.expect_value(t, ERC721_SAFE_TRANSFER_FROM_SELECTOR, abi.function_selector("safeTransferFrom(address,address,uint256)"))
	testing.expect_value(t, ERC721_APPROVE_SELECTOR, abi.function_selector("approve(address,uint256)"))
	testing.expect_value(t, ERC721_GET_APPROVED_SELECTOR, abi.function_selector("getApproved(uint256)"))
	testing.expect_value(t, ERC721_SET_APPROVAL_FOR_ALL_SELECTOR, abi.function_selector("setApprovalForAll(address,bool)"))
	testing.expect_value(t, ERC721_IS_APPROVED_FOR_ALL_SELECTOR, abi.function_selector("isApprovedForAll(address,address)"))
	testing.expect_value(t, ERC721_STF_DATA_SELECTOR, abi.function_selector("safeTransferFrom(address,address,uint256,bytes)"))
	// ERC-1155
	testing.expect_value(t, ERC1155_BALANCE_OF_SELECTOR, abi.function_selector("balanceOf(address,uint256)"))
	testing.expect_value(t, ERC1155_BALANCE_OF_BATCH_SELECTOR, abi.function_selector("balanceOfBatch(address[],uint256[])"))
	testing.expect_value(t, ERC1155_URI_SELECTOR, abi.function_selector("uri(uint256)"))
	testing.expect_value(t, ERC1155_SAFE_TRANSFER_FROM_SELECTOR, abi.function_selector("safeTransferFrom(address,address,uint256,uint256,bytes)"))
	testing.expect_value(t, E1155B_SAFE_BATCH_TRANSFER_FROM_SELECTOR, abi.function_selector("safeBatchTransferFrom(address,address,uint256[],uint256[],bytes)"))
	testing.expect_value(t, E1155B_SET_APPROVAL_FOR_ALL_SELECTOR, abi.function_selector("setApprovalForAll(address,bool)"))
	testing.expect_value(t, E1155B_IS_APPROVED_FOR_ALL_SELECTOR, abi.function_selector("isApprovedForAll(address,address)"))
	// EIP-2612 permit helpers
	testing.expect_value(t, E20P_PERMIT_SELECTOR, abi.function_selector("permit(address,address,uint256,uint256,uint8,bytes32,bytes32)"))
	testing.expect_value(t, E20P_NONCES_SELECTOR, abi.function_selector("nonces(address)"))
	testing.expect_value(t, E20P_DOMAIN_SEPARATOR_SELECTOR, abi.function_selector("DOMAIN_SEPARATOR()"))
	// Multicall3
	testing.expect_value(t, MCBUF_SELECTOR, abi.function_selector("aggregate3((address,bool,bytes)[])"))
	// Async NFT and token metadata selectors are also constants.
	testing.expect_value(t, ASYNC_NFT_OWNER_OF_SELECTOR, abi.function_selector("ownerOf(uint256)"))
	testing.expect_value(t, ASYNC_NFT_BALANCE_OF_SELECTOR, abi.function_selector("balanceOf(address)"))
	testing.expect_value(t, ASYNC_NFT_ERC1155_BALANCE_OF_SELECTOR, abi.function_selector("balanceOf(address,uint256)"))
	testing.expect_value(t, ASYNC_NFT_BATCH_SELECTOR, abi.function_selector("balanceOfBatch(address[],uint256[])"))
	testing.expect_value(t, ASYNC_METADATA_NAME_SELECTOR, abi.function_selector("name()"))
	testing.expect_value(t, ASYNC_METADATA_SYMBOL_SELECTOR, abi.function_selector("symbol()"))
	testing.expect_value(t, ASYNC_METADATA_DECIMALS_SELECTOR, abi.function_selector("decimals()"))
	testing.expect_value(t, ASYNC_METADATA_TOTAL_SUPPLY_SELECTOR, abi.function_selector("totalSupply()"))
	testing.expect_value(t, ASYNC_METADATA_TOKEN_URI_SELECTOR, abi.function_selector("tokenURI(uint256)"))
	testing.expect_value(t, ASYNC_METADATA_URI_SELECTOR, abi.function_selector("uri(uint256)"))
	// ABI revert selectors.
	testing.expect_value(t, abi.REVERT_ERROR_SELECTOR, abi.function_selector("Error(string)"))
	testing.expect_value(t, abi.REVERT_PANIC_SELECTOR, abi.function_selector("Panic(uint256)"))
}

@(test)
test_constant_encoders_emit_declared_selectors :: proc(t: ^testing.T) {
	sel4 :: proc(data: []u8) -> [4]u8 {
		return [4]u8{data[0], data[1], data[2], data[3]}
	}
	zero_addr := types.Address{}
	out, err := erc20_name_calldata(context.allocator)
	testing.expect(t, err == nil)
	testing.expect_value(t, sel4(out), E20_NAME_SELECTOR)
	delete(out, context.allocator)
	out, err = erc20_transfer_calldata(zero_addr, types.u256_from_u64(1), context.allocator)
	testing.expect(t, err == nil)
	testing.expect_value(t, sel4(out), E20_TRANSFER_SELECTOR)
	delete(out, context.allocator)
	out, err = erc721_owner_of_calldata(types.u256_from_u64(1), context.allocator)
	testing.expect(t, err == nil)
	testing.expect_value(t, sel4(out), ERC721_OWNER_OF_SELECTOR)
	delete(out, context.allocator)
	out, err = erc1155_uri_calldata(types.u256_from_u64(1), context.allocator)
	testing.expect(t, err == nil)
	testing.expect_value(t, sel4(out), ERC1155_URI_SELECTOR)
	delete(out, context.allocator)
}

@(test)
test_erc4337_typehash_constants :: proc(t: ^testing.T) {
	packed_sig := "PackedUserOperation(address sender,uint256 nonce,bytes initCode,bytes callData,bytes32 accountGasLimits,uint256 preVerificationGas,bytes32 gasFees,bytes paymasterAndData)"
	testing.expect(t, UOP_PACKED_TYPEHASH == types.Hash(legacy_keccak(transmute([]u8)packed_sig)))
	testing.expect(t, UOP_DOMAIN_NAME_HASH == types.Hash(legacy_keccak(transmute([]u8)string("ERC4337"))))
	testing.expect(t, UOP_DOMAIN_VERSION_HASH == types.Hash(legacy_keccak(transmute([]u8)string("1"))))
}
