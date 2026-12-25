package client

import tx "onaz:chain/evm/tx"
import types "onaz:chain/evm/types"
import secp256k1 "onaz:crypto/secp256k1"

// Bundler_7702_Authorization holds one EIP-7702 signed authorization and the
// authority recovered from it by bundler_7702_verify_authorization. It is the
// only accepted type for User_Operation.eip7702_auth. A zero value is invalid
// and rejected by user_operation_check_aa94. The recovered authority is only
// as trustworthy as the constructor call: callers must derive it with the
// verifier, never from untrusted field values, and must keep the secp256k1
// context trusted. The encoder and wire validator only compare stored values;
// they never link or run recovery.
Bundler_7702_Authorization :: struct {
	authorization: tx.Signed_Authorization,
	authority:     types.Address,
}

// bundler_7702_verify_authorization validates canonical EIP-7702 signature
// ranges (valid r/s/y parity and low-S), hashes 0x05 || rlp([chain,address,
// nonce]) through tx.authorization_recover_authority and returns the signed
// authorization with its recovered authority. It never signs or submits.
// allocator is used only for the temporary EIP-7702 signing preimage.
@(require_results)
bundler_7702_verify_authorization :: proc(
	ctx: ^secp256k1.Context,
	authorization: tx.Signed_Authorization,
	allocator := context.allocator,
) -> (Bundler_7702_Authorization, User_Operation_Error) {
	if ctx == nil {
		return {}, .Invalid_7702_Context
	}
	authority, terr := tx.authorization_recover_authority(ctx, authorization, allocator)
	// Other tx errors cannot arise from the fixed authorization codec.
	#partial switch terr {
	case .None:
	case .Alloc_Failed:
		return {}, .Allocation_Failed
	case .High_S:
		return {}, .High_7702_S
	case .Invalid_Signature, .Recover_Failed:
		return {}, .Invalid_7702_Signature
	case:
		return {}, .Invalid_7702_Signature
	}
	if types.address_is_zero(authority) {
		return {}, .Invalid_7702_Authority
	}
	return Bundler_7702_Authorization{
		authorization = authorization,
		authority     = authority,
	}, .None
}

@(private)
BUNDLER_7702_PREFIX_CHAIN :: `,"eip7702Auth":{"chainId":"`
@(private)
BUNDLER_7702_PREFIX_ADDRESS :: `,"address":"0x`
@(private)
BUNDLER_7702_PREFIX_NONCE :: `,"nonce":"`
@(private)
BUNDLER_7702_PREFIX_Y_PARITY :: `,"yParity":"`
@(private)
BUNDLER_7702_PREFIX_R :: `,"r":"`
@(private)
BUNDLER_7702_PREFIX_S :: `,"s":"`

@(private)
bundler_7702_size_field :: proc(state: ^Bundler_Size_State, auth: ^Bundler_7702_Authorization) {
	bundler_size_quantity_field(
		state, BUNDLER_7702_PREFIX_CHAIN, auth.authorization.auth.chain_id,
	)
	bundler_size_address_field(state, BUNDLER_7702_PREFIX_ADDRESS)
	bundler_size_quantity_field(
		state, BUNDLER_7702_PREFIX_NONCE,
		types.u256_from_u64(auth.authorization.auth.nonce),
	)
	bundler_size_quantity_field(
		state, BUNDLER_7702_PREFIX_Y_PARITY,
		types.u256_from_u64(u64(auth.authorization.signature.y_parity)),
	)
	bundler_size_quantity_field(state, BUNDLER_7702_PREFIX_R, auth.authorization.signature.r)
	bundler_size_quantity_field(state, BUNDLER_7702_PREFIX_S, auth.authorization.signature.s)
	bundler_size_add(state, 1) // }
}

@(private)
bundler_7702_write_field :: proc(state: ^Bundler_Write_State, auth: ^Bundler_7702_Authorization) {
	bundler_write_quantity_field(
		state, BUNDLER_7702_PREFIX_CHAIN, auth.authorization.auth.chain_id,
	)
	bundler_write_address_field(state, BUNDLER_7702_PREFIX_ADDRESS, auth.authorization.auth.address)
	bundler_write_quantity_field(
		state, BUNDLER_7702_PREFIX_NONCE,
		types.u256_from_u64(auth.authorization.auth.nonce),
	)
	bundler_write_quantity_field(
		state, BUNDLER_7702_PREFIX_Y_PARITY,
		types.u256_from_u64(u64(auth.authorization.signature.y_parity)),
	)
	bundler_write_quantity_field(state, BUNDLER_7702_PREFIX_R, auth.authorization.signature.r)
	bundler_write_quantity_field(state, BUNDLER_7702_PREFIX_S, auth.authorization.signature.s)
	bundler_write_string(state, "}")
}
