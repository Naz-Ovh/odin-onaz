package tx

import types "onaz:chain/evm/types"

// Access-list and EIP-7702 authorization-list decoders shared by the typed
// transaction decoders. Allocations are exact final slices (small lists
// stage on the stack first), and every partial allocation is released on
// error paths.

@(private)
destroy_access_items_dyn :: proc(items: [dynamic]Access_List_Item, allocator := context.allocator) {
	for item in items {
		delete(item.storage_keys, allocator)
	}
	delete(items)
}

@(private, require_results)
make_slice_keys :: proc(keys: [dynamic]types.Hash, allocator := context.allocator) -> ([]types.Hash, Error) {
	if len(keys) == 0 {
		return nil, .None
	}
	out, oerr := make([]types.Hash, len(keys), allocator)
	if oerr != nil {
		return nil, .Alloc_Failed
	}
	copy(out, keys[:])
	return out, .None
}

@(private, require_results)
decode_access_list :: proc(d: ^Tx_Cursor, allocator := context.allocator) -> ([]Access_List_Item, Error) {
	list_payload, lerr := dec_list(d)
	if lerr != .None {
		return nil, lerr
	}
	if len(list_payload) == 0 {
		return nil, .None
	}
	items: [dynamic]Access_List_Item
	items.allocator = allocator
	list_cur := Tx_Cursor{data = list_payload}
	for list_cur.pos < len(list_cur.data) {
		item_payload, ierr := dec_list(&list_cur)
		if ierr != .None {
			destroy_access_items_dyn(items, allocator)
			return nil, ierr
		}
		item_cur := Tx_Cursor{data = item_payload}
		addr_bytes, aerr := dec_string(&item_cur)
		if aerr != .None {
			destroy_access_items_dyn(items, allocator)
			return nil, aerr
		}
		if len(addr_bytes) != 20 {
			destroy_access_items_dyn(items, allocator)
			return nil, .Invalid_Address
		}
		addr: types.Address
		copy20_from_payload(&addr, addr_bytes)
		keys_payload, kerr := dec_list(&item_cur)
		if kerr != .None {
			destroy_access_items_dyn(items, allocator)
			return nil, kerr
		}
		keys: [dynamic]types.Hash
		keys.allocator = allocator
		keys_cur := Tx_Cursor{data = keys_payload}
		key_failed := false
		key_err: Error = .None
		for keys_cur.pos < len(keys_cur.data) {
			kb, kberr := dec_string(&keys_cur)
			if kberr != .None {
				key_failed = true
				key_err = kberr
				break
			}
			if len(kb) != 32 {
				key_failed = true
				key_err = .Invalid_Rlp
				break
			}
			key: types.Hash
			copy32_from_payload(&key, kb)
			if _, aerr2 := append(&keys, key); aerr2 != nil {
				key_failed = true
				key_err = .Alloc_Failed
				break
			}
		}
		if key_failed {
			delete(keys)
			destroy_access_items_dyn(items, allocator)
			return nil, key_err
		}
		if item_cur.pos != len(item_cur.data) {
			delete(keys)
			destroy_access_items_dyn(items, allocator)
			return nil, .Invalid_Rlp
		}
		owned_keys, kalloc := make_slice_keys(keys, allocator)
		if kalloc != .None {
			delete(keys)
			destroy_access_items_dyn(items, allocator)
			return nil, kalloc
		}
		delete(keys)
		if _, aerr3 := append(&items, Access_List_Item{address = addr, storage_keys = owned_keys}); aerr3 != nil {
			delete(owned_keys, allocator)
			destroy_access_items_dyn(items, allocator)
			return nil, .Alloc_Failed
		}
	}
	if len(items) == 0 {
		delete(items)
		return nil, .None
	}
	out, oerr := make([]Access_List_Item, len(items), allocator)
	if oerr != nil {
		destroy_access_items_dyn(items, allocator)
		return nil, .Alloc_Failed
	}
	copy(out, items[:])
	delete(items)
	return out, .None
}

@(private, require_results)
decode_access_list_fast :: #force_inline proc(d: ^Tx_Cursor, allocator := context.allocator) -> ([]Access_List_Item, Error) {
	if d.pos < len(d.data) && d.data[d.pos] == 0xc0 {
		d.pos += 1
		return nil, .None
	}
	return decode_access_list(d, allocator)
}

@(private, require_results)
decode_authorization_list :: proc(d: ^Tx_Cursor, allocator := context.allocator) -> ([]Signed_Authorization, Error) {
	list_payload, lerr := dec_list(d)
	if lerr != .None {
		return nil, lerr
	}
	if len(list_payload) == 0 {
		return nil, .Invalid_Auth_List
	}
	// Common lists fit in stack staging, so only the final exact result is
	// allocated; larger lists promote to the dynamic fallback.
	STAGE :: 4
	stack_items: [STAGE]Signed_Authorization
	dyn_items: [dynamic]Signed_Authorization
	dyn_items.allocator = allocator
	staged := 0
	count := 0
	list_cur := Tx_Cursor{data = list_payload}
	for list_cur.pos < len(list_cur.data) {
		item_payload, ierr := dec_list(&list_cur)
		if ierr != .None {
			delete(dyn_items)
			return nil, ierr
		}
		item_cur := Tx_Cursor{data = item_payload}
		chain_id, cerr := dec_u256_field(&item_cur)
		if cerr != .None {
			delete(dyn_items)
			return nil, cerr
		}
		addr_bytes, aerr := dec_string(&item_cur)
		if aerr != .None {
			delete(dyn_items)
			return nil, aerr
		}
		if len(addr_bytes) != 20 {
			delete(dyn_items)
			return nil, .Invalid_Address
		}
		addr: types.Address
		copy20_from_payload(&addr, addr_bytes)
		nonce, nerr := dec_u64_field(&item_cur)
		if nerr != .None {
			delete(dyn_items)
			return nil, nerr
		}
		sig, serr := dec_signature_tail(&item_cur)
		if serr != .None {
			delete(dyn_items)
			return nil, serr
		}
		if item_cur.pos != len(item_cur.data) {
			delete(dyn_items)
			return nil, .Invalid_Rlp
		}
		auth := Authorization{chain_id = chain_id, address = addr, nonce = nonce}
		item := Signed_Authorization{auth = auth, signature = sig}
		if count < STAGE {
			stack_items[staged] = item
			staged += 1
		} else {
			if count == STAGE {
				for j in 0 ..< STAGE {
					if _, aerr2 := append(&dyn_items, stack_items[j]); aerr2 != nil {
						delete(dyn_items)
						return nil, .Alloc_Failed
					}
				}
			}
			if _, aerr3 := append(&dyn_items, item); aerr3 != nil {
				delete(dyn_items)
				return nil, .Alloc_Failed
			}
		}
		count += 1
	}
	if count == 0 {
		delete(dyn_items)
		return nil, .Invalid_Auth_List
	}
	if count <= STAGE {
		out, oerr := make([]Signed_Authorization, count, allocator)
		if oerr != nil {
			return nil, .Alloc_Failed
		}
		copy(out, stack_items[:count])
		return out, .None
	}
	out, oerr := make([]Signed_Authorization, len(dyn_items), allocator)
	if oerr != nil {
		delete(dyn_items)
		return nil, .Alloc_Failed
	}
	copy(out, dyn_items[:])
	delete(dyn_items)
	return out, .None
}
