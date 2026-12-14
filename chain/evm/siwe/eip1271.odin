package siwe

import "core:time"
import abi "onaz:chain/evm/abi"
import client "onaz:chain/evm/client"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

// EIP-1271 contract-wallet signature verification.
//
// Verification order shared with verify for the EIP-4361 claim checks:
//   1. Strictly parse msg_text (ABNF, EIP-55 address, fields).
//   2. Check the relying-party bindings: domain, nonce, scheme, optional
//      chain_id and optional address.
//   3. Check expiration_time (now >= expiry is .Expired) and not_before
//      (now < not-before is .Not_Yet_Valid), then
//   4. Resolve the signer: call eth_getCode on the message address. If
//      the address has code, verify with EIP-1271 isValidSignature on
//      that contract. Otherwise it is an EOA, so recover the EIP-191
//      signer and require it to equal the message address.
// This mirrors the siwe reference crate, which validates the message
// claims and time window before checking EIP-191 and falling back to
// EIP-1271 contract validation for a non-matching/contract signer.
//
// ERC-6492 counterfactual (not-yet-deployed) wallet signatures are not
// supported: the high-level API takes a fixed types.Signature and has no
// factory-calldata wrapper path. Deploy the contract wallet first or use
// verify_eip1271 directly.

// EIP1271_MAGIC_VALUE is the bytes4 return value of a successful
// isValidSignature(bytes32,bytes) call.
EIP1271_MAGIC_VALUE :: [4]u8{0x16, 0x26, 0xba, 0x7e}

// verify_eip1271 calls isValidSignature(bytes32 hash, bytes signature)
// on address and returns .None only when the contract returns the EIP-1271
// magic value 0x1626ba7e. RPC failures map to .Rpc_Error; a short or
// non-magic return maps to .Invalid_Signature.
@(require_results)
verify_eip1271 :: proc(
	c: ^client.Client,
	address: types.Address,
	hash: types.Hash,
	signature: []u8,
	allocator := context.allocator,
) -> Error {
	if c == nil {
		return .Rpc_Error
	}
	param_types := [2]abi.Abi_Type{
		abi.Type_Fixed_Bytes{len = 32},
		abi.Type_Bytes{},
	}
	values := [2]abi.Abi_Value{
		abi.Val_Fixed_Bytes{data = hash, len = 32},
		abi.Val_Bytes{data = signature},
	}
	calldata, eerr := abi.encode_call(
		"isValidSignature(bytes32,bytes)",
		param_types[:],
		values[:],
		allocator,
	)
	if eerr != .None {
		if eerr == .Alloc_Failed {
			return .Alloc_Failed
		}
		return .Invalid_Signature
	}
	defer delete(calldata, allocator)
	ret, rerr := rpc.call(
		&c.rpc,
		rpc.Call_Request{to = address, data = calldata},
		rpc.Block_Tag_Name.Latest,
		allocator,
	)
	if rerr != nil {
		err := rerr
		rpc.error_destroy(&err, allocator)
		return .Rpc_Error
	}
	defer if len(ret) > 0 {
		delete(ret, allocator)
	}
	magic := EIP1271_MAGIC_VALUE
	if len(ret) < len(magic) {
		return .Invalid_Signature
	}
	for i in 0 ..< len(magic) {
		if ret[i] != magic[i] {
			return .Invalid_Signature
		}
	}
	return .None
}

// verify_with_client verifies an EIP-4361 message against a live or
// mocked EVM client. It follows the same claim checks and order as
// verify (parse, option bindings, time window), then:
//   - if eth_getCode(msg.address) is non-empty, treats the address as a
//     contract wallet and verifies the 65-byte r||s||v (legacy v 27/28)
//     signature through EIP-1271 isValidSignature on that address;
//   - otherwise recovers the EIP-191 EOA signer and requires it to match
//     msg.address.
// RPC errors return .Rpc_Error; a contract returning anything other than
// 0x1626ba7e returns .Invalid_Signature.
@(require_results)
verify_with_client :: proc(
	c: ^client.Client,
	msg_text: string,
	signature: types.Signature,
	now: time.Time,
	opts: Verify_Options,
	allocator := context.allocator,
) -> Error {
	if c == nil {
		return .Rpc_Error
	}
	msg, perr := parse(msg_text, allocator)
	if perr != .None {
		return perr
	}
	defer message_destroy(&msg, allocator)
	if err := verify_claims(msg, now, opts); err != .None {
		return err
	}
	code, gerr := rpc.get_code(&c.rpc, msg.address, rpc.Block_Tag_Name.Latest, allocator)
	if gerr != nil {
		err := gerr
		rpc.error_destroy(&err, allocator)
		return .Rpc_Error
	}
	defer if len(code) > 0 {
		delete(code, allocator)
	}
	if len(code) > 0 {
		if signature.y_parity > 1 {
			return .Invalid_Signature
		}
		sig65 := types.signature_to_bytes65(signature, legacy_v = true)
		return verify_eip1271(c, msg.address, signing_hash(msg_text), sig65[:], allocator)
	}
	recovered, rerr := recover_address(msg_text, signature)
	if rerr != .None {
		return rerr
	}
	if recovered != msg.address {
		return .Signature_Mismatch
	}
	return .None
}
