package sui_core

// Sui transaction data model (BCS layout).
//
// Every union below lists its variants in the exact declaration order of the
// corresponding Sui Rust enum, so an Odin union's variant index equals the
// BCS enum index. The Rust and TypeScript definitions this mirrors are in
// MystenLabs/sui `crates/sui-types/src/transaction.rs`,
// `crates/sui-types/src/type_input.rs`, and
// MystenLabs/ts-sdks `packages/sui/src/bcs/bcs.ts` and
// `packages/sui/src/bcs/transactions.ts` (both Apache-2.0).
//
// Notable wire-format details:
//   - ObjectID / SuiAddress are fixed [u8; 32] (no length prefix).
//   - ObjectDigest is serialized through serde_as Bytes, so BCS writes a
//     ULEB128 length (0x20) followed by the 32 digest bytes, exactly like
//     @mysten/sui bcs.byteVector().
//   - TransactionData is enum { V1(TransactionDataV1) }, index 0, and
//     TransactionDataV1.kind starts with TransactionKind's ULEB128 tag.
//     TransactionKind::ProgrammableTransaction is index 0.

SUI_ADDRESS_SIZE :: 32
OBJECT_DIGEST_SIZE :: 32
ED25519_FLAG :: u8(0x00)
ED25519_PUBLIC_KEY_SIZE :: 32
ED25519_SIGNATURE_SIZE :: 64
SERIALIZED_SIGNATURE_SIZE :: 97 // flag + signature + public key

// Object_Digest is a 32-byte Sui object digest. Its BCS form is a byte vector
// with a 0x20 length prefix, not a fixed 32-byte array.
Object_Digest :: distinct [32]u8

// Object_Ref mirrors sui-types `ObjectRef = (ObjectID, SequenceNumber,
// ObjectDigest)`. `version` is a little-endian u64.
Object_Ref :: struct {
	object_id: Address,
	version:   u64,
	digest:    Object_Digest,
}

object_digest_bytes :: proc(digest: Object_Digest) -> [32]u8 {
	raw := ([32]u8)(digest)
	return raw
}

object_digest_from_bytes :: proc(bytes: [32]u8) -> Object_Digest {
	out := (Object_Digest)(bytes)
	return out
}

// ObjectArg (sui-types transaction.rs) variant order:
//   0 ImmOrOwnedObject(ObjectRef)
//   1 SharedObject { id, initial_shared_version, mutability }
//   2 Receiving(ObjectRef)
Shared_Object_Mutability :: enum u8 {
	Immutable           = 0,
	Mutable             = 1,
	Non_Exclusive_Write = 2,
}

Object_Arg_Imm_Or_Owned :: struct {
	reference: Object_Ref,
}

Object_Arg_Shared :: struct {
	id:                     Address,
	initial_shared_version: u64,
	mutability:             Shared_Object_Mutability,
}

Object_Arg_Receiving :: struct {
	reference: Object_Ref,
}

Object_Arg :: union {
	Object_Arg_Imm_Or_Owned, // index 0
	Object_Arg_Shared,       // index 1
	Object_Arg_Receiving,    // index 2
}

// CallArg (sui-types transaction.rs) variant order:
//   0 Pure(Vec<u8>)
//   1 Object(ObjectArg)
//   2 FundsWithdrawal(FundsWithdrawalArg) -- newer address-balance variant,
//     not modeled here; decoder rejects tag 2 rather than misreading it.
Call_Arg_Pure :: struct {
	bytes: []u8,
}

Call_Arg_Object :: struct {
	object: Object_Arg,
}

Call_Arg :: union {
	Call_Arg_Pure,   // index 0
	Call_Arg_Object, // index 1
}

// TypeInput (crates/sui-types/src/type_input.rs) variant order:
//   0 Bool, 1 U8, 2 U64, 3 U128, 4 Address, 5 Signer, 6 Vector(Box),
//   7 Struct(Box<StructInput>), 8 U16, 9 U32, 10 U256.
// The same order as Move's TypeTag, with StructInput fields
// { address, module, name, type_params }.
Type_Input_Bool :: struct {}
Type_Input_U8 :: struct {}
Type_Input_U64 :: struct {}
Type_Input_U128 :: struct {}
Type_Input_Address :: struct {}
Type_Input_Signer :: struct {}
Type_Input_Vector :: struct {
	element: ^Type_Input,
}
Type_Input_Struct :: struct {
	address:     Address,
	module:      string,
	name:        string,
	type_params: []Type_Input,
}
Type_Input_U16 :: struct {}
Type_Input_U32 :: struct {}
Type_Input_U256 :: struct {}

Type_Input :: union {
	Type_Input_Bool,    // index 0
	Type_Input_U8,      // index 1
	Type_Input_U64,     // index 2
	Type_Input_U128,    // index 3
	Type_Input_Address, // index 4
	Type_Input_Signer,  // index 5
	Type_Input_Vector,  // index 6
	Type_Input_Struct,  // index 7
	Type_Input_U16,     // index 8
	Type_Input_U32,     // index 9
	Type_Input_U256,    // index 10
}

// Argument (sui-types transaction.rs) variant order:
//   0 GasCoin, 1 Input(u16), 2 Result(u16), 3 NestedResult(u16, u16).
Argument_Gas_Coin :: struct {}
Argument_Input :: struct {
	index: u16,
}
Argument_Result :: struct {
	index: u16,
}
Argument_Nested_Result :: struct {
	command: u16,
	index:   u16,
}

Argument :: union {
	Argument_Gas_Coin,      // index 0
	Argument_Input,         // index 1
	Argument_Result,        // index 2
	Argument_Nested_Result, // index 3
}

Programmable_Move_Call :: struct {
	package_id:     Address,
	module:         string,
	function:       string,
	type_arguments: []Type_Input,
	arguments:      []Argument,
}

// Command (sui-types transaction.rs) variant order:
//   0 MoveCall(ProgrammableMoveCall)
//   1 TransferObjects(Vec<Argument>, Argument)
//   2 SplitCoins(Argument, Vec<Argument>)
//   3 MergeCoins(Argument, Vec<Argument>)
//   4 Publish(Vec<Vec<u8>>, Vec<ObjectID>)
//   5 MakeMoveVec(Option<TypeInput>, Vec<Argument>)
//   6 Upgrade(Vec<Vec<u8>>, Vec<ObjectID>, ObjectID, Argument)
// Publish is kept in position 4 so MakeMoveVec is encoded with tag 5.
Command_Move_Call :: struct {
	call: Programmable_Move_Call,
}
Command_Transfer_Objects :: struct {
	objects: []Argument,
	address: Argument,
}
Command_Split_Coins :: struct {
	coin:    Argument,
	amounts: []Argument,
}
Command_Merge_Coins :: struct {
	destination: Argument,
	sources:     []Argument,
}
Command_Publish :: struct {
	modules:      [][]u8,
	dependencies: []Address,
}
Command_Make_Move_Vec :: struct {
	type_input: Maybe(Type_Input),
	elements:   []Argument,
}
Command_Upgrade :: struct {
	modules:      [][]u8,
	dependencies: []Address,
	package_id:   Address,
	ticket:       Argument,
}

Command :: union {
	Command_Move_Call,        // index 0
	Command_Transfer_Objects, // index 1
	Command_Split_Coins,      // index 2
	Command_Merge_Coins,      // index 3
	Command_Publish,          // index 4
	Command_Make_Move_Vec,    // index 5
	Command_Upgrade,          // index 6
}

Programmable_Transaction :: struct {
	inputs:   []Call_Arg,
	commands: []Command,
}

// TransactionKind (sui-types transaction.rs) variant order begins with
// ProgrammableTransaction index 0; the remaining system variants are not
// modeled and decode as .Invalid_Transaction_Data.
Transaction_Kind_Programmable :: struct {
	transaction: Programmable_Transaction,
}

Transaction_Kind :: union {
	Transaction_Kind_Programmable, // index 0
}

Gas_Data :: struct {
	payment: []Object_Ref,
	owner:   Address,
	price:   u64,
	budget:  u64,
}

// TransactionExpiration (sui-types transaction.rs) variant order:
//   0 None, 1 Epoch(EpochId), 2 ValidDuring, 3 Validity.
// Only None and Epoch are modeled; later variants decode as an error.
Expiration_None :: struct {}
Expiration_Epoch :: struct {
	epoch: u64,
}

Transaction_Expiration :: union {
	Expiration_None,  // index 0
	Expiration_Epoch, // index 1
}

// Transaction_Data is TransactionData::V1(TransactionDataV1) with the outer
// V1 enum tag written by transaction_data_encode/decode. Fields follow
// TransactionDataV1's order: kind, sender, gas_data, expiration.
Transaction_Data :: struct {
	kind:       Transaction_Kind,
	sender:     Address,
	gas_data:   Gas_Data,
	expiration: Transaction_Expiration,
}
