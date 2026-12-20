package abi

import types "onaz:chain/evm/types"

// Pure-Odin Solidity ABI codec: type parsing and canonicalisation,
// standard (head/tail) encoding and strict decoding, abi.encodePacked,
// function selectors and event topics, event-log and revert decoding,
// and Solidity JSON ABI parsing. The package has no C dependencies and
// imports only core: packages plus the sibling onaz:chain/evm/types
// package (for U256/I256/Address/Hash and keccak256).
//
// Ownership: values returned by decode_params, decode_event_log and
// parse_json_abi are owned by the caller and must be released with
// values_destroy, contract_abi_destroy or decoded_revert_destroy using
// the same allocator that produced them. Types returned by parse_type
// own their nested allocations and are released with type_destroy
// (which frees the contents reachable through the value passed by
// pointer, but not the top-level slot itself). Never delete an encoder's
// _buf result: it borrows dst. Release allocated encodings with
// delete(result, allocator). Destroy procs assume
// allocator-owned memory: never pass string/bytes literals or slices
// backed by caller/stack storage to a destroy proc.

MAX_DEPTH :: 32

WORD_BYTES :: 32

Error :: enum {
	None,
	Invalid_Type,
	Invalid_Signature,
	Type_Mismatch,
	Out_Of_Range,
	Selector_Mismatch,
	Input_Too_Short,
	Invalid_Offset,
	Invalid_Padding,
	Invalid_Bool,
	Invalid_Length,
	Invalid_Json,
	Topic_Count_Mismatch,
	Max_Depth_Exceeded,
	Alloc_Failed,
	Buffer_Too_Small,
}

Type_Uint :: struct {
	bits: u16,
}

Type_Int :: struct {
	bits: u16,
}

Type_Address :: struct {}

Type_Bool :: struct {}

Type_Fixed_Bytes :: struct {
	len: u8,
}

Type_Bytes :: struct {}

Type_String :: struct {}

Type_Fixed_Array :: struct {
	elem: ^Abi_Type,
	len:  int,
}

Type_Array :: struct {
	elem: ^Abi_Type,
}

Type_Tuple :: struct {
	components: []Abi_Param,
}

Abi_Type :: union {
	Type_Uint,
	Type_Int,
	Type_Address,
	Type_Bool,
	Type_Fixed_Bytes,
	Type_Bytes,
	Type_String,
	Type_Fixed_Array,
	Type_Array,
	Type_Tuple,
}

Abi_Param :: struct {
	name:    string,
	type:    Abi_Type,
	indexed: bool,
}

Val_Uint :: struct {
	value: types.U256,
}

Val_Int :: struct {
	value: types.I256,
}

Val_Address :: struct {
	value: types.Address,
}

Val_Bool :: struct {
	value: bool,
}

Val_Fixed_Bytes :: struct {
	data: [32]u8,
	len:  u8,
}

Val_Bytes :: struct {
	data: []u8,
}

Val_String :: struct {
	value: string,
}

Val_Array :: struct {
	items: []Abi_Value,
}

Val_Tuple :: struct {
	fields: []Abi_Value,
}

Abi_Value :: union {
	Val_Uint,
	Val_Int,
	Val_Address,
	Val_Bool,
	Val_Fixed_Bytes,
	Val_Bytes,
	Val_String,
	Val_Array,
	Val_Tuple,
}

State_Mutability :: enum {
	Pure,
	View,
	Non_Payable,
	Payable,
}

Abi_Function :: struct {
	name:             string,
	inputs:           []Abi_Param,
	outputs:          []Abi_Param,
	state_mutability: State_Mutability,
}

Abi_Event :: struct {
	name:      string,
	inputs:    []Abi_Param,
	anonymous: bool,
}

Abi_Error :: struct {
	name:   string,
	inputs: []Abi_Param,
}

Contract_Abi :: struct {
	constructor: Maybe(Abi_Function),
	functions:   []Abi_Function,
	events:      []Abi_Event,
	errors:      []Abi_Error,
}

Revert_Empty :: struct {}

Revert_Error :: struct {
	message: string,
}

Revert_Panic :: struct {
	code: types.U256,
}

Revert_Custom :: struct {
	selector: [4]u8,
	data:     []u8,
}

Decoded_Revert :: union {
	Revert_Empty,
	Revert_Error,
	Revert_Panic,
	Revert_Custom,
}
