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
//   4. Resolve the signer in the ERC-6492 order:
//      - if the signature ends with the ERC-6492 magic suffix, verify it
//        through the universal validator deployless eth_call (this
//        applies even if the wallet already has code);
//      - otherwise call eth_getCode on the message address. If the
//        address has code, verify with EIP-1271 isValidSignature on that
//        contract with the raw signature bytes;
//      - otherwise it is an EOA: require a 65-byte r||s||v signature,
//        recover the EIP-191 signer and require it to equal the message
//        address.
// This mirrors the siwe reference crate, which validates the message
// claims and time window before checking EIP-191 and falling back to
// EIP-1271 contract validation for a non-matching/contract signer, with
// ERC-6492 detection running first.

// EIP1271_MAGIC_VALUE is the bytes4 return value of a successful
// isValidSignature(bytes32,bytes) call.
EIP1271_MAGIC_VALUE :: [4]u8{0x16, 0x26, 0xba, 0x7e}

@(private)
EIP1271_IS_VALID_SIGNATURE_SELECTOR :: [4]u8{0x16, 0x26, 0xba, 0x7e}

// EIP1271_Result_Status classifies a raw isValidSignature return.
EIP1271_Result_Status :: enum {
	Valid,
	Invalid_Signature,
	Invalid_Length,
	Invalid_Padding,
}

// eip1271_decode_result_bytes strictly validates an exact 32-byte ABI
// return: zeros in bytes 4..31 and EIP1271_MAGIC_VALUE in bytes 0..3.
@(require_results)
eip1271_decode_result_bytes :: proc(raw: []u8) -> EIP1271_Result_Status {
	if len(raw) != 32 {
		return .Invalid_Length
	}
	r := abi.word_reader_init(raw)
	magic, merr := abi.word_reader_fixed_bytes(&r, len(EIP1271_MAGIC_VALUE))
	if merr != .None {
		return .Invalid_Padding
	}
	if magic != EIP1271_MAGIC_VALUE {
		return .Invalid_Signature
	}
	return .Valid
}

@(private, require_results)
eip1271_calldata_required_bytes :: proc(sig_len: int) -> (int, abi.Error) {
	span, serr := abi.word_bytes_span(sig_len)
	if serr != .None {
		return 0, serr
	}
	total, terr := abi.word_add_len(4 + 2 * abi.WORD_BYTES, span)
	if terr != .None {
		return 0, terr
	}
	return total, .None
}

@(private, require_results)
eip1271_calldata_buf :: proc(
	hash: types.Hash,
	signature: []u8,
	dst: []u8,
) -> (out: []u8, err: abi.Error) {
	total, terr := eip1271_calldata_required_bytes(len(signature))
	if terr != .None {
		return nil, terr
	}
	w, werr := abi.word_writer_init(dst, total)
	if werr != .None {
		return nil, werr
	}
	h := hash
	abi.word_put_selector(&w, EIP1271_IS_VALID_SIGNATURE_SELECTOR)
	abi.word_put_fixed_bytes(&w, h[:])
	abi.word_put_u64(&w, 64)
	abi.word_put_bytes(&w, signature)
	res, derr := abi.word_writer_done(&w)
	if derr != .None {
		return nil, derr
	}
	return res, .None
}

// verify_eip1271 calls isValidSignature(bytes32 hash, bytes signature)
// on address and returns .None only for the canonical 32-byte return.
// RPC failures map to .Rpc_Error, a wrong magic word to .Invalid_Signature,
// and a wrong length or nonzero padding to .Malformed_Response.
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
	total, terr := eip1271_calldata_required_bytes(len(signature))
	if terr != .None {
		return .Invalid_Signature
	}
	calldata, aerr := make([]u8, total, allocator)
	if aerr != nil {
		return .Alloc_Failed
	}
	out, cerr := eip1271_calldata_buf(hash, signature, calldata)
	if cerr != .None {
		delete(calldata, allocator)
		return .Invalid_Signature
	}
	defer delete(calldata, allocator)
	ret, rerr := rpc.call(
		&c.rpc,
		rpc.Call_Request{to = address, data = out},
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
	switch eip1271_decode_result_bytes(ret) {
	case .Valid:
		return .None
	case .Invalid_Signature:
		return .Invalid_Signature
	case .Invalid_Length, .Invalid_Padding:
		return .Malformed_Response
	}
	return .Malformed_Response
}

// verify_with_client verifies an EIP-4361 message against a live or
// mocked EVM client. It follows the same claim checks and order as
// verify (parse, option bindings, time window), then resolves the
// signature in ERC-6492 order:
//   - if signature ends with the ERC-6492 suffix, verify it through the
//     universal validator deployless eth_call;
//   - otherwise, if eth_getCode(msg.address) is non-empty, treat the
//     address as a contract wallet and verify the raw signature bytes
//     through EIP-1271 isValidSignature on that address;
//   - otherwise recover the EIP-191 EOA signer from a 65-byte r||s||v
//     signature and require it to match msg.address.
// RPC errors return .Rpc_Error; a contract returning a wrong canonical
// magic word returns .Invalid_Signature, a malformed contract return
// returns .Malformed_Response, and a validator returning anything other
// than 0x01 returns .Invalid_Signature.
@(require_results)
verify_with_client :: proc(
	c: ^client.Client,
	msg_text: string,
	signature: []u8,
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
	hash := signing_hash(msg_text)
	if is_erc6492_signature(signature) {
		return verify_erc6492(c, msg.address, hash, signature, allocator)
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
		return verify_eip1271(c, msg.address, hash, signature, allocator)
	}
	if len(signature) != 65 {
		return .Invalid_Signature
	}
	sig65: [65]u8
	copy(sig65[:], signature)
	sig, derr := types.signature_from_bytes65(sig65)
	if derr != .None {
		return .Invalid_Signature
	}
	recovered, rerr := recover_address(msg_text, sig)
	if rerr != .None {
		return rerr
	}
	if recovered != msg.address {
		return .Signature_Mismatch
	}
	return .None
}

// verify_with_client_signature is the thin wrapper around
// verify_with_client for callers that already hold a parsed
// types.Signature. It serializes the signature as 65-byte legacy
// r||s||v (v = 27/28) and delegates.
@(require_results)
verify_with_client_signature :: proc(
	c: ^client.Client,
	msg_text: string,
	signature: types.Signature,
	now: time.Time,
	opts: Verify_Options,
	allocator := context.allocator,
) -> Error {
	if signature.y_parity > 1 {
		return .Invalid_Signature
	}
	sig65 := types.signature_to_bytes65(signature, legacy_v = true)
	return verify_with_client(c, msg_text, sig65[:], now, opts, allocator)
}
