// Message compilation: account key ordering, instruction index compilation
// and v0 address lookup table extraction.
//
// Key ordering and v0 lookup extraction follow solana-program's CompiledKeys:
// keys are sorted by Pubkey bytes (BTreeMap order) within each group; the fee
// payer is first; groups are writable signers, readonly signers, writable
// non-signers and readonly non-signers. Invoked program ids are never moved
// into lookup tables.
package solana_core

import "core:mem"

@(private = "package")
Key_Meta :: struct {
	key:         Pubkey,
	is_signer:   bool,
	is_writable: bool,
	is_invoked:  bool,
	removed:     bool,
}

@(private = "package")
Compiled_Keys :: struct {
	payer:   Maybe(Pubkey),
	entries: [dynamic]Key_Meta,
}

@(private = "package", require_results)
compiled_keys_entry :: proc(ck: ^Compiled_Keys, key: Pubkey) -> (idx: int, err: Error) {
	for entry, i in ck.entries {
		if entry.key == key {
			return i, .None
		}
	}
	idx = len(ck.entries)
	_, aerr := append(&ck.entries, Key_Meta{key = key})
	if aerr != nil {
		return 0, .Alloc_Failed
	}
	return idx, .None
}

@(private = "package", require_results)
compiled_keys_compile :: proc(
	instructions: []Instruction,
	payer: Pubkey,
	allocator: mem.Allocator,
) -> (Compiled_Keys, Error) {
	ck := Compiled_Keys{}
	entries, aerr := make([dynamic]Key_Meta, 0, 8, allocator)
	if aerr != nil {
		return {}, .Alloc_Failed
	}
	ck.entries = entries
	ok := false
	defer {
		if !ok {
			delete(ck.entries)
		}
	}
	for ix in instructions {
		pid_idx, pid_err := compiled_keys_entry(&ck, ix.program_id)
		if pid_err != .None {
			return {}, pid_err
		}
		ck.entries[pid_idx].is_invoked = true
		for account in ix.accounts {
			idx, err := compiled_keys_entry(&ck, account.pubkey)
			if err != .None {
				return {}, err
			}
			ck.entries[idx].is_signer = ck.entries[idx].is_signer || account.is_signer
			ck.entries[idx].is_writable = ck.entries[idx].is_writable || account.is_writable
		}
	}
	ck.payer = payer
	pay_idx, pay_err := compiled_keys_entry(&ck, payer)
	if pay_err != .None {
		return {}, pay_err
	}
	ck.entries[pay_idx].is_signer = true
	ck.entries[pay_idx].is_writable = true
	ok = true
	return ck, .None
}

@(private = "package")
sort_key_entries :: proc(entries: []Key_Meta) {
	for i in 1 ..< len(entries) {
		cur := entries[i]
		j := i
		for j > 0 && pubkey_less(cur.key, entries[j - 1].key) {
			entries[j] = entries[j - 1]
			j -= 1
		}
		entries[j] = cur
	}
}

@(private = "package", require_results)
entry_skipped :: proc(
	entry: Key_Meta,
	skip_removed: bool,
	has_payer: bool,
	payer: Pubkey,
) -> bool {
	if skip_removed && entry.removed {
		return true
	}
	if has_payer && entry.key == payer {
		return true
	}
	return false
}

@(private = "package")
fill_message_keys :: proc(
	entries: []Key_Meta,
	keys: []Pubkey,
	payer: Pubkey,
	has_payer: bool,
	skip_removed: bool,
) {
	pos := 0
	if has_payer {
		keys[pos] = payer
		pos += 1
	}
	for entry in entries {
		if entry_skipped(entry, skip_removed, has_payer, payer) {
			continue
		}
		if entry.is_signer && entry.is_writable {
			keys[pos] = entry.key
			pos += 1
		}
	}
	for entry in entries {
		if entry_skipped(entry, skip_removed, has_payer, payer) {
			continue
		}
		if entry.is_signer && !entry.is_writable {
			keys[pos] = entry.key
			pos += 1
		}
	}
	for entry in entries {
		if entry_skipped(entry, skip_removed, has_payer, payer) {
			continue
		}
		if !entry.is_signer && entry.is_writable {
			keys[pos] = entry.key
			pos += 1
		}
	}
	for entry in entries {
		if entry_skipped(entry, skip_removed, has_payer, payer) {
			continue
		}
		if !entry.is_signer && !entry.is_writable {
			keys[pos] = entry.key
			pos += 1
		}
	}
}

@(private = "package", require_results)
build_message_keys :: proc(
	ck: ^Compiled_Keys,
	skip_removed: bool,
	allocator: mem.Allocator,
) -> (Message_Header, []Pubkey, Error) {
	payer, has_payer := ck.payer.?
	writable_signers := 0
	readonly_signers := 0
	writable_non_signers := 0
	readonly_non_signers := 0
	for entry in ck.entries {
		if entry_skipped(entry, skip_removed, has_payer, payer) {
			continue
		}
		if entry.is_signer {
			if entry.is_writable {
				writable_signers += 1
			} else {
				readonly_signers += 1
			}
		} else if entry.is_writable {
			writable_non_signers += 1
		} else {
			readonly_non_signers += 1
		}
	}
	if has_payer {
		writable_signers += 1
	}
	signers_len := writable_signers + readonly_signers
	total := signers_len + writable_non_signers + readonly_non_signers
	if signers_len > 255 || readonly_non_signers > 255 || total > MAX_ACCOUNT_KEYS {
		return {}, nil, .Account_Index_Overflow
	}
	header := Message_Header{
		num_required_signatures = u8(signers_len),
		num_readonly_signed_accounts = u8(readonly_signers),
		num_readonly_unsigned_accounts = u8(readonly_non_signers),
	}
	keys: []Pubkey
	if total > 0 {
		var_keys, aerr := make([]Pubkey, total, allocator)
		if aerr != nil {
			return {}, nil, .Alloc_Failed
		}
		keys = var_keys
	}
	fill_message_keys(ck.entries[:], keys, payer, has_payer, skip_removed)
	return header, keys, .None
}

@(private = "package")
Account_Resolver :: struct {
	static_keys:     []Pubkey,
	loaded_writable: []Pubkey,
	loaded_readonly: []Pubkey,
}

@(private = "package", require_results)
resolver_find_account :: proc(res: Account_Resolver, key: Pubkey) -> (u8, bool) {
	for k, i in res.static_keys {
		if k == key {
			if i >= MAX_ACCOUNT_KEYS {
				return 0, false
			}
			return u8(i), true
		}
	}
	base := len(res.static_keys)
	for k, i in res.loaded_writable {
		if k == key {
			idx := base + i
			if idx >= MAX_ACCOUNT_KEYS {
				return 0, false
			}
			return u8(idx), true
		}
	}
	base += len(res.loaded_writable)
	for k, i in res.loaded_readonly {
		if k == key {
			idx := base + i
			if idx >= MAX_ACCOUNT_KEYS {
				return 0, false
			}
			return u8(idx), true
		}
	}
	return 0, false
}

@(private = "package", require_results)
resolver_find_program :: proc(res: Account_Resolver, key: Pubkey) -> (u8, bool) {
	for k, i in res.static_keys {
		if k == key {
			if i >= MAX_ACCOUNT_KEYS {
				return 0, false
			}
			return u8(i), true
		}
	}
	return 0, false
}

@(private = "package", require_results)
compile_instruction_list :: proc(
	instructions: []Instruction,
	res: Account_Resolver,
	allocator: mem.Allocator,
) -> ([]Compiled_Instruction, Error) {
	if len(instructions) == 0 {
		return nil, .None
	}
	out, aerr := make([]Compiled_Instruction, len(instructions), allocator)
	if aerr != nil {
		return nil, .Alloc_Failed
	}
	for &ci in out {
		ci = {}
	}
	for ix, i in instructions {
		pid, ok := resolver_find_program(res, ix.program_id)
		if !ok {
			destroy_compiled_instructions(out, allocator)
			return nil, .Invalid_Instruction
		}
		out[i].program_id_index = pid
		if len(ix.accounts) > 0 {
			accounts, aerr2 := make([]u8, len(ix.accounts), allocator)
			if aerr2 != nil {
				destroy_compiled_instructions(out, allocator)
				return nil, .Alloc_Failed
			}
			out[i].accounts = accounts
			for account, j in ix.accounts {
				ai, found := resolver_find_account(res, account.pubkey)
				if !found {
					destroy_compiled_instructions(out, allocator)
					return nil, .Invalid_Instruction
				}
				accounts[j] = ai
			}
		}
		if len(ix.data) > 0 {
			data, derr := make([]u8, len(ix.data), allocator)
			if derr != nil {
				destroy_compiled_instructions(out, allocator)
				return nil, .Alloc_Failed
			}
			copy(data, ix.data)
			out[i].data = data
		}
	}
	return out, .None
}

// message_compile compiles legacy instructions into a legacy Message owned by
// allocator. The payer is always the first account key and a writable signer.
@(require_results)
message_compile :: proc(
	instructions: []Instruction,
	payer: Pubkey,
	recent_blockhash: Hash,
	allocator := context.allocator,
) -> (Message, Error) {
	ck, ck_err := compiled_keys_compile(instructions, payer, allocator)
	if ck_err != .None {
		return {}, ck_err
	}
	defer delete(ck.entries)
	sort_key_entries(ck.entries[:])
	header, keys, kerr := build_message_keys(&ck, false, allocator)
	if kerr != .None {
		return {}, kerr
	}
	res := Account_Resolver{static_keys = keys}
	compiled, cerr := compile_instruction_list(instructions, res, allocator)
	if cerr != .None {
		delete(keys, allocator)
		return {}, cerr
	}
	return Message{
		header = header,
		account_keys = keys,
		recent_blockhash = recent_blockhash,
		instructions = compiled,
	}, .None
}

@(private = "package", require_results)
find_address_index :: proc(addresses: []Pubkey, key: Pubkey) -> (int, bool) {
	for address, i in addresses {
		if address == key {
			return i, true
		}
	}
	return 0, false
}

@(private = "package", require_results)
extract_lookup_table :: proc(
	ck: ^Compiled_Keys,
	table: Address_Lookup_Table,
	loaded_writable: ^[MAX_ACCOUNT_KEYS]Pubkey,
	loaded_writable_count: ^int,
	loaded_readonly: ^[MAX_ACCOUNT_KEYS]Pubkey,
	loaded_readonly_count: ^int,
	allocator: mem.Allocator,
) -> (Address_Table_Lookup, bool, Error) {
	writable_indexes: [MAX_ACCOUNT_KEYS]u8
	readonly_indexes: [MAX_ACCOUNT_KEYS]u8
	writable_count := 0
	readonly_count := 0
	for &entry in ck.entries {
		if entry.removed || entry.is_signer || entry.is_invoked || !entry.is_writable {
			continue
		}
		idx, found := find_address_index(table.addresses, entry.key)
		if !found {
			continue
		}
		if idx > 255 {
			return {}, false, .Lookup_Index_Overflow
		}
		if writable_count >= MAX_ACCOUNT_KEYS || loaded_writable_count^ >= MAX_ACCOUNT_KEYS {
			return {}, false, .Account_Index_Overflow
		}
		writable_indexes[writable_count] = u8(idx)
		writable_count += 1
		loaded_writable[loaded_writable_count^] = entry.key
		loaded_writable_count^ += 1
		entry.removed = true
	}
	for &entry in ck.entries {
		if entry.removed || entry.is_signer || entry.is_invoked || entry.is_writable {
			continue
		}
		idx, found := find_address_index(table.addresses, entry.key)
		if !found {
			continue
		}
		if idx > 255 {
			return {}, false, .Lookup_Index_Overflow
		}
		if readonly_count >= MAX_ACCOUNT_KEYS || loaded_readonly_count^ >= MAX_ACCOUNT_KEYS {
			return {}, false, .Account_Index_Overflow
		}
		readonly_indexes[readonly_count] = u8(idx)
		readonly_count += 1
		loaded_readonly[loaded_readonly_count^] = entry.key
		loaded_readonly_count^ += 1
		entry.removed = true
	}
	if writable_count == 0 && readonly_count == 0 {
		return {}, false, .None
	}
	lookup := Address_Table_Lookup{account_key = table.key}
	if writable_count > 0 {
		arr, aerr := make([]u8, writable_count, allocator)
		if aerr != nil {
			return {}, false, .Alloc_Failed
		}
		copy(arr, writable_indexes[:writable_count])
		lookup.writable_indexes = arr
	}
	if readonly_count > 0 {
		arr, rerr := make([]u8, readonly_count, allocator)
		if rerr != nil {
			delete(lookup.writable_indexes, allocator)
			return {}, false, .Alloc_Failed
		}
		copy(arr, readonly_indexes[:readonly_count])
		lookup.readonly_indexes = arr
	}
	return lookup, true, .None
}

// message_compile_v0 compiles instructions into a v0 Message, moving eligible
// non-signer, non-invoked accounts into the supplied address lookup tables
// (first match wins, lowest index in each table). Returned slices are owned by
// allocator.
@(require_results)
message_compile_v0 :: proc(
	instructions: []Instruction,
	payer: Pubkey,
	recent_blockhash: Hash,
	lookup_tables: []Address_Lookup_Table,
	allocator := context.allocator,
) -> (Message_V0, Error) {
	ck, ck_err := compiled_keys_compile(instructions, payer, allocator)
	if ck_err != .None {
		return {}, ck_err
	}
	defer delete(ck.entries)
	sort_key_entries(ck.entries[:])
	lookups_dyn, aerr := make([dynamic]Address_Table_Lookup, 0, len(lookup_tables), allocator)
	if aerr != nil {
		return {}, .Alloc_Failed
	}
	loaded_writable: [MAX_ACCOUNT_KEYS]Pubkey
	loaded_readonly: [MAX_ACCOUNT_KEYS]Pubkey
	loaded_writable_count := 0
	loaded_readonly_count := 0
	for table in lookup_tables {
		lookup, found, lerr := extract_lookup_table(
			&ck, table,
			&loaded_writable, &loaded_writable_count,
			&loaded_readonly, &loaded_readonly_count,
			allocator,
		)
		if lerr != .None {
			destroy_lookups_dyn(lookups_dyn, allocator)
			return {}, lerr
		}
		if !found {
			continue
		}
		if _, append_err := append(&lookups_dyn, lookup); append_err != nil {
			delete(lookup.writable_indexes, allocator)
			delete(lookup.readonly_indexes, allocator)
			destroy_lookups_dyn(lookups_dyn, allocator)
			return {}, .Alloc_Failed
		}
	}
	header, keys, kerr := build_message_keys(&ck, true, allocator)
	if kerr != .None {
		destroy_lookups_dyn(lookups_dyn, allocator)
		return {}, kerr
	}
	if len(keys) + loaded_writable_count + loaded_readonly_count > MAX_ACCOUNT_KEYS {
		delete(keys, allocator)
		destroy_lookups_dyn(lookups_dyn, allocator)
		return {}, .Account_Index_Overflow
	}
	lookups: []Address_Table_Lookup
	if len(lookups_dyn) > 0 {
		lookups_arr, laerr := make([]Address_Table_Lookup, len(lookups_dyn), allocator)
		if laerr != nil {
			delete(keys, allocator)
			destroy_lookups_dyn(lookups_dyn, allocator)
			return {}, .Alloc_Failed
		}
		copy(lookups_arr, lookups_dyn[:])
		lookups = lookups_arr
	}
	delete(lookups_dyn)
	res := Account_Resolver{
		static_keys = keys,
		loaded_writable = loaded_writable[:loaded_writable_count],
		loaded_readonly = loaded_readonly[:loaded_readonly_count],
	}
	compiled, cerr := compile_instruction_list(instructions, res, allocator)
	if cerr != .None {
		destroy_lookups(lookups, allocator)
		delete(keys, allocator)
		return {}, cerr
	}
	return Message_V0{
		header = header,
		account_keys = keys,
		recent_blockhash = recent_blockhash,
		instructions = compiled,
		address_table_lookups = lookups,
	}, .None
}
