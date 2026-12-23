package main

// Neutral types shared by the reference and candidate adapters.

Side_Error :: enum {
	None,
	Unsupported_Platform,
	Context_Create_Failed,
	Context_Invalid,
	Random_Failed,
	Invalid_Secret_Key,
	Invalid_Public_Key,
	Invalid_Tweak,
	Invalid_Signature,
	High_S,
	Invalid_Recovery_Id,
	Sign_Failed,
	Recover_Failed,
	Ecdh_Failed,
	Unknown,
}

Secret_Key :: [32]u8
Public_Key_Compressed :: [33]u8
Public_Key_Uncompressed :: [65]u8
Public_Key_XY :: [64]u8
Signature :: [64]u8

Recoverable_Signature :: struct {
	r: [32]u8,
	s: [32]u8,
	recovery_id: u8,
}

Op :: enum {
	None,
	Secret_Key_Verify,
	Public_Key_Create_Compressed,
	Public_Key_Create_Uncompressed,
	Public_Key_Create_XY,
	Public_Key_Compress,
	Public_Key_Decompress,
	Public_Key_Verify,
	Secret_Key_Tweak_Add,
	Public_Key_Tweak_Add,
	Sign,
	Verify,
	Sign_Recoverable,
	Recover_Compressed,
	Recover_Compressed_Allow_High_S,
	Recover_Uncompressed,
	Recover_Uncompressed_Allow_High_S,
	Recover_XY,
	Recover_XY_Allow_High_S,
	ECDH,
}

Hex_Part :: struct {
	label: string,
	data: []u8,
}

op_name :: proc(op: Op) -> string {
	switch op {
	case .None:
		return "none"
	case .Secret_Key_Verify:
		return "secret_key_verify"
	case .Public_Key_Create_Compressed:
		return "public_key_create_compressed"
	case .Public_Key_Create_Uncompressed:
		return "public_key_create_uncompressed"
	case .Public_Key_Create_XY:
		return "public_key_create_xy"
	case .Public_Key_Compress:
		return "public_key_compress"
	case .Public_Key_Decompress:
		return "public_key_decompress"
	case .Public_Key_Verify:
		return "public_key_verify"
	case .Secret_Key_Tweak_Add:
		return "secret_key_tweak_add"
	case .Public_Key_Tweak_Add:
		return "public_key_tweak_add"
	case .Sign:
		return "sign"
	case .Verify:
		return "verify"
	case .Sign_Recoverable:
		return "sign_recoverable"
	case .Recover_Compressed:
		return "recover_compressed"
	case .Recover_Compressed_Allow_High_S:
		return "recover_compressed_allow_high_s"
	case .Recover_Uncompressed:
		return "recover_uncompressed"
	case .Recover_Uncompressed_Allow_High_S:
		return "recover_uncompressed_allow_high_s"
	case .Recover_XY:
		return "recover_xy"
	case .Recover_XY_Allow_High_S:
		return "recover_xy_allow_high_s"
	case .ECDH:
		return "ecdh"
	}
	return "unknown"
}

error_name :: proc(err: Side_Error) -> string {
	switch err {
	case .None:
		return "None"
	case .Unsupported_Platform:
		return "Unsupported_Platform"
	case .Context_Create_Failed:
		return "Context_Create_Failed"
	case .Context_Invalid:
		return "Context_Invalid"
	case .Random_Failed:
		return "Random_Failed"
	case .Invalid_Secret_Key:
		return "Invalid_Secret_Key"
	case .Invalid_Public_Key:
		return "Invalid_Public_Key"
	case .Invalid_Tweak:
		return "Invalid_Tweak"
	case .Invalid_Signature:
		return "Invalid_Signature"
	case .High_S:
		return "High_S"
	case .Invalid_Recovery_Id:
		return "Invalid_Recovery_Id"
	case .Sign_Failed:
		return "Sign_Failed"
	case .Recover_Failed:
		return "Recover_Failed"
	case .Ecdh_Failed:
		return "Ecdh_Failed"
	case .Unknown:
		return "Unknown"
	}
	return "Unknown"
}

recoverable_bytes :: proc(sig: Recoverable_Signature) -> [65]u8 {
	out: [65]u8
	r := sig.r
	s := sig.s
	copy(out[:32], r[:])
	copy(out[32:64], s[:])
	out[64] = sig.recovery_id
	return out
}

slice_32 :: proc(data: []u8) -> (out: [32]u8) {
	copy(out[:], data)
	return out
}

slice_signature :: proc(data: []u8) -> (out: Signature) {
	copy(out[:], data)
	return out
}

bytes_less :: proc(a, b: []u8) -> bool {
	for i in 0 ..< len(a) {
		if a[i] != b[i] {
			return a[i] < b[i]
		}
	}
	return false
}

bytes_equal :: proc(a, b: []u8) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

bytes_sub :: proc(a, b: [32]u8) -> [32]u8 {
	out: [32]u8
	borrow: int = 0
	for i := 31; i >= 0; i -= 1 {
		d := int(a[i]) - int(b[i]) - borrow
		if d < 0 {
			d += 256
			borrow = 1
		} else {
			borrow = 0
		}
		out[i] = u8(d)
	}
	return out
}

bytes_add_one :: proc(a: [32]u8) -> [32]u8 {
	out := a
	carry: int = 1
	for i := 31; i >= 0 && carry > 0; i -= 1 {
		v := int(out[i]) + carry
		out[i] = u8(v & 0xff)
		carry = v >> 8
	}
	return out
}

is_high_s :: proc(s: [32]u8) -> bool {
	sb := s
	return bytes_less(CURVE_HALF_N[:], sb[:])
}
