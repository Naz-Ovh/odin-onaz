package signer

import secp "onaz:crypto/secp256k1"
import bip39 "onaz:crypto/bip39"
import bip32 "onaz:crypto/bip32"
import vault "onaz:crypto/vault"
import tx "onaz:chain/evm/tx"
import eip712 "onaz:chain/evm/eip712"

@(private)
map_secp_error :: proc(err: secp.Error) -> Error {
	switch err {
	case .None: return .None
	case .Unsupported_Platform: return .Secp_Unsupported_Platform
	case .Context_Create_Failed: return .Secp_Context_Create_Failed
	case .Context_Invalid: return .Secp_Context_Invalid
	case .Random_Failed: return .Secp_Random_Failed
	case .Invalid_Secret_Key: return .Secp_Invalid_Secret_Key
	case .Invalid_Public_Key: return .Secp_Invalid_Public_Key
	case .Invalid_Tweak: return .Secp_Invalid_Tweak
	case .Invalid_Signature: return .Secp_Invalid_Signature
	case .High_S: return .Secp_High_S
	case .Invalid_Recovery_Id: return .Secp_Invalid_Recovery_Id
	case .Sign_Failed: return .Secp_Sign_Failed
	case .Recover_Failed: return .Secp_Recover_Failed
	case .Ecdh_Failed: return .Secp_Ecdh_Failed
	}
	return .None
}

@(private)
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

@(private)
map_bip32_error :: proc(err: bip32.Error) -> Error {
	switch err {
	case .None: return .None
	case .Invalid_Seed_Length: return .Bip32_Invalid_Seed_Length
	case .Invalid_Key: return .Bip32_Invalid_Key
	case .Invalid_Path: return .Bip32_Invalid_Path
	case .Hardened_From_Public: return .Bip32_Hardened_From_Public
	case .Depth_Overflow: return .Bip32_Depth_Overflow
	case .Invalid_Serialization: return .Bip32_Invalid_Serialization
	case .Invalid_Checksum: return .Bip32_Invalid_Checksum
	case .Buffer_Too_Small: return .Bip32_Buffer_Too_Small
	case .Crypto_Failed: return .Bip32_Crypto_Failed
	}
	return .None
}

@(private)
map_vault_error :: proc(err: vault.Error) -> Error {
	switch err {
	case .None: return .None
	case .Invalid_Json: return .Vault_Invalid_Json
	case .Unsupported_Kdf: return .Vault_Unsupported_Kdf
	case .Unsupported_Cipher: return .Vault_Unsupported_Cipher
	case .Invalid_Params: return .Vault_Invalid_Params
	case .Invalid_Mac: return .Vault_Invalid_Mac
	case .Invalid_Format: return .Vault_Invalid_Format
	case .Unsupported_Version: return .Vault_Unsupported_Version
	case .Io_Error: return .Vault_Io_Error
	case .Random_Failed: return .Vault_Random_Failed
	case .Out_Of_Memory: return .Vault_Out_Of_Memory
	}
	return .None
}

@(private)
map_tx_error :: proc(err: tx.Error) -> Error {
	switch err {
	case .None: return .None
	case .Unsupported_Tx_Type: return .Tx_Unsupported_Tx_Type
	case .Invalid_Rlp: return .Tx_Invalid_Rlp
	case .Trailing_Bytes: return .Tx_Trailing_Bytes
	case .Invalid_Address: return .Tx_Invalid_Address
	case .Invalid_Signature: return .Tx_Invalid_Signature
	case .High_S: return .Tx_High_S
	case .Invalid_V: return .Tx_Invalid_V
	case .Invalid_Chain_Id: return .Tx_Invalid_Chain_Id
	case .Invalid_Auth_List: return .Tx_Invalid_Auth_List
	case .Empty_To_Disallowed: return .Tx_Empty_To_Disallowed
	case .Sign_Failed: return .Tx_Sign_Failed
	case .Recover_Failed: return .Tx_Recover_Failed
	case .Alloc_Failed: return .Tx_Alloc_Failed
	case .Buffer_Too_Small: return .Tx_Buffer_Too_Small
	}
	return .None
}

@(private)
map_eip712_error :: proc(err: eip712.Error) -> Error {
	switch err {
	case .None: return .None
	case .Unknown_Type: return .Eip712_Unknown_Type
	case .Invalid_Type: return .Eip712_Invalid_Type
	case .Type_Mismatch: return .Eip712_Type_Mismatch
	case .Missing_Field: return .Eip712_Missing_Field
	case .Out_Of_Range: return .Eip712_Out_Of_Range
	case .Invalid_Hex: return .Eip712_Invalid_Hex
	case .Invalid_Decimal: return .Eip712_Invalid_Decimal
	case .Invalid_Json: return .Eip712_Invalid_Json
	case .Cyclic_Type: return .Eip712_Cyclic_Type
	case .Max_Depth_Exceeded: return .Eip712_Max_Depth_Exceeded
	case .Alloc_Failed: return .Eip712_Alloc_Failed
	}
	return .None
}
