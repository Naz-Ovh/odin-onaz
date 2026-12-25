package tx

import types "onaz:chain/evm/types"

// Transaction and authorization hashing. Transactions whose encoded form
// fits in HASH_STACK_LIMIT bytes are hashed from a stack buffer with zero
// allocations; larger forms make one exact-size allocation.

// HASH_STACK_LIMIT is the largest encoded transaction hashed without allocating.
@(private)
HASH_STACK_LIMIT :: 512

@(private, require_results)
hash_unsigned_layout :: proc(t: ^Tx, layout: ^Encode_Layout, allocator := context.allocator) -> (types.Hash, Error) {
	if layout.total <= HASH_STACK_LIMIT {
		buf: [HASH_STACK_LIMIT]u8 = ---
		out := buf[:layout.total]
		if err := write_unsigned_tx(out, t, layout); err != .None {
			return {}, err
		}
		return types.keccak256(out), .None
	}
	out, oerr := make([]u8, layout.total, allocator)
	if oerr != nil {
		return {}, .Alloc_Failed
	}
	defer delete(out, allocator)
	if err := write_unsigned_tx(out, t, layout); err != .None {
		return {}, err
	}
	return types.keccak256(out), .None
}

@(private, require_results)
hash_signed_layout :: proc(stx: ^Signed_Tx, layout: ^Encode_Layout, allocator := context.allocator) -> (types.Hash, Error) {
	if layout.total <= HASH_STACK_LIMIT {
		buf: [HASH_STACK_LIMIT]u8 = ---
		out := buf[:layout.total]
		if err := write_signed_tx(out, stx, layout); err != .None {
			return {}, err
		}
		return types.keccak256(out), .None
	}
	out, oerr := make([]u8, layout.total, allocator)
	if oerr != nil {
		return {}, .Alloc_Failed
	}
	defer delete(out, allocator)
	if err := write_signed_tx(out, stx, layout); err != .None {
		return {}, err
	}
	return types.keccak256(out), .None
}

// tx_signing_hash is keccak256(tx_encode_unsigned(t)).
@(require_results)
tx_signing_hash :: proc(t: Tx, allocator := context.allocator) -> (types.Hash, Error) {
	tt := t
	layout, lerr := unsigned_tx_layout(&tt)
	if lerr != .None {
		return {}, lerr
	}
	return hash_unsigned_layout(&tt, &layout, allocator)
}

// signed_tx_hash is the canonical transaction hash:
// keccak256(signed_tx_encode(stx)).
@(require_results)
signed_tx_hash :: proc(stx: Signed_Tx, allocator := context.allocator) -> (types.Hash, Error) {
	ss := stx
	layout, lerr := signed_tx_layout(&ss)
	if lerr != .None {
		return {}, lerr
	}
	return hash_signed_layout(&ss, &layout, allocator)
}
