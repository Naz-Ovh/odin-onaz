package client

import types "onaz:chain/evm/types"

// Checked ERC-4337 v0.7/v0.8 packed fields and standard userOpHash hashing.
// All paths use stack storage only; no signing, submission or heap allocation.
// Dynamic initCode, callData and paymasterData are borrowed for the call.
//
// Wire packing uses the full uint128 width for accountGasLimits, gasFees and
// paymasterAndData gas fields, and uint256 preVerificationGas. EntryPoint
// v0.7/v0.8 _validatePrepayment separately enforces AA94: all seven gas
// values, including preVerificationGas, must be <= type(uint120).max. Packing
// and hashing keep the wire rules; call user_operation_check_aa94 before
// execution/submission to apply the stricter EntryPoint limit.

User_Operation_Version :: enum u8 {
	Unknown = 0,
	V07,
	V08,
}

User_Operation_7702 :: struct {
	delegate: types.Address,
	verified: bool,
}

User_Operation_Error :: enum {
	None,
	Null_Operation,
	Invalid_Version,
	Invalid_EntryPoint,
	Invalid_Chain_Id,
	Out_Of_Range,
	Fee_Ordering,
	Invalid_Paymaster,
	Buffer_Too_Small,
	Aliasing,
	EntryPoint_AA94_Overflow,
	Unsupported_7702,
	Missing_7702_Delegate,
	Unverified_7702_Delegate,
	Invalid_7702_Delegate,
	Invalid_7702_Options,
	Invalid_7702_Chain_Id,
	Invalid_7702_Nonce,
	Invalid_7702_Authority,
	Invalid_7702_Signature,
	High_7702_S,
	Mismatched_7702_Delegate,
	Unverified_7702_Authorization,
	Invalid_7702_Context,
	Allocation_Failed,
}

User_Operation_Packed :: struct {
	account_gas_limits: types.Hash,
	gas_fees:           types.Hash,
}

User_Operation :: struct {
	version:                             User_Operation_Version,
	entry_point:                         types.Address,
	chain_id:                            types.U256,
	sender:                              types.Address,
	nonce:                               types.U256,
	init_code:                           []u8,
	call_data:                           []u8,
	verification_gas_limit:              types.U256,
	call_gas_limit:                      types.U256,
	pre_verification_gas:                types.U256,
	max_priority_fee_per_gas:            types.U256,
	max_fee_per_gas:                     types.U256,
	paymaster:                           Maybe(types.Address),
	paymaster_verification_gas_limit:    types.U256,
	paymaster_post_op_gas_limit:         types.U256,
	paymaster_data:                      []u8,
	eip7702:                             Maybe(User_Operation_7702),
	// eip7702_auth borrows a Bundler_7702_Authorization produced by
	// bundler_7702_verify_authorization for the ERC-7769 eip7702Auth field;
	// nil omits it. Validation compares stored values only; trust in the
	// recovered authority comes from that constructor. Caller keeps it alive.
	eip7702_auth:                        ^Bundler_7702_Authorization,
}

@(private)
UOP_PAYMASTER_DATA_OFFSET :: 52

@(private)
UOP_EIP712_DOMAIN_TYPEHASH :: types.Hash{
	0x8b, 0x73, 0xc3, 0xc6, 0x9b, 0xb8, 0xfe, 0x3d,
	0x51, 0x2e, 0xcc, 0x4c, 0xf7, 0x59, 0xcc, 0x79,
	0x23, 0x9f, 0x7b, 0x17, 0x9b, 0x0f, 0xfa, 0xca,
	0xa9, 0xa7, 0x5d, 0x52, 0x2b, 0x39, 0x40, 0x0f,
}

@(private)
UOP_PACKED_TYPEHASH :: types.Hash{
	0x29, 0xa0, 0xbc, 0xa4, 0xaf, 0x4b, 0xe3, 0x42,
	0x13, 0x98, 0xda, 0x00, 0x29, 0x5e, 0x58, 0xe6,
	0xd7, 0xde, 0x38, 0xcb, 0x49, 0x22, 0x14, 0x75,
	0x4c, 0xb6, 0xa4, 0x75, 0x07, 0xdd, 0x6f, 0x8e,
}

@(private)
UOP_DOMAIN_NAME_HASH :: types.Hash{
	0x36, 0x4d, 0xa2, 0x8a, 0x5c, 0x92, 0xbc, 0xc8,
	0x7f, 0xe9, 0x7c, 0x88, 0x13, 0xa6, 0xc6, 0xb8,
	0xa3, 0xa0, 0x49, 0xb0, 0xea, 0x0a, 0x32, 0x8f,
	0xcb, 0x0b, 0x4f, 0x0e, 0x00, 0x33, 0x75, 0x86,
}

@(private)
UOP_DOMAIN_VERSION_HASH :: types.Hash{
	0xc8, 0x9e, 0xfd, 0xaa, 0x54, 0xc0, 0xf2, 0x0c,
	0x7a, 0xdf, 0x61, 0x28, 0x82, 0xdf, 0x09, 0x50,
	0xf5, 0xa9, 0x51, 0x63, 0x7e, 0x03, 0x07, 0xcd,
	0xcb, 0x4c, 0x67, 0x2f, 0x29, 0x8b, 0x8b, 0xc6,
}

@(private, require_results)
user_op_fits_u128 :: proc(v: types.U256) -> bool {
	return v.limbs[2] == 0 && v.limbs[3] == 0
}

@(private, require_results)
user_op_fits_u120 :: proc(v: types.U256) -> bool {
	if !user_op_fits_u128(v) {
		return false
	}
	u := (u128(v.limbs[1]) << 64) | u128(v.limbs[0])
	return u <= (u128(1) << 120) - 1
}

@(private, require_results)
user_op_ranges_overlap :: proc(a: rawptr, a_len: int, b: rawptr, b_len: int) -> bool {
	if a == nil || b == nil || a_len <= 0 || b_len <= 0 {
		return false
	}
	ap := uintptr(a)
	bp := uintptr(b)
	al := uintptr(a_len)
	bl := uintptr(b_len)
	if ap <= bp {
		return bp - ap < al
	}
	return ap - bp < bl
}

@(private, require_results)
user_op_pack_pair :: proc(high, low: types.U256) -> types.Hash {
	hb := types.u256_to_be_bytes(high)
	lb := types.u256_to_be_bytes(low)
	out: types.Hash
	copy(out[:16], hb[16:32])
	copy(out[16:], lb[16:32])
	return out
}

// user_operation_pack_account_gas_limits packs verificationGasLimit (high
// uint128) and callGasLimit (low uint128), rejecting values above uint128.
@(require_results)
user_operation_pack_account_gas_limits :: proc(
	verification_gas_limit, call_gas_limit: types.U256,
) -> (types.Hash, User_Operation_Error) {
	if !user_op_fits_u128(verification_gas_limit) || !user_op_fits_u128(call_gas_limit) {
		return {}, .Out_Of_Range
	}
	return user_op_pack_pair(verification_gas_limit, call_gas_limit), .None
}

// user_operation_pack_gas_fees packs maxPriorityFeePerGas (high uint128) and
// maxFeePerGas (low uint128), enforcing uint128 bounds and priority <= max.
@(require_results)
user_operation_pack_gas_fees :: proc(
	max_priority_fee_per_gas, max_fee_per_gas: types.U256,
) -> (types.Hash, User_Operation_Error) {
	if !user_op_fits_u128(max_priority_fee_per_gas) || !user_op_fits_u128(max_fee_per_gas) {
		return {}, .Out_Of_Range
	}
	if types.u256_cmp(max_priority_fee_per_gas, max_fee_per_gas) > 0 {
		return {}, .Fee_Ordering
	}
	return user_op_pack_pair(max_priority_fee_per_gas, max_fee_per_gas), .None
}

@(private, require_results)
user_op_is_7702_marker :: proc(init_code: []u8) -> bool {
	if len(init_code) < 2 || init_code[0] != 0x77 || init_code[1] != 0x02 {
		return false
	}
	check_len := min(len(init_code), 20)
	for i in 2 ..< check_len {
		if init_code[i] != 0 {
			return false
		}
	}
	return true
}

@(private, require_results)
user_operation_validate_wire :: proc(op: ^User_Operation) -> User_Operation_Error {
	if op == nil {
		return .Null_Operation
	}
	if op.version != .V07 && op.version != .V08 {
		return .Invalid_Version
	}
	if types.address_is_zero(op.entry_point) {
		return .Invalid_EntryPoint
	}
	if types.u256_is_zero(op.chain_id) {
		return .Invalid_Chain_Id
	}
	if !user_op_fits_u128(op.verification_gas_limit) ||
		!user_op_fits_u128(op.call_gas_limit) ||
		!user_op_fits_u128(op.max_priority_fee_per_gas) ||
		!user_op_fits_u128(op.max_fee_per_gas) {
		return .Out_Of_Range
	}
	if types.u256_cmp(op.max_priority_fee_per_gas, op.max_fee_per_gas) > 0 {
		return .Fee_Ordering
	}
	if paymaster, has_paymaster := op.paymaster.?; has_paymaster {
		if types.address_is_zero(paymaster) {
			return .Invalid_Paymaster
		}
		if !user_op_fits_u128(op.paymaster_verification_gas_limit) ||
			!user_op_fits_u128(op.paymaster_post_op_gas_limit) {
			return .Out_Of_Range
		}
	} else {
		if !types.u256_is_zero(op.paymaster_verification_gas_limit) ||
			!types.u256_is_zero(op.paymaster_post_op_gas_limit) ||
			len(op.paymaster_data) != 0 {
			return .Invalid_Paymaster
		}
	}
	marker := user_op_is_7702_marker(op.init_code)
	if marker {
		if op.version == .V07 {
			return .Unsupported_7702
		}
		if option, ok := op.eip7702.?; ok {
			if !option.verified {
				return .Unverified_7702_Delegate
			}
			if types.address_is_zero(option.delegate) {
				return .Invalid_7702_Delegate
			}
		} else {
			return .Missing_7702_Delegate
		}
	} else if _, ok := op.eip7702.?; ok {
		return .Invalid_7702_Options
	}
	if auth := op.eip7702_auth; auth != nil {
		if op.version == .V07 {
			return .Unsupported_7702
		}
		if auth^ == (Bundler_7702_Authorization{}) {
			return .Unverified_7702_Authorization
		}
		if types.address_is_zero(auth.authority) || auth.authority != op.sender {
			return .Invalid_7702_Authority
		}
		// EIP-7702 behavior: nonce must be less than 2**64 - 1.
		if auth.authorization.auth.nonce == max(u64) {
			return .Invalid_7702_Nonce
		}
		// EIP-7702 behavior step 1: chain id is 0 (universal) or op chain.
		if !types.u256_is_zero(auth.authorization.auth.chain_id) &&
			!types.u256_eq(auth.authorization.auth.chain_id, op.chain_id) {
			return .Invalid_7702_Chain_Id
		}
		if !types.signature_is_valid(auth.authorization.signature) {
			return .Invalid_7702_Signature
		}
		if !types.signature_is_low_s(auth.authorization.signature) {
			return .High_7702_S
		}
		if marker {
			option, _ := op.eip7702.?
			if auth.authorization.auth.address != option.delegate {
				return .Mismatched_7702_Delegate
			}
		}
	}
	return .None
}

// user_operation_check_aa94 applies the EntryPoint v0.7/v0.8 AA94 execution
// guard from _validatePrepayment: all gas values, including the uint256
// preVerificationGas, must be <= type(uint120).max. Wire packing/hash allow
// the full uint128 packed width; this check rejects values that EntryPoint
// would reject at execution.
@(require_results)
user_operation_check_aa94 :: proc(
	op: ^User_Operation,
) -> User_Operation_Error {
	if err := user_operation_validate_wire(op); err != .None {
		return err
	}
	if !user_op_fits_u120(op.verification_gas_limit) ||
		!user_op_fits_u120(op.call_gas_limit) ||
		!user_op_fits_u120(op.pre_verification_gas) ||
		!user_op_fits_u120(op.max_priority_fee_per_gas) ||
		!user_op_fits_u120(op.max_fee_per_gas) ||
		!user_op_fits_u120(op.paymaster_verification_gas_limit) ||
		!user_op_fits_u120(op.paymaster_post_op_gas_limit) {
		return .EntryPoint_AA94_Overflow
	}
	return .None
}

// user_operation_pack_fields validates wire uint128 bounds, fee ordering and
// paymaster rules, returning the two fixed bytes32 packed fields used by
// v0.7/v0.8. It does not apply the EntryPoint AA94 uint120 execution limit.
@(require_results)
user_operation_pack_fields :: proc(
	op: ^User_Operation,
) -> (User_Operation_Packed, User_Operation_Error) {
	if err := user_operation_validate_wire(op); err != .None {
		return {}, err
	}
	return User_Operation_Packed{
		account_gas_limits = user_op_pack_pair(op.verification_gas_limit, op.call_gas_limit),
		gas_fees = user_op_pack_pair(op.max_priority_fee_per_gas, op.max_fee_per_gas),
	}, .None
}

// user_operation_paymaster_and_data_size returns the packed length: 0 with no
// paymaster, otherwise 52-byte static prefix plus paymasterData length.
@(require_results)
user_operation_paymaster_and_data_size :: proc(
	op: ^User_Operation,
) -> (int, User_Operation_Error) {
	if err := user_operation_validate_wire(op); err != .None {
		return 0, err
	}
	if _, ok := op.paymaster.?; !ok {
		return 0, .None
	}
	if len(op.paymaster_data) > max(int) - UOP_PAYMASTER_DATA_OFFSET {
		return 0, .Out_Of_Range
	}
	return UOP_PAYMASTER_DATA_OFFSET + len(op.paymaster_data), .None
}

@(private)
user_op_fill_paymaster_prefix :: proc(prefix: ^[52]u8, op: ^User_Operation) {
	paymaster, _ := op.paymaster.?
	prefix^ = {}
	copy(prefix[:20], paymaster[:])
	ver_b := types.u256_to_be_bytes(op.paymaster_verification_gas_limit)
	post_b := types.u256_to_be_bytes(op.paymaster_post_op_gas_limit)
	copy(prefix[20:36], ver_b[16:32])
	copy(prefix[36:52], post_b[16:32])
}

// user_operation_paymaster_and_data_buf writes the packed paymasterAndData
// (20-byte address, 16-byte verification gas, 16-byte postOp gas, data) into
// dst. No allocation occurs; a short dst is rejected before any write.
@(require_results)
user_operation_paymaster_and_data_buf :: proc(
	op: ^User_Operation,
	dst: []u8,
) -> ([]u8, User_Operation_Error) {
	size, serr := user_operation_paymaster_and_data_size(op)
	if serr != .None {
		return nil, serr
	}
	if len(dst) < size {
		return nil, .Buffer_Too_Small
	}
	if size == 0 {
		return dst[:0], .None
	}
	// The written region must not overwrite the operation descriptor or
	// borrowed paymasterData; reject before writing any byte.
	if user_op_ranges_overlap(
		raw_data(dst), size, rawptr(op), size_of(User_Operation),
	) || user_op_ranges_overlap(
		raw_data(dst), size, raw_data(op.paymaster_data), len(op.paymaster_data),
	) {
		return nil, .Aliasing
	}
	prefix: [52]u8
	user_op_fill_paymaster_prefix(&prefix, op)
	copy(dst[:52], prefix[:])
	copy(dst[52:size], op.paymaster_data)
	return dst[:size], .None
}

@(private, require_results)
user_op_paymaster_and_data_hash :: proc(op: ^User_Operation) -> types.Hash {
	if _, ok := op.paymaster.?; !ok {
		return types.keccak256(nil)
	}
	prefix: [52]u8
	user_op_fill_paymaster_prefix(&prefix, op)
	return types.keccak256_multi(prefix[:], op.paymaster_data)
}

@(private)
user_op_put_word :: proc(dst: []u8, word_index: int, word: [32]u8) {
	local_word := word
	copy(dst[word_index * 32:word_index * 32 + 32], local_word[:])
}

@(private)
user_op_put_u256 :: proc(dst: []u8, word_index: int, value: types.U256) {
	word := types.u256_to_be_bytes(value)
	user_op_put_word(dst, word_index, word)
}

@(private)
user_op_put_address :: proc(dst: []u8, word_index: int, addr: types.Address) {
	word: [32]u8
	local_addr := addr
	copy(word[12:], local_addr[:])
	user_op_put_word(dst, word_index, word)
}

@(private)
user_op_put_hash :: proc(dst: []u8, word_index: int, hash: types.Hash) {
	word: [32]u8
	local_hash := hash
	copy(word[:], local_hash[:])
	user_op_put_word(dst, word_index, word)
}

// user_operation_hash computes the standard EntryPoint v0.7 or v0.8
// getUserOpHash. v0.7 hashes the ABI encoding of the unpadded fields and outer
// (hash, entryPoint, chainId). v0.8 uses EIP-712 domain ERC4337/1 with
// PACKED_USEROP_TYPEHASH. It enforces wire packing bounds (uint128 packed
// fields, uint256 preVerificationGas) but intentionally does not apply the
// AA94 uint120 execution limit; use user_operation_check_aa94 separately.
// EIP-7702 initCode requires explicit v0.8 verified delegate; v0.7 rejects it.
@(require_results)
user_operation_hash :: proc(
	op: ^User_Operation,
) -> (types.Hash, User_Operation_Error) {
	if err := user_operation_validate_wire(op); err != .None {
		return {}, err
	}
	packed := User_Operation_Packed{
		account_gas_limits = user_op_pack_pair(op.verification_gas_limit, op.call_gas_limit),
		gas_fees = user_op_pack_pair(op.max_priority_fee_per_gas, op.max_fee_per_gas),
	}
	init_hash: types.Hash
	marker := user_op_is_7702_marker(op.init_code)
	if marker {
		option, _ := op.eip7702.?
		delegate := option.delegate
		if len(op.init_code) > 20 {
			init_hash = types.keccak256_multi(delegate[:], op.init_code[20:])
		} else {
			init_hash = types.keccak256(delegate[:])
		}
	} else {
		init_hash = types.keccak256(op.init_code)
	}
	call_hash := types.keccak256(op.call_data)
	paymaster_hash := user_op_paymaster_and_data_hash(op)

	switch op.version {
	case .V07:
		inner_buf: [8 * 32]u8
		user_op_put_address(inner_buf[:], 0, op.sender)
		user_op_put_u256(inner_buf[:], 1, op.nonce)
		user_op_put_hash(inner_buf[:], 2, init_hash)
		user_op_put_hash(inner_buf[:], 3, call_hash)
		user_op_put_hash(inner_buf[:], 4, packed.account_gas_limits)
		user_op_put_u256(inner_buf[:], 5, op.pre_verification_gas)
		user_op_put_hash(inner_buf[:], 6, packed.gas_fees)
		user_op_put_hash(inner_buf[:], 7, paymaster_hash)
		inner_hash := types.keccak256(inner_buf[:])
		outer_buf: [3 * 32]u8
		user_op_put_hash(outer_buf[:], 0, inner_hash)
		user_op_put_address(outer_buf[:], 1, op.entry_point)
		user_op_put_u256(outer_buf[:], 2, op.chain_id)
		return types.keccak256(outer_buf[:]), .None
	case .V08:
		struct_buf: [9 * 32]u8
		user_op_put_hash(struct_buf[:], 0, UOP_PACKED_TYPEHASH)
		user_op_put_address(struct_buf[:], 1, op.sender)
		user_op_put_u256(struct_buf[:], 2, op.nonce)
		user_op_put_hash(struct_buf[:], 3, init_hash)
		user_op_put_hash(struct_buf[:], 4, call_hash)
		user_op_put_hash(struct_buf[:], 5, packed.account_gas_limits)
		user_op_put_u256(struct_buf[:], 6, op.pre_verification_gas)
		user_op_put_hash(struct_buf[:], 7, packed.gas_fees)
		user_op_put_hash(struct_buf[:], 8, paymaster_hash)
		struct_hash := types.keccak256(struct_buf[:])
		domain_buf: [5 * 32]u8
		user_op_put_hash(domain_buf[:], 0, UOP_EIP712_DOMAIN_TYPEHASH)
		user_op_put_hash(domain_buf[:], 1, UOP_DOMAIN_NAME_HASH)
		user_op_put_hash(domain_buf[:], 2, UOP_DOMAIN_VERSION_HASH)
		user_op_put_u256(domain_buf[:], 3, op.chain_id)
		user_op_put_address(domain_buf[:], 4, op.entry_point)
		domain_hash := types.keccak256(domain_buf[:])
		prefix := [2]u8{0x19, 0x01}
		return types.keccak256_multi(prefix[:], domain_hash[:], struct_hash[:]), .None
	case .Unknown:
		return {}, .Invalid_Version
	}
	return {}, .Invalid_Version
}
