// Solana legacy and v0 message types and ownership helpers.
package solana_core

import "core:mem"

// Message_Header describes how static account keys are split into signer,
// writable and readonly regions.
Message_Header :: struct {
	num_required_signatures:       u8,
	num_readonly_signed_accounts:  u8,
	num_readonly_unsigned_accounts: u8,
}

// Compiled_Instruction is one instruction with account indexes instead of
// public keys.
Compiled_Instruction :: struct {
	program_id_index: u8,
	accounts:         []u8,
	data:             []u8,
}

// Address_Table_Lookup identifies one address lookup table and the indexes
// loaded from it as writable and readonly accounts.
Address_Table_Lookup :: struct {
	account_key:      Pubkey,
	writable_indexes: []u8,
	readonly_indexes: []u8,
}

// Message is a legacy Solana transaction message.
Message :: struct {
	header:           Message_Header,
	account_keys:     []Pubkey,
	recent_blockhash: Hash,
	instructions:     []Compiled_Instruction,
}

// Message_V0 is a version 0 transaction message with address lookup tables.
// Serialized form starts with the 0x80 version prefix byte.
Message_V0 :: struct {
	header:                 Message_Header,
	account_keys:           []Pubkey,
	recent_blockhash:       Hash,
	instructions:           []Compiled_Instruction,
	address_table_lookups:  []Address_Table_Lookup,
}

// Versioned_Message is either a legacy or v0 message.
Versioned_Message :: union {
	Message,
	Message_V0,
}

// Address_Lookup_Table is the input to v0 compilation: the table account key
// and its on-chain address list.
Address_Lookup_Table :: struct {
	key:       Pubkey,
	addresses: []Pubkey,
}

@(private = "package")
destroy_compiled_instructions :: proc(instructions: []Compiled_Instruction, allocator: mem.Allocator) {
	for ci in instructions {
		delete(ci.accounts, allocator)
		delete(ci.data, allocator)
	}
	delete(instructions, allocator)
}

@(private = "package")
destroy_lookups :: proc(lookups: []Address_Table_Lookup, allocator: mem.Allocator) {
	for lookup in lookups {
		delete(lookup.writable_indexes, allocator)
		delete(lookup.readonly_indexes, allocator)
	}
	delete(lookups, allocator)
}

@(private = "package")
destroy_lookups_dyn :: proc(lookups: [dynamic]Address_Table_Lookup, allocator: mem.Allocator) {
	for lookup in lookups {
		delete(lookup.writable_indexes, allocator)
		delete(lookup.readonly_indexes, allocator)
	}
	delete(lookups)
}

// message_destroy_legacy releases every slice owned by msg and zeroes it.
// Safe on nil and zero values.
message_destroy_legacy :: proc(msg: ^Message, allocator := context.allocator) {
	if msg == nil {
		return
	}
	delete(msg.account_keys, allocator)
	destroy_compiled_instructions(msg.instructions, allocator)
	msg^ = {}
}

// message_v0_destroy releases every slice owned by msg and zeroes it.
// Safe on nil and zero values.
message_v0_destroy :: proc(msg: ^Message_V0, allocator := context.allocator) {
	if msg == nil {
		return
	}
	delete(msg.account_keys, allocator)
	destroy_compiled_instructions(msg.instructions, allocator)
	destroy_lookups(msg.address_table_lookups, allocator)
	msg^ = {}
}

// versioned_message_destroy destroys whichever message variant is active.
versioned_message_destroy :: proc(msg: ^Versioned_Message, allocator := context.allocator) {
	if msg == nil {
		return
	}
	switch &v in msg^ {
	case Message:
		message_destroy_legacy(&v, allocator)
	case Message_V0:
		message_v0_destroy(&v, allocator)
	}
	msg^ = Message{}
}

// message_destroy dispatches on Message, Message_V0 or Versioned_Message.
message_destroy :: proc{
	message_destroy_legacy,
	message_v0_destroy,
	versioned_message_destroy,
}

@(private = "package", require_results)
versioned_message_header :: proc(msg: Versioned_Message) -> Message_Header {
	switch v in msg {
	case Message:
		return v.header
	case Message_V0:
		return v.header
	}
	return {}
}

@(private = "package", require_results)
versioned_message_account_keys :: proc(msg: Versioned_Message) -> []Pubkey {
	switch v in msg {
	case Message:
		return v.account_keys
	case Message_V0:
		return v.account_keys
	}
	return nil
}
