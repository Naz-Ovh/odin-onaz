package tx

import types "onaz:chain/evm/types"

// Ethereum transaction envelopes (EIP-2718 typed transactions) with
// signing-preimage and raw-transaction encoding, strict decoding,
// local secp256k1 signing, and sender recovery for Legacy (pre-EIP-155
// and EIP-155), EIP-2930 (0x01), EIP-1559 (0x02), and EIP-7702 (0x04).
// Semantics follow alloy-consensus, EIP-155, EIP-2718, EIP-2930,
// EIP-1559, and EIP-7702.

Tx_Type :: enum u8 {
	Legacy   = 0x00,
	Eip_2930 = 0x01,
	Eip_1559 = 0x02,
	Eip_7702 = 0x04,
}

Error :: enum {
	None,
	Unsupported_Tx_Type,
	Invalid_Rlp,
	Trailing_Bytes,
	Invalid_Address,
	Invalid_Signature,
	High_S,
	Invalid_V,
	Invalid_Chain_Id,
	Invalid_Auth_List,
	Empty_To_Disallowed,
	Sign_Failed,
	Recover_Failed,
	Alloc_Failed,
	Buffer_Too_Small,
}

Access_List_Item :: struct {
	address:      types.Address,
	storage_keys: []types.Hash,
}

// EIP-7702 Set-Code authorization tuple.
Authorization :: struct {
	chain_id: types.U256,
	address:  types.Address,
	nonce:    u64,
}

Signed_Authorization :: struct {
	auth:      Authorization,
	signature: types.Signature,
}

Legacy_Tx :: struct {
	chain_id:  Maybe(u64),
	nonce:     u64,
	gas_price: types.U256,
	gas_limit: u64,
	to:        Maybe(types.Address),
	value:     types.U256,
	input:     []u8,
}

Eip2930_Tx :: struct {
	chain_id:    u64,
	nonce:       u64,
	gas_price:   types.U256,
	gas_limit:   u64,
	to:          Maybe(types.Address),
	value:       types.U256,
	input:       []u8,
	access_list: []Access_List_Item,
}

Eip1559_Tx :: struct {
	chain_id:                 u64,
	nonce:                    u64,
	max_priority_fee_per_gas: types.U256,
	max_fee_per_gas:          types.U256,
	gas_limit:                u64,
	to:                       Maybe(types.Address),
	value:                    types.U256,
	input:                    []u8,
	access_list:              []Access_List_Item,
}

Eip7702_Tx :: struct {
	chain_id:                 u64,
	nonce:                    u64,
	max_priority_fee_per_gas: types.U256,
	max_fee_per_gas:          types.U256,
	gas_limit:                u64,
	to:                       types.Address,
	value:                    types.U256,
	input:                    []u8,
	access_list:              []Access_List_Item,
	authorization_list:       []Signed_Authorization,
}

Tx :: union {
	Legacy_Tx,
	Eip2930_Tx,
	Eip1559_Tx,
	Eip7702_Tx,
}

Signed_Tx :: struct {
	tx:        Tx,
	signature: types.Signature,
}

tx_type :: proc(t: Tx) -> Tx_Type {
	switch v in t {
	case Legacy_Tx:
		return .Legacy
	case Eip2930_Tx:
		return .Eip_2930
	case Eip1559_Tx:
		return .Eip_1559
	case Eip7702_Tx:
		return .Eip_7702
	}
	return .Legacy
}

@(private)
destroy_access_list :: proc(items: []Access_List_Item, allocator := context.allocator) {
	for item in items {
		delete(item.storage_keys, allocator)
	}
}

@(private)
destroy_typed_fields :: proc(input: []u8, access_list: []Access_List_Item, authorization_list: []Signed_Authorization, allocator := context.allocator) {
	delete(input, allocator)
	destroy_access_list(access_list, allocator)
	delete(access_list, allocator)
	delete(authorization_list, allocator)
}

// tx_destroy releases every slice owned by t (input, access list and
// its storage keys, authorization list) using allocator, then zeroes
// t. It is safe on a zero-initialised Tx and on a nil pointer.
//
// Ownership: a Tx produced by signed_tx_decode owns its slices, so
// tx_destroy (or signed_tx_destroy) must be called on it. A Tx inside
// a Signed_Tx produced by tx_sign only borrows the caller's slices;
// cloned/owned copies must not be passed here unless the caller
// intends to give up ownership (see tx_sign).
tx_destroy :: proc(t: ^Tx, allocator := context.allocator) {
	if t == nil {
		return
	}
	switch v in t^ {
	case Legacy_Tx:
		delete(v.input, allocator)
	case Eip2930_Tx:
		destroy_typed_fields(v.input, v.access_list, nil, allocator)
	case Eip1559_Tx:
		destroy_typed_fields(v.input, v.access_list, nil, allocator)
	case Eip7702_Tx:
		destroy_typed_fields(v.input, v.access_list, v.authorization_list, allocator)
	}
	t^ = Legacy_Tx{}
}

// signed_tx_destroy releases the transaction owned by stx using
// allocator, then zeroes stx. Safe on a zero-initialised Signed_Tx and
// on a nil pointer. Must only be used on Signed_Tx values that own
// their slices (signed_tx_decode output, or a tx_sign result whose Tx
// the caller cloned into allocator-owned slices before signing).
signed_tx_destroy :: proc(stx: ^Signed_Tx, allocator := context.allocator) {
	if stx == nil {
		return
	}
	tx_destroy(&stx.tx, allocator)
	stx.signature = {}
}
