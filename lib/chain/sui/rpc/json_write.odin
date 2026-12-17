package sui_rpc

import "core:encoding/base64"
import "core:strconv"
import "core:strings"
import sui "onaz:chain/sui/core"
import "onaz:net/jsonrpc"

write_json_string :: jsonrpc.write_json_string
write_param_sep :: jsonrpc.write_param_sep
write_object_key :: jsonrpc.write_object_key
request_begin :: jsonrpc.request_begin
request_end :: jsonrpc.request_end
batch_begin :: jsonrpc.batch_begin
batch_end :: jsonrpc.batch_end
param_raw :: jsonrpc.param_raw
param_null :: jsonrpc.param_null
param_bool :: jsonrpc.param_bool
param_string :: jsonrpc.param_string
param_int :: jsonrpc.param_int
param_uint :: jsonrpc.param_uint
param_array_begin :: jsonrpc.param_array_begin
param_array_end :: jsonrpc.param_array_end
param_object_begin :: jsonrpc.param_object_begin
param_object_end :: jsonrpc.param_object_end

// param_address writes a Sui address as a quoted full 0x + 64 hex string.
param_address :: proc(b: ^strings.Builder, addr: sui.Address) {
	buf: [66]u8
	s := sui.address_to_hex_buf(addr, &buf)
	param_string(b, s)
}

// param_address_array writes a JSON array of Sui addresses.
param_address_array :: proc(b: ^strings.Builder, ids: []sui.Address) {
	write_param_sep(b)
	strings.write_byte(b, '[')
	for id, idx in ids {
		if idx > 0 {
			strings.write_byte(b, ',')
		}
		param_address(b, id)
	}
	strings.write_byte(b, ']')
}

// param_digest writes a Base58 digest as a JSON string. The digest is not
// parsed here; callers may validate it with parse_object_digest.
param_digest :: proc(b: ^strings.Builder, digest: string) {
	param_string(b, digest)
}

// param_string_array writes a JSON array of strings.
param_string_array :: proc(b: ^strings.Builder, values: []string) {
	write_param_sep(b)
	strings.write_byte(b, '[')
	for value, idx in values {
		if idx > 0 {
			strings.write_byte(b, ',')
		}
		param_string(b, value)
	}
	strings.write_byte(b, ']')
}

// param_u64_string writes a u64 as a quoted decimal string, matching Sui's
// BigInt<u64> JSON encoding.
param_u64_string :: proc(b: ^strings.Builder, value: u64) {
	write_param_sep(b)
	buf: [24]u8
	s, _ := strconv.write_uint(buf[:], value, 10)
	strings.write_byte(b, '"')
	strings.write_string(b, s)
	strings.write_byte(b, '"')
}

// param_base64_bytes writes data as a quoted standard padded Base64 string.
// Temporary encoding memory uses allocator (default temp allocator).
param_base64_bytes :: proc(
	b: ^strings.Builder,
	data: []u8,
	allocator := context.temp_allocator,
) {
	encoded, err := base64.encode(data, base64.ENC_TABLE, allocator)
	if err != nil {
		param_null(b)
		return
	}
	defer delete(encoded, allocator)
	param_string(b, encoded)
}

// param_object_options writes a sui_getObject options object. Unset Maybe
// fields are omitted; an all-nil value writes {}.
param_object_options :: proc(b: ^strings.Builder, options: Object_Data_Options) {
	write_param_sep(b)
	strings.write_byte(b, '{')
	if v, ok := options.show_bcs.?; ok {
		write_object_key(b, "showBcs")
		param_bool(b, v)
	}
	if v, ok := options.show_content.?; ok {
		write_object_key(b, "showContent")
		param_bool(b, v)
	}
	if v, ok := options.show_display.?; ok {
		write_object_key(b, "showDisplay")
		param_bool(b, v)
	}
	if v, ok := options.show_owner.?; ok {
		write_object_key(b, "showOwner")
		param_bool(b, v)
	}
	if v, ok := options.show_previous_transaction.?; ok {
		write_object_key(b, "showPreviousTransaction")
		param_bool(b, v)
	}
	if v, ok := options.show_storage_rebate.?; ok {
		write_object_key(b, "showStorageRebate")
		param_bool(b, v)
	}
	if v, ok := options.show_type.?; ok {
		write_object_key(b, "showType")
		param_bool(b, v)
	}
	strings.write_byte(b, '}')
}

// param_transaction_options writes a TransactionBlockResponseOptions object.
// Unset Maybe fields are omitted; an all-nil value writes {}.
param_transaction_options :: proc(b: ^strings.Builder, options: Transaction_Options) {
	write_param_sep(b)
	strings.write_byte(b, '{')
	if v, ok := options.show_balance_changes.?; ok {
		write_object_key(b, "showBalanceChanges")
		param_bool(b, v)
	}
	if v, ok := options.show_effects.?; ok {
		write_object_key(b, "showEffects")
		param_bool(b, v)
	}
	if v, ok := options.show_events.?; ok {
		write_object_key(b, "showEvents")
		param_bool(b, v)
	}
	if v, ok := options.show_input.?; ok {
		write_object_key(b, "showInput")
		param_bool(b, v)
	}
	if v, ok := options.show_object_changes.?; ok {
		write_object_key(b, "showObjectChanges")
		param_bool(b, v)
	}
	if v, ok := options.show_raw_effects.?; ok {
		write_object_key(b, "showRawEffects")
		param_bool(b, v)
	}
	if v, ok := options.show_raw_input.?; ok {
		write_object_key(b, "showRawInput")
		param_bool(b, v)
	}
	strings.write_byte(b, '}')
}

// param_event_id writes an EventID cursor object. eventSeq is a quoted u64
// decimal string.
param_event_id :: proc(b: ^strings.Builder, id: Event_Id) {
	write_param_sep(b)
	strings.write_byte(b, '{')
	write_object_key(b, "txDigest")
	param_string(b, id.tx_digest)
	write_object_key(b, "eventSeq")
	param_u64_string(b, id.event_seq)
	strings.write_byte(b, '}')
}

request_type_string :: proc(kind: Request_Type) -> string {
	switch kind {
	case .Wait_For_Effects_Cert:
		return "WaitForEffectsCert"
	case .Wait_For_Local_Execution:
		return "WaitForLocalExecution"
	}
	return "WaitForLocalExecution"
}

// param_request_type writes an ExecuteTransactionRequestType enum string.
param_request_type :: proc(b: ^strings.Builder, kind: Request_Type) {
	param_string(b, request_type_string(kind))
}

@(private)
write_module_pair :: proc(b: ^strings.Builder, package_id: sui.Address, module: string) {
	write_param_sep(b)
	strings.write_byte(b, '{')
	write_object_key(b, "package")
	param_address(b, package_id)
	write_object_key(b, "module")
	param_string(b, module)
	strings.write_byte(b, '}')
}

// param_event_filter writes a Sui EventFilter object.
param_event_filter :: proc(b: ^strings.Builder, filter: Event_Filter) {
	write_param_sep(b)
	strings.write_byte(b, '{')
	switch f in filter {
	case Event_Filter_All:
		write_object_key(b, "All")
		strings.write_string(b, "[]")
	case Event_Filter_Sender:
		write_object_key(b, "Sender")
		param_address(b, f.sender)
	case Event_Filter_Transaction:
		write_object_key(b, "Transaction")
		param_string(b, f.digest)
	case Event_Filter_Move_Module:
		write_object_key(b, "MoveModule")
		write_module_pair(b, f.package_id, f.module)
	case Event_Filter_Move_Event_Type:
		write_object_key(b, "MoveEventType")
		param_string(b, f.event_type)
	case Event_Filter_Move_Event_Module:
		write_object_key(b, "MoveEventModule")
		write_module_pair(b, f.package_id, f.module)
	}
	strings.write_byte(b, '}')
}
