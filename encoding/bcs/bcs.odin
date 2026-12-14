// Binary Canonical Serialization (BCS) for Sui and Aptos transactions.
//
// The wire format follows the diem/bcs specification and the semantics of
// Mysten's @mysten/bcs and the Rust bcs crate: little-endian fixed-width
// integers, canonical ULEB128 lengths and variant tags, one-byte booleans
// and option tags, and no length prefix for fixed-size arrays.
//
// References: diem/bcs README and src/lib.rs (Apache-2.0), MystenLabs/sui
// @mysten/bcs (Apache-2.0).
package bcs

// MAX_DEPTH is the maximum BCS container depth, counting only structs and
// enums. Option, sequences, arrays, and strings do not add depth.
MAX_DEPTH :: 500

// MAX_SEQUENCE_LENGTH is the largest permitted variable-length sequence
// (including byte vectors and UTF-8 strings), matching diem/bcs.
MAX_SEQUENCE_LENGTH :: (1 << 31) - 1

// U256 is a 256-bit unsigned integer in four little-endian 64-bit limbs:
// limbs[0] is least significant. BCS writes it as 32 little-endian bytes.
// The package uses this local representation instead of importing
// onaz:chain/evm/types, so it stays dependency-free; an evm types.U256
// converts directly through its .limbs field.
U256 :: [4]u64

// Error is the result code of every fallible BCS operation. None is the
// zero value and means success.
Error :: enum {
	None,
	Input_Too_Short,
	Trailing_Bytes,
	Invalid_Boolean,
	Invalid_Option_Tag,
	Invalid_UTF8,
	Invalid_Variant,
	Non_Canonical_ULEB128,
	ULEB128_Overflow,
	Sequence_Too_Long,
	Length_Overflow,
	Max_Depth_Exceeded,
	Buffer_Too_Small,
	Alloc_Failed,
	Unsupported_Type,
	Missing_Value,
	Invalid_Target,
}
