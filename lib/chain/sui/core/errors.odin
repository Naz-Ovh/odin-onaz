package sui_core

import bcs "onaz:encoding/bcs"
import bip39 "onaz:crypto/bip39"
import slip10 "onaz:crypto/slip10"

// Error is the result code of every fallible operation in this package. None
// is the zero value and means success. Errors never carry key material.
Error :: enum {
	None,
	Invalid_Hex,
	Invalid_Address_Length,
	Invalid_Digest_Length,
	Invalid_Privkey_Prefix,
	Invalid_Privkey_Length,
	Invalid_Privkey_Flag,
	Invalid_Bech32,
	Invalid_Bech32_Character,
	Invalid_Bech32_Checksum,
	Invalid_Bech32_Mixed_Case,
	Invalid_Bech32_Padding,
	Invalid_Bech32_Length,
	Invalid_Mnemonic,
	Invalid_Derivation,
	Crypto_Failed,
	Invalid_Signature,
	Signature_Bad_Flag,
	Signature_Bad_Length,
	Invalid_Base64,
	Invalid_Transaction_Data,
	Buffer_Too_Small,
	Alloc_Failed,
	Bcs_Input_Too_Short,
	Bcs_Trailing_Bytes,
	Bcs_Invalid_Boolean,
	Bcs_Invalid_Option_Tag,
	Bcs_Invalid_UTF8,
	Bcs_Invalid_Variant,
	Bcs_Non_Canonical_ULEB128,
	Bcs_ULEB128_Overflow,
	Bcs_Sequence_Too_Long,
	Bcs_Length_Overflow,
	Bcs_Max_Depth_Exceeded,
	Bcs_Buffer_Too_Small,
	Bcs_Alloc_Failed,
	Bcs_Unsupported_Type,
	Bcs_Missing_Value,
	Bcs_Invalid_Target,
	Bip39_Invalid_Word_Count,
	Bip39_Invalid_Entropy_Length,
	Bip39_Unknown_Word,
	Bip39_Invalid_Checksum,
	Bip39_Random_Failed,
	Bip39_Out_Of_Memory,
	Bip39_Invalid_UTF8,
	Bip39_Invalid_Whitespace,
	Bip39_Invalid_Index,
	Bip39_Input_Too_Long,
	Slip10_Invalid_Seed_Length,
	Slip10_Invalid_Path,
	Slip10_Invalid_Index,
	Slip10_Not_Hardened,
	Slip10_Depth_Overflow,
	Slip10_Buffer_Too_Small,
	Slip10_Crypto_Failed,
}

@(private = "package", require_results)
map_bcs_error :: proc(err: bcs.Error) -> Error {
	switch err {
	case .None: return .None
	case .Input_Too_Short: return .Bcs_Input_Too_Short
	case .Trailing_Bytes: return .Bcs_Trailing_Bytes
	case .Invalid_Boolean: return .Bcs_Invalid_Boolean
	case .Invalid_Option_Tag: return .Bcs_Invalid_Option_Tag
	case .Invalid_UTF8: return .Bcs_Invalid_UTF8
	case .Invalid_Variant: return .Bcs_Invalid_Variant
	case .Non_Canonical_ULEB128: return .Bcs_Non_Canonical_ULEB128
	case .ULEB128_Overflow: return .Bcs_ULEB128_Overflow
	case .Sequence_Too_Long: return .Bcs_Sequence_Too_Long
	case .Length_Overflow: return .Bcs_Length_Overflow
	case .Max_Depth_Exceeded: return .Bcs_Max_Depth_Exceeded
	case .Buffer_Too_Small: return .Bcs_Buffer_Too_Small
	case .Alloc_Failed: return .Bcs_Alloc_Failed
	case .Unsupported_Type: return .Bcs_Unsupported_Type
	case .Missing_Value: return .Bcs_Missing_Value
	case .Invalid_Target: return .Bcs_Invalid_Target
	}
	return .None
}

@(private = "package", require_results)
map_bip39_error :: proc(err: bip39.Error) -> Error {
	switch err {
	case .None: return .None
	case .Invalid_Word_Count: return .Bip39_Invalid_Word_Count
	case .Invalid_Entropy_Length: return .Bip39_Invalid_Entropy_Length
	case .Unknown_Word: return .Bip39_Unknown_Word
	case .Invalid_Checksum: return .Bip39_Invalid_Checksum
	case .Random_Failed: return .Bip39_Random_Failed
	case .Out_Of_Memory: return .Bip39_Out_Of_Memory
	case .Invalid_UTF8: return .Bip39_Invalid_UTF8
	case .Invalid_Whitespace: return .Bip39_Invalid_Whitespace
	case .Invalid_Index: return .Bip39_Invalid_Index
	case .Input_Too_Long: return .Bip39_Input_Too_Long
	}
	return .None
}

@(private = "package", require_results)
map_slip10_error :: proc(err: slip10.Error) -> Error {
	switch err {
	case .None: return .None
	case .Invalid_Seed_Length: return .Slip10_Invalid_Seed_Length
	case .Invalid_Path: return .Slip10_Invalid_Path
	case .Invalid_Index: return .Slip10_Invalid_Index
	case .Not_Hardened: return .Slip10_Not_Hardened
	case .Depth_Overflow: return .Slip10_Depth_Overflow
	case .Buffer_Too_Small: return .Slip10_Buffer_Too_Small
	case .Crypto_Failed: return .Slip10_Crypto_Failed
	}
	return .None
}
